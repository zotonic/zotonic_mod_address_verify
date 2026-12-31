# Local US address verification

A Zotonic module using downloaded Zip-Codes.com **ZIP+4 Standard** CSV data and
its companion ZIP/city database. All address lookup and fuzzy matching runs in
Erlang and PostgreSQL. Only reference-data downloads contact the supplier.
No external address API or supplier executable is used.

To share one dataset across multiple websites, run this module on the
[addressverify](https://github.com/zotonic/addressverify) Zotonic site.
On each calling website, install
[`zotonic_mod_address_verify_client`](https://github.com/zotonic/zotonic_mod_address_verify_client)
and configure it with that website’s own OAuth2 key.

## Setup

1. Install this application in `apps_user` and compile Zotonic.
2. Enable `mod_address_verify` on the intended site. The database role must be
   able to install `pg_trgm` in `public` (or have a DBA install it first).
3. Open **System → Address verification** (`/admin/address-verification`).
4. Name a release with its supplier publication date. Upload all required state
   archives and matching full ZIP/city database into that same draft. With
   `mod_fileuploader` enabled, select multiple files or a complete folder (including
   subfolders); otherwise upload one ZIP or CSV at a time. Enter the full dataset’s
   publication month in **Full dataset base month**. Documentation/empty files are
   skipped. Do not select both ZIP archives and their extracted CSV copies.
5. Click **Import**. Refresh to see row counts and status. Review coverage before
   clicking **Activate**. All files in a folder selection belong to one draft.

The public sample is old, partial data for development only. It must not be used
for operational checks. The first implementation was exercised on `zotonicwww2`
with 48,188 sample ranges and 158 localities, not a licensed national release.
The purchased archive layout and national import/lookup performance still need
validation with the licensed data.

## Imports and storage

CSV records are imported in batches of 1,000 directly from a bounded ZIP stream.
State CSV entries are **not extracted to disk** or loaded completely into memory.
Compressed input is read in at most 64 KiB chunks; OTP `zlib:safeInflate/2` bounds
expanded output even at very high compression ratios. The database consumer runs
synchronously, so a slow insert pauses decompression rather than queuing data.
Uncompressed CSV uploads use the same incremental parser.

ZIP files can contain nested ZIPs (two levels). Only nested ZIP entries are
spooled to temporary files, still in their compressed archive form, so their
central directories can be read. Their CSV contents are streamed as well.
Executable files, spreadsheets and PDF documentation are ignored. Path traversal, unsupported file types,
oversized files and malformed records are rejected. Stored and deflated entries,
including ZIP data descriptors, are supported. Each fully consumed entry must
match its declared uncompressed size and CRC, and reach the deflate end marker.
A corrupt/truncated stream fails the staging release even if some batches have
already been inserted; active data is unchanged. Limits: 4 GiB per archive
or entry, 2,000 entries per ZIP, 40 GiB cumulative expanded data per outer ZIP,
64 KiB per CSV record, 1,000 dataset files per selection. Site upload ACL/size
limits also apply to the chunked uploader. Temporary nested-archive directories are removed afterward.
Uploaded archives stay in the site’s private `files/address_verify` directory.
They are not registered as public media.

Supported range headers include `ZipCode`, `UpdateKey`, `Action`, `RecordType`,
`StName`, direction/suffix fields, primary and secondary number ranges,
`Plus4Low`, `Plus4High`, `PreferredLastLineKey`, `State`, `UrbanizationKey`.
Locality CSVs require `ZipCode`, `City`, `State`, `CityStateKey`; aliases use
`CityAliasName`. If supplied, `MailingName=N` excludes an alias from matching.
Standard aliases are used as input search hints; suggestions use the range’s
linked canonical city. `CityType` is a facility classification, not a mailing
acceptance flag (see the [supplier data dictionary](https://www.zip-codes.com/zip-code-database-technical-specs.asp)). Column order is arbitrary. UTF-8/BOM, quoted
commas/newlines and CRLF are supported. Full releases require `Action=A`;
dated Standard update files support ordered add/delete transactions as described below.

Each release uses separate PostgreSQL partitions. Duplicate update keys,
missing locality links and empty range datasets prevent activation. Imports
never modify the active partitions; activation changes the active release in
one transaction. Lookups pin that release while retrieving candidates.
Interrupted persistent tasks restart the import from retained uploads; explicit
failures can be retried with **Import**. There are no mid-file checkpoints.
Long tasks send a heartbeat while downloading/indexing. Other pivot tasks on
the site may wait for a long import to finish.

## Release retention and rollback

After each manual or automatic activation, a background task keeps the active
release and the most recently active release. Choose **Activate** on the
release marked **Rollback available** to switch back. The release you just
switched away from becomes the new rollback copy.

Cleanup also runs daily, even when automatic downloads are disabled. It drops
older activated releases and their PostgreSQL partitions and indexes. A
persistent task removes their ZIP and CSV files after the database transaction
commits. Shared files stay in place while another release references them.

Drafts, queued and running imports, failed releases and releases awaiting their
first activation are preserved for review. Delete unwanted inactive releases
manually. Allow space for three datasets during an update (active, rollback and
staging), plus source archives, temporary files and PostgreSQL WAL. Index
creation can take up to six hours.

## Ordered monthly update files

ZIP+4 Standard transaction files must retain the supplier name
`YYYY-MM-ZIP4-Update-Standard.csv` (or ZIP archives containing that CSV).
The importer orders these by publication month, independently of picker order
or ZIP entry order. Months must be consecutive and unique. Within each file,
`Action=D` deletes by `UpdateKey` and `Action=A` inserts, preserving the original
record order, including delete/add replacements of the same key. Missing delete
keys and duplicate additions fail the import instead of hiding a base mismatch.
See the [supplier transaction specification](https://www.zip-codes.com/zip-plus-4-database-technical-specs.asp).

A selection can contain a full base dataset plus its subsequent updates; enter
the base publication month explicitly. An update-only selection copies the active
release, whose recorded month must immediately precede the first update. Older
releases imported without a month cannot serve as an update base: import a dated
full release first. Retries rebuild the staging partitions from retained inputs.
No update changes the active partitions; review and activate the completed release.

Supply the matching **full** ZIP/city CSV for the final month when localities
change. Without one, update-only imports retain the base localities and fail
validation if an updated range references a missing city. Locality transaction
files are rejected; only ZIP+4 Standard transactions are supported. Full state
files with an unknown publication month may still be imported alone, but cannot
be used as a dated base for later incremental updates.

## Automatic updates (recommended SFTP setup)

In **ZIP-Codes.com updates**, enter the provisioned username and password.
For SFTP, the SHA256 server fingerprint is optional. Obtain it through a trusted channel
from ZIP-Codes.com or your server administrator. If you leave it blank, SSH
checks the host key against `address_verify/ssh/known_hosts` in the site’s
files directory. For port 222, provision the verified key for
`[ftp.zip-codes.com]:222`. Unknown host keys are rejected.

Credentials use Zotonic’s secret configuration storage. The form never
returns the saved password. Leaving the password empty keeps it for the same
username. All connection fields opt out of 1Password autofill.

The supplier hostname is fixed to `ftp.zip-codes.com` for browser-configured
connections. Defaults follow the [supplier’s connection guide](https://www.zip-codes.com/learn-about/ftp-services-provided-by-zip-codes-com.asp):

| Protocol | Port | Connection |
| --- | --- | --- |
| SFTP | 222 | ECDSA host key, recommended default |
| FTPS | 990 | Implicit TLS with certificate and hostname verification |
| SFTP | 22 | Legacy SSH server, allows `ssh-dss` when supported by the runtime |
| FTP | 21 | Unencrypted, including credentials |

Select the protocol and port together. Changing the protocol keeps the saved
password when the username stays the same. A failed secure connection never
falls back to FTP. On port 222 we use SFTP v3 for reliable directory listings.

Use **Test connection** after saving. For an unknown SSH host key or a
self-signed FTPS certificate, compare the SHA256 fingerprint with ZIP-Codes.com
through a trusted channel. **Accept, save and test** pins that identity and
runs the dataset check. Cancel leaves the settings unchanged. A changed pin
requires explicit removal before you can review a replacement.

FTPS uses normal certificate and hostname checks unless you pin the exact
certificate with `tls_fingerprint`. This allows the supplier’s self-signed
certificate even when the certificate name differs from the FTP hostname.
The SSH host key and the TLS certificate are stored separately.

The default folders are `/ZIP-4` and `/ZIP-STANDARD`. FTP and FTPS
use [ftpfilez](https://github.com/mworrell/ftpfilez) for directory listings,
SIZE/MDTM metadata and streamed binary downloads. Use an updated checkout
in Zotonic’s `_checkouts/ftpfilez` with `ftpfilez_ftps:list/2`, `stat/2` and
`stream_path/3`. These APIs are newer than 2.4.1.
For server-managed connections use `protocol => ftps, port => 990` or
`protocol => ftp, port => 21` with `password` instead of an SSH key.

Adjust the folders under **Connection folders and port** to match your welcome
email. No list of 62 URLs or external cron job is needed. Click **Save connection
and schedule**, **Test connection**, then **Download / update now**.
The connection test lists and validates the current release without downloading it.

The live panel shows the current file and the number completed. During SFTP,
FTP and FTPS transfers the bar measures compressed bytes. Downloaded MB and
speed use decimal units. The estimated time remaining uses up to 30 seconds
of recent throughput and covers the download only. Import progress counts
CSV files separately, followed by indexing and validation.

The first imported national release waits for manual review and activation;
compare counts with the emailed supplier manifest. Email manifests are not
fetched or parsed automatically.

If the ZIP+4 folder is absent, inaccessible or contains no ZIP+4 files,
the dashboard reports this and downloads continue with the current ZIP/city
database. A partial set of state files still fails validation. Switching
between ZIP/city and street coverage needs manual activation. Once ZIP+4
access is granted, **Download / update now** can fetch the full release
even if this month’s ZIP/city file has already been imported.

With ZIP/city data alone, the API checks the five-digit ZIP, state and city
or acceptable mailing alias. It returns `match_level: "zip_city"` with
`zip_city_match` or `not_found`. The street, unit and ZIP extension remain
unchecked. The result always has `can_apply: false`.

Discovery scans the two folders and up to two subfolder levels. Full state files
must match `ZIP4-XX.zip`/`.csv` (optional `-STANDARD` suffix), covering all 62
state/territory codes. The companion is
`zip-codes-database-STANDARD-csv.zip` or `zip-codes-database-STANDARD.csv`.
Compressed copies are preferred. Ambiguous duplicate copies or missing files
stop the job. Full state and companion files must have current-month server
modification dates; file sizes and modification timestamps are checked again
after each transfer. Keep the saved paths directed at current-release folders.

After initial activation, a dated nationwide dataset uses all consecutive
`YYYY-MM-ZIP4-Update-Standard.zip`/`.csv` files through the current month,
plus the current full ZIP/city companion. Missing deltas (including expired
supplier history), undated bases or partial-state bases trigger a full national
download instead. The importer streams the ZIP CSVs, validates the complete
staging dataset and then switches releases. Later releases auto-activate only
when the active release has not changed during download, coverage is unchanged
and the range count is at least 90% of the previous release. Otherwise they wait
for manual review. Active partitions are never modified in place.

A persistent task schedules downloads for **02:00 UTC on the 5th**, with daily
retries at 02:00 UTC until a release imports successfully. Saving the schedule
queues the task immediately; the daily Zotonic tick recreates it if missing. Manual downloads can run before the 5th.
**Rebuild full release** bypasses the monthly skip and retrieves all state files
again, for example after a supplier republication. It always requires manual
activation. SHA256 digests avoid repeated unchanged imports during normal checks.
Keep space for retained compressed archives, active/staging partitions and WAL.

### Server-managed connections and existing installations

A trusted site `mod_address_verify.download` map overrides the UI connection;
its password is never exposed by the address-verification model. For key-based
SFTP authentication or centrally managed settings use:

```erlang
{mod_address_verify, [
    {download, #{
        source => zip_codes,
        protocol => sftp,
        host => <<"ftp.zip-codes.com">>, port => 222,
        user => <<"ACCOUNT">>,
        user_dir => <<"/private/path/to/ssh-directory">>,
        range_dir => <<"/ZIP-4">>,
        city_dir => <<"/ZIP-STANDARD">>
    }}
]}.
```

Provision verified `known_hosts` and the account’s private key in `user_dir`, or
set `fingerprint` to the verified SHA256 fingerprint and `password` in protected
configuration. Unknown host keys are never accepted automatically.
Subscription data use remains subject to your purchased licence. No supplier code or external address API runs.

Legacy `protocol => https` or `protocol => sftp` maps with explicit `files` lists
remain supported when `source => zip_codes` is absent. HTTPS additionally needs
exact allowed `hosts` and optionally an `authorization` header; redirects are
not followed. `{YYYY}` and `{MM}` in explicit paths expand to the current UTC
month. Legacy transfers do not discover or verify the 62-file national set.

The new workflow has local FTP and SFTP protocol and planning tests. The purchased
account’s actual folder layout, fingerprints and complete national performance
still need validation using the licensed data.

## Matching API and limits

Trusted Erlang callers use:

```erlang
m_address_verify:check(#{
    <<"street_1">> => <<"31 Kettle Crek Lane">>,
    <<"street_2">> => <<>>,
    <<"city">> => <<"Monroe">>, <<"state">> => <<"CT">>,
    <<"postcode">> => <<"06468">>, <<"country">> => <<"us">>
}, Context).
```

The model API requires an authenticated context with `use.mod_address_verify`:

- `model/address_verify/get/available` returns whether local data is active.
- `model/address_verify/post/check` checks the address map in the message payload.
- `model/address_verify/get/check` accepts the same payload for template use.

For example, from a Zotonic page:

```javascript
const response = await cotonic.broker.call("bridge/origin/model/address_verify/post/check", {
    street_1: "31 Kettle Crek Lane", street_2: "",
    city: "Monroe", state: "CT", postcode: "06468", country: "us"
});
// response.payload contains Zotonic’s result/error envelope.
```

When `response.payload.status` is `"ok"`, `response.payload.result` contains
the verification result. For the typo above, a single matching reference range
could produce this complete JSON result. The release metadata and ZIP+4 are
illustrative; actual values depend on the active dataset.

```json
{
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
}
```

`changes` compares the suggestion with normalized input, so `from` values are
uppercase and whitespace-normalized. Do not rely on the order of `changes`.
Up to five candidates are returned, each with its own address, score, changes
and warnings. Scores are ranking heuristics, not probabilities. Only apply a
correction when `can_apply` is true. Early validation results can contain only
`status` and `can_apply`.

Templates can use `m.address_verify.available` and
`m.address_verify.check::address`, where `address` is a map with the same keys.
Unauthorized calls return `eacces`; missing or non-map check payloads return
`badarg`. Prefer POST for browser address checks so addresses are not put in URLs.
The admin page and dataset status require `use.mod_address_verify`. Uploads,
connection settings and release management also require `use.mod_admin_config`
and a writable context. Users without configuration permission see only release
information and automatic-update health (disabled, setup needed, failed, in
progress, awaiting activation, waiting for the monthly window, overdue, or up
to date). Health uses the last successful import month and the active dataset
month, with the update window starting on the fifth UTC. Detailed import errors and connection
settings are omitted from their status response.
The status also shows the last successful downloaded-data import time and the
next scheduled date and time read from the persistent task queue. Times are
displayed in the site timezone; execution can be delayed by downtime or a busy
queue. Disabling updates removes the scheduled task. Failed attempts and connection tests do not
replace the successful-import timestamp. Older imports without a recorded
timestamp retain their publication month but show no success time.
Resource addresses can also be checked without sending the fields separately:

```javascript
const response = await cotonic.broker.call("bridge/origin/model/address_verify/post/check_rsc", {
    id: 123,
    address_type: "billing"
});
```

Select `address`, `mail` or `billing` to read the corresponding `address_*`,
`mail_*` or `billing_*` fields (`street_1`, `street_2`, `city`, `state`,
`postcode`, `country`). Templates use `m.address_verify.check_rsc[id].billing`;
the GET model path is `address_verify/get/check_rsc/123/billing`. Erlang callers
use `m_address_verify:check_rsc(Id, billing, Context)`.

All resource-check entry points enforce the module permission, resource
visibility and visibility of every selected address property. This includes
private billing fields. Missing or inaccessible resources return `eacces`;
invalid selectors return `badarg`. Checks do not modify resources or fall back
to a different address type when fields are empty. Results have the same shape
as a check of an address map.

Trusted Erlang callers must
perform their own resource ACL checks. Lookup parameters are not logged by this
module on SQL failures; infrastructure-level database query logging is outside
its control.

A ZIP (including one-digit substitutions and adjacent swaps) narrows the search.
An independent city/state branch tolerates a wrong ZIP or a missing ZIP. Street
and city aliases use PostgreSQL trigram candidate retrieval and Erlang edit
distance, including single adjacent transpositions. These ZIP variants are typo
candidates, not geographic neighbours. Number ranges/parity and direction tokens
must agree. Candidate limits or query timeouts fail conservatively.

Results include `status`, `can_apply`, `suggested`, `changes`, `warnings`,
`candidates`, `provider`, `match_level` and `dataset`, when available. Statuses
include `matched`, `suggested`, `ambiguous`, `incomplete`, `not_found` and
`unsupported_country`; unavailable data returns `{error,unavailable}`. Scores
are ranking heuristics, not probabilities. Only strong, distinct suggestions
without warnings allow application. An exact ZIP+4 is returned only when the
reference row supplies a single code. Otherwise only ZIP5 is suggested.

This is an **address-range check, not USPS DPV or CASS certification**. It cannot
confirm that a particular delivery point exists. Missing/unverified units and
Puerto Rico urbanizations require review. PO boxes are parsed; rural routes,
military formats and complex house-number ranges are not comprehensively
supported. Alphanumeric numbers only match identical range endpoints. No house
number is guessed. Results outside imported coverage cannot be verified.

## Tests

GitHub Actions runs on pushes and pull requests to `main`, and can also be
started manually. The workflow follows the other standalone Zotonic modules:
check out Zotonic master, place this module under `apps_user`, build with OTP
28.5, and use PostgreSQL 16 for the isolated test site. It runs unit tests and
integration checks for schema upgrades, import isolation, ordered deltas, ZIP
integrity, local FTP and SFTP, scheduling, resource privacy and page permissions, followed
by umbrella xref and Dialyzer. No supplier account or licensed data is needed.

After compiling Zotonic, run the same suite from the umbrella checkout:

```sh
ZOTONIC_DBHOST=localhost apps_user/zotonic_mod_address_verify/test/run-ci.sh
```

The runner uses temporary configuration and data directories and disables its
HTTP, SMTP and MQTT listeners, so it can coexist with a development node. Its
test node uses `zotonic_site_testsandbox`; do not run two sandbox runners at once.
Database connection settings follow Zotonic’s `ZOTONIC_DB*` environment variables.

For standalone unit checks, compile Zotonic and run `address_verify_tests`,
`address_verify_supplier_tests` and `address_verify_zip_tests` with EUnit and
application beams on the code path. Tests cover normalization, fuzzy ZIP/street matches, ranges/parity,
directions, units, ambiguity, CSV parsing, ZIP path safety, binary upload paths,
ACL refusal and update planning. Browser testing also exercises
upload, queued import and correction display on `zotonicwww2`.

For the explicit failure-isolation integration check, compile
`test/address_verify_integration_tests.erl` and call
`address_verify_integration_tests:run(z_acl:sudo(z:c(zotonicwww2)))`.
Integration fixtures accept `zotonicwww2`, or `zotonic_site_testsandbox` when
`ADDRESS_VERIFY_CI=1`. They refuse other sites and clean up their own fixtures.

## License

Copyright 2026 Marc Worrell.

This module is licensed under the **Apache License, Version 2.0**
(`Apache-2.0`). See [LICENSE](LICENSE) for the full license text.

ZIP-Codes.com datasets are not included and remain subject to their own supplier
license.
