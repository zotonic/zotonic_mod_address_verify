%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc Supplier planning tests and explicit local SFTP integration fixtures.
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

-module(address_verify_supplier_tests).
-moduledoc("
Supplier planning tests and explicit local SFTP integration fixtures.
").
-export([sftp/1,schedule_queue/1]).
-include_lib("eunit/include/eunit.hrl").
-include_lib("zotonic_core/include/zotonic.hrl").

full_discovery_test() ->
    ?assertEqual(62,length(address_verify_supplier:states())),
    ?assertEqual(lists:sort(address_verify_supplier:states()),address_verify_supplier:states()),
    ?assertMatch(#{kind := full,files := [_,_|_]},plan(full(),undefined)),
    ?assertEqual(63,length(maps:get(files,plan(full(),undefined)))),
    ?assertThrow({supplier,incomplete_release},plan(tl(full()),undefined)),
    [First|_] = full(),
    ?assertThrow({supplier,ambiguous_release},plan([First#{path => "/duplicate/file.zip"}|full()],undefined)),
    ?assertThrow({supplier,incomplete_release},plan([F#{month => <<"2026-10">>} || F <- full()],undefined)).

delta_selection_test() ->
    Base = #{data_month => <<"2026-09">>,coverage => address_verify_supplier:states()},
    Files = [delta(<<"2026-11">>),city(),delta(<<"2026-10">>)],
    #{kind := delta,files := Selected} = plan(Files,Base),
    ?assertEqual([maps:get(name,delta(<<"2026-10">>)),maps:get(name,delta(<<"2026-11">>)),maps:get(name,city())],
        [maps:get(name,F) || F <- Selected]),
    ?assertMatch(#{kind := full,reason := missing_deltas},plan(full()++[delta(<<"2026-11">>)],Base)),
    ?assertMatch(#{kind := full},plan(full(),Base#{coverage => [<<"CT">>]})),
    ?assertMatch(#{kind := full},plan(full(),Base#{data_month => undefined})),
    ?assertMatch(#{kind := current,files := []},plan([],Base#{data_month => <<"2026-11">>})),
    ?assertMatch(#{kind := full},address_verify_supplier:plan(full(),Base#{data_month => <<"2026-11">>},<<"2026-11">>,full)).

schedule_test() ->
    ?assertEqual(disabled,address_verify_supplier:next_update(false,undefined,{{2026,12,11},{12,0,0}})),
    ?assertEqual({{2026,12,5},{2,0,0}},address_verify_supplier:next_update(true,undefined,{{2026,12,4},{12,0,0}})),
    ?assertEqual({{2026,12,5},{2,0,0}},address_verify_supplier:next_update(true,undefined,{{2026,12,5},{1,59,59}})),
    ?assertEqual({{2026,12,6},{2,0,0}},address_verify_supplier:next_update(true,undefined,{{2026,12,5},{2,0,0}})),
    ?assertEqual({{2026,12,12},{2,0,0}},address_verify_supplier:next_update(true,<<"2026-11">>,{{2026,12,11},{12,0,0}})),
    ?assertEqual({{2027,1,5},{2,0,0}},address_verify_supplier:next_update(true,<<"2026-12">>,{{2026,12,11},{12,0,0}})),
    ?assertEqual({{2027,1,5},{2,0,0}},address_verify_supplier:next_update(true,undefined,{{2026,12,31},{12,0,0}})),
    ?assertEqual({{2028,2,29},{2,0,0}},address_verify_supplier:next_update(true,undefined,{{2028,2,28},{12,0,0}})),
    ?assertNot(address_verify_supplier:scheduled({2026,12,4})),
    ?assert(address_verify_supplier:scheduled({2026,12,5})),
    ?assert(address_verify_supplier:scheduled({2026,12,31})).

settings_test() ->
    Input = #{<<"download_user">> => <<"test">>,<<"download_password">> => <<"test-secret">>,
        <<"download_port">> => <<"222">>,<<"download_range_dir">> => <<"/ZIP4-STANDARD">>,
        <<"download_city_dir">> => <<"/ZIP-STANDARD">>,
        <<"download_fingerprint">> => <<"SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA">>},
    ?assertMatch({ok,#{port := 222}},m_address_verify_download:validate(Input)),
    ?assertMatch({error,_},m_address_verify_download:validate(Input#{<<"download_range_dir">> => <<"/../../etc">>})),
    ?assertMatch({error,_},m_address_verify_download:validate(Input#{<<"download_port">> => <<"21">>})),
    ?assertMatch({error,_},m_address_verify_download:validate(Input#{<<"download_fingerprint">> => <<>>})),
    ?assertEqual({error,eacces},m_address_verify_download:save(Input,#context{})),
    ?assertEqual({error,eacces},m_address_verify_download:m_get([<<"settings">>],undefined,#context{})).

plan(Files,Base) -> address_verify_supplier:plan(Files,Base,<<"2026-11">>,check).
full() -> [file(<<"ZIP4-",S/binary,".zip">>) || S <- address_verify_supplier:states()]++[city()].
city() -> file(<<"zip-codes-database-STANDARD-csv.zip">>).
delta(Month) -> file(<<Month/binary,"-ZIP4-Update-Standard.zip">>).
file(Name) -> #{path => <<"/data/",Name/binary>>,name => Name,size => 10,month => <<"2026-11">>}.

%% Local-only protocol integration. Generated credentials and host keys belong
%% solely to this ephemeral server; no supplier account or network is contacted.
sftp(C) ->
    ok = address_verify_test_support:ensure_site(C),
    {ok,_} = application:ensure_all_started(ssh),
    Dir = "/tmp/address-sftp-" ++ integer_to_list(erlang:unique_integer([positive])),
    ServerRoot = filename:join(Dir,"root"),
    Root = filename:join(ServerRoot,"référence-日本"), Keys = filename:join(Dir,"keys"),
    ok = filelib:ensure_dir(filename:join(Root,"ranges/.keep")),
    ok = filelib:ensure_dir(filename:join(Root,"cities/.keep")),
    ok = filelib:ensure_dir(filename:join(Keys,".keep")),
    Key = public_key:generate_key({rsa,2048,65537}),
    Pem = public_key:pem_encode([public_key:pem_entry_encode('RSAPrivateKey',Key)]),
    KeyPath = filename:join(Keys,"ssh_host_rsa_key"),
    ok = file:write_file(KeyPath,Pem), ok = file:change_mode(KeyPath,8#600),
    Fingerprint = list_to_binary(ssh:hostkey_fingerprint(sha256,ssh_file:extract_public_key(Key))),
    {ok,Server} = ssh:daemon({127,0,0,1},0,[{system_dir,Keys},{auth_methods,"password"},
        {user_passwords,[{"utilisateur-é日本","mot-de-passe-é日本"}]},
        {subsystems,[ssh_sftpd:subsystem_spec([{root,ServerRoot},{cwd,ServerRoot}])]}]),
    try
        {ok,Info} = ssh:daemon_info(Server), Port = proplists:get_value(port,Info),
        Config = #{host => <<"127.0.0.1">>,port => Port,user => <<"utilisateur-é日本"/utf8>>,password => <<"mot-de-passe-é日本"/utf8>>,
            fingerprint => Fingerprint,user_dir => unicode:characters_to_binary(filename:join(Dir,"client-é日本")),
            range_dir => <<"/référence-日本/ranges"/utf8>>,city_dir => <<"/référence-日本/cities"/utf8>>},
        lists:foreach(fun(State) ->
            Name = "ZIP4-" ++ binary_to_list(State) ++ ".csv",
            ok = file:write_file(filename:join([Root,"ranges",Name]),range_csv(State))
        end,address_verify_supplier:states()),
        Cities = iolist_to_binary(["ZipCode,State,City,CityStateKey\n",
            [["06468,",State,",TEST CITY,C",State,"\n"] || State <- address_verify_supplier:states()]]),
        ok = file:write_file(filename:join([Root,"cities","zip-codes-database-STANDARD.csv"]),Cities),
        UnicodeName = <<"notes-é日本.csv"/utf8>>,
        ok = file:write_file(filename:join([Root, "ranges", UnicodeName]), <<"unicode fixture">>),
        {Date,_} = calendar:universal_time(), Target = address_verify_supplier:month(Date),
        {ok,Sftp,Conn} = address_verify_supplier:connect(Config,C),
        try
            Listing = address_verify_supplier:discover(Sftp,Config),
            [UnicodeFile] = [F || #{name := Name} = F <- Listing, Name =:= UnicodeName],
            [UnicodeDownload] = address_verify_supplier:download(
                Sftp, [UnicodeFile], filename:join(Dir, "unicode-download")),
            ?assertEqual(UnicodeName, filename:basename(UnicodeDownload)),
            ?assertEqual({ok, <<"unicode fixture">>}, file:read_file(UnicodeDownload)),
            LegacyConfig = Config#{protocol => sftp, files => [maps:get(path, UnicodeFile)]},
            [LegacyDownload] = address_verify_fetch:download(
                LegacyConfig, filename:join(Dir, "legacy-download"), C),
            ?assertEqual(UnicodeName, filename:basename(LegacyDownload)),
            ?assertEqual({ok, <<"unicode fixture">>}, file:read_file(LegacyDownload)),
            #{kind := full,files := Selected} = address_verify_supplier:plan(Listing,undefined,Target,check),
            ?assertEqual(63,length(Selected)),
            [Downloaded] = address_verify_supplier:download(Sftp,[hd(Selected)],filename:join(Dir,"download")),
            ?assertMatch({ok,<<"ZipCode",_/binary>>},file:read_file(Downloaded))
        after ssh_sftp:stop_channel(Sftp),ssh:close(Conn) end,
        ?assertMatch({error,_},address_verify_supplier:connect(Config#{fingerprint => <<"SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA">>},C)),
        workflow(Config#{source => zip_codes,protocol => sftp},Root,Target,C)
    after ssh:stop_daemon(Server),file:del_dir_r(Dir) end.

range_csv(State) ->
    <<"ZipCode,State,Action,UpdateKey,RecordType,PreferredLastLineKey,StName,Plus4Low\n",
      "06468,",State/binary,",A,K",State/binary,",S,C",State/binary,",MAIN,0000\n">>.

workflow(Config,Root,Target,C) ->
    Before = m_address_verify_store:active(C),
    SiteSettings = application:get_env(z_context:site(C),mod_address_verify),
    Keys = [last_release,last_digest,last_success,fetch_status,fetch_state,last_fetch,updates_enabled],
    Values = [{K,m_config:get_value(mod_address_verify,K,C)} || K <- Keys],
    StartId = z_db:q1("SELECT coalesce(max(id),0) FROM address_verify_release",C),
    try
        ok = m_site:put(mod_address_verify,download,Config,C),
        m_config:set_value(mod_address_verify,updates_enabled,true,C),
        m_config:delete(mod_address_verify,last_release,C),
        m_config:delete(mod_address_verify,last_digest,C),
        ok = address_verify_fetch:run_now(C),
        FullId = latest(C),
        ?assert(FullId > StartId),
        ?assertMatch(#{status := <<"ready">>,row_count := 62,locality_count := 62,data_month := Target},m_address_verify_store:get(FullId,C)),
        ?assertEqual(Before,m_address_verify_store:active(C)),
        ?assertEqual(64,byte_size(m_config:get_value(mod_address_verify,last_digest,C))),
        ?assert(z_convert:to_integer(m_config:get_value(mod_address_verify,last_success,C)) > 0),
        ?assertEqual(awaiting_activation,maps:get(updates_health,m_address_verify:status(C))),
        %% Move only this fixture's date back to simulate the next monthly cycle.
        ok = m_address_verify_store:update(FullId,#{data_month => address_verify_import:previous_month(Target)},C),
        ok = m_address_verify_store:activate(FullId,C),
        Delta = <<"ZipCode,State,Action,UpdateKey,RecordType,PreferredLastLineKey,StName,Plus4Low\n",
            "06468,AA,D,KAA,S,CAA,MAIN,0000\n06468,AA,A,KAA,S,CAA,MAIN,1111\n">>,
        ok = file:write_file(filename:join([Root,"ranges",binary_to_list(<<Target/binary,"-ZIP4-Update-Standard.csv">>)]),Delta),
        m_config:delete(mod_address_verify,last_release,C),
        ok = address_verify_fetch:run_now(C),
        DeltaId = latest(C),
        ?assert(DeltaId > FullId),
        ?assertMatch(#{id := DeltaId,data_month := Target},m_address_verify_store:active(C)),
        ?assertEqual(<<"1111">>,z_db:q1("SELECT plus4_low FROM address_verify_range WHERE release_id=$1 AND update_key='KAA'",[DeltaId],C)),
        ?assertEqual(2,length(maps:get(files,m_address_verify_store:get(DeltaId,C)))),
        ?assertEqual(up_to_date,maps:get(updates_health,m_address_verify:status(C))),
        ok = address_verify_fetch:rebuild(C),
        RebuildId = latest(C),
        ?assert(RebuildId > DeltaId),
        ?assertMatch(#{status := <<"ready">>,is_active := false},m_address_verify_store:get(RebuildId,C)),
        ?assertMatch(#{id := DeltaId},m_address_verify_store:active(C)),
        LastSuccess = m_config:get_value(mod_address_verify,last_success,C),
        ok = m_site:put(mod_address_verify,download,Config#{fingerprint => <<"SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA">>},C),
        ok = address_verify_fetch:test_connection(C),
        ?assertEqual(error,maps:get(updates_health,m_address_verify:status(C))),
        ?assertEqual(LastSuccess,m_config:get_value(mod_address_verify,last_success,C)),
        m_config:set_value(mod_address_verify,updates_enabled,false,C),
        ?assertEqual(disabled,maps:get(updates_health,m_address_verify:status(C))),
        ok
    after
        case Before of
            #{id := Old} -> m_address_verify_store:activate(Old,C);
            undefined -> z_db:q("UPDATE address_verify_release SET is_active=false WHERE id>$1",[StartId],C)
        end,
        lists:foreach(fun({Id}) -> m_address_verify:delete(Id,C) end,
            z_db:q("SELECT id FROM address_verify_release WHERE id>$1 AND label=$2",[StartId,<<"Automatic ",Target/binary>>],C)),
        case SiteSettings of
            undefined -> application:unset_env(z_context:site(C),mod_address_verify);
            {ok,Settings} -> application:set_env(z_context:site(C),mod_address_verify,Settings)
        end,
        lists:foreach(fun
            ({K,undefined}) -> m_config:delete(mod_address_verify,K,C);
            ({K,V}) -> m_config:set_value(mod_address_verify,K,V,C)
        end,Values)
    end.
latest(C) -> z_db:q1("SELECT max(id) FROM address_verify_release",C).

%% Test only on a development site without an existing scheduled update.
schedule_queue(C) ->
    ok = address_verify_test_support:ensure_site(C),
    {error,enoent} = z_pivot_rsc:get_task(address_verify_fetch,run,<<"scheduled">>,C),
    Keys = [updates_enabled,last_release,fetch_status,fetch_state,last_fetch],
    Values = [{K,m_config:get_value(mod_address_verify,K,C)} || K <- Keys],
    {Date,_} = Now = calendar:universal_time(),
    Month = address_verify_supplier:month(Date),
    try
        m_config:set_value(mod_address_verify,updates_enabled,true,C),
        m_config:set_value(mod_address_verify,last_release,Month,C),
        ok = m_address_verify:schedule(C),
        {ok,Task} = z_pivot_rsc:get_task(address_verify_fetch,run,<<"scheduled">>,C),
        Due = maps:get(<<"due">>,Task),
        ?assertEqual(address_verify_supplier:next_update(true,Month,Now),Due),
        ?assertEqual(Due,maps:get(next_update,m_address_verify:status(C))),
        ok = m_address_verify:schedule(C),
        ?assertEqual({ok,Task},z_pivot_rsc:get_task(address_verify_fetch,run,<<"scheduled">>,C)),
        ?assertEqual({delay,Due},address_verify_fetch:run(C)),
        {Html,_} = z_render:output(z_template:render("_address_verify_updates_health.tpl",
            [{status,m_address_verify:status(C)}],C),C),
        Formatted = filter_date:date(Due,<<"Y-m-d H:i T">>,C),
        ?assertNotEqual(nomatch,binary:match(iolist_to_binary(Html),Formatted)),
        m_config:set_value(mod_address_verify,updates_enabled,false,C),
        ok = m_address_verify:schedule(C),
        ?assertEqual({error,enoent},z_pivot_rsc:get_task(address_verify_fetch,run,<<"scheduled">>,C)),
        ?assertEqual(disabled,maps:get(next_update,m_address_verify:status(C))),
        ok
    after
        z_pivot_rsc:delete_task(address_verify_fetch,run,<<"scheduled">>,C),
        lists:foreach(fun
            ({K,undefined}) -> m_config:delete(mod_address_verify,K,C);
            ({K,V}) -> m_config:set_value(mod_address_verify,K,V,C)
        end,Values)
    end.
