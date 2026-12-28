#!/usr/bin/env bash
# Reproduce: a rolling channel plus mise.lock.
#
# Everything runs in a temporary directory with isolated mise state, so the
# caller's mise installation and this repository are left untouched.
# [PASS] means the behaviour described in README.md was observed.
# Exit status: 0 = problem reproduced, 1 = an assertion did not hold
# (for example because the problem is fixed), 2 = setup error.
# Set REPRO_KEEP_TMP=1 to keep the temporary directory and its logs.
set -u
set -o pipefail
exec </dev/null

repo_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)

mise_bin=$(command -v mise || true)
if [ -z "$mise_bin" ]; then
    echo "error: mise is not on PATH" >&2
    exit 2
fi
# Prefer the system python3: resolving python3 through a mise shim can
# require trusting this repository's mise.toml, which is only a fixture.
if [ -x /usr/bin/python3 ]; then
    python_bin=/usr/bin/python3
else
    python_bin=$(command -v python3 || true)
fi
if [ -z "$python_bin" ]; then
    echo "error: python3 is required to serve the assets" >&2
    exit 2
fi

# Scrub inherited mise/XDG settings so nothing redirects state or changes
# the experiment; setup_phase sets the values this script wants.
for var in $(compgen -e MISE_); do unset "$var"; done
unset XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME XDG_STATE_HOME GITHUB_TOKEN

tmp=$(mktemp -d "${TMPDIR:-/tmp}/mise-rolling-lockfile-repro.XXXXXX") || exit 2
tmp=$(cd "$tmp" && pwd)
server_pid=""
# shellcheck disable=SC2329 # invoked via the EXIT trap below
cleanup() {
    if [ -n "$server_pid" ]; then
        kill "$server_pid" 2>/dev/null || true
        wait "$server_pid" 2>/dev/null || true
    fi
    if [ "${REPRO_KEEP_TMP:-}" = "1" ]; then
        echo "kept temporary directory: $tmp"
    else
        rm -rf "$tmp"
    fi
}
trap cleanup EXIT

failures=0
pass() { echo "[PASS] $1"; }
fail() { echo "[FAIL] $1"; failures=$((failures + 1)); }
step() { echo; echo "== $1"; }
show() { sed 's/^/    /' "$1"; }

