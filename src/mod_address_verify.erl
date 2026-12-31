%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc Local US address verification and ZIP-Codes.com dataset administration.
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

-module(mod_address_verify).
-moduledoc(#{
    zotonic_keywords => ["reference", "module", "site_administrator", "backend_developer", "import_and_migration", "configuration"]
}).
-moduledoc("
Verify US addresses locally against licensed ZIP-Codes.com ZIP+4 Standard data.
Address lookups use Erlang and PostgreSQL; only reference-data downloads contact
the supplier. Matches describe address ranges, not USPS DPV delivery-point
confirmation or CASS certification.

## Setup and usage

Enable `mod_address_verify` on a PostgreSQL site with the `pg_trgm` extension.
Open **System → Address verification** to upload state ZIP/CSV files and the
matching full ZIP/city companion into a named release. Import, review the counts
and coverage, then activate it. Enable `mod_fileuploader` for multi-file and
folder uploads. ZIP CSVs are streamed without extracting whole CSV files.

Use `m.address_verify.available` to check for active data and
`m.address_verify.check::address` to check an address map. Browser integrations
can call `bridge/origin/model/address_verify/post/check`; see `m_address_verify`
for fields, result shapes and access requirements.

## Automatic updates

SFTP is the default. Implicit FTPS on port 990 uses TLS from the start.
Legacy FTP on port 21 sends credentials and files
unencrypted and must be explicitly selected. SFTP connection failures never
trigger an automatic switch to FTP.

Save the provisioned account in the admin form. For SFTP, supply a verified SHA256
server fingerprint or provision the server key in `known_hosts`. The default
server is `ftp.zip-codes.com:222`, with `/ZIP-4` and `/ZIP-STANDARD`
folders. A site configuration `mod_address_verify.download` map overrides
these UI settings. See the application README for examples.

When enabled, a persistent task schedules downloads at 02:00 UTC on the fifth
of each month, with daily retries at 02:00 UTC. The daily tick recreates a
missing task. Saving settings creates or removes the scheduled task.
Accounts without ZIP+4 access download just the full ZIP/city database.
The first ZIP+4 download needs all 62 state segments and the full
ZIP/city companion. Later downloads use consecutive monthly deltas; missing
deltas trigger a full download. Manual rebuilds always wait for activation.
Subsequent scheduled releases can activate automatically after coverage and
record-count checks. Imports stage separately from the active release.
After activation and daily, cleanup retains the active release and the last
previously active release. It removes older activated releases and their
source files. Releases awaiting review are left untouched.

## Permissions and limits

The check model API requires authentication and `use.mod_address_verify`.
Page access requires `use.mod_address_verify`. Dataset administration also
requires `use.mod_admin_config` and a writable context.
Users without configuration permission see release information and update
health, including the last successful import and the queued next-run time.
Incomplete or ambiguous matches need review; apply suggestions only when
`can_apply` is true. Data freshness and coverage depend on the imported release.
No supplier executable or external address verification API is used.
").
-mod_title("Address verification").
-mod_description("Local US ZIP+4 address checks and reference data management.").
-mod_depends([admin]).
-mod_provides([address_verify]).
-mod_prio(500).
-mod_schema(2).
-export([
    manage_schema/2,
    observe_admin_menu/3,
    observe_tick_24h/2,
    event/2
]).

-include_lib("zotonic_core/include/zotonic.hrl").
-include_lib("zotonic_mod_admin/include/admin_menu.hrl").

manage_schema(_Version, Context) ->
    m_address_verify_store:install(Context).

observe_admin_menu(#admin_menu{}, Acc, Context) ->
    [#menu_item{
        id = admin_address_verify,
        parent = admin_system,
        label = ?__("Address verification", Context),
        url = {admin_address_verify},
        visiblecheck = {acl, use, mod_address_verify}
    } | Acc].

observe_tick_24h(_Tick, Context) ->
    %% Also cover pre-existing release history and sites with manual updates.
    {ok, _} = z_pivot_rsc:insert_task(m_address_verify_store, prune, <<"retention">>, Context),
    m_address_verify:schedule(Context).

event(#submit{message = {upload, []}}, Context) ->
    Id = id(z_context:get_q(<<"release">>, Context)),
    Label = z_context:get_q(<<"label">>, Context, <<>>),
    %% Transport validation has resolved fileuploader references to #upload{}.
    %% Read all values: a folder has repeated fields, and either picker can be used.
    Uploads = z_context:get_q_all(<<"upload_file">>, Context),
    Month = z_context:get_q(<<"data_month">>, Context),
    case m_address_verify:upload_batch(Id, Label, Month, Uploads, Context) of
        {ok, Release} ->
            z_render:wire({redirect, [
                {dispatch, admin_address_verify},
                {release, Release}
            ]}, Context);
        {error, release_name_required} ->
            z_render:growl_error(?__("Enter a name for the new release.", Context), Context);
        _ ->
            z_render:growl_error(?__("Could not store the datasets. Choose ZIP or CSV files, a draft release and a valid base month (YYYY-MM).", Context), Context)
    end;
event(#submit{message = {check, []}}, Context) ->
    case m_address_verify:check_allowed(Context) of
        false -> Context;
        true -> check_address(Context)
    end;
event(#submit{message = {settings, []}}, Context) ->
    case m_address_verify:manage_allowed(Context) of
        false -> Context;
        true -> save_settings(Context)
    end;
event(#postback{message = {test_connection, []}}, Context) ->
    test_connection(Context);
event(#postback{message = {accept_fingerprint, Args}}, Context) ->
    Port = proplists:get_value(port, Args),
    Fingerprint = proplists:get_value(fingerprint, Args),
    case m_address_verify_download:accept(Port, Fingerprint, Context) of
        ok ->
            Field = case Port of
                990 -> "download-tls-fingerprint";
                _ -> "download-fingerprint"
            end,
            test_connection(z_render:set_value(Field, Fingerprint, Context));
        _ -> z_render:growl_error(?__("Could not save this fingerprint. Reload and test the connection again.", Context), Context)
    end;
event(#postback{message = {Action, Args}}, Context) ->
    Id = id(proplists:get_value(id, Args)),
    Result = case Action of
        import -> m_address_verify:queue(Id, Context);
        activate -> m_address_verify:activate(Id, Context);
        delete -> m_address_verify:delete(Id, Context);
        fetch -> m_address_verify:fetch_now(Context);
        rebuild -> m_address_verify:download_action(rebuild, Context);
        _ -> {error, badarg}
    end,
    case Result of
        ok when Action =:= fetch; Action =:= rebuild ->
            fetch_feedback(info, ?__("Download queued.", Context), Context);
        ok ->
            z_render:wire({reload, []}, Context);
        _ ->
            z_render:growl_error(?__("The operation could not be completed. Check the release status and your permissions.", Context), Context)
    end.

test_connection(Context) ->
    case m_address_verify_download:test(Context) of
        ok ->
            fetch_feedback(info, ?__("Connection test queued.", Context), Context);
        {untrusted, Port, Fingerprint} ->
            z_render:update("address-trust", #render{
                template = "_address_verify_trust.tpl",
                vars = [{port, Port}, {fingerprint, Fingerprint}]
            }, Context);
        {error, pin_changed} ->
            fetch_feedback(error, ?__("The server key has changed. Verify it with ZIP-Codes.com before clearing the saved fingerprint.", Context), Context);
        _ ->
            fetch_feedback(error, ?__("Connection failed. Check the saved protocol, fingerprint and login details.", Context), Context)
    end.

fetch_feedback(Level, Message, Context) ->
    z_render:update("address-fetch-status", #render{
        template = "_address_verify_fetch_status.tpl",
        vars = [{level, Level}, {message, Message}]
    }, z_render:update("address-trust", <<>>, Context)).

check_address(Context) ->
    Keys = [<<"street_1">>, <<"street_2">>, <<"city">>, <<"state">>, <<"postcode">>, <<"country">>],
    Address = maps:with(Keys, z_context:get_q_map_noz(Context)),
    Result = case m_address_verify:check_admin(Address, Context) of
        {ok, Match} -> Match;
        _ -> #{status => unavailable}
    end,
    z_render:update("address-check-result", #render{
        template = "_address_verify_result.tpl",
        vars = [{result, Result}]
    }, Context).

save_settings(Context) ->
    Saved = case m_site:get(mod_address_verify, download, Context) of
        undefined -> m_address_verify_download:save(z_context:get_q_map_noz(Context), Context);
        _ -> ok
    end,
    case Saved of
        ok ->
            Enabled = z_convert:to_bool(z_context:get_q(<<"updates_enabled">>, Context)),
            m_config:set_value(mod_address_verify, updates_enabled, Enabled, Context),
            ok = m_address_verify:schedule(Context),
            z_render:wire({reload, []}, Context);
        _ ->
            z_render:growl_error(?__("Check the SFTP/FTPS/FTP username, password, SHA256 server fingerprint and absolute folder paths. A password is required for a new account.", Context), Context)
    end.

id(Id) when is_integer(Id), Id > 0 ->
    Id;
id(Value) when is_binary(Value), byte_size(Value) < 20 ->
    try binary_to_integer(Value) of
        Id when Id > 0 -> Id;
        _ -> 0
    catch
        _:_ -> 0
    end;
id(_) ->
    0.
