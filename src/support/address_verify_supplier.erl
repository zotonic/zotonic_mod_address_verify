%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc SFTP discovery and download planning for national Standard releases.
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

-module(address_verify_supplier).
-moduledoc("
ZIP-Codes.com Standard release discovery and planning. Accounts without
ZIP+4 access use the ZIP/city database alone. ZIP+4 requires all 62 full
state segments, or a consecutive dated delta chain against a nationwide base,
plus a current full ZIP/city companion. Missing deltas trigger a complete
rebuild. Remote modification months prevent stale full files being labelled as
current.
").
-export([
    states/0,
    state_file/1,
    plan/4,
    discover/2,
    readable/2,
    connect/2,
    test_sftp/2,
    download/3,
    download/4,
    month/1,
    scheduled/1,
    next_update/3
]).
-include_lib("kernel/include/file.hrl").

%% Supplier file segments include territories and military postal codes.
-spec states() -> [binary()].
states() ->
    [
        <<"AA">>, <<"AE">>, <<"AK">>, <<"AL">>, <<"AP">>, <<"AR">>, <<"AS">>, <<"AZ">>,
        <<"CA">>, <<"CO">>, <<"CT">>, <<"DC">>, <<"DE">>, <<"FL">>, <<"FM">>, <<"GA">>,
        <<"GU">>, <<"HI">>, <<"IA">>, <<"ID">>, <<"IL">>, <<"IN">>, <<"KS">>, <<"KY">>,
        <<"LA">>, <<"MA">>, <<"MD">>, <<"ME">>, <<"MH">>, <<"MI">>, <<"MN">>, <<"MO">>,
        <<"MP">>, <<"MS">>, <<"MT">>, <<"NC">>, <<"ND">>, <<"NE">>, <<"NH">>, <<"NJ">>,
        <<"NM">>, <<"NV">>, <<"NY">>, <<"OH">>, <<"OK">>, <<"OR">>, <<"PA">>, <<"PR">>,
        <<"PW">>, <<"RI">>, <<"SC">>, <<"SD">>, <<"TN">>, <<"TX">>, <<"UT">>, <<"VA">>,
        <<"VI">>, <<"VT">>, <<"WA">>, <<"WI">>, <<"WV">>, <<"WY">>
    ].

-spec scheduled(calendar:date()) -> boolean().
scheduled({_, _, Day}) -> Day >= 5.

%% Persisted task due times are UTC. Retry at 02:00 on eligible days; once the
%% current release is imported, wait until the fifth of the following month.
-spec next_update(boolean(), binary() | undefined, calendar:datetime()) -> disabled | calendar:datetime().
next_update(false, _, _) -> disabled;
next_update(true, LastRelease, {{Y, M, D} = Date, _} = Now) ->
    case LastRelease =:= month(Date) of
        true when M =:= 12 -> {{Y+1, 1, 5}, {2, 0, 0}};
        true -> {{Y, M+1, 5}, {2, 0, 0}};
        false when D < 5 -> {{Y, M, 5}, {2, 0, 0}};
        false when Now < {Date, {2, 0, 0}} -> {Date, {2, 0, 0}};
        false ->
            case calendar:gregorian_days_to_date(calendar:date_to_gregorian_days(Date)+1) of
                {NextY, NextM, 1} -> {{NextY, NextM, 5}, {2, 0, 0}};
                NextDate -> {NextDate, {2, 0, 0}}
            end
    end.
-spec month(calendar:date()) -> binary().
month({Y, M, _}) -> iolist_to_binary(io_lib:format("~4..0B-~2..0B", [Y, M])).

%% Listing records are data, never shell commands or local filesystem paths.
-spec discover(pid(), map()) -> [map()].
discover(Sftp, Config) ->
    Cities = list(Sftp, unicode:characters_to_binary(maps:get(city_dir, Config)), 0),
    RangeDir = unicode:characters_to_binary(maps:get(range_dir, Config)),
    Files = lists:usort(Cities ++ range_files(Sftp, RangeDir)),
    check_access(Sftp, Files).

range_files(Sftp, RangeDir) ->
    try list(Sftp, RangeDir, 0)
    catch
        throw:{listing, RangeDir, Reason} when
            Reason =:= no_such_file; Reason =:= no_such_path; Reason =:= permission_denied ->
            [];
        %% Older SFTP versions can return a generic failure for a missing folder.
        throw:{listing, RangeDir, Reason} when Reason =:= failure; Reason =:= not_a_directory ->
            case ssh_sftp:read_file_info(Sftp, unicode:characters_to_list(RangeDir), 30000) of
                {error, no_such_file} -> [];
                {error, permission_denied} -> [];
                _ -> throw({supplier, Reason})
            end
    end.

check_access(Sftp, Files) ->
    %% Some accounts can list the public filenames but cannot open ZIP+4.
    case lists:partition(fun is_zip4/1, Files) of
        {[], _} -> Files;
        {[First | _], Other} ->
            case readable(Sftp, First) of
                true -> Files;
                false -> Other
            end
    end.

readable(Sftp, #{path := Path}) ->
    case ssh_sftp:open(Sftp, unicode:characters_to_list(Path), [read, binary], 30000) of
        {ok, Handle} ->
            ok = ssh_sftp:close(Sftp, Handle),
            true;
        {error, permission_denied} -> false;
        {error, Reason} -> throw({supplier, Reason})
    end.

is_zip4(#{name := Name}) ->
    state_file(Name) =/= undefined orelse
        re:run(Name, <<"^[0-9]{4}-[0-9]{2}-ZIP4-Update-Standard[.](zip|csv)$">>,
            [caseless, {capture, none}]) =:= match.

list(_, _, Depth) when Depth > 2 -> throw({supplier, directory_depth});
list(Sftp, Dir, Depth) ->
    Names0 = case ssh_sftp:list_dir(Sftp, unicode:characters_to_list(Dir), 30000) of
        {ok, Names1} -> Names1;
        {error, Reason} -> throw({listing, Dir, Reason})
    end,
    true = length(Names0) =< 1000,
    %% SFTP accepts and returns Unicode character lists; keep paths binary internally.
    Names = [unicode:characters_to_binary(Name) || Name <- Names0],
    lists:append([begin
        true = filename:basename(Name) =:= Name andalso not z_string:contains(<<"\\">>, Name),
        Path = filename:join(Dir, Name),
        case ssh_sftp:read_link_info(Sftp, unicode:characters_to_list(Path), 30000) of
            {ok, #file_info{type = directory}} -> list(Sftp, Path, Depth+1);
            {ok, #file_info{type = regular, size = Size, mtime = Modified}} ->
                [#{path => Path, name => Name, size => Size, mtime => Modified, month => modified_month(Modified)}];
            {ok, _} -> [];
            {error, Reason1} -> throw({listing, Path, Reason1})
        end
    end || Name <- Names, not z_string:starts_with(<<".">>, Name)]).
modified_month({Date, _}) -> month(Date);
modified_month(Seconds) when is_integer(Seconds) ->
    {Date, _} = calendar:system_time_to_universal_time(Seconds, second), month(Date).

-spec plan([map()], map() | undefined, binary(), check | full) -> map().
plan(Files, Active, Target, Mode) ->
    %% A partial or stale ZIP+4 publication must still fail validation.
    case Files =/= [] andalso not lists:any(fun is_zip4/1, Files) of
        true -> #{kind => zip_city, files => [current_city(Files, Target)], month => Target};
        false -> range_plan(Files, Active, Target, Mode)
    end.

range_plan(Files, Active, Target, Mode) ->
    case delta_months(Active, Target, Mode) of
        current -> #{kind => current, files => [], month => Target};
        Months when is_list(Months) ->
            City = current_city(Files, Target),
            Deltas = [find_delta(Files, M) || M <- Months],
            case lists:member(missing, Deltas) of
                true -> full_plan(Files, City, Target, missing_deltas);
                false -> #{kind => delta, files => Deltas++[City], month => Target}
            end;
        full -> full_plan(Files, current_city(Files, Target), Target, full_required)
    end.

current_city(Files, Target) ->
    choose([F || F <- Files, maps:get(month, F) =:= Target, city_file(maps:get(name, F))]).

full_plan(Files, City, Target, Reason) ->
    Ranges = [choose([F || F <- Files, maps:get(month, F) =:= Target,
        state_file(maps:get(name, F)) =:= State]) || State <- states()],
    #{kind => full, files => Ranges++[City], month => Target, reason => Reason}.

delta_months(#{zip_city_only := true}, _, _) -> full;
delta_months(#{data_month := Target, coverage := Coverage}, Target, check) ->
    case lists:sort(Coverage) =:= states() of
        true -> current;
        false -> full
    end;
delta_months(#{data_month := Base, coverage := Coverage}, Target, check) when is_binary(Base), Base < Target ->
    case lists:sort(Coverage) =:= states() of
        true -> months(Base, Target, []);
        false -> full
    end;
delta_months(_, _, _) -> full.
months(Base, Target, Acc) when Base =:= Target -> Acc;
months(_, _, Acc) when length(Acc) >= 12 -> full;
months(Base, Target, Acc) ->
    Next = next_month(Base), months(Next, Target, Acc++[Next]).
next_month(<<Y:4/binary, "-", M:2/binary>>) ->
    case binary_to_integer(M) of
        12 -> month({binary_to_integer(Y)+1, 1, 1});
        N -> month({binary_to_integer(Y), N+1, 1})
    end.

find_delta(Files, Month) ->
    Matches = [F || F <- Files, delta_file(maps:get(name, F), Month)],
    case Matches of
        [] -> missing;
        _ -> choose(Matches)
    end.

-spec state_file(binary()) -> binary() | undefined.
state_file(Name) ->
    case re:run(Name, <<"^ZIP4-([A-Z]{2})(?:-STANDARD)?\\.(?:zip|csv)$">>, [caseless, {capture, [1], binary}]) of
        {match, [State]} -> z_string:to_upper(State);
        nomatch -> undefined
    end.
city_file(Name) ->
    re:run(Name, <<"^zip-codes-database-STANDARD(?:-csv)?\\.(?:zip|csv)$">>, [caseless, {capture, none}]) =:= match.
delta_file(Name, Month) ->
    re:run(Name, <<"^", Month/binary, "-ZIP4-Update-Standard\\.(?:zip|csv)$">>, [caseless, {capture, none}]) =:= match.
choose([]) -> throw({supplier, incomplete_release});
choose(Files) ->
    %% Prefer compressed copies; reject ambiguous copies in multiple folders.
    Zip = [F || F <- Files, z_string:to_lower(filename:extension(maps:get(name, F))) =:= <<".zip">>],
    case case Zip of [] -> Files; _ -> Zip end of
        [F] -> F;
        _ -> throw({supplier, ambiguous_release})
    end.

-spec connect(map(), z:context()) -> {ok, pid(), pid()} | {error, term()}.
connect(Config, Context) ->
    connect(Config, Context, false).

%% OTP asks about an unknown key before authentication. Report it to the
%% requesting process and always refuse it until explicitly pinned.
-spec test_sftp(map(), z:context()) -> ok | {untrusted, binary()} | {error, term()}.
test_sftp(Config, Context) ->
    Caller = self(),
    Ref = make_ref(),
    Reject = fun(_, Fingerprint) ->
        Caller ! {Ref, z_convert:to_binary(Fingerprint)},
        false
    end,
    case connect(Config, Context, {sha256, Reject}) of
        {ok, Channel, Connection} ->
            ssh_sftp:stop_channel(Channel),
            ssh:close(Connection),
            ok;
        Error ->
            receive
                {Ref, Fingerprint} -> {untrusted, Fingerprint}
            after 0 -> Error
            end
    end.

connect(Config, Context, AcceptHosts) ->
    {ok, _} = application:ensure_all_started(ssh),
    UserDir = maps:get(user_dir, Config, filename:join(m_address_verify:directory(Context), "ssh")),
    ok = filelib:ensure_dir(filename:join(UserDir, ".keep")),
    Trust = case maps:get(fingerprint, Config, <<>>) of
        <<>> -> [];
        Fingerprint -> [{key_cb, {address_verify_ssh_key, [{fingerprint, Fingerprint}]}}]
    end,
    Auth = case maps:get(password, Config, <<>>) of
        <<>> -> [];
        P -> [{password, unicode:characters_to_list(P)}, {auth_methods, "password"}]
    end,
    %% ZIP-Codes.com advertises a legacy DSS host key only on port 22.
    %% Keep normal SSH defaults everywhere else, including ECDSA on 222.
    Port = maps:get(port, Config, 222),
    Algorithms = case {Port, maps:get(source, Config, undefined)} of
        {22, zip_codes} -> [{modify_algorithms, [{append, [{public_key, ['ssh-dss']}]}]}];
        _ -> []
    end,
    %% Serv-U on port 222 accepts newer SFTP versions but its directory
    %% listings time out with OTP. Version 3 supports all operations we use.
    Version = case {maps:get(host, Config, <<"ftp.zip-codes.com">>), Port} of
        {<<"ftp.zip-codes.com">>, 222} -> [{sftp_vsn, 3}];
        _ -> []
    end,
    Options = [{user, unicode:characters_to_list(maps:get(user, Config))}, {silently_accept_hosts, AcceptHosts},
        {save_accepted_host, false},
        {user_interaction, false}, {user_dir, unicode:characters_to_list(UserDir)}, {connect_timeout, 30000}] ++ Trust ++ Auth ++ Algorithms ++ Version,
    ssh_sftp:start_channel(unicode:characters_to_list(maps:get(host, Config, <<"ftp.zip-codes.com">>)),
        Port, Options).

-spec download(pid(), [map()], file:filename_all()) -> [file:filename_all()].
download(Sftp, Files, Dir) ->
    download(Sftp, Files, Dir, fun(_, _, _) -> ok end).

-spec download(pid(), [map()], file:filename_all(),
    fun((binary(), non_neg_integer(), pos_integer()) -> ok)) -> [file:filename_all()].
download(Sftp, Files, Dir, Progress) ->
    Total = length(Files),
    [begin
        Path = unicode:characters_to_list(maps:get(path, F)), Size = maps:get(size, F),
        true = Size > 0 andalso Size =< 4*1024*1024*1024,
        Progress(maps:get(name, F), N - 1, Total),
        Dest = filename:join([Dir, integer_to_binary(N), maps:get(name, F)]),
        ok = filelib:ensure_dir(Dest),
        {ok, Handle} = ssh_sftp:open(Sftp, Path, [read, binary], 30000),
        try
            {ok, Out} = file:open(Dest, [write, binary, raw]),
            try copy(Sftp, Handle, Out, 0, Size) after file:close(Out) end
        after ssh_sftp:close(Sftp, Handle) end,
        %% Do not combine data from a file changed while we were downloading it.
        {ok, #file_info{size = Size, mtime = Modified}} = ssh_sftp:read_file_info(Sftp, Path, 30000),
        true = Modified =:= maps:get(mtime, F, Modified),
        Dest
    end || {N, F} <- lists:enumerate(Files)].
copy(S, H, F, N, Size) ->
    case ssh_sftp:read(S, H, 65536, 30000) of
        {ok, B} when N+byte_size(B) =< Size -> ok = file:write(F, B), copy(S, H, F, N+byte_size(B), Size);
        eof when N =:= Size -> ok;
        _ -> error(incomplete_download)
    end.
