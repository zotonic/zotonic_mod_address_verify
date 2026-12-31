#!/usr/bin/env bash
# Run unit and integration checks in Zotonic's isolated test sandbox.
set -euo pipefail
cd "$(dirname "$0")/../../.."
build_dir=$(mktemp -d "${TMPDIR:-/tmp}/address-verify-ci.XXXXXX")
trap 'rm -rf "$build_dir"' EXIT
export ERL_LIBS="$PWD/_build/default/lib"
export ZOTONIC="$PWD"
export ADDRESS_VERIFY_CI=1

# Do not inherit a developer's listener settings or conflict with a running node.
# These tests use model calls and loopback FTP and SFTP servers, not HTTP/MQTT.
export ZOTONIC_CONFIG_DIR="$build_dir/config"
export ZOTONIC_DATA_DIR="$build_dir/data"
export ZOTONIC_LOG_DIR="$build_dir/log"
export ZOTONIC_SECURITY_DIR="$build_dir/security"
mkdir -p "$ZOTONIC_CONFIG_DIR" "$ZOTONIC_DATA_DIR" "$ZOTONIC_LOG_DIR" "$ZOTONIC_SECURITY_DIR"
cat > "$ZOTONIC_CONFIG_DIR/zotonic.config" <<'CONFIG'
[{zotonic, [
    {environment, test},
    {listen_port, none}, {ssl_listen_port, none},
    {smtp_listen_ip, none},
    {mqtt_listen_port, none}, {mqtt_listen_ssl_port, none}
]}].
CONFIG
printf '[].\n' > "$ZOTONIC_CONFIG_DIR/erlang.config"

erlc +debug_info -I apps -I apps_user -o "$build_dir" \
    apps_user/zotonic_mod_address_verify/src/*.erl \
    apps_user/zotonic_mod_address_verify/src/models/*.erl \
    apps_user/zotonic_mod_address_verify/src/support/*.erl \
    apps_user/zotonic_mod_address_verify/test/*.erl

# The stock test discovery only scans apps/, so include this user module explicitly.
erl -pa "$PWD"/_build/default/lib/*/ebin -pa "$PWD"/_build/default/checkouts/*/ebin -pa "$build_dir" \
    -sname zotonic001_testsandbox -sasl errlog_type error -s zotonic -noshell \
    -eval 'spawn(fun() -> receive after 600000 ->
        io:format(standard_error, "Address verification CI timed out~n", []), halt(1)
        end end),
        Files = filelib:wildcard("apps_user/zotonic_mod_address_verify/test/*_tests.erl"),
        Tests = [list_to_atom(filename:basename(F, ".erl")) || F <- Files],
        zotonic:runtests([address_verify_ci_sandbox_tests |
            Tests -- [address_verify_ci_sandbox_tests]]).'
