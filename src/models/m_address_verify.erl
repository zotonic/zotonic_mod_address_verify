%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc Permission-protected model API for local US address checks.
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

-module(m_address_verify).
-behaviour(zotonic_model).
-moduledoc(#{
    zotonic_keywords => ["reference", "model", "backend_developer", "integrator", "authorization_and_access_control"]
}).
-moduledoc("
Check addresses against the site’s active local reference dataset.

## Model routes

The following routes require an authenticated context with
`use.mod_address_verify` permission:

- `get/available`: whether the module and an active dataset are available.
- `post/check`: check the address map in the message payload.
- `get/check`: the same check, for template use such as
  `m.address_verify.check::address`. Remaining path segments select result
  fields.
- `post/check_rsc`: check a resource using payload keys `id` and `address_type`.
- `get/check_rsc/Id/Selector`: check a resource from a template or model call.

Resource selectors are `address`, `mail` and `billing`, using the corresponding
`address_*`, `mail_*` or `billing_*` properties. For example,
`m.address_verify.check_rsc[id].billing` checks the billing address. Each selected
property must be visible to the caller, including private billing properties.
Missing or inaccessible resources return `eacces`; invalid selectors return
`badarg`. There is no fallback to another address type and no resource update.
The direct Erlang `check_rsc/3` API enforces the same permission checks.

Address maps use binary keys `street_1`, `street_2`, `city`, `state`, `postcode`
and `country`. Set `country` to `us`; supply a ZIP code or both city and state.
For example, a model callback call from Erlang is:

```erlang
m_address_verify:m_post([<<\"check\">>], #{payload => #{
    <<\"street_1\">> => <<\"31 Kettle Crek Lane\">>,
    <<\"city\">> => <<\"Monroe\">>, <<\"state\">> => <<\"CT\">>,
    <<\"postcode\">> => <<\"06468\">>, <<\"country\">> => <<\"us\">>
}}, Context).
```

Checks return `{ok, Result}`. Result maps contain `status` and `can_apply`, with
`suggested`, `changes`, `warnings`, `candidates` and dataset information where
applicable. Match statuses include `matched`, `suggested`, `ambiguous`,
`not_found`, `incomplete` and `unsupported_country`. Only apply corrections when
`can_apply` is true. A range match does not certify delivery.

When the active dataset has only ZIP/city data, `match_level` is `zip_city`.
A matching ZIP, state and city or mailing alias returns `zip_city_match`.
The street and unit are unchecked and `can_apply` is always false.

For the typo above, a single matching reference range could return the complete
result below. The release metadata and ZIP+4 are illustrative; actual values
depend on the active dataset.

```erlang
{ok, #{
    status => suggested,
    can_apply => true,
    provider => <<\"zip_codes_com\">>,
    match_level => <<\"address_range\">>,
    score => 92,
    dataset => #{
        id => 7,
        label => <<\"December 2026\">>,
        coverage => [<<\"CT\">>],
        data_month => <<\"2026-12\">>,
        activated => {{2026, 12, 5}, {2, 15, 0}}
    },
    suggested => #{
        <<\"street_1\">> => <<\"31 KETTLE CREEK LN\">>,
        <<\"street_2\">> => <<>>,
        <<\"city\">> => <<\"MONROE\">>,
        <<\"state\">> => <<\"CT\">>,
        <<\"postcode\">> => <<\"06468-1234\">>,
        <<\"country\">> => <<\"us\">>
    },
    changes => [
        #{field => <<\"postcode\">>,
          from => <<\"06468\">>, to => <<\"06468-1234\">>},
        #{field => <<\"street_1\">>,
          from => <<\"31 KETTLE CREK LANE\">>, to => <<\"31 KETTLE CREEK LN\">>}
    ],
    warnings => [],
    candidates => [#{
        address => #{
            <<\"street_1\">> => <<\"31 KETTLE CREEK LN\">>,
            <<\"street_2\">> => <<>>,
            <<\"city\">> => <<\"MONROE\">>,
            <<\"state\">> => <<\"CT\">>,
            <<\"postcode\">> => <<\"06468-1234\">>,
            <<\"country\">> => <<\"us\">>
        },
        score => 92,
        changes => [
            #{field => <<\"postcode\">>,
              from => <<\"06468\">>, to => <<\"06468-1234\">>},
            #{field => <<\"street_1\">>,
              from => <<\"31 KETTLE CREK LANE\">>, to => <<\"31 KETTLE CREEK LN\">>}
        ],
        warnings => []
    }]
}}.
```

For JavaScript callers, when `response.payload.status` is `\"ok\"`, the same
result is available as `response.payload.result` in this JSON form. Datetimes
are serialized as ISO 8601 strings in UTC.

```json
{
    \"status\": \"suggested\",
    \"suggested\": {
        \"city\": \"MONROE\",
        \"country\": \"us\",
        \"postcode\": \"06468-1234\",
        \"state\": \"CT\",
        \"street_1\": \"31 KETTLE CREEK LN\",
        \"street_2\": \"\"
    },
    \"can_apply\": true,
    \"provider\": \"zip_codes_com\",
    \"match_level\": \"address_range\",
    \"score\": 92,
    \"dataset\": {
        \"id\": 7,
        \"label\": \"December 2026\",
        \"coverage\": [
            \"CT\"
        ],
        \"data_month\": \"2026-12\",
        \"activated\": \"2026-12-05T02:15:00Z\"
    },
    \"changes\": [
        {
            \"field\": \"postcode\",
            \"from\": \"06468\",
            \"to\": \"06468-1234\"
        },
        {
            \"field\": \"street_1\",
            \"from\": \"31 KETTLE CREK LANE\",
            \"to\": \"31 KETTLE CREEK LN\"
        }
    ],
    \"warnings\": [],
    \"candidates\": [
        {
            \"address\": {
                \"city\": \"MONROE\",
                \"country\": \"us\",
                \"postcode\": \"06468-1234\",
                \"state\": \"CT\",
                \"street_1\": \"31 KETTLE CREEK LN\",
                \"street_2\": \"\"
            },
            \"score\": 92,
            \"changes\": [
                {
                    \"field\": \"postcode\",
                    \"from\": \"06468\",
                    \"to\": \"06468-1234\"
                },
                {
                    \"field\": \"street_1\",
                    \"from\": \"31 KETTLE CREK LANE\",
                    \"to\": \"31 KETTLE CREEK LN\"
                }
            ],
            \"warnings\": []
        }
    ]
}
```

`changes` compares the suggestion with normalized input, so `from` values are
uppercase and whitespace-normalized. Candidate scores are ranking heuristics,
not probabilities. Up to five candidates are returned; each includes its own
address, score, changes and warnings. Do not rely on the order of `changes`.
Early validation results can be smaller, for example
`{ok, #{status => incomplete, can_apply => false}}`.

Denied calls return `{error, eacces}`; missing/non-map model payloads return
`{error, badarg}`; unavailable reference data returns `{error, unavailable}`.
GET callbacks wrap successful values as `{ok, {Value, Rest}}`.

## Administration and trusted Erlang calls

`get/status` requires `use.mod_address_verify` and returns release and update
health information. Without configuration permission it omits detailed errors.
The status map includes `active`, `releases`, `can_manage`, `updates_enabled`,
`updates_health`, `last_release`, `last_success`, `last_fetch` and
`next_update`.
`last_success` records successful downloaded-data imports, not connection tests.
`next_update` is the queued UTC datetime, `disabled`, or `undefined` when no job
is queued. Configuration users also receive the detailed `fetch_status` text
and `fetch_state` (running, ready, ok or error). While a job runs,
`fetch_progress` reports its phase, completed and total files and, when
available, the current basename and state code.
Dataset administration additionally requires `use.mod_admin_config` and a
writable context. No model route exposes credentials or raw reference rows.

Direct `check/2`, `available/1` and `status/1` calls are trusted Erlang APIs and do
not perform the model-route ACL checks. Their callers must authorize access,
including access to the address records being checked. Upload, import, activation,
deletion and download actions enforce their own administration checks.
").
-export([
    m_get/3,
    m_post/3,
    check/2,
    check_rsc/3,
    available/1,
    status/1,
    upload/4,
    upload_batch/5,
    queue/2,
    activate/2,
    delete/2,
    manage_allowed/1,
    check_allowed/1,
    directory/1,
    schedule/1,
    fetch_now/1,
    download_action/2
]).
-include_lib("zotonic_core/include/zotonic.hrl").

-spec m_get(list(), zotonic_model:opt_msg(), z:context()) -> zotonic_model:return().
m_get([<<"status">> | Rest], _, Context) ->
    case check_allowed(Context) of
        true -> {ok, {status(Context), Rest}};
        false -> {error, eacces}
    end;
m_get([<<"available">> | Rest], _, Context) ->
    case check_allowed(Context) of
        true -> {ok, {available(Context), Rest}};
        false -> {error, eacces}
    end;
m_get([<<"check_rsc">>, Id, Selector | Rest], _, Context) ->
    case check_rsc(Id, Selector, Context) of
        {ok, Result} -> {ok, {Result, Rest}};
        Error -> Error
    end;
m_get([<<"check">> | Rest], Msg, Context) ->
    case model_check(Msg, Context) of
        {ok, Result} -> {ok, {Result, Rest}};
        Error -> Error
    end;
m_get(_, _, _) -> {error, unknown_path}.

-spec m_post(list(), zotonic_model:opt_msg(), z:context()) -> term().
m_post([<<"check">>], Msg, Context) -> model_check(Msg, Context);
m_post([<<"check_rsc">>], Msg, Context) ->
    case check_allowed(Context) of
        false -> {error, eacces};
        true ->
            case Msg of
                #{payload := #{<<"id">> := Id, <<"address_type">> := Selector}} -> check_rsc(Id, Selector, Context);
                _ -> {error, badarg}
            end
    end;
m_post(_, _, _) -> {error, unknown_path}.

%% Resource checks never bypass resource or property privacy, including billing.
%% No corrections are written back to the resource.
-spec check_rsc(m_rsc:resource(), binary() | atom(), z:context()) -> {ok, map()} | {error, atom()}.
check_rsc(Id, Selector, Context) ->
    case check_allowed(Context) of
        false -> {error, eacces};
        true ->
            case address_prefix(Selector) of
                undefined -> {error, badarg};
                Prefix when is_integer(Id); is_binary(Id); is_atom(Id) ->
                    check_resource(m_rsc:rid(Id, Context), Prefix, Context);
                _ -> {error, badarg}
            end
    end.

address_prefix(address) -> <<"address_">>;
address_prefix(<<"address">>) -> <<"address_">>;
address_prefix(mail) -> <<"mail_">>;
address_prefix(<<"mail">>) -> <<"mail_">>;
address_prefix(billing) -> <<"billing_">>;
address_prefix(<<"billing">>) -> <<"billing_">>;
address_prefix(_) -> undefined.

check_resource(undefined, _, _) -> {error, eacces};
check_resource(Id, Prefix, Context) ->
    Keys = [<<"street_1">>, <<"street_2">>, <<"city">>, <<"state">>, <<"postcode">>, <<"country">>],
    Fields = [{K, <<Prefix/binary, K/binary>>} || K <- Keys],
    case m_rsc:is_visible(Id, Context) andalso m_rsc:exists(Id, Context)
        andalso lists:all(fun({_, P}) -> z_acl:rsc_prop_visible(Id, P, Context) end, Fields) of
        false -> {error, eacces};
        true -> check(maps:from_list([{K, address_value(m_rsc:p(Id, P, Context))} || {K, P} <- Fields]), Context)
    end.

address_value(Value) when is_binary(Value) -> z_html:unescape(Value);
address_value(_) -> <<>>.

%% Authorize before inspecting any caller-supplied payload or looking up data.
model_check(Msg, Context) ->
    case check_allowed(Context) of
        false -> {error, eacces};
        true ->
            case Msg of
                #{payload := Address} when is_map(Address) -> check(Address, Context);
                _ -> {error, badarg}
            end
    end.

-spec check_allowed(z:context()) -> boolean().
check_allowed(Context) -> z_acl:user(Context) =/= undefined andalso z_acl:is_allowed(use, mod_address_verify, Context).
-spec manage_allowed(z:context()) -> boolean().
manage_allowed(Context) -> check_allowed(Context) andalso z_acl:is_allowed(use, mod_admin_config, Context)
    andalso not z_acl:is_read_only(Context).

-spec available(z:context()) -> boolean().
available(Context) ->
    z_module_manager:active(mod_address_verify, Context) andalso m_address_verify_store:active(Context) =/= undefined.

-spec check(map(), z:context()) -> {ok, map()} | {error, atom()}.
check(Input, Context) ->
    case address_verify_match:normalize(Input) of
        {error, incomplete} ->
            %% A ZIP/city release does not require a parseable street.
            {ok, Location} = address_verify_match:normalize_location(Input),
            case has_search_location(Location) of
                true -> check_candidates(Location, Context);
                false -> {ok, #{status => incomplete, can_apply => false}}
            end;
        {error, Reason} ->
            {ok, #{status => Reason, can_apply => false}};
        {ok, Address} ->
            case has_search_location(Address) of
                false -> {ok, #{status => incomplete, can_apply => false}};
                true -> check_candidates(Address, Context)
            end
    end.

%% A ZIP code or a city/state pair is needed to bound the candidate search.
has_search_location(Address) ->
    maps:get(zip, Address) =/= <<>> orelse
        (maps:get(<<"city">>, Address) =/= <<>> andalso
         maps:get(<<"state">>, Address) =/= <<>>).

check_candidates(Address, Context) ->
    case available(Context) of
        false ->
            {error, unavailable};
        true ->
            case m_address_verify_store:candidates(Address, Context) of
                {ok, Rows, Dataset} ->
                    {ok, address_verify_match:rank(Address, Rows, Dataset)};
                {error, incomplete} ->
                    {ok, #{status => incomplete, can_apply => false}};
                {error, too_many_candidates} ->
                    {ok, #{status => ambiguous, can_apply => false}};
                _ ->
                    {error, unavailable}
            end
    end.

-spec status(z:context()) -> map().
status(Context) ->
    CanManage = manage_allowed(Context),
    Active = m_address_verify_store:active(Context),
    Enabled = z_convert:to_bool(m_config:get_value(mod_address_verify, updates_enabled, Context)),
    LastRelease = m_config:get_value(mod_address_verify, last_release, Context),
    Releases = m_address_verify_store:releases(Context),
    Status = #{active => Active, can_manage => CanManage,
        releases => [case CanManage of
            true -> R;
            false -> maps:remove(error, R)
        end || R <- Releases],
        updates_enabled => Enabled, updates_health => updates_health(Enabled, Active, Context),
        zip4_unavailable => z_convert:to_bool(m_config:get_value(mod_address_verify, zip4_unavailable, Context)),
        last_release => LastRelease,
        last_success => m_config:get_value(mod_address_verify, last_success, Context),
        next_update => scheduled_update(Enabled, Context),
        last_fetch => m_config:get_value(mod_address_verify, last_fetch, Context)},
    case CanManage of
        true -> Status#{
            fetch_status => m_config:get_value(mod_address_verify, fetch_status, Context),
            fetch_progress => address_verify_progress:current(Context),
            fetch_state => m_config:get_value(mod_address_verify, fetch_state, Context)
        };
        false -> Status
    end.

scheduled_update(false, _) -> disabled;
scheduled_update(true, Context) ->
    case z_pivot_rsc:get_task(address_verify_fetch, run, <<"scheduled">>, Context) of
        {ok, #{<<"due">> := Due}} -> Due;
        _ -> undefined
    end.

%% Report evidence of update health, not just whether the schedule is enabled.
updates_health(false, _, _) -> disabled;
updates_health(true, Active, Context) ->
    {{_, _, Day} = Date, _} = calendar:universal_time(),
    Current = address_verify_supplier:month(Date),
    Expected = case Day >= 5 of
        true -> Current;
        false -> address_verify_import:previous_month(Current)
    end,
    LastRelease = m_config:get_value(mod_address_verify, last_release, Context),
    State = m_config:get_value(mod_address_verify, fetch_state, Context),
    LastFetch = z_convert:to_integer(m_config:get_value(mod_address_verify, last_fetch, Context)),
    Configured = m_address_verify_download:config(Context) =/= undefined,
    case {Configured, State} of
        {false, _} -> not_configured;
        {_, <<"error">>} -> error;
        {_, <<"running">>} when is_integer(LastFetch), LastFetch > 0 ->
            case z_datetime:timestamp()-LastFetch < 86400 of
                true -> running;
                false -> overdue
            end;
        _ ->
            LastKind = m_config:get_value(mod_address_verify, last_kind, Context),
            case {LastRelease, Active} of
                {L, #{zip_city_only := true}} when is_binary(L), L >= Expected,
                    LastKind =:= <<"full">> -> awaiting_activation;
                {L, #{zip_city_only := false}} when is_binary(L), L >= Expected,
                    LastKind =:= <<"zip_city">> -> awaiting_activation;
                {L, #{data_month := M}} when is_binary(L), L >= Expected, is_binary(M), M >= Expected -> up_to_date;
                {L, _} when is_binary(L), L >= Expected -> awaiting_activation;
                _ when Day < 5 -> pending;
                _ -> overdue
            end
    end.

-spec directory(z:context()) -> file:filename_all().
directory(Context) ->
    case z_path:files_subdir_ensure("address_verify", Context) of
        {error, Reason} -> error({address_verify_directory, Reason});
        Dir -> Dir
    end.

-spec upload(integer(), binary(), #upload{}, z:context()) -> {ok, integer()} | {error, term()}.
upload(Id, Label, Upload, Context) -> upload_batch(Id, Label, undefined, [Upload], Context).

%% Store a whole selection atomically in one draft. Original basenames preserve
%% supplier release dates; they are never used as directory paths.
-spec upload_batch(integer(), binary(), term(), [#upload{}], z:context()) -> {ok, integer()} | {error, term()}.
upload_batch(Id, Label, Month, Uploads, Context) ->
    case manage_allowed(Context) of
        false -> {error, eacces};
        true ->
            case address_verify_import:valid_month(Month) of
                false -> {error, invalid_month};
                true ->
                    case {Id, z_string:trim(z_convert:to_binary(Label))} of
                        {0, <<>>} -> {error, release_name_required};
                        {_, Name} -> store_uploads(Id, Name, Month, Uploads, Context)
                    end
            end
    end.

store_uploads(Id, Label, Month, Uploads, Context) when is_list(Uploads), length(Uploads) =< 1000 ->
    Selected = [U || #upload{filename = N} = U <- Uploads, is_binary(N),
        lists:member(z_string:to_lower(filename:extension(N)), [<<".zip">>, <<".csv">>])],
    Dir = filename:join(directory(Context), z_ids:identifier(24)),
    try
        true = Selected =/= [],
        Paths = [store_upload(U, Dir, N) || {U, N} <- lists:zip(Selected, lists:seq(1, length(Selected)))],
        Result = z_db:transaction(fun(Ctx) ->
            {ok, Release} = case Id of
                0 -> m_address_verify_store:create(z_string:truncatechars(Label, 100), Ctx);
                _ -> {ok, Id}
            end,
            case m_address_verify_store:add_files(Release, Paths, Month, Ctx) of
                ok -> {ok, Release};
                Error -> throw(Error)
            end
        end, Context),
        case Result of
            {ok, _} -> Result;
            _ -> file:del_dir_r(Dir), {error, store_failed}
        end
    catch
        _:_ ->
            file:del_dir_r(Dir),
            {error, invalid_upload}
    end;
store_uploads(_, _, _, _, _) -> {error, invalid_upload}.

store_upload(#upload{tmpfile = File, filename = Name}, Dir, N) ->
    Size = filelib:file_size(File),
    true = Size > 0 andalso Size =< 4*1024*1024*1024,
    Base = filename:basename(Name),
    true = not z_string:contains(<<"\\">>, Base) andalso not z_string:contains(<<":">>, Base),
    case z_string:to_lower(filename:extension(Base)) of
        <<".zip">> ->
            %% The ZIP API interprets binaries as archive contents, not paths.
            {ok, _} = zip:list_dir(unicode:characters_to_list(File));
        <<".csv">> -> ok
    end,
    Dest = filename:join([Dir, integer_to_binary(N), Base]),
    ok = filelib:ensure_dir(Dest),
    ok = z_filelib:rename(File, Dest),
    Dest.

-spec queue(integer(), z:context()) -> ok | {error, term()}.
queue(Id, Context) ->
    case manage_allowed(Context) of
        false -> {error, eacces};
        true ->
            z_db:transaction(fun(Ctx) ->
                case z_db:qmap_row("SELECT status,is_active,files FROM address_verify_release WHERE id=$1 FOR UPDATE", [Id], [{keys, atom}], Ctx) of
                    {ok, #{status := Status, is_active := false, files := [_ | _]}}
                        when Status =:= <<"draft">>; Status =:= <<"failed">> ->
                        ok = m_address_verify_store:update(Id, #{status => <<"queued">>, error => undefined}, Ctx),
                        {ok, _} = z_pivot_rsc:insert_task_after_transaction(0, address_verify_import, run, integer_to_binary(Id), [Id], Ctx), ok;
                    _ -> {error, not_draft}
                end
            end, Context)
    end.

-spec activate(integer(), z:context()) -> ok | {error, term()}.
activate(Id, Context) ->
    case manage_allowed(Context) of
        true -> m_address_verify_store:activate(Id, Context);
        false -> {error, eacces}
    end.

-spec delete(integer(), z:context()) -> ok | {error, term()}.
delete(Id, Context) ->
    case manage_allowed(Context) of
        false -> {error, eacces};
        true ->
            case m_address_verify_store:get(Id, Context) of
                #{files := Files} ->
                    case m_address_verify_store:delete(Id, Context) of
                        ok ->
                            lists:foreach(fun(File) -> delete_upload(File, Context) end, Files),
                            ok;
                        Error -> Error
                    end;
                _ -> {error, enoent}
            end
    end.

%% New uploads have a private batch/file directory; legacy uploads are directly
%% under the module directory. Remove only empty directories, never a tree that
%% could still contain another retained release.
delete_upload(File, Context) ->
    _ = file:delete(File),
    Root = unicode:characters_to_binary(directory(Context)),
    Parent = filename:dirname(unicode:characters_to_binary(File)),
    case Parent =:= Root of
        true -> ok;
        false ->
            _ = file:del_dir(Parent),
            case filename:dirname(Parent) of
                Root -> ok;
                Batch -> _ = file:del_dir(Batch), ok
            end
    end.

-spec schedule(z:context()) -> ok.
schedule(Context) ->
    case z_convert:to_bool(m_config:get_value(mod_address_verify, updates_enabled, Context)) of
        true ->
            case z_pivot_rsc:get_task(address_verify_fetch, run, <<"scheduled">>, Context) of
                {ok, _} -> ok;
                {error, enoent} ->
                    Due = address_verify_supplier:next_update(true,
                        m_config:get_value(mod_address_verify, last_release, Context), calendar:universal_time()),
                    {ok, _} = z_pivot_rsc:insert_task_after(Due, address_verify_fetch, run, <<"scheduled">>, [], Context),
                    ok
            end;
        false ->
            _ = z_pivot_rsc:delete_task(address_verify_fetch, run, <<"scheduled">>, Context),
            ok
    end.

-spec fetch_now(z:context()) -> ok | {error, term()}.
fetch_now(Context) -> download_action(run_now, Context).

-spec download_action(run_now | rebuild | test_connection, z:context()) -> ok | {error, term()}.
download_action(Action, Context) when Action =:= run_now; Action =:= rebuild; Action =:= test_connection ->
    case manage_allowed(Context) of
        true ->
            {ok, _} = z_pivot_rsc:insert_task(address_verify_fetch, Action, <<"manual">>, [], Context),
            ok;
        false -> {error, eacces}
    end.
