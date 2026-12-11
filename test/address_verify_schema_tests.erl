%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc Transactional fresh-install and schema-upgrade checks on zotonicwww2.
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

-module(address_verify_schema_tests).
-moduledoc("
Explicit fresh-install/upgrade check on zotonicwww2. All DDL is rolled back,
including temporary renames of the existing tables; no dataset is removed.
").
-export([run/1]).
-include_lib("eunit/include/eunit.hrl").

run(C) ->
    ok = address_verify_test_support:ensure_site(C),
    Before = m_address_verify_store:active(C),
    Result = z_db:transaction(fun(Ctx) ->
        lists:foreach(fun(T) ->
            z_db:q(["ALTER TABLE ",T," RENAME TO ",T,"_schema_fixture"],Ctx)
        end,["address_verify_release","address_verify_range","address_verify_locality","address_verify_street"]),
        z_db:q("ALTER INDEX address_verify_one_active RENAME TO address_verify_schema_fixture_active",Ctx),
        ok = m_address_verify_store:install(Ctx),
        Fresh = columns(Ctx),
        ?assert(lists:keymember(<<"data_month">>,1,Fresh)),
        ?assert(lists:keymember(<<"base_month">>,1,Fresh)),
        {ok,Id} = m_address_verify_store:create(<<"Schema preservation fixture">>,Ctx),
        z_db:q("ALTER TABLE address_verify_release DROP COLUMN data_month, DROP COLUMN base_month",Ctx),
        z_db:flush(Ctx),
        ok = m_address_verify_store:install(Ctx),
        ?assertEqual(Fresh,columns(Ctx)),
        ok = m_address_verify_store:install(Ctx),
        ?assertMatch(#{label := <<"Schema preservation fixture">>},m_address_verify_store:get(Id,Ctx)),
        {rollback,schema_checks_passed}
    end,C),
    z_db:flush(C),
    ?assertEqual({rollback,schema_checks_passed},Result),
    ?assertEqual(Before,m_address_verify_store:active(C)),
    ok.

columns(C) ->
    z_db:q("SELECT column_name,data_type,is_nullable,column_default FROM information_schema.columns
        WHERE table_schema=current_schema() AND table_name='address_verify_release'
        ORDER BY column_name",C).
