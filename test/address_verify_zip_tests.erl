%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc ZIP streaming tests and explicit failed-import isolation fixtures.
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

-module(address_verify_zip_tests).
-moduledoc("
ZIP streaming tests and explicit failed-import isolation fixtures.
").
-export([integration/1]).
-include_lib("eunit/include/eunit.hrl").
-include_lib("zotonic_core/include/zotonic.hrl").

streaming_test_() ->
    [{"stored CSV",{timeout,30,fun() -> streaming(0,0) end}},
     {"deflated CSV",{timeout,30,fun() -> streaming(8,0) end}},
     {"deflate with data descriptor",{timeout,30,fun() -> streaming(8,8) end}}].

streaming(Method,Flags) ->
    %% A highly compressible 8 MiB CSV. No callback may receive the whole entry.
    Count = 2*1024*1024,
    Data = binary:copy(<<"a,b\n">>,Count),
    with_zip(archive("state.csv",Data,Method,Flags,erlang:crc32(Data)),fun(Path,Dir) ->
        [Source] = address_verify_zip:sources(Path,Dir),
        {Size,Calls,Max} = address_verify_zip:fold(Source,fun(B,{S,N,M}) ->
            {S+byte_size(B),N+1,max(M,byte_size(B))}
        end,{0,0,0}),
        ?assertEqual(byte_size(Data),Size),
        ?assert(Calls > 100),
        ?assert(Max =< 65536),
        ?assertEqual(Count,address_verify_import:fold_csv(Source,fun(_,N) -> N+1 end,0)),
        ?assertNot(filelib:is_dir(Dir))
    end).

csv_boundaries_test() ->
    Field = binary:copy(<<195,169>>,20000),
    Row = <<"\"",Field/binary,"\nsecond \"\"line\"\"\",end\r\n">>,
    Data = <<"first,last\r\n",Row/binary,Row/binary,Row/binary>>,
    with_zip(archive("state.csv",Data,8,0,erlang:crc32(Data)),fun(Path,Dir) ->
        [Source] = address_verify_zip:sources(Path,Dir),
        Rows = address_verify_import:fold_csv(Source,fun(R,A) -> [R|A] end,[]),
        ?assertEqual(4,length(Rows)),
        ?assertEqual([<<Field/binary,"\nsecond \"line\"">>,<<"end">>],hd(Rows))
    end).

unicode_names_test() ->
    Name = "référence-日本.CSV",
    Data = <<"city,state\nSAN JUAN,PR\n">>,
    {ok, {_, Inner}} = zip:create("inner.zip", [{Name, Data}], [memory]),
    {ok, {_, Outer}} = zip:create("outer.zip", [{"états-日本.ZIP", Inner}], [memory]),
    with_zip(Outer, fun(Path, Dir) ->
        UnicodePath = unicode:characters_to_binary(Path ++ "-référence-日本.ZIP"),
        ok = file:rename(Path, UnicodePath),
        try
            [Source] = address_verify_zip:sources(UnicodePath, Dir),
            ?assertEqual(Name, address_verify_zip:name(Source)),
            ?assertEqual({[Source], [], undefined}, address_verify_import:plan([Source], undefined)),
            ?assertEqual(byte_size(Data), fold(Source)),
            CsvPath = filename:join(Dir, unicode:characters_to_binary(Name)),
            ok = file:write_file(CsvPath, Data),
            ?assertEqual([CsvPath], address_verify_zip:sources(CsvPath, Dir)),
            ?assertEqual(2, address_verify_import:fold_csv(CsvPath, fun(_, N) -> N+1 end, 0))
        after file:delete(UnicodePath) end
    end).

integrity_test() ->
    Data = <<"a,b\n1,2\n">>,
    with_zip(archive("state.csv",Data,0,0,erlang:crc32(Data) bxor 1),fun(Path,Dir) ->
        [Source] = address_verify_zip:sources(Path,Dir),
        ?assertThrow({import,archive_checksum_mismatch},fold(Source))
    end),
    with_zip(archive("state.csv",Data,8,0,erlang:crc32(Data)),fun(Path,Dir) ->
        [Source] = address_verify_zip:sources(Path,Dir),
        ?assertThrow({import,archive_size_limit},fold(Source#{size => 1})),
        ?assertThrow({import,archive_checksum_mismatch},fold(Source#{size => byte_size(Data)+1})),
        %% Removing the deflate end marker must fail even if decoded bytes match.
        ?assertError(data_error,fold(Source#{compressed => maps:get(compressed,Source)-1})),
        {ok,F} = file:open(Path,[read,write,binary,raw]),
        ok = file:pwrite(F,6,<<1:16/little>>), file:close(F),
        ?assertThrow({import,encrypted_archive},fold(Source))
    end).

nested_archive_test() ->
    Data = <<"a,b\n1,2\n">>,
    Inner = archive("state.csv",Data,8,0,erlang:crc32(Data)),
    Outer = archive("states/CT.zip",Inner,0,0,erlang:crc32(Inner)),
    with_zip(Outer,fun(Path,Dir) ->
        [Source] = address_verify_zip:sources(Path,Dir),
        ?assertEqual("state.csv",address_verify_zip:name(Source)),
        ?assertEqual(byte_size(Data),fold(Source)),
        ?assertEqual([],filelib:wildcard(filename:join(Dir,"**/*.csv"))),
        ?assertMatch([_],filelib:wildcard(filename:join(Dir,"*.zip")))
    end).

%% A bad CRC is discovered after rows have reached staging. It must still
%% prevent activation and leave the previously active release untouched.
integration(C) ->
    ok = address_verify_test_support:ensure_site(C),
    Before = m_address_verify_store:active(C),
    Rows = [io_lib:format("06468,CT,A,K~B,S,TESTCITY,MAIN,0000\n",[N]) || N <- lists:seq(1,1001)],
    Data = iolist_to_binary(["ZipCode,State,Action,UpdateKey,RecordType,PreferredLastLineKey,StName,Plus4Low\n",Rows]),
    with_zip(archive("state.csv",Data,8,0,erlang:crc32(Data) bxor 1),fun(Path,_) ->
        {ok,Id} = m_address_verify:upload(0,<<"Streaming CRC failure fixture">>,
            #upload{filename = <<"state.zip">>,tmpfile=Path},C),
        try
            ok = m_address_verify_store:update(Id,#{status => <<"queued">>},C),
            ok = address_verify_import:run(Id,C),
            ?assertMatch(#{status := <<"failed">>,row_count := 1000,error := <<"archive_checksum_mismatch">>},
                m_address_verify_store:get(Id,C)),
            ?assertEqual({error,not_ready},m_address_verify:activate(Id,C)),
            ?assertEqual(Before,m_address_verify_store:active(C)),
            ok
        after ok = m_address_verify:delete(Id,C) end
    end).

fold(Source) -> address_verify_zip:fold(Source,fun(B,N) -> N+byte_size(B) end,0).

with_zip(Bytes,Fun) ->
    Path = filename:join("/tmp","address-stream-" ++ integer_to_list(erlang:unique_integer([positive])) ++ ".zip"),
    Dir = Path ++ ".tmp",
    ok = file:write_file(Path,Bytes),
    try Fun(Path,Dir) after file:delete(Path),file:del_dir_r(Dir) end.

%% Minimal standard ZIP fixtures, including non-seekable-writer descriptors.
archive(Name0,Data,Method,Flags,CRC) ->
    Name = list_to_binary(Name0), N = byte_size(Name), Size = byte_size(Data),
    Compressed = case Method of 0 -> Data; 8 -> zlib:zip(Data) end,
    CSize = byte_size(Compressed),
    {LocalCRC,LocalCSize,LocalSize,Descriptor} = case Flags band 8 of
        0 -> {CRC,CSize,Size,<<>>};
        8 -> {0,0,0,<<16#08074b50:32/little,CRC:32/little,CSize:32/little,Size:32/little>>}
    end,
    Local = <<16#04034b50:32/little,20:16/little,Flags:16/little,Method:16/little,
        0:16,0:16,LocalCRC:32/little,LocalCSize:32/little,LocalSize:32/little,N:16/little,0:16,
        Name/binary,Compressed/binary,Descriptor/binary>>,
    Central = <<16#02014b50:32/little,20:16/little,20:16/little,Flags:16/little,Method:16/little,
        0:16,0:16,CRC:32/little,CSize:32/little,Size:32/little,N:16/little,0:16,0:16,
        0:16,0:16,0:32,0:32,Name/binary>>,
    End = <<16#06054b50:32/little,0:16,0:16,1:16/little,1:16/little,
        (byte_size(Central)):32/little,(byte_size(Local)):32/little,0:16>>,
    <<Local/binary,Central/binary,End/binary>>.
