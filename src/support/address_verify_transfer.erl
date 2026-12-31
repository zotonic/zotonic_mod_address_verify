%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc Download speed and remaining transfer time.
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

-module(address_verify_transfer).
-moduledoc("
Sample the size of the file currently being written. Completed files use the
verified sizes in the supplier plan. A rolling 30-second window smooths short
pauses without putting progress callbacks in the streaming hot path.
").
-export([start/4, stop/1, stats/1, sample/4]).

-spec start(pid(), [map()], file:filename_all(), z:context()) -> pid().
start(Owner, Files, Dir, Context) ->
    spawn(fun() ->
        Ref = monitor(process, Owner),
        {Entries, Total} = lists:mapfoldl(fun(#{name := Name, size := Size}, Bytes) ->
            {{Name, Bytes, Size}, Bytes + Size}
        end, 0, Files),
        track(Ref, list_to_tuple(Entries), Total, Dir, [], Context)
    end).

-spec stop(pid()) -> ok.
stop(Pid) ->
    Pid ! stop,
    ok.

track(Ref, Entries, Total, Dir, History, Context) ->
    receive
        {'DOWN', Ref, process, _, _} -> ok;
        stop -> ok
    after 2000 ->
        case address_verify_progress:current(Context) of
            #{phase := download, name := Name, done := Done} when Done < tuple_size(Entries) ->
                {Name, Before, Size} = element(Done + 1, Entries),
                Path = filename:join([Dir, integer_to_binary(Done + 1), Name]),
                Bytes = Before + min(Size, filelib:file_size(Path)),
                {Stats, Next} = sample(Bytes, Total, erlang:monotonic_time(millisecond), History),
                z_depcache:set(?MODULE, {self(), Stats}, 10, Context),
                address_verify_progress:notify(Context),
                track(Ref, Entries, Total, Dir, Next, Context);
            _ -> ok
        end
    end.

-spec stats(z:context()) -> map().
stats(Context) ->
    case z_depcache:get(?MODULE, Context) of
        {ok, {Pid, Stats}} ->
            case is_process_alive(Pid) of
                true -> Stats;
                false -> #{}
            end;
        undefined -> #{}
    end.

-spec sample(non_neg_integer(), pos_integer(), integer(), [{integer(), non_neg_integer()}]) ->
    {map(), [{integer(), non_neg_integer()}]}.
sample(Bytes, Total, Now, History) ->
    Recent = [{T, B} || {T, B} <- History, T >= Now - 30000, T < Now, B =< Bytes],
    Base = #{bytes => Bytes, total_bytes => Total, mb => mb(Bytes), total_mb => mb(Total)},
    Stats = case Recent of
        [] -> Base;
        _ ->
            {Start, Initial} = lists:last(Recent),
            Rate = (Bytes - Initial) * 1000 / (Now - Start),
            Eta = case Rate > 0 of
                true -> duration(ceil((Total - Bytes) / Rate));
                false -> undefined
            end,
            Base#{mb_per_second => float_to_binary(Rate / 1000000, [{decimals, 2}]), eta => Eta}
    end,
    {Stats, [{Now, Bytes} | Recent]}.

mb(Bytes) ->
    float_to_binary(Bytes / 1000000, [{decimals, 1}]).

duration(Seconds) ->
    iolist_to_binary(io_lib:format("~B:~2..0B:~2..0B",
        [Seconds div 3600, Seconds div 60 rem 60, Seconds rem 60])).
