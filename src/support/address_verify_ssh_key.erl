%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc SFTP server verification using a pinned SHA256 host-key fingerprint.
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

-module(address_verify_ssh_key).
-moduledoc("
SFTP host-key verification against an administrator-provided SHA256 fingerprint.
Never learns or accepts an unknown host key. Private-key authentication
delegates to OTP ssh_file.
").
-behaviour(ssh_client_key_api).
-export([
    is_host_key/5,
    user_key/2,
    add_host_key/4
]).

is_host_key(Key, _Host, _Port, _Algorithm, Options) ->
    Private = proplists:get_value(key_cb_private, Options, []),
    Expected = proplists:get_value(fingerprint, Private),
    Expected =/= undefined andalso
        unpadded(z_convert:to_binary(ssh:hostkey_fingerprint(sha256, Key))) =:= unpadded(Expected).
user_key(Algorithm, Options) -> ssh_file:user_key(Algorithm, Options).
add_host_key(_, _, _, _) -> {error, host_key_not_trusted}.

unpadded(Value) -> binary:replace(Value, <<"=">>, <<>>, [global]).
