%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc Pure address normalization and conservative fuzzy range matching.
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

-module(address_verify_match).
-moduledoc("
Pure US address normalization and conservative range matching. Scores are
ranking heuristics, not probabilities. Never claims DPV confirmation.
").
-export([
    normalize/1,
    normalize_location/1,
    text/1,
    street/1,
    zip_candidates/1,
    rank/3,
    distance/2,
    in_range/4
]).

-spec text(term()) -> binary().
text(V) when is_binary(V), byte_size(V) =< 1024 ->
    z_string:trim(re:replace(z_string:to_upper(V), <<"\\s+">>, <<" ">>, [global, unicode, {return, binary}]));
text(_) -> <<>>.

-spec normalize(map()) -> {ok, map()} | {error, atom()}.
normalize(Input) ->
    case normalize_location(Input) of
        {ok, A} -> parse(A);
        Error -> Error
    end.

-spec normalize_location(map()) -> {ok, map()} | {error, atom()}.
normalize_location(Input) when is_map(Input) ->
    Keys = [<<"street_1">>, <<"street_2">>, <<"city">>, <<"state">>, <<"postcode">>, <<"country">>],
    A = maps:from_list([{K, text(maps:get(K, Input, <<>>))} || K <- Keys]),
    case maps:get(<<"country">>, A) of
        <<"US">> -> {ok, parse_zip(A#{<<"country">> => <<"us">>})};
        _ -> {error, unsupported_country}
    end;
normalize_location(_) -> {error, badarg}.

parse_zip(A) ->
    Zip = re:replace(maps:get(<<"postcode">>, A), <<"[ -]">>, <<>>, [global, {return, binary}]),
    {Zip5, Plus4} = case re:run(Zip, <<"^([0-9]{5})([0-9]{4})?$">>, [{capture, [1, 2], binary}]) of
        {match, [Z, P]} -> {Z, P};
        nomatch -> {Zip, <<>>}
    end,
    A#{zip => Zip5, plus4 => Plus4}.

parse(A) ->
    Line = maps:get(<<"street_1">>, A),
    {Main, InlineUnit} = case re:run(Line, <<"^(.*?)\\s+((?:APT|APARTMENT|UNIT|STE|SUITE|#)\\s*.+)$">>, [{capture, [1, 2], binary}]) of
        {match, [M, U]} -> {M, U};
        nomatch -> {Line, <<>>}
    end,
    Unit0 = maps:get(<<"street_2">>, A),
    Unit = case Unit0 of
        <<>> -> InlineUnit;
        _ -> Unit0
    end,
    Conflict = InlineUnit =/= <<>> andalso Unit0 =/= <<>> andalso unit(InlineUnit) =/= unit(Unit0),
    case parse_primary(Main) of
        {Number, Road} when Road =/= <<>>, Number =/= <<>> ->
            {ok, A#{number => Number, street => street(Road), unit => unit(Unit),
                unit_text => Unit, unit_conflict => Conflict}};
        _ -> {error, incomplete}
    end.

parse_primary(Line) ->
    case re:run(Line, <<"^(?:P\\.?O\\.?|POST OFFICE)\\s+BOX\\s+(\\S+)$">>, [{capture, [1], binary}]) of
        {match, [N]} -> {N, <<"PO BOX">>};
        nomatch ->
            case re:run(Line, <<"^(\\d[0-9A-Z/-]*)\\s+(.+)$">>, [{capture, [1, 2], binary}]) of
                {match, [N, S]} -> {N, S};
                nomatch -> {<<>>, <<>>}
            end
    end.

unit(V) ->
    re:replace(text(V), <<"^(?:APT|APARTMENT|UNIT|STE|SUITE|BLDG|FL|RM|#)\\s*">>, <<>>, [{return, binary}]).

%% Normalize full tokens, never substrings (e.g. NORTHAMPTON must stay intact).
-spec street(binary()) -> binary().
street(S) ->
    Words = binary:split(re:replace(text(S), <<"[.,]">>, <<>>, [global, {return, binary}]), <<" ">>, [global, trim_all]),
    iolist_to_binary(lists:join(<<" ">>, [abbr(W) || W <- Words])).

abbr(<<"STREET">>) -> <<"ST">>;
abbr(<<"ROAD">>) -> <<"RD">>;
abbr(<<"AVENUE">>) -> <<"AVE">>;
abbr(<<"BOULEVARD">>) -> <<"BLVD">>;
abbr(<<"DRIVE">>) -> <<"DR">>;
abbr(<<"LANE">>) -> <<"LN">>;
abbr(<<"COURT">>) -> <<"CT">>;
abbr(<<"CIRCLE">>) -> <<"CIR">>;
abbr(<<"PLACE">>) -> <<"PL">>;
abbr(<<"PARKWAY">>) -> <<"PKWY">>;
abbr(<<"HIGHWAY">>) -> <<"HWY">>;
abbr(<<"TERRACE">>) -> <<"TER">>;
abbr(<<"NORTH">>) -> <<"N">>;
abbr(<<"SOUTH">>) -> <<"S">>;
abbr(<<"EAST">>) -> <<"E">>;
abbr(<<"WEST">>) -> <<"W">>;
abbr(<<"NORTHEAST">>) -> <<"NE">>;
abbr(<<"NORTHWEST">>) -> <<"NW">>;
abbr(<<"SOUTHEAST">>) -> <<"SE">>;
abbr(<<"SOUTHWEST">>) -> <<"SW">>;
abbr(W) -> W.

-spec zip_candidates(binary()) -> [binary()].
zip_candidates(Zip) when byte_size(Zip) =:= 5 ->
    L = binary_to_list(Zip),
    case lists:all(fun(C) -> C >= $0 andalso C =< $9 end, L) of
        true -> lists:usort([Zip | [list_to_binary(replace(L, I, D)) || I <- lists:seq(1, 5), D <- lists:seq($0, $9)]
            ++ [list_to_binary(swap(L, I)) || I <- lists:seq(1, 4)]]);
        false -> []
    end;
zip_candidates(_) -> [].

replace(L, I, D) -> lists:sublist(L, I-1) ++ [D | lists:nthtail(I, L)].
swap(L, I) -> lists:sublist(L, I-1) ++ [lists:nth(I+1, L), lists:nth(I, L) | lists:nthtail(I+1, L)].

-spec distance(binary(), binary()) -> non_neg_integer().
distance(A, B) ->
    %% Bounded by validated field lengths and candidate limits at the API boundary.
    As = unicode:characters_to_list(A),
    Bs = unicode:characters_to_list(B),
    {_, Row} = lists:foldl(fun(C, {I, Prev}) ->
        {_, _, Rev} = lists:foldl(fun({D, Above}, {Left, Diag, Acc}) ->
            V = min(min(Left+1, Above+1), Diag + case C =:= D of
                true -> 0;
                false -> 1
            end),
            {V, Above, [V | Acc]}
        end, {I, hd(Prev), [I]}, lists:zip(Bs, tl(Prev))),
        {I+1, lists:reverse(Rev)}
    end, {1, lists:seq(0, length(Bs))}, As),
    case transposed(As, Bs) of
        true -> 1;
        false -> lists:last(Row)
    end.

transposed([A, B | Rest], [B, A | Rest]) when A =/= B -> true;
transposed([H | A], [H | B]) -> transposed(A, B);
transposed(_, _) -> false.

%% Only compare numeric ranges numerically. For alphanumeric/hyphenated numbers,
%% exact endpoints are safe; guessing an ordering would produce false positives.
-spec in_range(binary(), binary(), binary(), binary()) -> boolean().
in_range(N, L, H, Parity) ->
    case {integer(N), integer(L), integer(H)} of
        {{ok, V}, {ok, Low}, {ok, High}} ->
            V >= Low andalso V =< High andalso
                (Parity =:= <<"B">> orelse Parity =:= <<>> orelse
                 (Parity =:= <<"E">> andalso V rem 2 =:= 0) orelse
                 (Parity =:= <<"O">> andalso V rem 2 =:= 1));
        _ -> N =:= L andalso N =:= H andalso N =/= <<>>
    end.

integer(B) ->
    case re:run(B, <<"^[0-9]+$">>, [{capture, none}]) of
        match -> {ok, binary_to_integer(B)};
        nomatch -> error
    end.

-spec rank(map(), [map()], map()) -> map().
rank(_A, Rows, #{zip_city_only := true} = Dataset) ->
    Status = case Rows of
        [] -> not_found;
        [_] -> zip_city_match
    end,
    #{provider => <<"zip_codes_com">>, match_level => <<"zip_city">>,
        dataset => Dataset, status => Status, can_apply => false};
rank(A, Rows, Dataset) ->
    Candidates0 = [candidate(A, R) || R <- Rows, compatible(A, R)],
    Candidates1 = [C || C <- Candidates0, maps:get(score, C) >= 65],
    %% Multiple reference rows can describe the same suggestion; do not make
    %% duplicate ranges look like competing addresses.
    ByAddress = lists:foldl(fun(C, Acc) ->
        Key = maps:get(address, C),
        case maps:get(Key, Acc, undefined) of
            undefined -> Acc#{Key => C};
            Old -> Acc#{Key =>
                case maps:get(score, C) > maps:get(score, Old) of
                    true -> C;
                    false -> Old
                end}
        end
    end, #{}, Candidates1),
    Cs = lists:sort(fun(X, Y) -> maps:get(score, X) > maps:get(score, Y) end, maps:values(ByAddress)),
    Base = #{provider => <<"zip_codes_com">>, match_level => <<"address_range">>,
        dataset => Dataset, candidates => lists:sublist(Cs, 5)},
    case Cs of
        [] -> Base#{status => not_found, can_apply => false};
        [Best | Rest] ->
            Margin = case Rest of
                [] -> 100;
                [Next | _] -> maps:get(score, Best)-maps:get(score, Next)
            end,
            Strong = maps:get(score, Best) >= 85 andalso Margin >= 8,
            Warnings = maps:get(warnings, Best),
            Status = case {Strong, Warnings, maps:get(changes, Best)} of
                {false, _, _} -> ambiguous;
                {true, [_ | _], _} -> incomplete;
                {true, [], []} -> matched;
                {true, [], _} -> suggested
            end,
            Base#{status => Status, suggested => maps:get(address, Best),
                changes => maps:get(changes, Best), warnings => Warnings,
                score => maps:get(score, Best), can_apply => Strong andalso Warnings =:= []}
    end.

