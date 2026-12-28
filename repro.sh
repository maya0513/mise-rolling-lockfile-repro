#!/usr/bin/env bash
# Reproduce: a rolling channel plus mise.lock.
#
# Everything runs in a temporary directory with isolated mise state, so the
# caller's mise installation and this repository are left untouched.
# Exit status is 0 when the problem reproduces exactly as described in
# README.md, and non-zero otherwise.
set -u
set -o pipefail

repo_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

mise_bin=$(command -v mise || true)
if [ -z "$mise_bin" ]; then
    echo "error: mise is not on PATH" >&2
    exit 2
fi
if [ -x /usr/bin/python3 ]; then
    python_bin=/usr/bin/python3
else
    python_bin=$(command -v python3 || true)
fi
if [ -z "$python_bin" ]; then
    echo "error: python3 is required to serve the assets" >&2
    exit 2
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/mise-rolling-lockfile-repro.XXXXXX")
server_pid=""
cleanup() {
    if [ -n "$server_pid" ]; then
        kill "$server_pid" 2>/dev/null || true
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
# download server; plugin/channel.txt decides which asset "nightly" means.
port=$("$python_bin" -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
"$python_bin" -m http.server "$port" --bind 127.0.0.1 \
    --directory "$repo_dir/assets" >"$tmp/server.log" 2>&1 &
server_pid=$!
export MISE_REPRO_ASSET_BASE_URL="http://127.0.0.1:$port"
ready=0
for _ in $(seq 1 50); do
    if "$python_bin" -c 'import sys, urllib.request; urllib.request.urlopen(sys.argv[1], timeout=2)' \
        "$MISE_REPRO_ASSET_BASE_URL/repro-tool-1.tar.gz" 2>/dev/null; then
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

unset MISE_GITHUB_TOKEN GITHUB_TOKEN
echo "mise version: $("$mise_bin" --version 2>/dev/null)"
echo "asset server: $MISE_REPRO_ASSET_BASE_URL"

# Point mise at fresh state under $tmp/<name> and copy the project there.
# Sets $project to the copy's path.
setup_phase() {
    local name=$1
    project="$tmp/$name/project"
    mkdir -p "$project" "$tmp/$name/home"
    cp "$repo_dir/mise.toml" "$project/"
    cp -R "$repo_dir/plugin" "$project/"
    export HOME="$tmp/$name/home"
    export MISE_DATA_DIR="$tmp/$name/data"
    export MISE_CACHE_DIR="$tmp/$name/cache"
    export MISE_CONFIG_DIR="$tmp/$name/config"
    export MISE_STATE_DIR="$tmp/$name/state"
    export MISE_TRUSTED_CONFIG_PATHS="$project"
    export MISE_REPRO_CHANNEL_FILE="$project/plugin/channel.txt"
    cd "$project" || exit 2
}

tool_version() {
    "$mise_bin" exec -- repro-tool 2>/dev/null
}

sha1=d5bb0d01d6a13337c38fe83cee55797c5a95d38ea29fbde87a8dfa55fe159bae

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
    && grep -q "repro-tool-1.tar.gz" mise.lock \
    && grep -q "sha256:$sha1" mise.lock; then
    pass "mise lock recorded asset 1's URL and checksum under version \"nightly\""
else
    fail "mise lock did not record asset 1"
    show "$tmp/lock1.log"
fi
grep -E '^(version|checksum|url) =' mise.lock | head -3 | sed 's/^/    /'
cp mise.lock "$tmp/mise.lock.before"

step "The channel moves to asset 2"
printf '2\n' > plugin/channel.txt
"$mise_bin" cache clear >/dev/null 2>&1 || true
echo "    plugin/channel.txt now contains 2; mise cache cleared"

step "mise lock does not refresh the stale entry"
"$mise_bin" lock >"$tmp/lock2.log" 2>&1
lock_status=$?
show "$tmp/lock2.log"
if [ "$lock_status" -eq 0 ] && cmp -s "$tmp/mise.lock.before" mise.lock; then
    pass "mise lock left the asset-1 entry unchanged"
else
    fail "mise lock changed the entry (exit $lock_status)"
    diff "$tmp/mise.lock.before" mise.lock | sed 's/^/    /' || true
fi

step "mise lock --bump does not refresh the stale entry"
"$mise_bin" lock --bump >"$tmp/lock-bump.log" 2>&1
bump_status=$?
show "$tmp/lock-bump.log"
if [ "$bump_status" -eq 0 ] && cmp -s "$tmp/mise.lock.before" mise.lock; then
    pass "mise lock --bump left the asset-1 entry unchanged"
else
    fail "mise lock --bump changed the entry (exit $bump_status)"
    diff "$tmp/mise.lock.before" mise.lock | sed 's/^/    /' || true
fi

step "Reinstalling fails with a checksum mismatch"
"$mise_bin" install --force repro-tool@nightly >"$tmp/reinstall.log" 2>&1
reinstall_status=$?
grep -iE 'checksum|error|expected|actual' "$tmp/reinstall.log" | sed 's/^/    /' || show "$tmp/reinstall.log"
if [ "$reinstall_status" -ne 0 ] && grep -qi 'checksum' "$tmp/reinstall.log"; then
    pass "reinstall failed with a checksum mismatch (exit $reinstall_status)"
else
    fail "reinstall did not fail with a checksum mismatch (exit $reinstall_status)"
fi
if [ "$(tool_version)" != "repro-tool 1" ]; then
    pass "the previously installed asset 1 is gone after the failed reinstall"
else
    fail "the previously installed asset 1 survived the failed reinstall"
fi

step "Control case: without a lockfile, mise upgrade follows the channel"
setup_phase control
sed -i.bak 's/^lockfile = true$/lockfile = false/' mise.toml
rm -f mise.toml.bak
if "$mise_bin" install >"$tmp/control-install.log" 2>&1 \
    && [ "$(tool_version)" = "repro-tool 1" ] \
    && [ ! -e mise.lock ]; then
    pass "control: installed repro-tool 1, no mise.lock"
else
    fail "control: initial install"
    show "$tmp/control-install.log"
fi
printf '2\n' > plugin/channel.txt
"$mise_bin" cache clear >/dev/null 2>&1 || true
if "$mise_bin" upgrade repro-tool >"$tmp/control-upgrade.log" 2>&1 \
    && [ "$(tool_version)" = "repro-tool 2" ]; then
    pass "control: mise upgrade moved nightly from asset 1 to asset 2"
else
    fail "control: mise upgrade did not follow the channel"
    show "$tmp/control-upgrade.log"
fi

echo
if [ "$failures" -eq 0 ]; then
    echo "RESULT: reproduced. With a lockfile, the moved rolling channel"
    echo "cannot be refreshed by mise lock or mise lock --bump, and"
    echo "reinstalling fails with a checksum mismatch. Without a"
    echo "lockfile, mise upgrade follows the channel."
    exit 0
else
    echo "RESULT: $failures assertion(s) did not hold; see [FAIL] lines above."
    exit 1
fi
