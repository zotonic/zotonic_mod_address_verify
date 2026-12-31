%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc Streaming imports of full datasets and ordered monthly updates.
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

-module(address_verify_import).
-moduledoc("
Background full-release and ordered monthly update import. Archives are private,
bounded and never executed. A failed/interrupted job can be retried from its
retained uploads; the active release is untouched.
").
-export([
    run/2,
    run/3,
    fold_csv/3,
    row/2,
    digest/1,
    valid_month/1,
    plan/2,
    previous_month/1
]).
-include_lib("zotonic_core/include/zotonic.hrl").

-spec run(integer(), z:context()) -> ok.
run(Id, Context) ->
    run(Id, ranges, Context).

-spec run(integer(), ranges | zip_city, z:context()) -> ok.
run(Id, Kind, Context) ->
    %% The persistent task is unique per release. This also serializes downloads
    %% and manual imports on every node serving the same site.
    Lock = {{?MODULE, z_context:site(Context)}, self()},
    global:trans(Lock, fun() ->
        address_verify_job:run(fun() -> run_locked(Id, Kind, Context) end, Context)
    end),
    ok.

run_locked(Id, Kind, Context) ->
    case m_address_verify_store:get(Id, Context) of
        #{is_active := false, status := Status, files := Files, base_month := BaseMonth}
            when Status =:= <<"queued">>; Status =:= <<"importing">> ->
            Dir = filename:join(m_address_verify:directory(Context), integer_to_list(Id) ++ "-extract"),
            try
                address_verify_progress:phase(preparing, 0, 0, Context),
                ok = m_address_verify_store:prepare(Id, Context),
                _ = file:del_dir_r(Dir),
                ok = filelib:ensure_dir(filename:join(Dir, ".keep")),
                import_sources(Kind, Id, csv_sources(Files, Dir), BaseMonth, Context)
            catch
                Class:Reason ->
                    %% Do not log row contents, URLs or credentials.
                    Code = failure(Class, Reason),
                    m_address_verify_store:update(Id, #{status => <<"failed">>, error => Code}, Context),
                    ?LOG_WARNING(#{
                        in => zotonic_mod_address_verify,
                        text => <<"Address dataset import failed">>,
                        release_id => Id,
                        result => error,
                        reason => Code
                    })
            after
                address_verify_progress:clear(Context),
                _ = file:del_dir_r(Dir)
            end;
        _ ->
            ok
    end.

csv_sources(Files, Dir) ->
    NumberedFiles = lists:zip(Files, lists:seq(1, length(Files))),
    lists:append([
        address_verify_zip:sources(File, filename:join(Dir, integer_to_list(N)))
        || {File, N} <- NumberedFiles
    ]).

import_sources(zip_city, Id, Csvs, Month, Context) ->
    true = Csvs =/= [],
    Total = length(Csvs),
    import_files(Csvs, 0, Total, fun(File) -> import_csv(File, Id, zip_city, Context) end, Context),
    address_verify_progress:phase(finalizing, Total, Total, Context),
    ok = m_address_verify_store:update(Id, #{data_month => Month}, Context),
    ok = m_address_verify_store:finish_localities(Id, Context);
import_sources(ranges, Id, Csvs, BaseMonth, Context) ->
    true = Csvs =/= [],
    {Localities, Ranges} = lists:partition(fun is_locality/1, Csvs),
    {Full, Updates, FinalMonth} = plan(Ranges, BaseMonth),
    Total = length(Csvs),
    Import = fun(File) -> import_csv(File, Id, Context) end,
    case {Full, Updates} of
        {[], [{Month, _} | _]} ->
            address_verify_progress:phase(cloning, 0, Total, Context),
            m_address_verify_store:clone_active(Id, previous_month(Month), Context);
        _ ->
            import_files(Full, 0, Total, Import, Context)
    end,
    case Localities of
        [] -> ok;
        _ ->
            ok = m_address_verify_store:clear_localities(Id, Context),
            import_files(Localities, length(Full), Total, Import, Context)
    end,
    Done = Total - length(Updates),
    address_verify_progress:phase(indexing, Done, Total, Context),
    ok = m_address_verify_store:index_keys(Id, Context),
    import_files([File || {_, File} <- Updates], Done, Total,
        fun(File) -> import_update(File, Id, Context) end, Context),
    address_verify_progress:phase(finalizing, Total, Total, Context),
    ok = m_address_verify_store:update(Id, #{data_month => FinalMonth}, Context),
    ok = m_address_verify_store:finish(Id, Context),
    ok.

%% Count CSV members in the actual import order, including nested archives.
import_files(Files, Offset, Total, Import, Context) ->
    lists:foreach(fun({Done, File}) ->
        address_verify_progress:file(import, address_verify_zip:name(File), Done, Total, Context),
        Import(File)
    end, lists:enumerate(Offset, Files)).

failure(_, {badmatch, {error, missing_localities}}) -> <<"Missing ZIP/city records: upload the matching companion database and start a new release.">>;
failure(_, {badmatch, {error, empty_dataset}}) -> <<"The archive contains no usable records.">>;
failure(_, {badmatch, {error, base_month_mismatch}}) -> <<"Updates need an active dataset from the preceding month. Import a dated full release first.">>;
failure(_, {import, full_locality_database_required}) -> <<"Upload the matching full ZIP/city database; locality transaction files are not supported.">>;
failure(_, {import, base_month_required}) -> <<"Enter the full dataset base month (YYYY-MM) before combining it with updates.">>;
failure(_, {import, update_month_gap_or_duplicate}) -> <<"Update months must be consecutive, with one Standard update file per month, starting after the base month.">>;
failure(_, {import, update_missing_key}) -> <<"An update deletes a missing record. Check that the base dataset and update sequence match.">>;
failure(_, {import, unrecognized_update_filename}) -> <<"Keep supplier update names: YYYY-MM-ZIP4-Update-Standard.csv (or ZIP containing that CSV).">>;
failure(_, {import, Reason}) -> atom_to_binary(Reason);
failure(_, _) -> <<"Import failed. Check the archive layout, duplicate update keys, database permissions and available disk space.">>.

%% Only the supplier’s dated transaction filenames are classified as updates.
%% A malformed/renamed update must not accidentally become a full release.
-spec valid_month(term()) -> boolean().
valid_month(undefined) -> true;
valid_month(<<>>) -> true;
valid_month(M) when is_binary(M) ->
    re:run(M, <<"^[0-9]{4}-(0[1-9]|1[0-2])$">>, [{capture, none}]) =:= match;
valid_month(_) -> false.

-spec previous_month(binary()) -> binary().
previous_month(<<Y:4/binary, "-", M:2/binary>>) ->
    {Year, Month} = case binary_to_integer(M) of
        1 -> {binary_to_integer(Y)-1, 12};
        N -> {binary_to_integer(Y), N-1}
    end,
    iolist_to_binary(io_lib:format("~4..0B-~2..0B", [Year, Month])).

-spec plan([address_verify_zip:source()], term()) -> {[address_verify_zip:source()], [{binary(), address_verify_zip:source()}], term()}.
plan(Files, BaseMonth0) ->
    BaseMonth = case BaseMonth0 of
        <<>> -> undefined;
        _ -> BaseMonth0
    end,
    true = valid_month(BaseMonth),
    Tagged = [{update_month(F), F} || F <- Files],
    Full = lists:sort([F || {full, F} <- Tagged]),
    Updates = lists:sort([{M, F} || {M, F} <- Tagged, M =/= full]),
    case Updates of
        [] -> {Full, [], BaseMonth};
        [{First, _} | _] ->
            Start = case Full of
                [] -> previous_month(First);
                _ when BaseMonth =/= undefined -> BaseMonth;
                _ -> throw({import, base_month_required})
            end,
            Final = lists:foldl(fun({Month, _}, Prev) ->
                case previous_month(Month) =:= Prev of
                    true -> Month;
                    false -> throw({import, update_month_gap_or_duplicate})
                end
            end, Start, Updates),
            {Full, Updates, Final}
    end.

update_month(File) ->
    Name = unicode:characters_to_binary(filename:basename(address_verify_zip:name(File))),
    case re:run(Name, <<"^([0-9]{4}-(?:0[1-9]|1[0-2]))-ZIP4-Update-Standard\\.csv$">>,
            [caseless, {capture, [1], binary}]) of
        {match, [Month]} -> Month;
        nomatch ->
            case re:run(Name, <<"update">>, [caseless, {capture, none}]) of
                match -> throw({import, unrecognized_update_filename});
                nomatch -> full
            end
    end.

is_locality(File) ->
    try fold_csv(File, fun(H, _) -> throw({csv_header, [header(K) || K <- H]}) end, undefined) of
        undefined -> throw({import, empty_csv})
    catch throw:{csv_header, H} ->
        IsLocality = not lists:member(<<"StName">>, H) andalso lists:member(<<"CityStateKey">>, H),
        IsLocality andalso reject_locality_update(File),
        IsLocality
    end.

reject_locality_update(File) ->
    Name = filename:basename(address_verify_zip:name(File)),
    case re:run(unicode:characters_to_binary(Name), "update", [caseless, {capture, none}]) of
        match -> throw({import, full_locality_database_required});
        nomatch -> ok
    end.

import_update(File, Id, Context) ->
    {_, Action, Rows, _} = fold_csv(File, fun
        (Header, {undefined, _, _, _}) ->
            H = [header(K) || K <- Header],
            true = lists:member(<<"Action">>, H) andalso lists:member(<<"UpdateKey">>, H),
            {H, undefined, [], 0};
        (Values, {H, Old, Acc, N}) ->
            case length(Values) =:= length(H) of
                true -> ok;
                false -> throw({import, invalid_column_count})
            end,
            M = maps:from_list(lists:zip(H, Values)),
            A = value(<<"Action">>, M),
            R = case A of
                <<"D">> -> #{update_key => required(<<"UpdateKey">>, M)};
                <<"A">> -> row(range, M);
                _ -> throw({import, invalid_update_action})
            end,
            case A =/= Old orelse N >= 1000 of
                true -> flush_update(Old, Id, Acc, Context), {H, A, [R], 1};
                false -> {H, A, [R | Acc], N+1}
            end
    end, {undefined, undefined, [], 0}),
    flush_update(Action, Id, Rows, Context).

flush_update(_, _, [], _) -> ok;
flush_update(Action, Id, Rows, Context) -> m_address_verify_store:delta(Action, Id, lists:reverse(Rows), Context).

import_csv(File, Id, Context) ->
    import_csv(File, Id, ranges, Context).

import_csv(File, Id, Mode, Context) ->
    {Kind, _, Batch, _} = fold_csv(File, fun
        (Header, {undefined, _, _, _}) ->
            H = [header(K) || K <- Header],
            Kind = case {Mode, lists:member(<<"StName">>, H), lists:member(<<"CityStateKey">>, H)} of
                {zip_city, false, _} ->
                    reject_locality_update(File),
                    locality;
                {ranges, true, _} -> range;
                {ranges, false, true} -> locality;
                _ -> throw({import, unknown_csv_header})
            end,
            {Kind, H, [], 0};
        (Values, {K, H, Rows, N}) ->
            case length(Values) =:= length(H) of
                true -> ok;
                false -> throw({import, invalid_column_count})
            end,
            Fields = maps:from_list(lists:zip(H, Values)),
            R = case Mode of
                zip_city -> locality(Fields, value(<<"CityStateKey">>, Fields));
                ranges -> row(K, Fields)
            end,
            case N of
                999 -> ok = m_address_verify_store:insert(K, Id, [R | Rows], Context), {K, H, [], 0};
                _ -> {K, H, [R | Rows], N+1}
            end
    end, {undefined, [], [], 0}),
    case Kind of
        undefined -> throw({import, empty_csv});
        _ -> m_address_verify_store:insert(Kind, Id, Batch, Context)
    end.

header(<<239, 187, 191, Rest/binary>>) -> header(Rest);
header(<<"AddressSecondaryLowNumber">>) -> <<"AddressSecLowNumber">>;
header(<<"AddressSecondaryHighNumber">>) -> <<"AddressSecHighNumber">>;
header(<<"AddressSecondaryOddEven">>) -> <<"AddressSecOddEven">>;
header(H) -> z_string:trim(H).

-spec row(range | locality, map()) -> map().
row(locality, M) ->
    locality(M, required(<<"CityStateKey">>, M));
row(range, M) ->
    Zip = required(<<"ZipCode">>, M), validate_zip(Zip),
    case value(<<"Action">>, M) of
        <<"A">> -> ok;
        _ -> throw({import, full_release_required})
    end,
    Road = iolist_to_binary(lists:join(<<" ">>, [V || K <- [<<"StPreDirAbbr">>, <<"StName">>, <<"StSuffixAbbr">>, <<"StPostDirAbbr">>],
        V <- [value(K, M)], V =/= <<>>])),
    #{zip => Zip, update_key => required(<<"UpdateKey">>, M), state => required(<<"State">>, M),
        street => address_verify_match:street(Road), low => value(<<"AddressPrimaryLowNumber">>, M),
        high => value(<<"AddressPrimaryHighNumber">>, M), parity => value(<<"AddressPrimaryEvenOdd">>, M),
        unit_low => value(<<"AddressSecLowNumber">>, M), unit_high => value(<<"AddressSecHighNumber">>, M),
        unit_parity => value(<<"AddressSecOddEven">>, M), plus4_low => value(<<"Plus4Low">>, M), plus4_high => value(<<"Plus4High">>, M),
        record_type => required(<<"RecordType">>, M), city_key => required(<<"PreferredLastLineKey">>, M),
        urbanization => value(<<"UrbanizationKey">>, M)}.

%% Standalone ZIP/city files do not need a join key for street ranges.
locality(M, CityKey) ->
    case value(<<"Action">>, M) of
        <<>> -> ok;
        <<"A">> -> ok;
        _ -> throw({import, full_locality_database_required})
    end,
    Zip = required(<<"ZipCode">>, M), State = required(<<"State">>, M),
    validate_zip(Zip),
    City = required(<<"City">>, M),
    Alias = case value(<<"CityAliasName">>, M) of
        <<>> -> City;
        V -> V
    end,
    #{zip => Zip, state => State, city => City, alias => Alias,
      city_key => CityKey, acceptable => value(<<"MailingName">>, M) =/= <<"N">>}.

value(K, M) -> address_verify_match:text(maps:get(K, M, <<>>)).
required(K, M) ->
    case value(K, M) of
        <<>> -> throw({import, missing_required_field});
        V -> V
    end.
validate_zip(Z) ->
    case re:run(Z, <<"^[0-9]{5}$">>, [{capture, none}]) of
        match -> ok;
        _ -> throw({import, invalid_zip})
    end.

%% Bounded logical records, including quoted commas/newlines. z_csv_parser handles
%% the individual record; it is never asked to load the entire national file.
-spec fold_csv(address_verify_zip:source(), fun(([binary()], term()) -> term()), term()) -> term().
fold_csv(Source, Fun, Acc) ->
    {A, Tail, Record, Quoted} = address_verify_zip:fold(Source,
        fun(B, State) -> csv_chunk(B, Fun, State) end, {Acc, <<>>, <<>>, false}),
    End = <<Record/binary, Tail/binary>>,
    case Quoted xor (length(binary:matches(Tail, <<"\"">>)) rem 2 =:= 1) of
        true -> throw({import, unterminated_csv_quote});
        false -> emit(End, Fun, A)
    end.

csv_chunk(B, Fun, {Acc, Tail, Record, Quoted}) ->
    Parts = binary:split(<<Tail/binary, B/binary>>, <<"\n">>, [global]),
    Last = lists:last(Parts),
    {A, R, Q} = lists:foldl(fun(Line, {A0, R0, Q0}) ->
        R1 = <<R0/binary, Line/binary, "\n">>, bounded(R1),
        Q1 = Q0 xor (length(binary:matches(Line, <<"\"">>)) rem 2 =:= 1),
        case Q1 of
            true -> {A0, R1, true};
            false -> {emit(R1, Fun, A0), <<>>, false}
        end
    end, {Acc, Record, Quoted}, lists:sublist(Parts, length(Parts)-1)),
    bounded(<<R/binary, Last/binary>>),
    {A, Last, R, Q}.

bounded(B) when byte_size(B) =< 65536 -> ok;
bounded(_) -> throw({import, csv_record_too_large}).
emit(<<>>, _, A) -> A;
emit(B, Fun, A) ->
    case unicode:characters_to_binary(B) of
        B ->
            case z_csv_parser:scan_data(B) of
                [] -> A;
                [[<<>>]] -> A;
                [Row] -> Fun(Row, A);
                _ -> throw({import, invalid_csv})
            end;
        _ -> throw({import, invalid_utf8})
    end.

-spec digest(file:filename_all()) -> binary().
digest(Path) ->
    {ok, F} = file:open(Path, [read, binary, raw]),
    try binary:encode_hex(hash_file(F, crypto:hash_init(sha256))) after file:close(F) end.
hash_file(F, H) ->
    case file:read(F, 65536) of
        {ok, B} -> hash_file(F, crypto:hash_update(H, B));
        eof -> crypto:hash_final(H)
    end.
