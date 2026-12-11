%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc Limit integration fixtures to authorized development and CI sites.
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

-module(address_verify_test_support).
-export([ensure_site/1]).

-spec ensure_site(z:context()) -> ok.
ensure_site(C) ->
    case z_context:site(C) of
        zotonicwww2 -> ok;
        zotonic_site_testsandbox ->
            "1" = os:getenv("ADDRESS_VERIFY_CI"),
            ok
    end.