compatible(A, R) ->
    in_range(maps:get(number, A), maps:get(low, R), maps:get(high, R), maps:get(parity, R))
        andalso maps:get(record_type, R) =/= <<"G">>
        andalso binary:match(maps:get(plus4_low, R), <<"ND">>) =:= nomatch
        andalso directions(maps:get(street, A)) =:= directions(maps:get(street, R)).

directions(S) -> [W || W <- binary:split(S, <<" ">>, [global]), lists:member(W, [<<"N">>, <<"S">>, <<"E">>, <<"W">>, <<"NE">>, <<"NW">>, <<"SE">>, <<"SW">>])].

candidate(A, R) ->
    Street = maps:get(street, R),
    D = distance(maps:get(street, A), Street),
    StreetScore = max(0, 60 - 8*D),
    ZipScore = case maps:get(zip, A) of
        Z when Z =:= map_get(zip, R) -> 20;
        <<>> -> 10;
        Z ->
            case lists:member(map_get(zip, R), zip_candidates(Z)) of
                true -> 10;
                false -> 0
            end
    end,
    CityScore = case maps:get(<<"city">>, A) of
        <<>> -> 5;
        City -> case lists:any(fun(C) -> distance(City, C) =< 1 end, maps:get(cities, R, [])) of true -> 10; false -> 0 end
    end,
    StateScore = case maps:get(<<"state">>, A) of
        S when S =:= map_get(state, R) -> 10;
        <<>> -> 5;
        _ -> 0
    end,
    Unit = maps:get(unit, A),
    Low = maps:get(unit_low, R),
    UnitOK = in_range(Unit, Low, maps:get(unit_high, R), maps:get(unit_parity, R)),
    UnitWarnings = case {Unit, Low, UnitOK} of
        {<<>>, <<>>, _} -> [];
        {<<>>, _, _} -> [missing_unit];
        {_, _, true} -> [];
        {_, _, false} -> [unit_not_verified]
    end,
    Warnings = UnitWarnings ++ case maps:get(unit_conflict, A) of
        true -> [conflicting_units];
        false -> []
    end
        ++ case maps:get(urbanization, R, <<>>) of
            <<>> -> [];
            _ -> [urbanization_requires_review]
        end,
    Line = case Street of <<"PO BOX">> -> <<"PO BOX ", (map_get(number, A))/binary>>;
        _ -> <<(map_get(number, A))/binary, " ", Street/binary>> end,
    %% Append +4 only when one exact code is supplied by the reference row.
    Postcode = case {maps:get(plus4_low, R), maps:get(plus4_high, R)} of
        {P, P} when byte_size(P) =:= 4 -> <<(map_get(zip, R))/binary, "-", P/binary>>;
        _ -> maps:get(zip, R)
    end,
    Suggested = #{<<"street_1">> => Line, <<"street_2">> => maps:get(unit_text, A),
        <<"city">> => maps:get(city, R), <<"state">> => maps:get(state, R),
        <<"postcode">> => Postcode, <<"country">> => <<"us">>},
    Changes = [#{field => K, from => maps:get(K, A), to => V} || {K, V} <- maps:to_list(Suggested), maps:get(K, A) =/= V],
    #{address => Suggested, score => StreetScore+ZipScore+CityScore+StateScore,
        warnings => Warnings, changes => Changes}.
