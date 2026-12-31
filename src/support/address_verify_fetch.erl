%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc Scheduled supplier downloads and staged release activation.
%% @end

%% Copyright 2026 Marc Worrell
%%
%% Licensed under the Apache License, Version 2.0 (the "License");
%% you may not use this file except in compliance with the License.
%% You may obtain a copy of the License at
%%
%%     http://www.apache.org/licenses/LICENSE-2.0
%%
%% Unless required by applicable law or agreed to in writing, software
%% distributed under the License is distributed on an "AS IS" BASIS,
%% WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
%% See the License for the specific language governing permissions and
%% limitations under the License.

-module(address_verify_fetch).
-moduledoc("
Scheduled supplier downloads from the fifth of each month. Discovers full
national Standard releases and uses ordered deltas thereafter. Legacy explicit
HTTPS, FTP, FTPS and SFTP file lists remain supported. Failed transfers or imports never
replace active data.
").
-export([
    run/1,
    run_now/1,
    rebuild/1,
    test_connection/1,
    download/3
]).
-include_lib("zotonic_core/include/zotonic.hrl").
-include_lib("kernel/include/file.hrl").

-spec run(z:context()) -> ok | {delay, calendar:datetime()}.
run(Context) ->
    {Date, _} = calendar:universal_time(),
    case address_verify_supplier:scheduled(Date) andalso
        z_convert:to_bool(m_config:get_value(mod_address_verify, updates_enabled, Context)) of
        true -> run_mode(check, Context);
        false -> ok
    end,
    case z_convert:to_bool(m_config:get_value(mod_address_verify, updates_enabled, Context)) of
        true -> {delay, address_verify_supplier:next_update(true,
            m_config:get_value(mod_address_verify, last_release, Context), calendar:universal_time())};
        false -> ok
    end.

run_now(Context) ->
    run_mode(check, Context).

rebuild(Context) ->
    run_mode(full, Context).

run_mode(Mode, Context) ->
    global:trans({{?MODULE, z_context:site(Context)}, self()}, fun() ->
        address_verify_job:run(fun() -> fetch(Mode, Context) end, Context)
    end),
    ok.

fetch(Mode, Context) ->
    {Date, _} = calendar:universal_time(),
    Release = address_verify_supplier:month(Date),
    %% Allow a same-month upgrade after the supplier grants ZIP+4 access.
    Last = case m_config:get_value(mod_address_verify, last_kind, Context) of
        <<"zip_city">> -> undefined;
        _ -> m_config:get_value(mod_address_verify, last_release, Context)
    end,
    case {m_address_verify_download:config(Context), Last, Mode} of
        {undefined, _, _} -> record_status(error, <<"Enter and save your ZIP-Codes.com connection details first.">>, Context);
        {_, Release, check} -> record_status(ok, <<"This month’s release has already been imported. Review Releases if it is waiting for activation."/utf8>>, Context);
        {Config, _, _} when is_map(Config) -> fetch_config(Config, Release, Mode, Context)
    end.

fetch_config(Config, Release, Mode, Context) ->
    record_status(running, <<"Checking supplier release files">>, Context),
    Dir = filename:join(m_address_verify:directory(Context), <<"download-", (z_ids:identifier(16))/binary>>),
    ok = filelib:ensure_dir(filename:join(Dir, ".keep")),
    try
        {Plan, Files} = case Config of
            #{source := zip_codes} -> supplier_download(Config, Release, Mode, Dir, Context);
            _ -> {#{kind => full, month => Release}, download_files(Config, Dir, Context)}
        end,
        case maps:get(kind, Plan) of
            current -> record_status(ok, <<"The active dataset is already current.">>, Context);
            _ ->
                true = Files =/= [],
                %% Configuration values are UTF-8 text, not arbitrary digest bytes.
                address_verify_progress:phase(checking, length(Files), length(Files), Context),
                Hash = binary:encode_hex(crypto:hash(sha256, iolist_to_binary([address_verify_import:digest(F) || F <- Files]))),
                LastMonth = m_config:get_value(mod_address_verify, last_release, Context),
                case {m_config:get_value(mod_address_verify, last_digest, Context), Mode, LastMonth} of
                    {Hash, check, Release} -> record_status(ok, <<"No changed data found.">>, Context);
                    _ -> import(Files, Release, Hash, Plan, Mode, Context)
                end
        end
    catch
        throw:{supplier, incomplete_release} -> record_status(error, <<"The current release is incomplete: need all 62 state/territory files and the current full ZIP/city companion. Check the two remote folders and file publication dates.">>, Context);
        throw:{supplier, ambiguous_release} -> record_status(error, <<"Multiple copies of a required file were found. Point the connection at the supplier’s current-release folders."/utf8>>, Context);
        _:_ -> record_status(error, <<"Download/import failed. Check saved connection details, the SFTP server key (if applicable), assigned folders and free disk space. Scheduled checks retry after the 5th; active data is unchanged.">>, Context)
    after
        address_verify_progress:clear(Context),
        file:del_dir_r(Dir)
    end.

supplier_download(Config, Release, Mode, Dir, Context) ->
    with_supplier(Config, Context, fun(Transport, Session) ->
        Listing = Transport:discover(Session, Config),
        Active = m_address_verify_store:active(Context),
        BaseId = case Active of
            undefined -> undefined;
            #{id := ActiveId} -> ActiveId
        end,
        Plan = (plan(Listing, Active, Release, Mode, Context))#{base_id => BaseId},
        case Plan of
            #{kind := current} -> {Plan, []};
            _ ->
                Message = case Plan of
                    #{kind := zip_city} -> <<"ZIP+4 unavailable. Downloading ZIP/city data only.">>;
                    #{kind := delta} -> <<"Downloading consecutive monthly deltas and the full ZIP/city companion">>;
                    #{reason := missing_deltas} -> <<"A required delta is no longer available. Downloading a complete national release instead">>;
                    _ -> <<"Downloading all 62 state/territory files and the full ZIP/city companion">>
                end,
                record_status(running, Message, Context),
                Files = transfer(Transport, Session, maps:get(files, Plan), Dir, Context),
                {Plan#{national => maps:get(kind, Plan) =/= zip_city}, Files}
        end
    end).

transfer(Transport, Session, Files, Dir, Context) ->
    Progress = fun(Name, Done, Total) ->
        address_verify_progress:file(download, Name, Done, Total, Context)
    end,
    Sampler = address_verify_transfer:start(self(), Files, Dir, Context),
    try Transport:download(Session, Files, Dir, Progress)
    after address_verify_transfer:stop(Sampler) end.

with_supplier(#{protocol := Protocol} = Config, _Context, Fun) when Protocol =:= ftp; Protocol =:= ftps ->
    Fun(address_verify_ftp, address_verify_ftp:config(Config));
with_supplier(Config, Context, Fun) ->
    {ok, Sftp, Conn} = address_verify_supplier:connect(Config, Context),
    try Fun(address_verify_supplier, Sftp)
    after
        ssh_sftp:stop_channel(Sftp),
        ssh:close(Conn)
    end.

plan(Listing, Active, Month, Mode, Context) ->
    Plan = address_verify_supplier:plan(Listing, Active, Month, Mode),
    CityOnly = maps:get(kind, Plan) =:= zip_city,
    ok = m_config:set_value(mod_address_verify, zip4_unavailable, CityOnly, Context),
    Plan.

-spec test_connection(z:context()) -> ok.
test_connection(Context) ->
    record_status(running, <<"Checking the connection and available datasets…"/utf8>>, Context),
    try
        #{source := zip_codes} = Config = m_address_verify_download:config(Context),
        with_supplier(Config, Context, fun(Transport, Session) ->
            Listing = Transport:discover(Session, Config),
            {Date, _} = calendar:universal_time(),
            Plan = plan(Listing, undefined, address_verify_supplier:month(Date), full, Context),
            true = Transport:readable(Session, lists:last(maps:get(files, Plan))),
            case Plan of
                #{kind := zip_city} ->
                    record_status(ok, <<"Connection verified. ZIP+4 unavailable. ZIP/city data is available.">>, Context);
                #{kind := full} ->
                    record_status(ok, <<"Connection verified. Found all 62 current state/territory files and the full ZIP/city companion. Ready to download.">>, Context)
            end
        end)
    catch
        _:_ -> record_status(error, <<"Connection check failed. Verify the credentials, server key, "
            "assigned folders, current ZIP/city file and any incomplete ZIP+4 release.">>, Context)
    end,
    ok.

import(Files, Release, Hash, Plan, Mode, Context) ->
    {ok, Id} = m_address_verify_store:create(<<"Automatic ", Release/binary>>, Context),
    ok = m_address_verify_store:update(Id, #{base_month => Release}, Context),
    %% Preserve supplier basenames: raw CSV uploads and dated deltas depend on them.
    lists:foreach(fun(F) ->
        Dest = filename:join([m_address_verify:directory(Context), z_ids:identifier(24), filename:basename(F)]),
        ok = filelib:ensure_dir(Dest),
        ok = z_filelib:rename(F, Dest),
        ok = m_address_verify_store:add_file(Id, Dest, Context)
    end, Files),
    ok = m_address_verify_store:update(Id, #{status => <<"queued">>}, Context),
    Kind = maps:get(kind, Plan),
    ImportKind = case Kind of
        zip_city -> zip_city;
        _ -> ranges
    end,
    ok = address_verify_import:run(Id, ImportKind, Context),
    case m_address_verify_store:get(Id, Context) of
        #{status := <<"ready">>, coverage := NewCoverage, row_count := NewCount} ->
            case maps:get(national, Plan, false) andalso lists:sort(NewCoverage) =/= address_verify_supplier:states() of
                true ->
                    m_address_verify_store:update(Id, #{status => <<"failed">>, error => <<"The downloaded release does not cover all 62 states and territories.">>}, Context),
                    record_status(error, <<"National coverage validation failed. Active data is unchanged.">>, Context);
                false ->
                    ActiveId = case m_address_verify_store:active(Context) of
                        undefined -> undefined;
                        #{id := AId} -> AId
                    end,
                    case maps:get(base_id, Plan, ActiveId) =:= ActiveId of
                        true -> activate_download(Id, NewCoverage, NewCount, Mode, Context);
                        false -> record_status(ready, <<"Release ready. The active dataset changed during the download; review and activate manually.">>, Context)
                    end,
                    m_config:set_value(mod_address_verify, last_kind, atom_to_binary(Kind), Context),
                    m_config:set_value(mod_address_verify, last_release, Release, Context),
                    m_config:set_value(mod_address_verify, last_success, integer_to_binary(z_datetime:timestamp()), Context),
                    m_config:set_value(mod_address_verify, last_digest, Hash, Context), ok
            end;
        _ -> record_status(error, <<"Downloaded release failed validation. See Releases; the active dataset is unchanged.">>, Context)
    end.

activate_download(_Id, _Coverage, _Count, full, Context) ->
    record_status(ready, <<"Full release is ready. Compare its counts with the supplier manifest, then activate it in Releases.">>, Context);
activate_download(Id, NewCoverage, NewCount, check, Context) ->
    case m_address_verify_store:active(Context) of
        undefined -> record_status(ready, <<"First release is ready. Compare its counts with the supplier manifest, then activate it in Releases.">>, Context);
        #{id := OldId, coverage := OldCoverage} ->
            Old = m_address_verify_store:get(OldId, Context),
            Comparable = case {NewCount, maps:get(row_count, Old)} of
                {0, 0} ->
                    New = m_address_verify_store:get(Id, Context),
                    maps:get(locality_count, New) >= maps:get(locality_count, Old) * 0.9;
                {0, _} -> false;
                {_, 0} -> false;
                {_, OldCount} -> NewCount >= OldCount * 0.9
            end,
            case lists:sort(NewCoverage) =:= lists:sort(OldCoverage) andalso Comparable of
                true -> ok = m_address_verify_store:activate(Id, Context), record_status(ok, <<"New monthly release activated.">>, Context);
                false -> record_status(ready, <<"Release ready; coverage or record count changed substantially. Review and activate it manually.">>, Context)
            end
    end.

record_status(State, S, Context) ->
    m_config:set_value(mod_address_verify, fetch_state, atom_to_binary(State, utf8), Context),
    m_config:set_value(mod_address_verify, fetch_status, S, Context),
    m_config:set_value(mod_address_verify, last_fetch, integer_to_binary(z_datetime:timestamp()), Context),
    %% Only signal a change. The live template reads the details under
    %% the viewing administrator’s ACLs.
    address_verify_progress:notify(Context),
    ok.

-spec download(map(), file:filename_all(), z:context()) -> [file:filename_all()].
download(Config, Dir, Context) ->
    try download_files(Config, Dir, Context)
    after address_verify_progress:clear(Context) end.

download_files(#{protocol := https, files := Urls} = Config, Dir, Context) when length(Urls) =< 100 ->
    Total = length(Urls),
    [begin
        Url = expand(Url0),
        #{scheme := <<"https">>, host := Host} = uri_string:parse(Url),
        true = lists:member(Host, maps:get(hosts, Config, [])),
        false = maps:is_key(userinfo, uri_string:parse(Url)),
        Dest = filename:join(Dir, integer_to_list(N) ++ ".zip"),
        address_verify_progress:file(download, Dest, N - 1, Total, Context),
        {ok, F} = file:open(Dest, [write, binary]),
        try
            Auth = maps:get(authorization, Config, undefined),
            {ok, _} = z_fetch:fetch(Url, [{device, F}, {timeout, 600000}, {max_length, 4*1024*1024*1024},
                {autoredirect, false}, {authorization, Auth}], Context)
        after file:close(F) end,
        Dest
    end || {Url0, N} <- lists:zip(Urls, lists:seq(1, length(Urls)))];
download_files(#{protocol := Protocol, files := Paths} = Config, Dir, Context)
        when (Protocol =:= ftp orelse Protocol =:= ftps), length(Paths) =< 100 ->
    Ftp = address_verify_ftp:config(Config),
    Files = [address_verify_ftp:stat(Ftp, expand(Path)) || Path <- Paths],
    transfer(address_verify_ftp, Ftp, Files, Dir, Context);
download_files(#{protocol := sftp, files := Paths} = Config, Dir, Context) when length(Paths) =< 100 ->
    {ok, Sftp, Conn} = address_verify_supplier:connect(Config#{port => maps:get(port, Config, 22)}, Context),
    try
        Files = [begin
            Remote = expand(Path),
            {ok, #file_info{size = Size, type = regular, mtime = Modified}} =
                ssh_sftp:read_file_info(Sftp, unicode:characters_to_list(Remote), 30000),
            #{name => filename:basename(Remote), path => Remote, size => Size, mtime => Modified}
        end || Path <- Paths],
        transfer(address_verify_supplier, Sftp, Files, Dir, Context)
    after
        ssh_sftp:stop_channel(Sftp),
        ssh:close(Conn)
    end.

expand(P) ->
    {{Y, M, _}, _} = calendar:universal_time(),
    B = unicode:characters_to_binary(P),
    Month = iolist_to_binary(io_lib:format("~2..0B", [M])),
    binary:replace(binary:replace(B, <<"{YYYY}">>, integer_to_binary(Y), [global]), <<"{MM}">>, Month, [global]).
