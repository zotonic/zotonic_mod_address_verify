%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc Loopback FTP transport tests.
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

-module(address_verify_ftp_tests).
-include_lib("eunit/include/eunit.hrl").

implicit_tls_test() ->
    Config = #{protocol => ftps, user => <<"test">>, password => <<"secret">>},
    #{tls := true, port := 990, tls_options := Options} = address_verify_ftp:config(Config),
    ?assertEqual(verify_peer, proplists:get_value(verify, Options)),
    ?assertEqual("ftp.zip-codes.com", proplists:get_value(server_name_indication, Options)).

certificate_pin_test() ->
    Der = <<"certificate">>,
    Hash = base64:encode(crypto:hash(sha256, Der), #{padding => false}),
    Pin = <<"SHA256:", Hash/binary>>,
    Config = #{protocol => ftps, user => <<"test">>, password => <<"secret">>, tls_fingerprint => Pin},
    #{tls_options := Options} = address_verify_ftp:config(Config),
    ?assertEqual(verify_peer, proplists:get_value(verify, Options)),
    ?assertEqual(<<>>, proplists:get_value(reuse_session, Options)),
    {Check, State} = proplists:get_value(verify_fun, Options),
    lists:foreach(fun(Event) ->
        ?assertMatch({valid, _}, Check(undefined, Der, Event, State)),
        ?assertMatch({fail, _}, Check(undefined, <<"different">>, Event, State))
    end, [{bad_cert, selfsigned_peer}, {bad_cert, hostname_check_failed}, valid_peer]),
    ?assertMatch({fail, _}, Check(undefined, Der, {bad_cert, cert_expired}, State)).

ftp_test_() ->
    {timeout, 45, fun transfer/0}.

transfer() ->
    Dir = filename:join(<<"/tmp">>, <<"address-ftp-", (z_ids:identifier(16))/binary>>),
    {Listener, Port} = listen(),
    Server = spawn_link(fun() ->
        {ok, Socket} = gen_tcp:accept(Listener, 10000),
        serve(Socket, undefined, "220-Welcome\r\n220 Ready")
    end),
    Config = #{protocol => ftp, host => <<"127.0.0.1">>, port => Port, user => <<"test">>, password => <<"secret">>,
        range_dir => <<"/ranges">>, city_dir => <<"/cities">>},
    try
        Ftp = address_verify_ftp:config(Config),
        Month = <<"2026-12">>,
        Listing = address_verify_ftp:discover(Ftp, Config),
        #{kind := full, files := Full} = address_verify_supplier:plan(Listing, undefined, Month, check),
        ?assertEqual(63, length(Full)),
        [Range, _] = address_verify_ftp:download(Ftp, lists:sublist(Full, 2), Dir,
            fun(Name, Done, Total) ->
                self() ! {download_progress, Name, Done, Total},
                ok
            end),
        lists:foreach(fun(Done) ->
            Expected = maps:get(name, lists:nth(Done + 1, Full)),
            receive
                {download_progress, Name, Count, Total} ->
                    ?assertEqual({Expected, Done, 2}, {Name, Count, Total})
            after 1000 -> error(missing_download_progress)
            end
        end, [0, 1]),
        ?assertEqual({ok, <<"data">>}, file:read_file(Range)),
        Only = address_verify_ftp:discover(Ftp, Config#{range_dir => <<"/denied">>}),
        #{kind := zip_city, files := [City]} = address_verify_supplier:plan(Only, undefined, Month, check),
        ?assert(address_verify_ftp:readable(Ftp, City)),
        [Local] = address_verify_ftp:download(Ftp, [City], Dir),
        ?assertEqual({ok, <<"data">>}, file:read_file(Local)),
        ?assertThrow({ftp, epath, <<"/denied">>},
            address_verify_ftp:discover(Ftp, Config#{city_dir => <<"/denied">>}))
    after
        unlink(Server),
        exit(Server, shutdown),
        gen_tcp:close(Listener),
        file:del_dir_r(Dir)
    end.

listen() ->
    {ok, Socket} = gen_tcp:listen(0, [binary, {ip, {127,0,0,1}}, {active, false}, {packet, line}]),
    {ok, Port} = inet:port(Socket),
    {Socket, Port}.

serve(Socket, Data, Reply) ->
    ok = gen_tcp:send(Socket, [Reply, "\r\n"]),
    case gen_tcp:recv(Socket, 0, 10000) of
        {ok, Line} -> command(z_string:trim(Line), Socket, Data);
        {error, closed} -> ok
    end.

command(<<"USER test">>, S, D) -> serve(S, D, "331 Password");
command(<<"PASS secret">>, S, D) -> serve(S, D, "230 Logged in");
command(<<"TYPE I">>, S, D) -> serve(S, D, "200 Binary");
command(<<"PWD">>, S, D) -> serve(S, D, "257 \"/\"");
command(<<"CWD /">>, S, D) -> serve(S, D, "250 OK");
command(<<"EPSV">>, S, _) ->
    {D, Port} = listen(),
    serve(S, D, ["229 Entering Extended Passive Mode (|||", integer_to_list(Port), "|)"]);
command(<<"NLST /ranges">>, S, D) ->
    send(S, D, [["/ranges/ZIP4-", State, ".zip\r\n"] || State <- address_verify_supplier:states()]);
command(<<"NLST /cities">>, S, D) ->
    send(S, D, "zip-codes-database-STANDARD.csv\r\n");
command(<<"NLST /denied">>, S, D) ->
    gen_tcp:close(D),
    serve(S, undefined, "550 Access denied");
command(<<"SIZE ", _/binary>>, S, D) -> serve(S, D, "213 4");
command(<<"MDTM ", _/binary>>, S, D) -> serve(S, D, "213 20261201120000");
command(<<"RETR ", _/binary>>, S, D) -> send(S, D, <<"data">>);
command(<<"QUIT">>, S, _) -> gen_tcp:close(S).

send(S, D, Bytes) ->
    {ok, Socket} = gen_tcp:accept(D, 5000),
    ok = gen_tcp:send(S, "150 Transfer\r\n"),
    ok = gen_tcp:send(Socket, Bytes),
    gen_tcp:close(Socket),
    gen_tcp:close(D),
    serve(S, undefined, "226 Complete").
