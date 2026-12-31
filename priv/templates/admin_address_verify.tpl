{% extends "admin_base.tpl" %}
{% block title %}{_ Address verification _}{% endblock %}
{% block head_extra %}{% inherit %}{% lib "css/address-verify.css" %}{% endblock %}
{% block content %}
<div class="av-page">
    <div class="admin-header">
        <h2>{_ Address verification _}</h2>
        <p>{_ Check US addresses against your local ZIP+4 reference data. _}</p>
    </div>
    {% if m.acl.use.mod_address_verify %}
    {% with m.address_verify.status as status %}
    <section class="av-summary" aria-label="{_ Active dataset _}">
        <div>
            <span class="av-eyebrow">{_ Active dataset _}</span>
            {% if status.active %}
                <strong>{{ status.active.label|escape }}</strong>
                <span class="av-muted">{_ Coverage: _} {{ status.active.coverage|join:", "|escape }}</span>
            {% else %}
                <strong>{_ No dataset activated _}</strong>
                <span class="av-muted">{_ An active release is needed to check addresses. _}</span>
            {% endif %}
        </div>
        <span class="av-badge {% if status.active and not status.active.zip_city_only %}av-badge-success{% endif %}">
            {% if status.active.zip_city_only %}{_ ZIP/city only _}
            {% elseif status.active %}{_ Ready to check _}
            {% else %}{_ Setup needed _}{% endif %}
        </span>
    </section>
    {% if status.zip4_unavailable %}
        <p class="av-note" role="status">{_ ZIP+4 unavailable. Downloads include ZIP/city data only. _}</p>
    {% endif %}

    {% if status.can_manage %}
    <section class="widget av-checker" aria-labelledby="av-check-title">
        <div class="av-section-heading">
            <div><h3 id="av-check-title">{_ Check an address _}</h3>
                {% if not status.active.zip_city_only %}<p class="av-muted">{_ Enter a ZIP code, or a city and state. Spelling mistakes are checked automatically. _}</p>{% endif %}
            </div>
            <span class="av-badge">{_ Local check _}</span>
        </div>
        <div class="av-check-grid">
            {% wire id="address-test" type="submit" postback={check} delegate=`mod_address_verify` %}
            <form data-1p-ignore="true" id="address-test" method="post" action="postback" autocomplete="off">
                <input data-1p-ignore="true" autocomplete="off" type="hidden" name="country" value="us">
                {% if not status.active.zip_city_only %}
                <div class="form-group"><label for="check-street">{_ Street and number _}</label><input data-1p-ignore="true" autocomplete="off" class="form-control" id="check-street" name="street_1" maxlength="200" placeholder="123 Main Street" required></div>
                <div class="form-group"><label for="check-unit">{_ Apartment or unit _} <span class="av-muted">{_ (optional) _}</span></label><input data-1p-ignore="true" autocomplete="off" class="form-control" id="check-unit" name="street_2" maxlength="100" placeholder="Apt 4B"></div>
                {% endif %}
                <div class="av-locality-fields">
                    <div class="form-group"><label for="check-city">{_ City _}</label><input data-1p-ignore="true" autocomplete="off" class="form-control" id="check-city" {% if status.active.zip_city_only %}required{% endif %} name="city" maxlength="100"></div>
                    <div class="form-group"><label for="check-state">{_ State _}</label><input data-1p-ignore="true" autocomplete="off" class="form-control" id="check-state" {% if status.active.zip_city_only %}required{% endif %} name="state" maxlength="2" placeholder="NY" autocapitalize="characters"></div>
                    <div class="form-group"><label for="check-zip">{_ ZIP code _}</label><input data-1p-ignore="true" autocomplete="off" class="form-control" id="check-zip" {% if status.active.zip_city_only %}required{% endif %} name="postcode" maxlength="10" placeholder="10001"></div>
                </div>
                {% button type="submit" class="btn btn-primary" text=_"Check address" %}
                <p class="av-note">{_ Addresses stay on this server. A range match does not confirm an individual USPS delivery point. _}</p>
            </form>
            <div id="address-check-result" class="av-result" aria-live="polite" aria-atomic="true">
                <div class="av-empty-result"><span class="av-eyebrow">{_ Check result _}</span><h4>{_ Ready when you are _}</h4><p>{_ Suggested corrections and any details that need review will appear here. _}</p></div>
            </div>
        </div>
    </section>

    <div class="av-management-grid">
        <section class="widget av-panel" aria-labelledby="av-upload-title">
            <h3 id="av-upload-title">{_ Upload ZIP-Codes.com data _}</h3>
            <p class="av-muted">{_ Add the ZIP+4 state archives and matching ZIP/city database from ZIP-Codes.com to the same release. _} <a href="https://www.zip-codes.com/" target="_blank" rel="noopener noreferrer">{_ Visit ZIP-Codes.com _}</a></p>
            {% wire id="address-upload" type="submit" postback={upload} delegate=`mod_address_verify` %}
            <form data-1p-ignore="true" id="address-upload" method="post" action="postback" autocomplete="off">
                <div class="av-two-fields">
                    <div class="form-group">
                        <label for="address-release">{_ Release _}</label>
                        <select data-1p-ignore="true" autocomplete="off" id="address-release" name="release" class="form-control">
                            <option value="0">{_ Create a new release _}</option>
                            {% for r in status.releases|filter_by:"status":"eq":"draft" %}
                                <option value="{{ r.id }}" {% if q.release == r.id %}selected{% endif %}>{{ r.label|escape }} (#{{ r.id }})</option>
                            {% empty %}
                                <option disabled>{_ No draft releases _}</option>
                            {% endfor %}
                        </select>
                    </div>
                    <div class="form-group">
                        <label for="address-month">{_ Full dataset base month _}</label>
                        <input data-1p-ignore="true" autocomplete="off" id="address-month" class="form-control av-month" type="text" name="data_month" placeholder="YYYY-MM" maxlength="7" size="7">
                        {% validate id="address-month" name="data_month" type={format pattern="^[0-9]{4}-(0[1-9]|1[0-2])$" failure_message=_"Enter a month as YYYY-MM, for example 2026-12."} %}
                        <p class="av-note">{_ Publication month of the full dataset (YYYY-MM). _}</p>
                    </div>
                </div>
                <div id="address-name-field" class="form-group" hidden>
                    <label for="address-label">{_ New release name _}</label>
                    <input data-1p-ignore="true" autocomplete="off" id="address-label" class="form-control" name="label" maxlength="100" placeholder="{_ e.g. December 2026 _}">
                </div>
                <div class="av-file-field form-group">
                    <div class="{% if m.modules.active.mod_fileuploader %}av-two-fields{% endif %}">
                        <div class="form-group">
                            <label for="address-file">{_ Dataset files _}</label>
                            <input data-1p-ignore="true" autocomplete="off" id="address-file" type="file" name="upload_file" accept=".zip,.csv" {% if m.modules.active.mod_fileuploader %}multiple{% endif %}>
                            {% if not m.modules.active.mod_fileuploader %}
                                <p class="av-note">{_ Upload one ZIP or CSV at a time. _}</p>
                            {% endif %}
                        </div>
                        {% if m.modules.active.mod_fileuploader %}
                            <div class="form-group">
                                <label for="address-folder">{_ Or choose a complete dataset folder _}</label>
                                <input data-1p-ignore="true" autocomplete="off" id="address-folder" type="file" name="upload_file" webkitdirectory multiple>
                                <p class="av-note">{_ Includes ZIP and CSV files in subfolders. _}</p>
                            </div>
                        {% endif %}
                    </div>
                    <p id="address-selection-status" class="av-note" aria-live="polite" data-selected-label="{_ dataset file(s) selected _}" data-skipped-label="{_ other file(s) skipped _}"></p>
                    <p class="av-note">{_ Choose files or a folder, and keep this page open until the upload finishes. _}</p>
                    <details class="av-download-help">
                        <summary>{_ Dataset requirements and update instructions _}</summary>
                        <ul>
                            <li>{_ Include all required states and the matching full ZIP/city database in the same release. ZIP/city transaction files are not supported. _}</li>
                            <li>{_ Choose ZIP archives or extracted CSVs, not both copies. Nested ZIP archives are supported and imported in batches without extracting full CSV files. _}</li>
                            {% if m.modules.active.mod_fileuploader %}
                                <li>{_ Folder uploads include all non-empty ZIP and CSV files in subfolders. Other files are ignored. _}</li>
                            {% else %}
                                <li>{_ Add each file to the same draft release. Enable mod_fileuploader for multiple-file and folder uploads. _}</li>
                            {% endif %}
                            <li>{_ Use the full dataset’s publication month, not the upload date. It is required when combining a full dataset with monthly updates. Leave it blank for updates to an already dated active dataset. _}</li>
                            <li>{_ Keep the YYYY-MM-ZIP4-Update-Standard filenames for monthly updates. Updates are applied from oldest to newest; missing or duplicate months stop the import. _}</li>
                        </ul>
                    </details>
                </div>
                {% button type="submit" class="btn btn-default" text=_"Upload datasets" %}
            </form>
        </section>
        <section class="widget av-panel" aria-labelledby="av-updates-title">
            <div class="av-section-heading"><h3 id="av-updates-title">{_ ZIP-Codes.com updates _}</h3><span class="av-badge {% if status.updates_enabled %}av-badge-success{% endif %}">{% if status.updates_enabled %}{_ Enabled _}{% else %}{_ Disabled _}{% endif %}</span></div>
            {% if not status.zip4_unavailable %}
            <p class="av-muted">{_ Download the complete US dataset once, then apply monthly ZIP+4 changes automatically from the 5th. The full ZIP/city companion is refreshed every month. _}</p>
            {% endif %}
            {% with m.address_verify_download.settings as connection %}
            {% wire id="address-settings" type="submit" postback={settings} delegate=`mod_address_verify` %}
            <form data-1p-ignore="true" id="address-settings" method="post" action="postback" autocomplete="off">
                {% if connection.managed %}
                    <p class="av-note">{_ This connection is managed in the site’s server configuration. _}</p>
                {% else %}
                    <p>{_ Request SFTP/FTPS/FTP access for your Standard subscription from ZIP-Codes.com. Use the credentials and folder names from their welcome email. _} <a href="https://www.zip-codes.com/account_home.asp" target="_blank" rel="noopener noreferrer">{_ Account dashboard _}</a></p>
                    <div class="av-two-fields">
                        <div class="form-group">
                            <label for="download-protocol">{_ Protocol _}</label>
                            <select class="form-control" id="download-protocol" name="download_port" autocomplete="off" data-1p-ignore="true" aria-describedby="download-ftp-warning">
                                <option value="222" {% if connection.port == 222 %}selected{% endif %}>SFTP · 222 · ECDSA — {_ Recommended _}</option>
                                <option value="990" {% if connection.port == 990 %}selected{% endif %}>FTPS · 990 · {_ Implicit TLS _}</option>
                                <option value="22" {% if connection.port == 22 %}selected{% endif %}>SFTP · 22 · ssh-dss — {_ Legacy server _}</option>
                                <option value="21" {% if connection.port == 21 %}selected{% endif %}>FTP · 21 · {_ Unencrypted _}</option>
                            </select>
                        </div>
                        <div><strong>{_ Server: _}</strong> <code>ftp.zip-codes.com</code></div>
                    </div>
                    <p id="download-ftp-warning" class="alert alert-warning" role="status" {% if connection.protocol != `ftp` %}hidden{% endif %}>
                        {_ FTP sends your username, password and files without encryption. _}
                    </p>
                    <div class="av-two-fields">
                        <div class="form-group"><label for="download-user">{_ Username _}</label><input id="download-user" class="form-control" name="download_user" value="{{ connection.user|escape }}" maxlength="200" autocomplete="off" data-1p-ignore="true" required></div>
                        <div class="form-group">
                            <label for="download-password">{_ Password _}</label>
                            <input id="download-password" class="form-control" type="password" name="download_password" maxlength="1000" autocomplete="off" data-1p-ignore="true" aria-describedby="download-password-help" {% if not connection.has_password %}required{% endif %}>
                            <p id="download-password-help" class="av-note">{_ Leave blank to keep the current password. Enter it again if you change the username. _}{% if not connection.has_password %} {_ No password is saved yet. _}{% endif %}</p>
                        </div>
                    </div>
                    <div class="form-group" id="download-key-field" {% if connection.protocol != `sftp` %}hidden{% endif %}>
                        <label for="download-fingerprint">{_ Server fingerprint (SHA256) _} <span class="av-muted">{_ (optional) _}</span></label>
                        <input id="download-fingerprint" class="form-control" name="download_fingerprint" value="{{ connection.fingerprint|escape }}" maxlength="100" placeholder="SHA256:…" autocomplete="off" data-1p-ignore="true" aria-describedby="download-fingerprint-help">
                        <p id="download-fingerprint-help" class="av-note">{_ Enter the verified fingerprint from ZIP-Codes.com or leave blank to use the server key in known_hosts. _}</p>
                    </div>
                    <div class="form-group" id="download-tls-field" {% if connection.protocol != `ftps` %}hidden{% endif %}>
                        <label for="download-tls-fingerprint">{_ FTPS certificate fingerprint (SHA256) _} <span class="av-muted">{_ (optional) _}</span></label>
                        <input id="download-tls-fingerprint" class="form-control" name="download_tls_fingerprint" value="{{ connection.tls_fingerprint|escape }}" maxlength="100" placeholder="SHA256:…" autocomplete="off" data-1p-ignore="true" aria-describedby="download-tls-help">
                        <p id="download-tls-help" class="av-note">{_ Leave blank for normal certificate verification. Save and test the connection to review a self-signed certificate. _}</p>
                    </div>
                    <details class="av-download-help">
                        <summary>{_ Connection folders and port _}</summary>
                        <div class="form-group"><label for="download-range-dir">{_ ZIP+4 folder _}</label><input id="download-range-dir" class="form-control" name="download_range_dir" value="{{ connection.range_dir|escape }}" maxlength="500" autocomplete="off" data-1p-ignore="true" required></div>
                        <div class="form-group"><label for="download-city-dir">{_ ZIP/city folder _}</label><input id="download-city-dir" class="form-control" name="download_city_dir" value="{{ connection.city_dir|escape }}" maxlength="500" autocomplete="off" data-1p-ignore="true" required></div>
                        <p class="av-note">{_ The defaults follow the supplier’s published layout. Change them if your welcome email assigns different folders. Files are discovered automatically, including up to two subfolder levels. _} <a href="https://www.zip-codes.com/learn-about/ftp-services-provided-by-zip-codes-com.asp" target="_blank" rel="noopener noreferrer">{_ Supplier connection guide _}</a></p>
                    </details>
                {% endif %}
                <label class="av-checkbox"><input type="checkbox" name="updates_enabled" value="1" autocomplete="off" data-1p-ignore="true" {% if status.updates_enabled %}checked{% endif %}> {_ Enable monthly updates from the 5th _}</label>
                {% button type="submit" class="btn btn-default" text=_"Save connection and schedule" %}
            </form>
            {% if connection.configured and not connection.managed %}
                <p class="av-note">{_ Test uses the saved settings. Save changes first, then test to review an unknown server fingerprint. _}</p>
                <div id="address-trust" aria-live="polite"></div>
            {% endif %}
            <div class="av-actions av-download-actions">
                {% if connection.configured %}
                    {% if not connection.managed %}{% button class="btn btn-default" text=_"Test connection" postback={test_connection} delegate=`mod_address_verify` %}{% endif %}
                    {% button class="btn btn-primary" text=_"Download / update now" postback={fetch} delegate=`mod_address_verify` %}
                    {% if status.zip4_unavailable %}
                        {% button class="btn btn-default" text=_"Rebuild full release" action={confirm text=_"Rebuild full release" postback={rebuild} delegate=`mod_address_verify`} %}
                    {% else %}
                        {% button class="btn btn-default" text=_"Rebuild full release" action={confirm text=_"Download all state files again? The new full release will wait for manual review and activation." postback={rebuild} delegate=`mod_address_verify`} %}
                    {% endif %}
                {% else %}
                    <p class="av-note">{_ Save the connection first. Then test it and download the initial release. _}</p>
                {% endif %}
            </div>
            {% endwith %}
            <div id="address-fetch-status" role="status" aria-live="polite" aria-atomic="true">
                {% live target="address-fetch-status" template="_address_verify_fetch_status.tpl" topic="bridge/origin/model/address_verify/event/fetch" %}
            </div>
            <details class="av-download-help">
                <summary>{_ What happens automatically? _}</summary>
                <ol>
                    {% if not status.zip4_unavailable %}
                    <li>{_ First download: fetch all 62 state/territory datasets plus the full ZIP/city companion. Review coverage and compare counts with the emailed supplier manifest, then activate the release below. _}</li>
                    <li>{_ Later months: download every required monthly Standard delta in chronological order, plus the full ZIP/city companion. If a delta is no longer available, download a complete national release instead. _}</li>
                    {% endif %}
                    <li>{_ Scheduled checks run at 02:00 UTC on the 5th and retry daily at 02:00 UTC until a release imports successfully. Manual downloads can run earlier. _}</li>
                    <li>{_ New data is imported separately. Later releases activate automatically only when coverage is unchanged and the range count is at least 90% of the active dataset; otherwise they wait for review. A full rebuild requested here always waits for manual activation. _}</li>
                </ol>
                <p class="av-note">{_ Full files must have current-month server modification dates. Missing, stale or ambiguous files stop the download. The supplier manifest is checked manually; it is not retrieved from email. Use Rebuild full release for a supplier republication after this month’s import. _}</p>
            </details>
        </section>
    </div>

    {% endif %}

    {% include "_address_verify_updates_health.tpl" status=status %}

    <section class="widget av-panel" aria-labelledby="av-releases-title">
        <div class="av-section-heading"><div><h3 id="av-releases-title">{_ Releases _}</h3>{% if status.can_manage %}<p class="av-muted">{_ Import uploaded archives, review coverage, then activate. Full releases replace the entire active dataset. Monthly updates are applied to a separate copy before activation. _}</p>{% endif %}</div>{% button class="btn btn-default btn-sm" text=_"Refresh status" action={reload} %}</div>
        {% if status.can_manage %}
            <p class="av-note">{_ After activation, the previous active release stays available for rollback. Older activated releases and their source files are deleted automatically. Releases awaiting review are kept. _}</p>
        {% endif %}
        <div class="av-table-scroll">
            <table class="table av-release-table">
                <thead><tr><th scope="col">{_ Release _}</th><th scope="col">{_ Status _}</th><th scope="col" class="av-number">{_ Address ranges _}</th><th scope="col" class="av-number">{_ Localities _}</th>{% if status.can_manage %}<th scope="col">{_ Actions _}</th>{% endif %}</tr></thead>
                <tbody>{% for r in status.releases %}
                    <tr {% if r.is_active %}class="av-active-row"{% endif %}>
                        <td><strong>{{ r.label|escape }}</strong><div class="av-note">#{{ r.id }} · {{ r.archive_count }} {_ file(s) _}{% if r.data_month %} · {{ r.data_month|escape }}{% elseif r.base_month %} · {_ Base: _} {{ r.base_month|escape }}{% endif %}{% if r.coverage %} · {{ r.coverage|join:", "|escape }}{% endif %}</div></td>
                        <td>{% include "_address_verify_release_status.tpl" release=r %}{% if r.error %}<p class="text-danger av-import-error">{{ r.error|escape }}</p>{% endif %}</td>
                        <td class="av-number">{% if not r.row_count and r.locality_count and r.status == "ready" %}{_ ZIP/city only _}{% else %}{{ r.row_count }}{% endif %}</td><td class="av-number">{{ r.locality_count }}</td>
                        {% if status.can_manage %}<td><div class="av-actions">
                            {% if r.status == "draft" or r.status == "failed" %}{% button class="btn btn-default btn-sm" text=_"Import" postback={import id=r.id} delegate=`mod_address_verify` %}{% endif %}
                            {% if r.status == "ready" and not r.is_active %}{% button class="btn btn-primary btn-sm" text=_"Activate" postback={activate id=r.id} delegate=`mod_address_verify` %}{% endif %}
                            {% if not r.is_active and r.status != "queued" and r.status != "importing" %}{% button class="btn btn-default btn-sm" text=_"Delete" action={confirm text=_"Delete this inactive dataset and its uploaded archives?" postback={delete id=r.id} delegate=`mod_address_verify`} %}{% endif %}
                            {% if r.is_active %}<span class="av-muted">{_ In use _}</span>{% endif %}
                        </div></td>{% endif %}
                    </tr>
                {% empty %}<tr><td colspan="{% if status.can_manage %}5{% else %}4{% endif %}" class="av-table-empty">{_ No releases yet. _}</td></tr>{% endfor %}</tbody>
            </table>
        </div>
        <p class="av-note">{_ Imports run in the background. Refresh to see the latest counts and status. _}</p>
    </section>
    {% if status.can_manage %}
    <details class="widget av-panel av-download-help">
        <summary>{_ Model API examples _}</summary>
        <p>{_ Calls require an authenticated user with use.mod_address_verify permission. Address checks use the active local dataset. _}</p>
        <h4>{_ JavaScript: check an address _}</h4>
        <p class="av-note">{_ Use Cotonic from a Zotonic page. The address is sent to this server, not an external API. _}</p>
        <pre><code>const response = await cotonic.broker.call(
    "bridge/origin/model/address_verify/post/check",
    {
        street_1: "31 Kettle Crek Lane",
        street_2: "",
        city: "Monroe",
        state: "CT",
        postcode: "06468",
        country: "us"
    }
);

if (response.payload.status === "ok") {
    const result = response.payload.result;
    // result.status, result.can_apply, result.suggested
} else {
    const error = response.payload.error;
}</code></pre>
        <h4>{_ Complete result example (JSON) _}</h4>
        <p class="av-note">{_ For the typo above, a single matching reference range could return this result. The release metadata and ZIP+4 are illustrative; actual values depend on the active dataset. This JSON object is available as response.payload.result. _}</p>
        <pre><code>{
    "status": "suggested",
    "suggested": {
        "city": "MONROE",
        "country": "us",
        "postcode": "06468-1234",
        "state": "CT",
        "street_1": "31 KETTLE CREEK LN",
        "street_2": ""
    },
    "can_apply": true,
    "provider": "zip_codes_com",
    "match_level": "address_range",
    "score": 92,
    "dataset": {
        "id": 7,
        "label": "December 2026",
        "coverage": [
            "CT"
        ],
        "data_month": "2026-12",
        "activated": "2026-12-05T02:15:00Z"
    },
    "changes": [
        {
            "field": "postcode",
            "from": "06468",
            "to": "06468-1234"
        },
        {
            "field": "street_1",
            "from": "31 KETTLE CREK LANE",
            "to": "31 KETTLE CREEK LN"
        }
    ],
    "warnings": [],
    "candidates": [
        {
            "address": {
                "city": "MONROE",
                "country": "us",
                "postcode": "06468-1234",
                "state": "CT",
                "street_1": "31 KETTLE CREEK LN",
                "street_2": ""
            },
            "score": 92,
            "changes": [
                {
                    "field": "postcode",
                    "from": "06468",
                    "to": "06468-1234"
                },
                {
                    "field": "street_1",
                    "from": "31 KETTLE CREK LANE",
                    "to": "31 KETTLE CREEK LN"
                }
            ],
            "warnings": []
        }
    ]
}</code></pre>
        <p class="av-note">{_ Changes compare the suggestion with normalized input. Scores are ranking heuristics, not probabilities. Up to five candidates are returned, each with its own address, score, changes and warnings. Do not rely on the order of changes. Early validation results can contain only status and can_apply. _}</p>
        <h4>{_ Check an address stored on a resource _}</h4>
        <p class="av-note">{_ Select address, mail or billing. The resource and all selected address fields must be visible to the caller. Checks return suggestions without changing the resource. _}</p>
        <pre><code>const response = await cotonic.broker.call(
    "bridge/origin/model/address_verify/post/check_rsc",
    { id: 123, address_type: "billing" }
);</code></pre>
        <p class="av-note">{_ In a template, use the resource ID and the same selector: _}</p>
        <pre><code>&#123;% with m.address_verify.check_rsc[id].billing as result %&#125;
    &#123;&#123; result.status|escape &#125;&#125;
&#123;% endwith %&#125;</code></pre>
        <p class="av-note">{_ Missing or inaccessible resources return eacces. Invalid selectors return badarg. Empty fields do not fall back to another address type. _}</p>
        <h4>{_ JavaScript: check availability _}</h4>
        <pre><code>const response = await cotonic.broker.call(
    "bridge/origin/model/address_verify/get/available",
    {}
);
const available = response.payload.status === "ok"
    &amp;&amp; response.payload.result === true;</code></pre>
        <h4>{_ Zotonic templates _}</h4>
        <p class="av-note">{_ Pass an address map with the same keys as the JavaScript example. Escape values when displaying them. _}</p>
        <pre><code>&#123;% if m.address_verify.available %&#125;
    &#123;% with m.address_verify.check::address as result %&#125;
        &#123;&#123; result.status|escape &#125;&#125;
    &#123;% endwith %&#125;
&#123;% endif %&#125;</code></pre>
        <p class="av-note">{_ Results include status, can_apply, suggested, changes and warnings when available. Only apply a correction when can_apply is true. This checks address ranges, not individual delivery points. _}</p>
        <p class="av-note">{_ Errors: eacces means permission denied; badarg means a missing or invalid address payload; unavailable means no active dataset is available. Dataset administration requires use.mod_admin_config permission. _}</p>
    </details>
    {% endif %}
    {% endwith %}
    {% else %}<p class="alert alert-warning">{_ Address verification permission is required. _}</p>{% endif %}
</div>
{% javascript %}
    const protocol = document.getElementById("download-protocol");
    if (protocol) {
        const syncProtocol = () => {
            document.getElementById("download-ftp-warning").hidden = protocol.value !== "21";
            document.getElementById("download-tls-field").hidden = protocol.value !== "990";
            document.getElementById("download-key-field").hidden = !["222", "22"].includes(protocol.value);
        };
        protocol.addEventListener("change", syncProtocol);
        syncProtocol();
    }

    const releaseSelect = document.getElementById("address-release");
    const syncReleaseName = () => {
        const isNewRelease = releaseSelect.value === "0";
        document.getElementById("address-name-field").hidden = !isNewRelease;
        document.getElementById("address-label").disabled = !isNewRelease;
        document.getElementById("address-label").required = isNewRelease;
    };
    if (releaseSelect) {
        releaseSelect.addEventListener("change", syncReleaseName);
        syncReleaseName();
    }

    // Keep folder documentation and empty housekeeping files out of the upload
    // worker. The server independently checks file types, sizes and permissions.
    const datasetPickers = [document.getElementById("address-file"), document.getElementById("address-folder")].filter(Boolean);
    datasetPickers.forEach(input => input.addEventListener("change", () => {
        const selected = Array.from(input.files);
        const datasets = selected.filter(file => /\.(zip|csv)$/i.test(file.name) && file.size > 0);
        const transfer = new DataTransfer();
        datasets.forEach(file => transfer.items.add(file));
        input.files = transfer.files;
        datasetPickers.filter(other => other !== input).forEach(other => { other.value = ""; });
        const status = document.getElementById("address-selection-status");
        status.textContent = datasets.length + " " + status.dataset.selectedLabel + "; " +
            (selected.length - datasets.length) + " " + status.dataset.skippedLabel;
    }));
{% endjavascript %}
{% endblock %}
