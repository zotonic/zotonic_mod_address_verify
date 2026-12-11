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
HTTPS/SFTP file lists remain supported. Failed transfers or imports never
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
    case {m_address_verify_download:config(Context), m_config:get_value(mod_address_verify, last_release, Context), Mode} of
        {undefined, _, _} -> record_status(error, <<"Enter and save your ZIP-Codes.com SFTP connection details first.">>, Context);
        {_, Release, check} -> record_status(ok, <<"This month’s release has already been imported. Review Releases if it is waiting for activation."/utf8>>, Context);
        {Config, _, _} when is_map(Config) -> fetch_config(Config, Release, Mode, Context);
        _ -> record_status(error, <<"Invalid download configuration.">>, Context)
    end.

fetch_config(Config, Release, Mode, Context) ->
    record_status(running, <<"Checking supplier release files">>, Context),
    Dir = filename:join(m_address_verify:directory(Context), <<"download-", (z_ids:identifier(16))/binary>>),
    ok = filelib:ensure_dir(filename:join(Dir, ".keep")),
    try
        {Plan, Files} = case Config of
            #{source := zip_codes} -> supplier_download(Config, Release, Mode, Dir, Context);
            _ -> {#{kind => full, month => Release}, download(Config, Dir, Context)}
        end,
        case maps:get(kind, Plan) of
            current -> record_status(ok, <<"The active dataset is already current.">>, Context);
            _ ->
                true = Files =/= [],
                %% Configuration values are UTF-8 text, not arbitrary digest bytes.
                Hash = binary:encode_hex(crypto:hash(sha256, iolist_to_binary([address_verify_import:digest(F) || F <- Files]))),
                case {m_config:get_value(mod_address_verify, last_digest, Context), Mode} of
                    {Hash, check} -> record_status(ok, <<"No changed data found.">>, Context);
                    _ -> import(Files, Release, Hash, Plan, Mode, Context)
                end
        end
    catch
        throw:{supplier, incomplete_release} -> record_status(error, <<"The current release is incomplete: need all 62 state/territory files and the current full ZIP/city companion. Check the two remote folders and file publication dates.">>, Context);
        throw:{supplier, ambiguous_release} -> record_status(error, <<"Multiple copies of a required file were found. Point the connection at the supplier’s current-release folders."/utf8>>, Context);
        _:_ -> record_status(error, <<"Download/import failed. Check saved connection details, the verified server fingerprint, assigned folders and free disk space. Scheduled checks retry after the 5th; active data is unchanged.">>, Context)
    after
        file:del_dir_r(Dir)
    end.

supplier_download(Config, Release, Mode, Dir, Context) ->
    {ok, Sftp, Conn} = address_verify_supplier:connect(Config, Context),
    try
        Listing = address_verify_supplier:discover(Sftp, Config),
        Active = m_address_verify_store:active(Context),
        BaseId = case Active of
            undefined -> undefined;
            #{id := ActiveId} -> ActiveId
        end,
        Plan = (address_verify_supplier:plan(Listing, Active, Release, Mode))#{base_id => BaseId},
        case Plan of
            #{kind := current} -> {Plan, []};
            _ ->
                Message = case Plan of
                    #{kind := delta} -> <<"Downloading consecutive monthly deltas and the full ZIP/city companion">>;
                    #{reason := missing_deltas} -> <<"A required delta is no longer available. Downloading a complete national release instead">>;
                    _ -> <<"Downloading all 62 state/territory files and the full ZIP/city companion">>
                end,
                record_status(running, Message, Context),
                {Plan#{national => true}, address_verify_supplier:download(Sftp, maps:get(files, Plan), Dir)}
        end
    after
        ssh_sftp:stop_channel(Sftp),
        ssh:close(Conn)
    end.

-spec test_connection(z:context()) -> ok.
test_connection(Context) ->
    try
        #{source := zip_codes} = Config = m_address_verify_download:config(Context),
        {ok, Sftp, Conn} = address_verify_supplier:connect(Config, Context),
        try
            Listing = address_verify_supplier:discover(Sftp, Config),
            {Date, _} = calendar:universal_time(),
            Plan = address_verify_supplier:plan(Listing, undefined, address_verify_supplier:month(Date), full),
            63 = length(maps:get(files, Plan)),
            record_status(ok, <<"Connection verified. Found all 62 current state/territory files and the full ZIP/city companion. Ready to download.">>, Context)
        after
            ssh_sftp:stop_channel(Sftp),
            ssh:close(Conn)
        end
    catch _:_ -> record_status(error, <<"Connection check failed. Verify the username, password, server fingerprint and assigned folders. The current release must include all 62 state/territory files and the full ZIP/city companion.">>, Context) end,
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
    ok = address_verify_import:run(Id, Context),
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
                    m_config:set_value(mod_address_verify, last_release, Release, Context),
                    m_config:set_value(mod_address_verify, last_success, z_datetime:timestamp(), Context),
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
            #{row_count := OldCount} = m_address_verify_store:get(OldId, Context),
            case lists:sort(NewCoverage) =:= lists:sort(OldCoverage) andalso NewCount >= OldCount*0.9 of
                true -> ok = m_address_verify_store:activate(Id, Context), record_status(ok, <<"New monthly release activated.">>, Context);
                false -> record_status(ready, <<"Release ready; coverage or record count changed substantially. Review and activate it manually.">>, Context)
            end
    end.

record_status(State, S, Context) ->
    m_config:set_value(mod_address_verify, fetch_state, atom_to_binary(State, utf8), Context),
    m_config:set_value(mod_address_verify, fetch_status, S, Context),
    m_config:set_value(mod_address_verify, last_fetch, z_datetime:timestamp(), Context),
    ok.

-spec download(map(), file:filename_all(), z:context()) -> [file:filename_all()].
download(#{protocol := https, files := Urls} = Config, Dir, Context) when length(Urls) =< 100 ->
    [begin
        Url = expand(Url0),
        #{scheme := <<"https">>, host := Host} = uri_string:parse(Url),
        true = lists:member(Host, maps:get(hosts, Config, [])),
        false = maps:is_key(userinfo, uri_string:parse(Url)),
        Dest = filename:join(Dir, integer_to_list(N) ++ ".zip"),
        {ok, F} = file:open(Dest, [write, binary]),
        try
            Auth = maps:get(authorization, Config, undefined),
            {ok, _} = z_fetch:fetch(Url, [{device, F}, {timeout, 600000}, {max_length, 4*1024*1024*1024},
                {autoredirect, false}, {authorization, Auth}], Context)
        after file:close(F) end,
        Dest
    end || {Url0, N} <- lists:zip(Urls, lists:seq(1, length(Urls)))];
download(#{protocol := sftp, files := Paths} = Config, Dir, Context) when length(Paths) =< 100 ->
    {ok, Sftp, Conn} = address_verify_supplier:connect(Config#{port => maps:get(port, Config, 22)}, Context),
    try
        [begin
            Remote = expand(Path),
            {ok, #file_info{size = Size, type = regular}} = ssh_sftp:read_file_info(Sftp, Remote, 30000),
            true = Size > 0 andalso Size =< 4*1024*1024*1024,
            Dest = filename:join([Dir, integer_to_binary(N), filename:basename(Remote)]),
            ok = filelib:ensure_dir(Dest),
            {ok, Handle} = ssh_sftp:open(Sftp, Remote, [read, binary], 30000),
            {ok, F} = file:open(Dest, [write, binary, raw]),
            try copy_sftp(Sftp, Handle, F, 0, Size) after file:close(F), ssh_sftp:close(Sftp, Handle) end,
            Dest
        end || {Path, N} <- lists:zip(Paths, lists:seq(1, length(Paths)))]
    after
        ssh_sftp:stop_channel(Sftp),
        ssh:close(Conn)
    end.

copy_sftp(Sftp, Handle, File, BytesRead, Size) ->
    case ssh_sftp:read(Sftp, Handle, 65536, 30000) of
        {ok, Chunk} when BytesRead + byte_size(Chunk) =< Size ->
            ok = file:write(File, Chunk),
            copy_sftp(Sftp, Handle, File, BytesRead + byte_size(Chunk), Size);
        eof when BytesRead =:= Size -> ok;
        _ -> error(incomplete_download)
    end.

expand(P) ->
    {{Y, M, _}, _} = calendar:universal_time(),
    B = unicode:characters_to_binary(P),
    Month = iolist_to_binary(io_lib:format("~2..0B", [M])),
    binary:replace(binary:replace(B, <<"{YYYY}">>, integer_to_binary(Y), [global]), <<"{MM}">>, Month, [global]).
