%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc Unit tests for matching, imports, and model API access control.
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

-module(address_verify_tests).
-moduledoc("Unit tests for matching, imports, and model API access control.").
-include_lib("eunit/include/eunit.hrl").
-include_lib("zotonic_core/include/zotonic.hrl").

address() -> #{<<"street_1">> => <<"12 Main Street">>, <<"city">> => <<"Boston">>,
    <<"state">> => <<"MA">>, <<"postcode">> => <<"02110">>, <<"country">> => <<"us">>}.
row() -> #{street => <<"MAIN ST">>,zip => <<"02110">>,state => <<"MA">>,city => <<"BOSTON">>,
    cities => [<<"BOSTON">>],low => <<"0000000002">>,high => <<"0000000098">>,parity => <<"E">>,
    unit_low => <<>>,unit_high => <<>>,unit_parity => <<>>,plus4_low => <<"1234">>,plus4_high => <<"1234">>,record_type => <<"S">>}.
check(A,Rs) -> {ok,N} = address_verify_match:normalize(A), address_verify_match:rank(N,Rs,#{id => 1}).

normalization_test() ->
    {ok,A} = address_verify_match:normalize((address())#{<<"street_1">> => <<"12 Main Street Apt 5">>}),
    ?assertMatch(#{number := <<"12">>,street := <<"MAIN ST">>,unit := <<"5">>,zip := <<"02110">>},A),
    ?assertEqual({error,unsupported_country},address_verify_match:normalize(#{<<"country">> => <<"nl">>})),
    ?assertEqual({error,incomplete},address_verify_match:normalize((address())#{<<"street_1">> => <<"Main St">>})).

exact_and_correction_test() ->
    R = check(address(),[row()]),
    ?assertMatch(#{status := suggested,can_apply := true,match_level := <<"address_range">>},R),
    ?assertMatch(#{<<"postcode">> := <<"02110-1234">>},maps:get(suggested,R)),
    ?assertNot(maps:is_key(dpv_confirmation,R)),
    ?assertMatch(#{can_apply := true},check((address())#{<<"street_1">> => <<"12 Mainn St">>},[row()])),
    ?assertMatch(#{can_apply := true},check((address())#{<<"postcode">> => <<"02101">>},[row()])),
    ?assertMatch(#{can_apply := true},check((address())#{<<"postcode">> => <<>>},[row()])).

range_and_direction_test() ->
    ?assertMatch(#{status := not_found},check((address())#{<<"street_1">> => <<"13 Main St">>},[row()])),
    ?assertMatch(#{status := not_found},check((address())#{<<"street_1">> => <<"100 Main St">>},[row()])),
    ?assertMatch(#{status := not_found},check((address())#{<<"street_1">> => <<"12 N Main St">>},[row()])),
    ?assert(address_verify_match:in_range(<<"12A">>,<<"12A">>,<<"12A">>,<<>>)),
    ?assertNot(address_verify_match:in_range(<<"12B">>,<<"12A">>,<<"12C">>,<<>>)),
    ?assertMatch(#{status := not_found},check(address(),[(row())#{plus4_low => <<"12ND">>}])).

units_and_ambiguity_test() ->
    ?assertMatch(#{status := incomplete,can_apply := false},check((address())#{<<"street_2">> => <<"APT 2">>},[row()])),
    UnitRow = (row())#{unit_low => <<"1">>,unit_high => <<"20">>,unit_parity => <<"B">>},
    ?assertMatch(#{status := incomplete},check(address(),[UnitRow])),
    ?assertMatch(#{can_apply := true},check((address())#{<<"street_2">> => <<"APT 2">>},[UnitRow])),
    ?assertMatch(#{status := ambiguous,can_apply := false},check(address(),[row(),(row())#{plus4_low => <<"5678">>,plus4_high => <<"5678">>}])),
    ?assertMatch(#{can_apply := true},check(address(),[row(),row()])),
    ?assertMatch(#{suggested := #{<<"postcode">> := <<"02110">>}},check(address(),[(row())#{plus4_high => <<"5678">>}])).

zip_distance_test() ->
    Zs = address_verify_match:zip_candidates(<<"02110">>),
    ?assert(lists:member(<<"02101">>,Zs)),
    ?assert(lists:member(<<"02111">>,Zs)),
    ?assertNot(lists:member(<<"92111">>,Zs)),
    ?assertEqual(1,address_verify_match:distance(<<"MAIN">>,<<"MAIIN">>)),
    ?assertEqual(1,address_verify_match:distance(<<"MAIN">>,<<"MIAN">>)),
    ?assertEqual(0,address_verify_match:distance(<<"MAIN">>,<<"MAIN">>)).

csv_test() ->
    File = filename:join("/tmp","address-csv-" ++ integer_to_list(erlang:unique_integer([positive]))),
    try
        ok = file:write_file(File,<<"\"a\",b\r\n\"two, words\",\"two\nlines\"\r\n\"quote \"\"inside\"\"\",end\r\n">>),
        Rows = address_verify_import:fold_csv(File,fun(R,A) -> A++[R] end,[]),
        ?assertEqual([[<<"a">>,<<"b">>],[<<"two, words">>,<<"two\nlines">>],[<<"quote \"inside\"">>,<<"end">>]],Rows),
        ok = file:write_file(File,<<"a,b\n\"unterminated">>),
        ?assertThrow({import,unterminated_csv_quote},address_verify_import:fold_csv(File,fun(_,A)->A end,[]))
    after file:delete(File) end.

acl_test() ->
    ?assertNot(m_address_verify:manage_allowed(#context{})),
    ?assert(m_address_verify:manage_allowed(#context{user_id=1})),
    ?assertNot(m_address_verify:manage_allowed(#context{user_id=1,acl_is_read_only=true})),
    ?assertEqual({error,eacces},m_address_verify:m_post([<<"check">>],#{payload => address()},#context{})).

archive_paths_test() ->
    Base = filename:join("/tmp","address-zip-" ++ integer_to_list(erlang:unique_integer([positive]))),
    Zip = Base ++ ".zip",
    Dir = Base ++ "-extract",
    try
        {ok,_} = zip:create(Zip,[{"data.csv",<<"a,b\n1,2\n">>}]),
        [Source] = address_verify_zip:sources(list_to_binary(Zip),list_to_binary(Dir)),
        ?assertEqual("data.csv",address_verify_zip:name(Source)),
        ?assertEqual(2,address_verify_import:fold_csv(Source,fun(_,N) -> N+1 end,0)),
        ?assertNot(filelib:is_file(filename:join(Dir,"data.csv"))),
        {ok,_} = zip:create(Zip,[{"../outside.csv",<<"a,b\n">>}]),
        ?assertThrow({import,unsafe_archive},address_verify_zip:sources(Zip,Dir))
    after file:delete(Zip),file:del_dir_r(Dir) end.

missing_range_test() ->
    M = #{<<"ZipCode">> => <<"06468">>,<<"State">> => <<"CT">>,
        <<"Action">> => <<"A">>,<<"UpdateKey">> => <<"TEST">>,
        <<"RecordType">> => <<"G">>,<<"PreferredLastLineKey">> => <<"TESTCITY">>},
    ?assertMatch(#{low := <<>>,high := <<>>},address_verify_import:row(range,M)),
    ?assertNot(address_verify_match:in_range(<<"12">>,<<>>,<<>>,<<>>)),
    ?assertThrow({import,full_release_required},address_verify_import:row(range,M#{<<"Action">> => <<"D">>})).

locality_codes_test() ->
    M = #{<<"ZipCode">> => <<"06468">>,<<"State">> => <<"CT">>,
        <<"City">> => <<"MONROE">>,<<"CityStateKey">> => <<"TESTCITY">>,<<"CityType">> => <<"A">>},
    ?assertMatch(#{acceptable := true},address_verify_import:row(locality,M)),
    ?assertMatch(#{acceptable := false},address_verify_import:row(locality,M#{<<"MailingName">> => <<"N">>})).

update_order_test() ->
    Oct = "2026-10-ZIP4-Update-Standard.csv",
    Nov = "2026-11-ZIP4-Update-Standard.csv",
    ?assertEqual({["ZIP4-CT.csv"],[{<<"2026-10">>,Oct},{<<"2026-11">>,Nov}],<<"2026-11">>},
        address_verify_import:plan([Nov,"ZIP4-CT.csv",Oct],<<"2026-09">>)),
    ?assertThrow({import,update_month_gap_or_duplicate},
        address_verify_import:plan([Nov,"ZIP4-CT.csv"],<<"2026-09">>)),
    ?assertThrow({import,update_month_gap_or_duplicate},
        address_verify_import:plan([Oct,Oct],undefined)),
    ?assertThrow({import,base_month_required},
        address_verify_import:plan([Oct,"ZIP4-CT.csv"],undefined)),
    ?assertThrow({import,unrecognized_update_filename},
        address_verify_import:plan(["renamed-update.csv"],undefined)),
    ?assertEqual(<<"2025-12">>,address_verify_import:previous_month(<<"2026-01">>)),
    ?assertNot(address_verify_import:valid_month(<<"2026-13">>)),
    ?assertNot(address_verify_import:valid_month(<<"26-01">>)).

model_api_test() ->
    Anonymous = #context{},
    Admin = #context{user_id=1},
    lists:foreach(fun(Path) ->
        ?assertEqual({error,eacces},m_address_verify:m_get([Path],undefined,Anonymous))
    end,[<<"available">>,<<"check">>]),
    ?assertEqual({error,eacces},m_address_verify:m_post([<<"check">>],undefined,Anonymous)),
    ?assertEqual({error,eacces},m_address_verify:check_rsc(1,billing,Anonymous)),
    ?assertEqual({error,eacces},m_address_verify:m_post([<<"check_rsc">>],undefined,Anonymous)),
    ?assertEqual({error,eacces},m_address_verify:m_get([<<"check_rsc">>,<<"1">>,<<"billing">>],undefined,Anonymous)),
    ?assertEqual({error,badarg},m_address_verify:check_rsc(1,<<"unknown">>,Admin)),
    ?assertEqual({error,badarg},m_address_verify:check_rsc(#{},address,Admin)),
    ?assertEqual({error,badarg},m_address_verify:m_post([<<"check_rsc">>],#{payload => #{}},Admin)),
    ?assertEqual({error,badarg},m_address_verify:m_post([<<"check">>],undefined,Admin)),
    ?assertEqual({error,badarg},m_address_verify:m_post([<<"check">>],#{payload => []},Admin)),
    Msg = #{payload => #{<<"country">> => <<"us">>}},
    ?assertMatch({ok,#{status := incomplete}},m_address_verify:m_post([<<"check">>],Msg,Admin)),
    ?assertMatch({ok,{#{status := incomplete},[<<"status">>]}},
        m_address_verify:m_get([<<"check">>,<<"status">>],Msg,Admin)).

folder_upload_acl_test() ->
    ?assertEqual({error,eacces},m_address_verify:upload_batch(0,<<"Denied">>,undefined,[],#context{})),
    ?assertEqual({error,eacces},m_address_verify:upload_batch(0,<<"Read only">>,undefined,[],
        #context{user_id=1,acl_is_read_only=true})).
