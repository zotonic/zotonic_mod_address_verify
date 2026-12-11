%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc Task queue heartbeat for long-running reference-data jobs.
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

-module(address_verify_job).
-moduledoc("
Keep long reference-data tasks alive during downloads and index creation. The
monitor stops the heartbeat if the owning task exits; the persistent task queue
remains responsible for retries.
").
-export([
    run/2
]).

-spec run(fun(() -> term()), z:context()) -> term().
run(Fun, Context) ->
    Owner = self(),
    Heartbeat = spawn(fun() -> heartbeat(Owner, erlang:monitor(process, Owner), Context) end),
    try
        Fun()
    after
        Heartbeat ! stop
    end.

heartbeat(Owner, Ref, Context) ->
    receive
        stop ->
            erlang:demonitor(Ref, [flush]),
            ok;
        {'DOWN', Ref, process, Owner, _} -> ok
    after 60000 ->
        case z_pivot_rsc:status(Context) of
            {ok, #{task_pid := Owner, task_id := Id}} when is_integer(Id) ->
                z_pivot_rsc:task_job_ping(Id, 0, Context);
            _ -> ok
        end,
        heartbeat(Owner, Ref, Context)
    end.
