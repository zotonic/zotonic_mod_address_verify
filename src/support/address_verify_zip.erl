%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc Bounded ZIP streaming with integrity and archive path checks.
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

-module(address_verify_zip).
-moduledoc("
Bounded ZIP-to-consumer streaming using OTP zip metadata and zlib. CSV entries
are never extracted to disk. Nested archives alone are spooled to private
temporary files for central-directory access. Full reads verify uncompressed
size, CRC and deflate completion.
").
-export([
    sources/2,
    name/1,
    fold/3
]).
-export_type([source/0]).
-include_lib("stdlib/include/zip.hrl").
-include_lib("kernel/include/file.hrl").

-type source() :: file:filename_all() | #{
    path := file:filename_all(), name := string(), offset := non_neg_integer(),
    compressed := non_neg_integer(), size := non_neg_integer(), crc := non_neg_integer()
}.
-define(CHUNK, 65536).
-define(MAX_FILE, 4*1024*1024*1024).
-define(MAX_EXPANDED, 40*1024*1024*1024).

-spec sources(Path, TempDir) -> [source()] when
    Path :: file:filename_all(), TempDir :: file:filename_all().
sources(Path, TempDir) ->
    case extension(Path) of
        <<".csv">> -> [Path];
        _ ->
            {Sources, _} = archive(unicode:characters_to_list(Path), unicode:characters_to_list(TempDir), 0, ?MAX_EXPANDED),
            Sources
    end.

