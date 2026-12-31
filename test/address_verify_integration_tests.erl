%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc Explicit failed-import isolation check on zotonicwww2.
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

-module(address_verify_integration_tests).
-moduledoc("
Explicit integration checks for the authorized zotonicwww2 development site.
run/1 tests failed-import isolation; resources/1 checks address selectors,
property privacy and module permissions. Each check cleans up only its own
fixtures.
").
-export([run/1,resources/1,page_access/1,resource_acl/2,property_acl/2]).
-include_lib("eunit/include/eunit.hrl").
-include_lib("zotonic_core/include/zotonic.hrl").

run(C) ->
    ok = address_verify_test_support:ensure_site(C),
    Before = m_address_verify_store:active(C),
    Zip = filename:join("/tmp","address-failure-" ++ integer_to_list(erlang:unique_integer([positive])) ++ ".zip"),
    {ok,_} = zip:create(Zip,[{"invalid.csv",<<"unknown,header\n1,2\n">>}]),
    try
        {ok,Id} = m_address_verify:upload(0,<<"Integration failure fixture">>,
            #upload{filename = <<"référence-日本.ZIP"/utf8>>,tmpfile = list_to_binary(Zip)},C),
        try
            #{files := [Stored]} = m_address_verify_store:get(Id,C),
            ?assertEqual(<<"référence-日本.ZIP"/utf8>>, filename:basename(Stored)),
            ?assert(filelib:is_regular(Stored)),
            [Source] = address_verify_zip:sources(Stored, filename:dirname(Stored)),
            ?assertEqual("invalid.csv", address_verify_zip:name(Source)),
            ok = m_address_verify:queue(Id,C),
            ok = address_verify_import:run(Id,C),
            ?assertMatch(#{status := <<"failed">>,is_active := false},m_address_verify_store:get(Id,C)),
            ?assertEqual({error,not_ready},m_address_verify:activate(Id,C)),
            ?assertEqual(Before,m_address_verify_store:active(C)),
            ok
        after
            ok = m_address_verify:delete(Id,C)
        end
    after file:delete(Zip) end.

%% Exercise selectors and permission boundaries with a disposable resource.
%% Observers respond only to contexts explicitly marked by this test.
resources(C) ->
    ok = address_verify_test_support:ensure_site(C),
    Addresses = [
        {<<"address">>,#{<<"country">> => <<"us">>,<<"street_1">> => <<>>}},
        {<<"mail">>,#{<<"country">> => <<"nl">>,<<"city">> => <<"Amsterdam">>}},
        {<<"billing">>,#{<<"country">> => <<"us">>,<<"street_1">> => <<"12 Main & Side Street">>,
            <<"city">> => <<"Monroe">>,<<"state">> => <<"CT">>,<<"postcode">> => <<"06468">>}}
    ],
    Props = maps:from_list([{<<Prefix/binary,"_",K/binary>>,V} ||
        {Prefix,A} <- Addresses,{K,V} <- maps:to_list(A)]),
    {ok,Id} = m_rsc:insert(Props#{<<"category_id">> => text,
        <<"title">> => <<"Address verification API fixture">>},C),
    SavedProps = [{P,m_rsc:p(Id,P,C)} || P <- maps:keys(Props)],
    ok = z_notifier:observe(acl_is_allowed,{?MODULE,resource_acl},1,C),
    ok = z_notifier:observe(acl_is_allowed_prop,{?MODULE,property_acl},1,C),
    try
        Allowed = z_context:set(address_api_fixture,allow,C#context{user_id=-1001,acl=undefined}),
        lists:foreach(fun({Selector,A}) ->
            Expected = m_address_verify:check(A,C),
            ?assertEqual(Expected,m_address_verify:check_rsc(Id,Selector,Allowed)),
            ?assertEqual(Expected,m_address_verify:m_post([<<"check_rsc">>],
                #{payload => #{<<"id">> => Id,<<"address_type">> => Selector}},Allowed)),
            ExpectedGet = case Expected of {ok,Result} -> {ok,{Result,[]}}; Error -> Error end,
            ?assertEqual(ExpectedGet,m_address_verify:m_get(
                [<<"check_rsc">>,integer_to_binary(Id),Selector],undefined,Allowed))
        end,Addresses),
        lists:foreach(fun({Mode,User}) ->
            Denied = z_context:set(address_api_fixture,Mode,C#context{user_id=User,acl=undefined}),
            ?assertEqual({error,eacces},m_address_verify:check_rsc(Id,billing,Denied))
        end,[{deny_use,-1002},{deny_resource,-1003},{deny_billing,-1004}]),
        ?assertEqual({error,eacces},m_address_verify:check_rsc(<<"nonexistent_address_api_fixture">>,address,Allowed)),
        %% Read-only checks must leave every input property unchanged.
        lists:foreach(fun({P,V}) -> ?assertEqual(V,m_rsc:p(Id,P,C)) end,SavedProps),
        ok
    after
        z_notifier:detach(acl_is_allowed,C),
        z_notifier:detach(acl_is_allowed_prop,C),
        m_rsc:delete(Id,C)
    end.

resource_acl(#acl_is_allowed{action=Action,object=Object},C) ->
    case {z_context:get(address_api_fixture,C),Action,Object} of
        {undefined,_,_} -> undefined;
        {deny_use,use,mod_address_verify} -> false;
        {config_only,use,mod_address_verify} -> false;
        {_,use,mod_address_verify} -> true;
        {manage,use,mod_admin_config} -> true;
        {config_only,use,mod_admin_config} -> true;
        {_,use,mod_admin_config} -> false;
        {deny_resource,view,_} -> false;
        {_,view,_} -> true;
        _ -> undefined
    end.

property_acl(#acl_is_allowed_prop{action=view,prop=Prop},C) ->
    case {z_context:get(address_api_fixture,C),Prop} of
        {undefined,_} -> undefined;
        {deny_billing,<<"billing_",_/binary>>} -> false;
        _ -> true
    end;
property_acl(_,_) -> undefined.

page_access(C) ->
    ok = address_verify_test_support:ensure_site(C),
    %% Signing the live postback can create the site key. Do that with a
    %% real user before rendering the page with synthetic ACL identities.
    _ = z_ids:sign_key(C),
    ok = z_notifier:observe(acl_is_allowed,{?MODULE,resource_acl},1,C),
    try
        View = z_context:set(address_api_fixture,allow,C#context{user_id=-1101,acl=undefined}),
        Manage = z_context:set(address_api_fixture,manage,C#context{user_id=-1102,acl=undefined}),
        Denied = z_context:set(address_api_fixture,config_only,C#context{user_id=-1103,acl=undefined}),
        ?assertMatch({true,_},controller_admin:is_authorized(z_context:set(acl_module,mod_address_verify,View))),
        ?assertMatch({false,_},controller_admin:is_authorized(z_context:set(acl_module,mod_address_verify,Denied))),
        ?assert(m_address_verify:manage_allowed(Manage)),
        ?assertNot(m_address_verify:manage_allowed(Manage#context{acl_is_read_only=true})),
        ?assertNot(m_address_verify:manage_allowed(View)),
        ?assertNot(m_address_verify:manage_allowed(Denied)),
        {ok,{Status,[]}} = m_address_verify:m_get([<<"status">>],undefined,View),
        ?assertNot(maps:is_key(fetch_status,Status)),
        ?assertNot(maps:is_key(fetch_state,Status)),
        ?assertNot(maps:is_key(fetch_progress,Status)),
        ?assert(lists:all(fun(R) -> not maps:is_key(error,R) andalso not maps:is_key(files,R) end,maps:get(releases,Status))),
        ?assertEqual({error,eacces},m_address_verify_download:m_get([<<"settings">>],undefined,View)),
        ?assertEqual({error,eacces},m_address_verify:upload_batch(0,<<"Denied">>,undefined,[],View)),
        ?assertEqual({error,eacces},m_address_verify:queue(0,View)),
        ?assertEqual({error,eacces},m_address_verify:activate(0,View)),
        ?assertEqual({error,eacces},m_address_verify:delete(0,View)),
        ?assertEqual({error,eacces},m_address_verify:download_action(run_now,View)),
        ?assertEqual({error,eacces},m_address_verify_download:save(#{},View)),
        {Html,_} = z_render:output(z_template:render_block(content,"admin_address_verify.tpl",[],View),View),
        Bin = iolist_to_binary(Html),
        lists:foreach(fun(Text) -> ?assertNotEqual(nomatch,binary:match(Bin,Text)) end,
            [<<"av-releases-title">>,<<"av-update-health-title">>]),
        lists:foreach(fun(Text) -> ?assertEqual(nomatch,binary:match(Bin,Text)) end,
            [<<"address-fetch-status">>,<<"id=\"address-upload\"">>,<<"id=\"address-settings\"">>,<<"id=\"address-test\"">>,
             <<"class=\"av-actions\"">>,<<"Model API examples">>]),
        ok = compact_results(View),
        _ = z_template:render_block(content,"admin_address_verify.tpl",[],Manage),
        ok
    after z_notifier:detach(acl_is_allowed,C) end.

compact_results(Context) ->
    Candidates = [#{address => #{<<"street_1">> => <<"12 MAIN ST">>,
        <<"street_2">> => <<"APT 5">>, <<"city">> => <<"BOSTON">>,
        <<"state">> => <<"MA">>, <<"postcode">> => Zip}}
        || Zip <- [<<"02110-1111">>, <<"02110-2222">>, <<"02110-3333">>, <<"02110-4444">>]],
    [#{address := First} | _] = Candidates,
    lists:foreach(fun(Status) ->
        Result = #{status => Status, suggested => First, candidates => Candidates},
        Html = iolist_to_binary(z_template:render("_address_verify_result.tpl", [{result, Result}], Context)),
        ?assertEqual(3, length(binary:matches(Html, <<"APT 5">>))),
        ?assertEqual(1, length(binary:matches(Html, <<"02110-1111">>))),
        ?assertEqual(nomatch, binary:match(Html, <<"02110-4444">>))
    end, [ambiguous, suggested]).
