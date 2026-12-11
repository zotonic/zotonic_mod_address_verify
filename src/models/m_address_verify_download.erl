%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc Permission-protected ZIP-Codes.com connection settings.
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

-module(m_address_verify_download).
-moduledoc(#{
    zotonic_keywords => ["reference", "model", "site_administrator", "configuration", "security"]
}).
-moduledoc("
Manage the site’s ZIP-Codes.com SFTP connection from the address-verification
admin page.

The `m.address_verify_download.settings` model route requires both
`use.mod_address_verify` and `use.mod_admin_config` in a writable context.
It returns connection fields and the flags `configured`,
`has_password` and `managed`; it never returns the saved password. `configured`
means settings exist, not that the connection has been verified.

`save/2` accepts a map of binary form keys: `download_user`,
`download_password`,
`download_port`, `download_range_dir`, `download_city_dir` and
`download_fingerprint`. It checks administration permissions before validation.
A blank password preserves the current password only when the username is
unchanged. New accounts or changed usernames require a password.

Browser-configured connections use `ftp.zip-codes.com`, port 222 by default,
absolute supplier folder paths and a SHA256 host-key fingerprint obtained from
a trusted source. Passwords are stored using Zotonic’s secret configuration
handling; this is not a promise of database encryption.

A site configuration `mod_address_verify.download` map takes precedence and
makes the UI connection read-only. The trusted Erlang `config/1` function
returns
the effective configuration including credentials for the downloader; do not
expose it to clients. `public/1` returns the password-free view but does not
check
ACLs itself. `validate/1` checks input without storing it.
").
-behaviour(zotonic_model).
-export([
    m_get/3,
    public/1,
    config/1,
    save/2,
    validate/1
]).

m_get([<<"settings">> | Rest], _Msg, Context) ->
    case m_address_verify:manage_allowed(Context) of
        true -> {ok, {public(Context), Rest}};
        false -> {error, eacces}
    end;
m_get(_Path, _Msg, _Context) ->
    {error, unknown_path}.

-spec public(z:context()) -> map().
public(Context) ->
    case config(Context) of
        undefined ->
            (settings(Context))#{
                configured => false,
                has_password => false,
                managed => false
            };
        Config ->
            Public = maps:with([user, port, range_dir, city_dir, fingerprint], Config),
            Public#{
                configured => true,
                managed => m_site:get(mod_address_verify, download, Context) =/= undefined,
                has_password => maps:get(password, Config, <<>>) =/= <<>>
            }
    end.

-spec config(z:context()) -> map() | undefined.
config(Context) ->
    case m_site:get(mod_address_verify, download, Context) of
        undefined ->
            Settings = settings(Context),
            case maps:get(user, Settings) of
                <<>> -> undefined;
                _ -> Settings#{
                    source => zip_codes,
                    protocol => sftp,
                    host => <<"ftp.zip-codes.com">>,
                    password => value(download_password, <<>>, Context)
                }
            end;
        Config ->
            Config
    end.

settings(Context) ->
    #{
        user => value(download_user, <<>>, Context),
        port => z_convert:to_integer(value(download_port, 222, Context)),
        range_dir => value(download_range_dir, <<"/ZIP4-STANDARD">>, Context),
        city_dir => value(download_city_dir, <<"/ZIP-STANDARD">>, Context),
        fingerprint => value(download_fingerprint, <<>>, Context)
    }.

value(Key, Default, Context) ->
    m_config:get_value(mod_address_verify, Key, Default, Context).

-spec save(map(), z:context()) -> ok | {error, atom()}.
save(Input, Context) ->
    case m_address_verify:manage_allowed(Context) of
        false -> {error, eacces};
        true -> save_allowed(Input, Context)
    end.

save_allowed(Input, Context) ->
    case m_site:get(mod_address_verify, download, Context) of
        undefined ->
            case validate(Input) of
                {ok, Settings} -> save_settings(Settings, Context);
                Error -> Error
            end;
        _ ->
            {error, managed_by_site_configuration}
    end.

save_settings(Settings, Context) ->
    OldUser = value(download_user, <<>>, Context),
    HasPassword = value(download_password, <<>>, Context) =/= <<>>,
    CanKeepPassword = HasPassword andalso maps:get(user, Settings) =:= OldUser,
    case maps:get(password, Settings) =/= <<>> orelse CanKeepPassword of
        false ->
            {error, password_required};
        true ->
            z_db:transaction(fun(TxContext) ->
                store_settings(Settings, TxContext)
            end, Context)
    end.

store_settings(Settings, Context) ->
    Values = [
        {download_user, maps:get(user, Settings)},
        {download_port, maps:get(port, Settings)},
        {download_range_dir, maps:get(range_dir, Settings)},
        {download_city_dir, maps:get(city_dir, Settings)},
        {download_fingerprint, maps:get(fingerprint, Settings)}
    ],
    lists:foreach(fun({Key, Value}) ->
        ok = m_config:set_value(mod_address_verify, Key, Value, Context)
    end, Values),
    case maps:get(password, Settings) of
        <<>> -> ok;
        Password -> m_config:set_value(mod_address_verify, download_password, Password, Context)
    end.

-spec validate(map()) -> {ok, map()} | {error, atom()}.
validate(Input) ->
    try
        User = text(<<"download_user">>, Input, 200),
        true = User =/= <<>>,
        Port = z_convert:to_integer(maps:get(<<"download_port">>, Input, 222)),
        true = Port =:= 222 orelse Port =:= 22,
        Ranges = path(text(<<"download_range_dir">>, Input, 500)),
        Cities = path(text(<<"download_city_dir">>, Input, 500)),
        Fingerprint = text(<<"download_fingerprint">>, Input, 100),
        match = re:run(Fingerprint, <<"^SHA256:[A-Za-z0-9+/]{43}=?$">>, [{capture, none}]),
        Password = maps:get(<<"download_password">>, Input, <<>>),
        true = is_binary(Password) andalso byte_size(Password) =< 1000,
        {ok, #{user => User, port => Port, range_dir => Ranges, city_dir => Cities,
            fingerprint => Fingerprint, password => Password}}
    catch
        _:_ -> {error, invalid_connection_settings}
    end.

text(Key, Input, Max) ->
    Value = maps:get(Key, Input, <<>>),
    true = is_binary(Value) andalso byte_size(Value) =< Max,
    z_string:trim(Value).

path(<<"/", _/binary>> = P) ->
    true = not lists:member(<<"..">>, binary:split(P, <<"/">>, [global])),
    nomatch = re:run(P, <<"[\\x00-\\x1f\\\\]">>, [{capture, none}]),
    P.
