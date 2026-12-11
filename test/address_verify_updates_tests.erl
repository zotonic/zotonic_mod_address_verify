%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc Explicit ordered-update integration fixtures on zotonicwww2.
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

-module(address_verify_updates_tests).
-moduledoc("
Explicit, small integration fixtures for the authorized zotonicwww2 site.
Restores the previously active release and deletes only fixtures created here.
").
-export([run/1]).
-include_lib("eunit/include/eunit.hrl").
-include_lib("zotonic_core/include/zotonic.hrl").

run(C) ->
    ok = address_verify_test_support:ensure_site(C),
    Before = m_address_verify_store:active(C),
    put(address_test_releases,[]),
    try
        %% Selection order deliberately differs from publication order. A D/A
        %% pair reuses its key, exercising action ordering and final counts.
        Mixed = upload([
            {"2026-11-ZIP4-Update-Standard.zip",zipped("2026-11-ZIP4-Update-Standard.csv",update(<<"2222">>))},
            {"ZIP4-CT.csv",base()},
            {"cities.csv",cities()},
            {"2026-10-ZIP4-Update-Standard.csv",update(<<"1111">>)},
            {"README.txt",<<"ignored documentation">>}
        ],<<"2026-09">>,C),
        import(Mixed,C),
        ?assertMatch(#{status := <<"ready">>,row_count := 1,locality_count := 1,
            data_month := <<"2026-11">>},m_address_verify_store:get(Mixed,C)),
        ?assertEqual(<<"2222">>,plus4(Mixed,C)),
        ?assertEqual(Before,m_address_verify_store:active(C)),
        ok = m_address_verify:activate(Mixed,C),
        Delta = upload([{"2026-12-ZIP4-Update-Standard.csv",update(<<"3333">>)}],undefined,C),
        import(Delta,C),
        ?assertMatch(#{status := <<"ready">>,row_count := 1,locality_count := 1,
            data_month := <<"2026-12">>},m_address_verify_store:get(Delta,C)),
        ?assertEqual(<<"3333">>,plus4(Delta,C)),
        ?assertEqual(<<"2222">>,plus4(Mixed,C)),
        %% Re-running from retained input starts from the same base, not from
        %% a half-applied staging partition.
        import(Delta,C),
        ?assertEqual(<<"3333">>,plus4(Delta,C)),
        Bad = upload([{"2026-12-ZIP4-Update-Standard.csv",
            <<"Action,UpdateKey\nD,MISSING\n">>}],undefined,C),
        import(Bad,C),
        ?assertMatch(#{status := <<"failed">>},m_address_verify_store:get(Bad,C)),
        ?assertEqual({error,not_ready},m_address_verify:activate(Bad,C)),
        Gap = upload([{"2027-01-ZIP4-Update-Standard.csv",update(<<"4444">>)}],undefined,C),
        import(Gap,C),
        ?assertMatch(#{status := <<"failed">>},m_address_verify_store:get(Gap,C)),
        ?assertMatch(#{id := Mixed},m_address_verify_store:active(C)),
        ok
    after
        case Before of
            #{id := Old} -> ok = m_address_verify:activate(Old,C);
            undefined -> z_db:q("UPDATE address_verify_release SET is_active=false WHERE id=ANY($1::bigint[])",
                [get(address_test_releases)],C)
        end,
        lists:foreach(fun(Id) -> ok = m_address_verify:delete(Id,C) end,get(address_test_releases)),
        erase(address_test_releases)
    end.

upload(Files,Month,C) ->
    Dir = filename:join("/tmp","address-updates-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = filelib:ensure_dir(filename:join(Dir,".keep")),
    try
        Uploads = [begin
            Path = filename:join(Dir,Name), ok = file:write_file(Path,Data),
            #upload{filename=list_to_binary(Name),tmpfile=Path}
        end || {Name,Data} <- Files],
        {ok,Id} = m_address_verify:upload_batch(0,<<"Ordered updates integration fixture">>,Month,Uploads,C),
        put(address_test_releases,[Id|get(address_test_releases)]),
        Id
    after file:del_dir_r(Dir) end.

import(Id,C) ->
    ok = m_address_verify_store:update(Id,#{status => <<"queued">>},C),
    ok = address_verify_import:run(Id,C).
plus4(Id,C) -> z_db:q1("SELECT plus4_low FROM address_verify_range WHERE release_id=$1",[Id],C).
header() -> <<"ZipCode,State,Action,UpdateKey,RecordType,PreferredLastLineKey,StName,Plus4Low\n">>.
base() -> <<(header())/binary,"06468,CT,A,TESTKEY,S,TESTCITY,MAIN,0000\n">>.
update(Plus4) -> <<(header())/binary,"06468,CT,D,TESTKEY,S,TESTCITY,MAIN,0000\n",
    "06468,CT,A,TESTKEY,S,TESTCITY,MAIN,",Plus4/binary,"\n">>.
cities() -> <<"ZipCode,State,City,CityStateKey\n06468,CT,MONROE,TESTCITY\n">>.

zipped(Name,Data) ->
    {ok,{_,Zip}} = zip:create("fixture.zip",[{Name,Data}],[memory]),
    Zip.