# Serve assets/ on a free localhost port. This stands in for the publisher's
# download server. The port is chosen at runtime, so repro.sh passes the
# base URL (and the channel file's path, since hooks cannot locate the
# copied plugin) to the plugin through the environment.
port=$("$python_bin" -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
"$python_bin" -m http.server "$port" --bind 127.0.0.1 \
    --directory "$repo_dir/assets" >"$tmp/server.log" 2>&1 &
server_pid=$!
export REPRO_ASSET_BASE_URL="http://127.0.0.1:$port"
ready=0
for _ in {1..50}; do
    if "$python_bin" -c 'import sys, urllib.request; urllib.request.urlopen(sys.argv[1], timeout=1)' \
        "$REPRO_ASSET_BASE_URL/repro-tool-1.tar.gz" 2>/dev/null; then
        ready=1
        break
    fi
    sleep 0.1
done
if [ "$ready" != "1" ]; then
    echo "error: asset server did not start" >&2
    show "$tmp/server.log" >&2
    exit 2
fi

echo "mise version: $("$mise_bin" --version 2>/dev/null)"
echo "asset server: $REPRO_ASSET_BASE_URL"

# Point mise at fresh state under $tmp/<name> and copy the project there.
setup_phase() {
    local name=$1
    local project="$tmp/$name/project"
    mkdir -p "$project" "$tmp/$name/home" || exit 2
    cp "$repo_dir/mise.toml" "$project/" || exit 2
    cp -R "$repo_dir/plugin" "$project/" || exit 2
    printf '1\n' >"$project/plugin/channel.txt" || exit 2
    export HOME="$tmp/$name/home"
    export MISE_DATA_DIR="$tmp/$name/data"
    export MISE_CACHE_DIR="$tmp/$name/cache"
    export MISE_CONFIG_DIR="$tmp/$name/config"
    export MISE_STATE_DIR="$tmp/$name/state"
    export MISE_TRUSTED_CONFIG_PATHS="$project"
    export REPRO_CHANNEL_FILE="$project/plugin/channel.txt"
    cd "$project" || exit 2
}

# The channel moves: flip the copy's channel file, and drop the cache the
# way it would eventually expire after an upstream channel moves.
move_channel() {
    printf '2\n' >plugin/channel.txt || exit 2
    rm -rf "$MISE_CACHE_DIR"
    echo "    channel now points at asset 2; mise cache dropped"
}

tool_version() {
    "$mise_bin" exec -- repro-tool 2>/dev/null
}

asset1_sha256=d5bb0d01d6a13337c38fe83cee55797c5a95d38ea29fbde87a8dfa55fe159bae
asset2_sha256=15bc8498d23f22e6025b6ec31200cb88ffd2317380bb0b92295a188fddc23ade

step "Lockfile case: install nightly while the channel points at asset 1"
setup_phase lockfile
if "$mise_bin" install >"$tmp/install1.log" 2>&1 \
    && [ "$(tool_version)" = "repro-tool 1" ]; then
    pass "installed repro-tool 1 via the nightly channel"
else
    fail "initial install"
    show "$tmp/install1.log"
fi

if "$mise_bin" lock >"$tmp/lock1.log" 2>&1 \
    && grep -q '^version = "nightly"$' mise.lock \
    && grep -q 'platforms\.' mise.lock \
    && grep -q "repro-tool-1.tar.gz" mise.lock \
    && grep -q "sha256:$asset1_sha256" mise.lock; then
    pass "mise.lock records asset 1's URL and checksum under version \"nightly\""
else
    fail "mise.lock does not record asset 1"
    show "$tmp/lock1.log"
fi
sed -n '1,12p' mise.lock | sed 's/^/    /'
cp mise.lock "$tmp/mise.lock.stale" || exit 2

step "The channel moves to asset 2"
move_channel
if "$mise_bin" outdated >"$tmp/outdated.log" 2>&1 \
    && grep -q '^repro-tool' "$tmp/outdated.log"; then
    pass "mise outdated reports repro-tool, so mise sees the channel move"
else
    fail "mise outdated does not report repro-tool"
    show "$tmp/outdated.log"
fi
show "$tmp/outdated.log"

step "No mise lock form refreshes the stale entry"
refresh_ok=1
for cmd in "lock" "lock --bump" "lock repro-tool" "lock --bump repro-tool" \
    "lock repro-tool@nightly"; do
    # shellcheck disable=SC2086
    if ! "$mise_bin" $cmd >"$tmp/refresh.log" 2>&1 \
        || ! cmp -s "$tmp/mise.lock.stale" mise.lock; then
        refresh_ok=0
        echo "    mise $cmd changed the entry or failed:"
        show "$tmp/refresh.log"
        diff "$tmp/mise.lock.stale" mise.lock | sed 's/^/    /' || true
    fi
done
if [ "$refresh_ok" = "1" ]; then
    pass "mise lock, --bump, and the tool-argument forms all leave the asset-1 entry unchanged"
else
    fail "a mise lock form refreshed the entry"
fi

step "mise upgrade installs asset 2 but leaves mise.lock stale"
if "$mise_bin" upgrade repro-tool >"$tmp/upgrade.log" 2>&1 \
    && [ "$(tool_version)" = "repro-tool 2" ] \
    && cmp -s "$tmp/mise.lock.stale" mise.lock; then
    pass "mise upgrade moved to asset 2; mise.lock still records asset 1"
else
    fail "mise upgrade with a lockfile"
    show "$tmp/upgrade.log"
fi

step "A forced reinstall fails and removes the working install"
"$mise_bin" install --force repro-tool@nightly >"$tmp/reinstall.log" 2>&1
reinstall_status=$?
grep -iE 'checksum|expected|actual' "$tmp/reinstall.log" | sed 's/^/    /' || show "$tmp/reinstall.log"
if [ "$reinstall_status" -ne 0 ] \
    && grep -qi 'checksum mismatch' "$tmp/reinstall.log" \
    && grep -q "Expected: $asset1_sha256" "$tmp/reinstall.log" \
    && grep -q "Actual:   $asset2_sha256" "$tmp/reinstall.log"; then
    pass "reinstall downloaded asset 2 and failed against asset 1's locked checksum"
else
    fail "reinstall did not fail with the expected checksum mismatch (exit $reinstall_status)"
fi
if [ -z "$(find "$MISE_DATA_DIR/installs" -name repro-tool -type f 2>/dev/null)" ]; then
    pass "no repro-tool install remains after the failed reinstall"
else
    fail "a repro-tool install survived the failed reinstall"
fi

step "Fresh install with the stale lockfile (another machine, CI)"
setup_phase fresh
cp "$tmp/mise.lock.stale" mise.lock || exit 2
move_channel
"$mise_bin" install --locked >"$tmp/fresh.log" 2>&1
fresh_status=$?
grep -iE 'checksum|expected|actual' "$tmp/fresh.log" | sed 's/^/    /' || show "$tmp/fresh.log"
if [ "$fresh_status" -ne 0 ] \
    && grep -qi 'checksum mismatch' "$tmp/fresh.log" \
    && grep -q "Expected: $asset1_sha256" "$tmp/fresh.log" \
    && grep -q "Actual:   $asset2_sha256" "$tmp/fresh.log"; then
    pass "fresh mise install --locked downloads asset 2 and fails against the locked checksum"
else
    fail "fresh install did not fail with the expected checksum mismatch (exit $fresh_status)"
fi

step "Recovery: delete the entry by hand, re-lock, install"
"$python_bin" - <<'PY' || exit 2
import pathlib
lines = pathlib.Path("mise.lock").read_text().splitlines(keepends=True)
kept, dropping = [], False
for line in lines:
    if line.startswith("["):
        dropping = line.startswith("[[tools.repro-tool]]") or line.startswith("[tools.repro-tool.")
    if not dropping:
        kept.append(line)
pathlib.Path("mise.lock").write_text("".join(kept))
PY
if "$mise_bin" lock >"$tmp/recovery-lock.log" 2>&1 \
    && grep -q "repro-tool-2.tar.gz" mise.lock \
    && grep -q "sha256:$asset2_sha256" mise.lock \
    && "$mise_bin" install >"$tmp/recovery-install.log" 2>&1 \
    && [ "$(tool_version)" = "repro-tool 2" ]; then
    pass "deleting the entry and re-running mise lock recovers; asset 2 installs"
else
    fail "recovery by deleting the entry"
    show "$tmp/recovery-lock.log"
    show "$tmp/recovery-install.log"
fi

step "Control case: without a lockfile, mise upgrade follows the channel"
setup_phase control
sed -i.bak 's/^lockfile = true$/lockfile = false/' mise.toml || exit 2
rm -f mise.toml.bak
grep -q '^lockfile = false$' mise.toml || exit 2
if "$mise_bin" install >"$tmp/control-install.log" 2>&1 \
    && [ "$(tool_version)" = "repro-tool 1" ] \
    && [ ! -e mise.lock ]; then
    pass "control: installed repro-tool 1, no mise.lock"
else
    fail "control: initial install"
    show "$tmp/control-install.log"
fi
move_channel
if "$mise_bin" upgrade repro-tool >"$tmp/control-upgrade.log" 2>&1 \
    && [ "$(tool_version)" = "repro-tool 2" ]; then
    pass "control: mise upgrade moved nightly from asset 1 to asset 2"
else
    fail "control: mise upgrade did not follow the channel"
    show "$tmp/control-upgrade.log"
fi

echo
if [ "$failures" -eq 0 ]; then
    echo "RESULT: reproduced. After the rolling channel moves, no mise lock"
    echo "form refreshes the entry, mise upgrade installs the new target"
    echo "but leaves mise.lock stale, and a fresh locked install then"
    echo "downloads the new target and fails against the old checksum."
    exit 0
else
    echo "RESULT: $failures assertion(s) did not hold; see [FAIL] lines above."
    exit 1
fi
