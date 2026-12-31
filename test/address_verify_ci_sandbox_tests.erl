%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc Run address verification integration checks in the isolated CI sandbox.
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

-module(address_verify_ci_sandbox_tests).
-include_lib("eunit/include/eunit.hrl").

sandbox_test_() ->
    case os:getenv("ADDRESS_VERIFY_CI") of
        "1" -> {timeout,300,fun integration/0};
        _ -> []
    end.

integration() ->
    C = z_acl:sudo(z_context:new(zotonic_site_testsandbox)),
    1 = z_db:q1("SELECT 1",C),
    ok = z_module_manager:activate_await(mod_address_verify,C),
    ?assert(z_module_manager:active(mod_address_verify,C)),
    ?assert(z_db:table_exists(address_verify_release,C)),
    z_module_indexer:reindex(C),
    wait_template(C,300),
    ok = address_verify_schema_tests:run(C),
    ok = address_verify_integration_tests:run(C),
    ok = address_verify_updates_tests:run(C),
    ok = address_verify_zip_tests:integration(C),
    ok = address_verify_supplier_tests:sftp(C),
    ok = address_verify_supplier_tests:schedule_queue(C),
    ok = address_verify_integration_tests:resources(C),
    ok = address_verify_integration_tests:page_access(C),
    protocol_settings(C).

protocol_settings(C) ->
    Form = #{<<"download_user">> => <<"test">>, <<"download_password">> => <<"fixture">>,
        <<"download_range_dir">> => <<"/ranges">>, <<"download_city_dir">> => <<"/cities">>},
    ok = m_address_verify_download:save(Form, C),
    Ftp = Form#{<<"download_port">> => <<"21">>, <<"download_password">> => <<>>},
    ok = m_address_verify_download:save(Ftp, C),
    ?assertMatch(#{protocol := ftp, port := 21, password := <<"fixture">>},
        m_address_verify_download:config(C)),
    ?assertNot(maps:is_key(password, m_address_verify_download:public(C))),
    ?assertEqual({error, password_required},
        m_address_verify_download:save(Ftp#{<<"download_user">> => <<"other">>}, C)),
    ok = m_address_verify_download:save(Ftp#{<<"download_port">> => <<"990">>}, C),
    ?assertMatch(#{protocol := ftps, port := 990, password := <<"fixture">>},
        m_address_verify_download:config(C)),
    Pin = <<"SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA">>,
    ?assertEqual({error, stale_confirmation}, m_address_verify_download:accept(222, Pin, C)),
    ?assertEqual({error, eacces}, m_address_verify_download:accept(990, Pin, z_acl:anondo(C))),
    ok = m_address_verify_download:accept(990, Pin, C),
    ?assertEqual({error, stale_confirmation}, m_address_verify_download:accept(990, Pin, C)),
    ?assertMatch(#{tls_fingerprint := Pin, fingerprint := <<>>}, m_address_verify_download:public(C)),
    lists:foreach(fun(Port) ->
        {Html, _} = z_render:output(z_template:render("_address_verify_trust.tpl",
            [{port, Port}, {fingerprint, Pin}], C), C),
        ?assertNotEqual(nomatch, binary:match(iolist_to_binary(Html), Pin))
    end, [222, 990]),
    ok = m_address_verify_download:save(Ftp#{<<"download_port">> => <<"222">>}, C),
    ?assertMatch(#{protocol := sftp, port := 222, password := <<"fixture">>},
        m_address_verify_download:config(C)).

wait_template(_,0) -> error(template_index_timeout);
wait_template(C,N) ->
    case z_module_indexer:find(template, <<"_address_verify_updates_health.tpl">>, C) of
        {ok,_} -> ok;
        _ -> timer:sleep(100),wait_template(C,N-1)
    end.
