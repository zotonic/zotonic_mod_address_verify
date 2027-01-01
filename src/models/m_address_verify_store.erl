%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc Trusted persistence and release lifecycle for address reference data.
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

-module(m_address_verify_store).
-moduledoc(#{
    zotonic_keywords => ["reference", "model", "backend_developer", "database", "import_and_migration"]
}).
-moduledoc("
Store and query local address reference data in PostgreSQL. Each release has
separate range, locality and street partitions, so imports can be staged without
changing the active dataset.

## Trusted Erlang interface

This is an internal persistence model, not a `zotonic_model` callback module.
It has no template, HTTP or MQTT model routes and does not enforce user ACLs.
Callers must authorize operations before using it. Browser integrations should
use `m_address_verify`, which supplies the permission-checked model API.

For example, after authorizing the caller:

```erlang
case m_address_verify_store:active(Context) of
    undefined -> {error, unavailable};
    #{id := Id} -> m_address_verify_store:get(Id, Context)
end.
```

`active/1` returns active release metadata or `undefined`. `get/2` returns the
stored release map, including private upload paths, or `undefined`. `releases/1`
returns up to 20 releases with archive counts instead of upload paths.
The active and rollback releases are listed first.
These maps are intended for authorized server-side use.

## Import lifecycle

`install/1` creates or upgrades the schema and requires PostgreSQL `pg_trgm`.
`create/2` creates a draft; `add_file/3` and `add_files/4` attach retained
uploads.
The importer uses `prepare/2`, `insert/4` and `finish/2` to build and validate
staging partitions. `finish/2` rejects empty ranges or missing companion
localities before marking a release ready.

For incremental imports, `clone_active/3` requires the expected base month and
copies the active ranges and localities to staging. `delta/4` applies add/delete
rows by update key. `clear_localities/2` allows the full companion to be
replaced.

`activate/2` atomically switches to a ready release, otherwise returning
`{error, not_ready}`. Activation queues `prune/1` to keep the active release
and the most recently active rollback copy. Never-activated releases remain
available for review. Archive deletion is queued in the same transaction as
partition removal and runs only after commit.

`delete/2` refuses active, queued or importing releases with `{error, in_use}`.
It removes database partitions but leaves archive handling to the caller.
Use the authorized `m_address_verify:delete/2` entry point for file cleanup too.

## Candidate lookup

`candidates/2` accepts an address normalized by
`address_verify_match:normalize/1`
and returns `{ok, Rows, Dataset}` or an error such as `unavailable` or
`too_many_candidates`. In preview mode `candidates/3` can also return
`{partial, Rows, Dataset}` for display only. A transaction pins the active release during lookup so
range and locality rows cannot come from different releases. Ranking and the
decision whether a correction can be applied belong to `address_verify_match`.
").
-include_lib("epgsql/include/epgsql.hrl").
-export([
    install/1,
    create/2,
    releases/1,
    get/2,
    active/1,
    update/3,
    add_file/3,
    add_files/4,
    clone_active/3,
    clear_localities/2,
    delta/4,
    index_keys/2,
    prepare/2,
    insert/4,
    finish/2,
    finish_localities/2,
    activate/2,
    prune/1,
    delete/2,
    candidates/2,
    candidates/3
]).

-spec install(z:context()) -> ok.
install(Context) ->
    z_db:q("CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA public", Context),
    Existing = z_db:table_exists(address_verify_release, Context),
    z_db:q("CREATE TABLE IF NOT EXISTS address_verify_release (
        id bigserial PRIMARY KEY, label text NOT NULL, status text NOT NULL DEFAULT 'draft',
        is_active boolean NOT NULL DEFAULT false, files bytea, error text,
        row_count bigint NOT NULL DEFAULT 0, locality_count bigint NOT NULL DEFAULT 0,
        coverage text[] NOT NULL DEFAULT '{}', created timestamptz NOT NULL DEFAULT now(),
        data_month text, base_month text, activated timestamptz, updated timestamptz NOT NULL DEFAULT now())", Context),
    case Existing of
        true ->
            z_db:q("ALTER TABLE address_verify_release ADD COLUMN IF NOT EXISTS data_month text", Context),
            z_db:q("ALTER TABLE address_verify_release ADD COLUMN IF NOT EXISTS base_month text", Context);
        false -> ok
    end,
    z_db:q("CREATE UNIQUE INDEX IF NOT EXISTS address_verify_one_active ON address_verify_release(is_active) WHERE is_active", Context),
    z_db:q("CREATE TABLE IF NOT EXISTS address_verify_range (
        release_id bigint NOT NULL, update_key text NOT NULL, zip text NOT NULL, state text NOT NULL,
        street text NOT NULL, low text NOT NULL, high text NOT NULL, parity text NOT NULL,
        unit_low text NOT NULL, unit_high text NOT NULL, unit_parity text NOT NULL,
        plus4_low text NOT NULL, plus4_high text NOT NULL, record_type text NOT NULL,
        city_key text NOT NULL, urbanization text NOT NULL) PARTITION BY LIST(release_id)", Context),
    z_db:q("CREATE TABLE IF NOT EXISTS address_verify_locality (
        release_id bigint NOT NULL, zip text NOT NULL, state text NOT NULL,
        city text NOT NULL, alias text NOT NULL, city_key text NOT NULL,
        acceptable boolean NOT NULL) PARTITION BY LIST(release_id)", Context),
    z_db:q("CREATE TABLE IF NOT EXISTS address_verify_street (
        release_id bigint NOT NULL, zip text NOT NULL, state text NOT NULL,
        street text NOT NULL) PARTITION BY LIST(release_id)", Context),
    z_db:flush(Context),
    ok.

-spec create(binary(), z:context()) -> {ok, integer()} | {error, term()}.
create(Label, Context) ->
    {ok, z_db:q1("INSERT INTO address_verify_release(label,files) VALUES ($1,$2) RETURNING id", [Label, {term, []}], Context)}.
-spec releases(z:context()) -> [map()].
releases(Context) ->
    [maps:remove(files, R#{archive_count => length(maps:get(files, R, []))})
        || R <- rows("SELECT id,label,status,is_active,error,row_count,locality_count,
                coverage,data_month,base_month,created,updated,files,
                id IN (SELECT id FROM address_verify_release
                       WHERE NOT is_active AND status='ready' AND activated IS NOT NULL
                       ORDER BY activated DESC, id DESC LIMIT 1) AS is_rollback
            FROM address_verify_release
            ORDER BY is_active DESC, is_rollback DESC, id DESC LIMIT 20", [], Context)].
-spec get(integer(), z:context()) -> map() | undefined.
get(Id, Context) ->
    case rows("SELECT * FROM address_verify_release WHERE id=$1", [Id], Context) of
        [R] -> R;
        [] -> undefined
    end.
-spec active(z:context()) -> map() | undefined.
active(Context) ->
    case rows("SELECT id,label,coverage,data_month,activated, (row_count=0) AS zip_city_only FROM address_verify_release WHERE is_active", [], Context) of
        [R] -> R;
        [] -> undefined
    end.
-spec update(integer(), map(), z:context()) -> ok.
update(Id, Props, Context) ->
    {ok, _} = z_db:update(address_verify_release, Id, Props, Context), ok.

-spec add_file(integer(), file:filename_all(), z:context()) -> ok | {error, term()}.
add_file(Id, File, Context) -> add_files(Id, [File], undefined, Context).

-spec add_files(integer(), [file:filename_all()], term(), z:context()) -> ok | {error, term()}.
add_files(Id, NewFiles, Month, Context) ->
    z_db:transaction(fun(Ctx) ->
        case rows("SELECT status,files,base_month FROM address_verify_release WHERE id=$1 FOR UPDATE", [Id], Ctx) of
            [#{status := <<"draft">>, files := Files, base_month := OldMonth}] ->
                M = case Month of
                    undefined -> OldMonth;
                    <<>> -> OldMonth;
                    _ -> Month
                end,
                z_db:q("UPDATE address_verify_release SET files=$2,base_month=$3 WHERE id=$1",
                    [Id, {term, Files++NewFiles}, M], Ctx), ok;
            _ -> {error, not_draft}
        end
    end, Context).

%% Pin the active dataset against activation/deletion while copying it. All
%% subsequent changes affect only the new release’s private partitions.
-spec clone_active(integer(), binary(), z:context()) -> ok.
clone_active(Id, ExpectedMonth, Context) ->
    ok = z_db:transaction(fun(Ctx) ->
        z_db:q("LOCK TABLE address_verify_release IN SHARE MODE", Ctx),
        case active(Ctx) of
            #{id := Base, data_month := ExpectedMonth, zip_city_only := false} when Base =/= Id ->
                lists:foreach(fun(K) ->
                    bulk(["INSERT INTO ", table(K, Id), " SELECT $1,",
                        case K of
                            range -> "update_key,zip,state,street,low,high,parity,unit_low,unit_high,unit_parity,plus4_low,plus4_high,record_type,city_key,urbanization";
                            locality -> "zip,state,city,alias,city_key,acceptable"
                        end, " FROM ", table(K, Base)], [Id], Ctx)
                end, [range, locality]), ok;
            _ -> {error, base_month_mismatch}
        end
    end, Context).

-spec clear_localities(integer(), z:context()) -> ok.
clear_localities(Id, Context) -> bulk(["TRUNCATE ", table(locality, Id)], Context), ok.

-spec index_keys(integer(), z:context()) -> ok.
index_keys(Id, Context) ->
    T = table(range, Id),
    bulk(["CREATE UNIQUE INDEX IF NOT EXISTS ", T, "_update_key ON ", T, " (update_key)"], Context), ok.

%% Batches contain only one action, in original file order. A D/A replacement
%% must never be reordered into A/D or silently treated as an upsert.
-spec delta(binary(), integer(), [map()], z:context()) -> ok.
delta(<<"A">>, Id, Rows, Context) -> insert(range, Id, Rows, Context);
delta(<<"D">>, Id, Rows, Context) ->
    Keys = [maps:get(update_key, R) || R <- Rows],
    Count = z_db:q(["DELETE FROM ", table(range, Id), " WHERE update_key=ANY($1::text[])"], [Keys], Context),
    case Count =:= length(Keys) of
        true -> ok;
        false -> throw({import, update_missing_key})
    end.

%% Partition identifiers come only from an integer database id, never a filename.
table(Kind, Id) when is_integer(Id), Id > 0 ->
    "address_verify_" ++ atom_to_list(Kind) ++ "_" ++ integer_to_list(Id).

-spec prepare(integer(), z:context()) -> ok.
prepare(Id, Context) ->
    lists:foreach(fun(Kind) ->
        T = table(Kind, Id),
        z_db:q(["DROP TABLE IF EXISTS ", T], Context),
        z_db:q(["CREATE TABLE ", T, " PARTITION OF address_verify_", atom_to_list(Kind),
            " FOR VALUES IN (", integer_to_list(Id), ")"], Context)
    end, [range, locality, street]),
    {ok, _} = z_db:update(address_verify_release, Id, #{status => <<"importing">>, error => undefined, row_count => 0, locality_count => 0}, Context),
    ok.

-spec insert(range | locality, integer(), [map()], z:context()) -> ok.
insert(_, _, [], _) -> ok;
insert(Kind, Id, Rows, Context) ->
    {Columns, Types} = case Kind of
        range -> {"update_key,zip,state,street,low,high,parity,unit_low,unit_high,unit_parity,plus4_low,plus4_high,record_type,city_key,urbanization",
            "update_key text,zip text,state text,street text,low text,high text,parity text,unit_low text,unit_high text,unit_parity text,plus4_low text,plus4_high text,record_type text,city_key text,urbanization text"};
        locality -> {"zip,state,city,alias,city_key,acceptable", "zip text,state text,city text,alias text,city_key text,acceptable boolean"}
    end,
    z_db:q(["INSERT INTO ", table(Kind, Id), " SELECT $1,", Columns, " FROM jsonb_to_recordset($2::text::jsonb) AS x(", Types, ")"],
        [Id, z_json:encode(Rows)], Context),
    Counter = case Kind of
        range -> "row_count";
        locality -> "locality_count"
    end,
    z_db:q(["UPDATE address_verify_release SET ", Counter, "=", Counter, "+$2, updated=now() WHERE id=$1"], [Id, length(Rows)], Context), ok.

%% Only a deliberately selected ZIP/city release may omit street ranges.
-spec finish_localities(integer(), z:context()) -> ok | {error, empty_dataset}.
finish_localities(Id, Context) ->
    L = table(locality, Id),
    case bulk_one(["SELECT count(*) FROM ", L, " WHERE acceptable"], Context) of
        0 -> {error, empty_dataset};
        _ ->
            bulk(["CREATE INDEX ON ", L, " (zip,state)"], Context),
            bulk(["ANALYZE ", L], Context),
            bulk(["UPDATE address_verify_release SET status='ready',",
                " locality_count=(SELECT count(*) FROM ", L, "),",
                " coverage=(SELECT array_agg(DISTINCT state) FROM ", L, "),",
                " updated=now() WHERE id=$1"], [Id], Context),
            ok
    end.

-spec finish(integer(), z:context()) -> ok | {error, atom()}.
finish(Id, Context) ->
    R = table(range, Id), L = table(locality, Id), S = table(street, Id),
    index_keys(Id, Context),
    bulk(["CREATE INDEX ON ", R, " (zip,street)"], Context),
    bulk(["CREATE INDEX ON ", L, " (city_key,zip)"], Context),
    bulk(["CREATE INDEX ON ", L, " (zip)"], Context),
    bulk(["CREATE INDEX ON ", L, " (state,city)"], Context),
    bulk(["CREATE INDEX ON ", L, " USING gin (alias public.gin_trgm_ops)"], Context),
    Missing = bulk_one(["SELECT count(*) FROM ", R, " r WHERE NOT EXISTS (SELECT 1 FROM ", L,
        " l WHERE l.city_key=r.city_key AND l.zip=r.zip)"], Context),
    case {bulk_one(["SELECT count(*) FROM ", R], Context), Missing} of
        {0, _} -> {error, empty_dataset};
        {_, N} when N > 0 -> {error, missing_localities};
        _ ->
            bulk(["INSERT INTO ", S, " SELECT DISTINCT release_id,zip,state,street FROM ", R], Context),
            bulk(["CREATE INDEX ON ", S, " (zip)"], Context),
            bulk(["CREATE INDEX ON ", S, " (state)"], Context),
            bulk(["CREATE INDEX ON ", S, " USING gin (street public.gin_trgm_ops)"], Context),
            lists:foreach(fun(T) -> bulk(["ANALYZE ", T], Context) end, [R, L, S]),
            bulk(["UPDATE address_verify_release SET status='ready', row_count=(SELECT count(*) FROM ", R, "), locality_count=(SELECT count(*) FROM ", L, "), coverage=(SELECT array_agg(DISTINCT state) FROM ", R,
                "),updated=now() WHERE id=$1"], [Id], Context), ok
    end.

-spec activate(integer(), z:context()) -> ok | {error, atom()}.
activate(Id, Context) ->
    z_db:transaction(fun(Ctx) ->
        z_db:q("LOCK TABLE address_verify_release IN EXCLUSIVE MODE", Ctx),
        case z_db:q1("SELECT status FROM address_verify_release WHERE id=$1", [Id], Ctx) of
            <<"ready">> ->
                z_db:q("UPDATE address_verify_release SET is_active=false WHERE is_active", Ctx),
                z_db:q("UPDATE address_verify_release SET is_active=true,activated=clock_timestamp() WHERE id=$1", [Id], Ctx),
                {ok, _} = z_pivot_rsc:insert_task_after_transaction(0, ?MODULE, prune, <<"retention">>, [], Ctx),
                ok;
            _ -> {error, not_ready}
        end
    end, Context).

%% Re-evaluate the rollback choice under the activation lock. A queued task
%% may run after another activation, including a rollback to an older month.
-spec prune(z:context()) -> ok.
prune(Context) ->
    ok = z_db:transaction(fun(Ctx) ->
        z_db:q("LOCK TABLE address_verify_release IN EXCLUSIVE MODE", Ctx),
        Expired = rows("SELECT id, files FROM address_verify_release
            WHERE NOT is_active AND status='ready' AND activated IS NOT NULL
              AND EXISTS (SELECT 1 FROM address_verify_release WHERE is_active AND status='ready')
            ORDER BY activated DESC, id DESC OFFSET 1", [], Ctx),
        lists:foreach(fun(#{id := Id, files := Files}) ->
            drop_release(Id, Ctx),
            case Files of
                [_ | _] ->
                    {ok, _} = z_pivot_rsc:insert_task_after_transaction(0,
                        address_verify_cleanup, archives, integer_to_binary(Id), [Files], Ctx);
                [] -> ok;
                undefined -> ok
            end
        end, Expired)
    end, Context).

-spec delete(integer(), z:context()) -> ok | {error, atom()}.
delete(Id, Context) ->
    z_db:transaction(fun(Ctx) ->
        case rows("SELECT is_active,status FROM address_verify_release WHERE id=$1 FOR UPDATE", [Id], Ctx) of
            [#{is_active := false, status := Status}] when Status =/= <<"importing">>, Status =/= <<"queued">> ->
                drop_release(Id, Ctx);
            _ -> {error, in_use}
        end
    end, Context).

drop_release(Id, Context) ->
    lists:foreach(fun(Kind) ->
        z_db:q(["DROP TABLE IF EXISTS ", table(Kind, Id)], Context)
    end, [range, locality, street]),
    {ok, 1} = z_db:delete(address_verify_release, Id, Context),
    ok.

-spec candidates(map(), z:context()) -> {ok, [map()], map()} | {error, atom()}.
candidates(A, Context) ->
    case lookup_candidates(A, standard, Context) of
        {ok, _, _} = Complete -> Complete;
        {partial, _, _} -> {error, too_many_candidates};
        {error, _} = Error -> Error
    end.

-spec candidates(map(), standard | preview, z:context()) ->
    {ok | partial, [map()], map()} | {error, atom()}.
candidates(A, standard, Context) ->
    candidates(A, Context);
candidates(A, preview, Context) ->
    lookup_candidates(A, preview, Context).

lookup_candidates(A, Mode, Context) ->
    %% One transaction pins the release against activation/retirement throughout
    %% candidate retrieval. Never combine localities and ranges from two releases.
    Result = z_db:transaction(fun(Ctx) ->
        z_db:q("LOCK TABLE address_verify_release IN SHARE MODE", Ctx),
        case active(Ctx) of
            undefined -> {error, unavailable};
            #{zip_city_only := true} when map_get(zip, A) =:= <<>>;
                    map_get(<<"city">>, A) =:= <<>>; map_get(<<"state">>, A) =:= <<>> ->
                {error, incomplete};
            #{id := Id, zip_city_only := true} = Dataset ->
                #{zip := Zip, <<"city">> := City, <<"state">> := State} = A,
                Rows = private_rows(["SELECT zip FROM ", table(locality, Id),
                    " WHERE zip=$1 AND state=$2 AND acceptable AND (city=$3 OR alias=$3) LIMIT 1"],
                    [Zip, State, City], Ctx),
                {ok, Rows, Dataset};
            _ when not is_map_key(street, A) -> {error, incomplete};
            #{id := Id} = Dataset ->
                case lookup(Id, A, Mode, Ctx) of
                    {error, Reason} -> {error, Reason};
                    {Coverage, Rows} -> {Coverage, Rows, Dataset}
                end
        end
    end, Context),
    case Result of
        {rollback, _} -> {error, unavailable};
        _ -> Result
    end.

lookup(Id, A, Mode, Context) ->
    z_db:q("SET LOCAL statement_timeout = '3000ms'", Context),
    z_db:q("SET LOCAL pg_trgm.similarity_threshold = 0.35", Context),
    S = table(street, Id), R = table(range, Id), L = table(locality, Id),
    Zip = maps:get(zip, A), Road = maps:get(street, A),
    State = maps:get(<<"state">>, A), City = maps:get(<<"city">>, A),
    Zips = address_verify_match:zip_candidates(Zip),
    %% ZIP and locality branches each get a bounded search. A wrong but valid ZIP
    %% does not suppress the city/state branch. No nationwide fuzzy street scan.
    Streets = private_rows(["SELECT zip,street FROM (",
        "(SELECT zip,street,public.similarity(street,$2) AS score FROM ", S,
        " WHERE zip=ANY($1::text[]) AND (street=$2 OR street OPERATOR(public.%) $2)",
        " ORDER BY (zip=$3) DESC,score DESC,zip,street LIMIT 40) UNION ",
        "(SELECT s.zip,s.street,public.similarity(s.street,$2) AS score FROM ", S, " s WHERE s.state=$4 AND $5<>''",
        " AND s.zip IN (SELECT zip FROM ", L, " WHERE state=$4 AND acceptable AND (city=$5 OR alias=$5 OR alias OPERATOR(public.%) $5))",
        " AND (s.street=$2 OR s.street OPERATOR(public.%) $2) ORDER BY score DESC,s.zip,s.street LIMIT 40)) c",
        " ORDER BY (zip=$3) DESC,score DESC,zip,street LIMIT 40"],
        [Zips, Road, Zip, State, City], Context),
    case Streets of
        [] -> {ok, []};
        _ when length(Streets) >= 40, Mode =:= standard -> {error, too_many_candidates};
        _ ->
            Rows = private_rows(["SELECT r.zip,r.state,r.street,r.low,r.high,r.parity,",
                " r.unit_low,r.unit_high,r.unit_parity,r.plus4_low,r.plus4_high,r.record_type,",
                " r.urbanization,l.city,ARRAY(SELECT DISTINCT x.alias FROM ", L,
                " x WHERE x.zip=r.zip AND x.acceptable) AS cities FROM ", R, " r JOIN ", L,
                " l ON l.city_key=r.city_key AND l.zip=r.zip JOIN jsonb_to_recordset($1::text::jsonb) AS c(zip text,street text)",
                " ON c.zip=r.zip AND c.street=r.street LIMIT 2001"], [z_json:encode(Streets)], Context),
            case length(Streets) >= 40 orelse length(Rows) > 2000 of
                false -> {ok, Rows};
                true -> {partial, lists:sublist(Rows, 2000)}
            end
    end.

rows(Sql, Args, Context) ->
    {ok, Rows} = z_db:qmap(Sql, Args, [{keys, atom}], Context), Rows.

%% These parameters contain user input. Do not use qmap, which logs all arguments
%% on SQL errors. Column names are from our fixed queries, never user input.
private_rows(Sql, Args, Context) ->
    case z_db:equery(Sql, Args, Context) of
        {ok, Columns, Rows} ->
            Keys = [binary_to_existing_atom(N) || #column{name = N} <- Columns],
            [maps:from_list(lists:zip(Keys, tuple_to_list(R))) || R <- Rows];
        {error, _} -> throw(address_lookup_failed)
    end.

bulk(Sql, Context) -> z_db:q(Sql, [], Context, 21600000).
bulk(Sql, Args, Context) -> z_db:q(Sql, Args, Context, 21600000).
bulk_one(Sql, Context) -> [{V}] = bulk(Sql, Context), V.