-spec name(Source) -> file:filename_all() when Source :: source().
name(#{name := Name}) -> Name;
name(Path) -> Path.

archive(_, _, Depth, _) when Depth > 2 -> throw({import, archive_nesting_limit});
archive(Path, Dir, Depth, Budget) ->
    Entries = entries(Path),
    Size = lists:sum([maps:get(size, E) || E <- Entries]),
    require(Size =< Budget, archive_size_limit),
    lists:foldl(fun(E, {Acc, Remaining}) ->
        case extension(name(E)) of
            <<".csv">> -> {[E | Acc], Remaining};
            <<".zip">> ->
                %% Never use an archive member’s name as a filesystem path.
                Nested = filename:join(Dir, integer_to_list(maps:get(offset, E)) ++ ".zip"),
                ok = filelib:ensure_dir(Nested),
                {ok, Out} = file:open(Nested, [write, binary, raw]),
                try fold(E, fun(B, ok) -> ok = file:write(Out, B) end, ok)
                after file:close(Out) end,
                {Children, Left} = archive(Nested, Nested ++ ".contents", Depth+1, Remaining),
                {Children++Acc, Left}
        end
    end, {[], Budget-Size}, Entries).

entries(Path) ->
    {ok, Zip} = zip:zip_open(Path),
    try
        {ok, Directory} = zip:zip_list_dir(Zip),
        Files = [F || #zip_file{} = F <- Directory],
        Names = [N || #zip_file{name = N} <- Files],
        require(length(Files) =< 2000 andalso length(Names) =:= length(lists:usort(Names))
            andalso lists:all(fun safe_entry/1, Files), unsafe_archive),
        [begin
            {ok, CRC} = zip:zip_get_crc32(N, Zip),
            #{path => Path, name => N, offset => Offset, compressed => Compressed, size => Size, crc => CRC}
        end || #zip_file{name = N, offset = Offset, comp_size = Compressed,
                        info = #file_info{type = regular, size = Size}} <- Files,
            lists:member(extension(N), [<<".csv">>, <<".zip">>])]
    after zip:zip_close(Zip) end.

safe_entry(#zip_file{name = N, offset = Offset, comp_size = Compressed, info = #file_info{type = T, size = S}}) ->
    filename:pathtype(N) =:= relative andalso not lists:member("..", filename:split(N))
        andalso not lists:member($\\, N) andalso not lists:member($:, N)
        andalso (T =:= regular orelse T =:= directory)
        andalso Offset >= 0 andalso Compressed >= 0 andalso Compressed =< ?MAX_FILE
        andalso S >= 0 andalso S =< ?MAX_FILE.

%% The consumer runs synchronously. Database backpressure therefore stops both
%% compressed reads and decompression; no producer can queue the rest of a CSV.
-spec fold(Source, Consumer, Acc) -> term() when
    Source :: source(), Consumer :: fun((binary(), term()) -> term()), Acc :: term().
fold(#{path := Path} = Entry, Consumer, Acc) ->
    {ok, F} = file:open(Path, [read, binary, raw]),
    try
        {Method, Start} = local_header(F, Entry),
        State = {Acc, 0, 0},
        Final = case Method of
            0 -> stored(F, Start, maps:get(compressed, Entry), Entry, Consumer, State);
            8 ->
                Z = zlib:open(),
                try
                    ok = zlib:inflateInit(Z, -15),
                    Inflated = deflated(F, Start, maps:get(compressed, Entry), Z, Entry, Consumer, State),
                    ok = zlib:inflateEnd(Z),
                    Inflated
                after zlib:close(Z) end
        end,
        {Result, Size, CRC} = Final,
        require(Size =:= maps:get(size, Entry) andalso CRC =:= maps:get(crc, Entry), archive_checksum_mismatch),
        Result
    after file:close(F) end;
fold(Path, Consumer, Acc) ->
    {ok, F} = file:open(Path, [read, binary, raw, {read_ahead, ?CHUNK}]),
    try plain(F, Consumer, Acc) after file:close(F) end.

local_header(F, #{offset := Offset, compressed := Compressed}) ->
    case file:pread(F, Offset, 30) of
        {ok, <<16#04034b50:32/little, _Version:16/little, Flags:16/little, Method:16/little,
              _Time:16/little, _Date:16/little, _CRC:32/little, _Compressed:32/little,
              _Size:32/little, NameLength:16/little, ExtraLength:16/little>>} ->
            require(Flags band (1 bor 64) =:= 0, encrypted_archive),
            require(Method =:= 0 orelse Method =:= 8, unsupported_zip_compression),
            Start = Offset+30+NameLength+ExtraLength,
            {ok, End} = file:position(F, eof),
            require(Start+Compressed =< End, truncated_archive),
            {Method, Start};
        _ -> throw({import, invalid_zip_header})
    end.

stored(_, _, 0, _, _, State) -> State;
stored(F, Pos, Left, Entry, Consumer, State) ->
    B = read(F, Pos, min(Left, ?CHUNK)),
    stored(F, Pos+byte_size(B), Left-byte_size(B), Entry, Consumer, consume(B, Entry, Consumer, State)).

deflated(_, _, 0, _, _, _, State) -> State;
deflated(F, Pos, Left, Z, Entry, Consumer, State) ->
    B = read(F, Pos, min(Left, ?CHUNK)),
    Next = inflate(Z, B, Entry, Consumer, State),
    deflated(F, Pos+byte_size(B), Left-byte_size(B), Z, Entry, Consumer, Next).

inflate(Z, Input, Entry, Consumer, State) ->
    %% Unlike inflate/2, safeInflate bounds each output even for very high ratios.
    case zlib:safeInflate(Z, Input) of
        {continue, Output} ->
            inflate(Z, [], Entry, Consumer, consume(iolist_to_binary(Output), Entry, Consumer, State));
        {finished, Output} -> consume(iolist_to_binary(Output), Entry, Consumer, State);
        {need_dictionary, _, _} -> throw({import, unsupported_zip_dictionary})
    end.

consume(<<>>, _, _, State) -> State;
consume(B, #{size := Expected}, Consumer, {Acc, Size, CRC}) ->
    Total = Size+byte_size(B),
    require(Total =< Expected andalso Total =< ?MAX_FILE, archive_size_limit),
    {Consumer(B, Acc), Total, erlang:crc32(CRC, B)}.

read(F, Pos, Size) ->
    case file:pread(F, Pos, Size) of
        {ok, B} when byte_size(B) =:= Size -> B;
        _ -> throw({import, truncated_archive})
    end.

plain(F, Consumer, Acc) ->
    case file:read(F, ?CHUNK) of
        {ok, B} -> plain(F, Consumer, Consumer(B, Acc));
        eof -> Acc;
        {error, _} -> throw({import, file_read_failed})
    end.

extension(Path) -> z_string:to_lower(filename:extension(Path)).
require(true, _) -> ok;
require(false, Reason) -> throw({import, Reason}).
