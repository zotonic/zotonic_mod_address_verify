%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc Live file progress for address datasets.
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

-module(address_verify_progress).
-moduledoc("
Track file boundaries for the current site’s download or import. Only the
administrator’s live template reads the short-lived progress snapshot.
File counts exclude the current file until processing succeeds. Indexing and
validation are separate phases because they can take longer than the import.
").
-export([file/5, phase/4, current/1, clear/1, notify/1]).

-spec file(download | import, file:filename_all(), non_neg_integer(), pos_integer(), z:context()) -> ok.
file(Phase, Path, Done, Total, Context) ->
    Name = filename:basename(unicode:characters_to_binary(Path)),
    report(#{phase => Phase, name => Name, state => address_verify_supplier:state_file(Name),
        done => Done, total => Total}, Context).

-spec phase(atom(), non_neg_integer(), non_neg_integer(), z:context()) -> ok.
phase(Phase, Done, Total, Context) ->
    report(#{phase => Phase, done => Done, total => Total}, Context).

-spec current(z:context()) -> map() | undefined.
current(Context) ->
    case z_depcache:get(?MODULE, Context) of
        {ok, {Owner, Progress}} ->
            case is_process_alive(Owner) of
                true when map_get(phase, Progress) =:= download ->
                    maps:merge(Progress, address_verify_transfer:stats(Context));
                true -> Progress;
                false -> undefined
            end;
        undefined -> undefined
    end.

report(Progress, Context) ->
    ok = z_depcache:set(?MODULE, {self(), Progress}, 86400, Context),
    %% A missed UI refresh must not fail the transfer or import.
    _ = notify(Context),
    ok.

-spec clear(z:context()) -> ok.
clear(Context) ->
    case z_depcache:get(?MODULE, Context) of
        {ok, {Owner, _}} when Owner =:= self() ->
            z_depcache:flush(?MODULE, Context),
            _ = notify(Context),
            ok;
        _ -> ok
    end.

%% Background jobs have no user. Publish only a fixed, empty invalidation
%% event as the site. The live template still checks the viewer’s permissions.
-spec notify(z:context()) -> ok | {error, term()}.
notify(Context) ->
    z_mqtt:publish(<<"model/address_verify/event/fetch">>, #{}, z_acl:sudo(Context)).
