%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc Legacy FTP transport for ZIP-Codes.com data.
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

-module(address_verify_ftp).
-moduledoc("
ZIP-Codes.com FTP and implicit FTPS adapter. The ftpfilez library owns the
protocol, pooling and TLS handling. Directory metadata feeds the same
release planner as SFTP. A failed secure transfer never falls back to FTP.
").
-export([valid_credentials/2, test_tls/1, config/1, discover/2, stat/2, readable/2, download/3, download/4]).

-spec valid_credentials(binary(), binary()) -> boolean().
valid_credentials(User, Password) ->
    safe_argument(User) andalso safe_argument(Password).

safe_argument(Value) ->
    binary:match(Value, [<<0>>, <<"\r">>, <<"\n">>]) =:= nomatch.

-spec config(map()) -> ftpfilez_ftps:config().
config(#{protocol := Protocol, user := User, password := Password} = Config) ->
    true = valid_credentials(User, Password) andalso User =/= <<>> andalso Password =/= <<>>,
    {ok, _} = application:ensure_all_started(ftpfilez),
    Host = maps:get(host, Config, <<"ftp.zip-codes.com">>),
    Base = #{host => Host, username => User, password => Password},
    case Protocol of
        ftp -> Base#{tls => false, port => maps:get(port, Config, 21)};
        ftps ->
            %% ftpfilez selects implicit TLS on 990. Never request explicit TLS.
            990 = maps:get(port, Config, 990),
            Base#{tls => true, port => 990, tls_options => tls_options(Host, maps:get(tls_fingerprint, Config, <<>>))}
    end.

%% Inspect the control channel without logging in. Only a self-signed leaf
%% can trigger a trust prompt. Never offer an exception for other TLS errors.
-spec test_tls(map()) -> ok | {untrusted, binary()} | {error, term()}.
test_tls(#{host := Host, port := 990} = Config) ->
    {ok, _} = application:ensure_all_started(ssl),
    Ref = make_ref(),
    Pin = maps:get(tls_fingerprint, Config, <<>>),
    Options = tls_options(Host, {probe, self(), Ref, Pin}),
    case ssl:connect(binary_to_list(Host), 990, [{versions, ['tlsv1.2']} | Options], 10000) of
        {ok, Socket} ->
            ssl:close(Socket),
            ok;
        {ok, Socket, _Extensions} ->
            %% A paused handshake has not verified the server yet.
            ssl:handshake_cancel(Socket),
            {error, incomplete_handshake};
        {error, _} = Error ->
            receive
                {Ref, Fingerprint} -> {untrusted, Fingerprint}
            after 0 -> Error
            end
    end.

%% Force a fresh control handshake even when ftpfilez enables session
%% caching. OTP FTP may still resume that control session for its data socket.
tls_options(Host, <<>>) ->
    [{reuse_session, <<>>} | tls_certificate_check:options(Host)];
tls_options(Host, State) ->
    Options = tls_options(Host, <<>>),
    lists:keystore(verify_fun, 1, Options, {verify_fun, {fun verify_certificate/4, State}}).

verify_certificate(_, Der, {bad_cert, selfsigned_peer}, {probe, Caller, Ref, <<>>}) ->
    Caller ! {Ref, certificate_fingerprint(Der)},
    {fail, selfsigned_peer};
verify_certificate(Cert, Der, Event, {probe, _, _, Pin} = State) ->
    case verify_certificate(Cert, Der, Event, Pin) of
        {valid, _} -> {valid, State};
        {unknown, _} -> {unknown, State};
        Error -> Error
    end;
verify_certificate(_, _, valid_peer, <<>>) -> {valid, <<>>};
verify_certificate(_, Der, Event, Pin) when
    Event =:= {bad_cert, selfsigned_peer};
    Event =:= {bad_cert, hostname_check_failed};
    Event =:= valid_peer ->
    case certificate_fingerprint(Der) of
        Pin -> {valid, Pin};
        _ -> {fail, certificate_mismatch}
    end;
verify_certificate(_, _, {bad_cert, Reason}, _) -> {fail, Reason};
verify_certificate(_, _, {extension, _}, Pin) -> {unknown, Pin};
verify_certificate(_, _, valid, Pin) -> {valid, Pin}.

certificate_fingerprint(Der) ->
    Hash = base64:encode(crypto:hash(sha256, Der), #{padding => false}),
    <<"SHA256:", Hash/binary>>.

-spec discover(ftpfilez_ftps:config(), map()) -> [map()].
discover(Ftp, #{range_dir := RangeDir, city_dir := CityDir}) ->
    Cities = list(Ftp, unicode:characters_to_binary(CityDir), 0),
    Root = unicode:characters_to_binary(RangeDir),
    Ranges = try list(Ftp, Root, 0)
    catch
        throw:{ftp, epath, Root} -> []
    end,
    lists:usort(Cities ++ Ranges).

list(_, _, Depth) when Depth > 2 -> throw({supplier, directory_depth});
list(Ftp, <<"/", _/binary>> = Dir, Depth) ->
    case ftpfilez_ftps:list(Ftp, Dir) of
        {ok, Names} when length(Names) =< 1000 ->
            lists:flatmap(fun(Name) -> entry(Ftp, Dir, filename:basename(Name), Depth) end, Names);
        {ok, _} -> throw({supplier, too_many_files});
        {error, Reason} -> throw({ftp, Reason, Dir})
    end.

entry(_, _, <<".", _/binary>>, _) -> [];
entry(Ftp, Dir, Name, Depth) ->
    true = binary:match(Name, [<<"/">>, <<"\\">>]) =:= nomatch,
    Path = filename:join(Dir, Name),
    case stat(Ftp, Path) of
        #{type := directory} -> list(Ftp, Path, Depth + 1);
        File -> [File]
    end.

-spec stat(ftpfilez_ftps:config(), binary()) -> map().
stat(Ftp, Path) ->
    Name = filename:basename(Path),
    true = Name =/= <<".">> andalso Name =/= <<"..">> andalso Name =/= <<"/">>,
    case ftpfilez_ftps:stat(Ftp, Path) of
        {ok, #{type := directory} = Info} -> Info;
        {ok, #{mtime := <<Year:4/binary, Month:2/binary, _:8/binary, _/binary>>} = Info} ->
            Info#{name => Name, path => Path, month => <<Year/binary, "-", Month/binary>>};
        _ -> throw({supplier, metadata_unavailable})
    end.

-spec readable(ftpfilez_ftps:config(), map()) -> boolean().
readable(Ftp, #{path := Path, size := Size} = File) ->
    Size > 0 andalso Size =< 4*1024*1024*1024 andalso stat(Ftp, Path) =:= File.

-spec download(ftpfilez_ftps:config(), [map()], file:filename_all()) -> [file:filename_all()].
download(Ftp, Files, Dir) ->
    download(Ftp, Files, Dir, fun(_, _, _) -> ok end).

-spec download(ftpfilez_ftps:config(), [map()], file:filename_all(),
    fun((binary(), non_neg_integer(), pos_integer()) -> ok)) -> [file:filename_all()].
download(Ftp, Files, Dir, Progress) ->
    Total = length(Files),
    [begin
        #{path := Path, name := Name, size := Size} = File,
        true = Size > 0 andalso Size =< 4*1024*1024*1024,
        Progress(Name, N - 1, Total),
        Dest = filename:join([Dir, integer_to_binary(N), Name]),
        ok = filelib:ensure_dir(Dest),
        ok = stream(Ftp, Path, Dest, Size),
        File = stat(Ftp, Path),
        Dest
    end || {N, File} <- lists:enumerate(Files)].

stream(Ftp, Path, Dest, Size) ->
    {ok, Out} = file:open(Dest, [write, binary, raw]),
    try
        ok = ftpfilez_ftps:stream_path(Ftp, Path, fun
            (stream_start) -> ok;
            (Chunk) when is_binary(Chunk) ->
                {ok, Offset} = file:position(Out, cur),
                true = Offset + byte_size(Chunk) =< Size,
                ok = file:write(Out, Chunk);
            (eof) -> {ok, Size} = file:position(Out, cur);
            ({error, Reason}) -> throw({ftp, Reason})
        end)
    after
        file:close(Out)
    end.
