# mise-rolling-lockfile-repro

mise supports rolling versions, channels whose name stays the same while the target moves to newer builds. A name such as `nightly` or `rc` keeps its spelling, and what it points at is replaced. A plugin returns the name with `rolling = true` and the checksum of the current target, and `mise upgrade` follows the channel when the checksum changes.

Combined with `mise.lock`, however, a rolling channel can no longer be installed once it moves. The locked entry records the old URL and checksum, but a locked install downloads from the new URL and checks it against the old locked checksum, so it always fails with a checksum mismatch. Also, no `mise lock` command updates the entry to the new target, so the stale record stays.

![The channel moves from asset 1 to asset 2 while mise.lock keeps recording asset 1, so a locked install downloads asset 2 and fails the asset 1 checksum check](diagram.svg)

I found this while developing my own mise plugin, [mise-plugin-moonbit](https://github.com/maya0513/mise-plugin-moonbit), which has an `rc` channel pointing at the newest MoonBit prerelease. This repository reproduces the same behavior with a small stand-in plugin: a `nightly` channel pointing at two tiny local archives, asset 1 and asset 2.

## Reproduction

### Setup

The plugin declares one version, `nightly`, with `rolling = true`. The project configuration is:

```toml
# mise.toml
[plugins]
repro-tool = "./plugin"

[tools]
repro-tool = "nightly"

[settings]
lockfile = true
```

The channel points at asset 1. `mise install` installs it, and `mise lock` records asset 1's URL and checksum under the version name `nightly`. The recorded entry is below (mise writes seven platform tables, all identical here).

```toml
# mise.lock
[[tools.repro-tool]]
version = "nightly" # points at asset 1 at this point
backend = "vfox:repro-tool"
specifiers = ["nightly"]

[tools.repro-tool."platforms.linux-x64"]
checksum = "sha256:d5bb0d01d6a13337c38fe83cee55797c5a95d38ea29fbde87a8dfa55fe159bae"
url = "http://127.0.0.1:<port>/repro-tool-1.tar.gz"
```

Then suppose the rolling channel moves to asset 2 (the name `nightly` stays, and the URL and checksum change). `mise outdated` reports `repro-tool`, so mise sees the move.

### Steps

Requires `mise`, `bash`, and `python3`.

```sh
./repro.sh
```

The script runs a sequence of checks in a temporary directory with isolated mise state: recording the lock, moving the channel, trying to refresh the lock, and installing in a fresh environment. It prints a pass/fail line for each check. Verified with mise 2026.12.20 linux-x64 (2026-12-27).

The main checks are two. One tries to refresh the lock after the move with `mise lock --bump`. The other runs `mise install --locked` in a fresh environment with that lockfile, as on another machine or in CI. The script also checks the items under "Also observed" below.

### Expected

Either of these results is expected:

- `mise install --locked` in a fresh environment uses the recorded URL as well as the recorded checksum and installs asset 1.
- `mise lock --bump` or a similar command refreshes the lockfile entry to asset 2.

In both cases, what the lockfile records and what gets installed agree.

### Actual

In a fresh environment with that lockfile, despite the recorded asset 1 URL, `mise install --locked` downloads asset 2 instead of asset 1 and fails with a checksum mismatch against the recorded asset 1 checksum.

```text
Checksum mismatch for file .../repro-tool-2.tar.gz:
Expected: d5bb0d01d6a13337c38fe83cee55797c5a95d38ea29fbde87a8dfa55fe159bae
Actual:   15bc8498d23f22e6025b6ec31200cb88ffd2317380bb0b92295a188fddc23ade
```

No `mise lock` form changes the entry either. All of these succeed and leave it unchanged:

```sh
mise lock
mise lock --bump
mise lock repro-tool
mise lock --bump repro-tool
mise lock repro-tool@nightly
```

`mise upgrade` installs asset 2, but `mise.lock` still records asset 1. The only recovery I found is deleting the entry from `mise.lock` by hand and running `mise lock` again.

So, because a rolling version keeps its name, neither expected result happens: an install with the lockfile fails, and the lock cannot be refreshed. Fixing either side would resolve the problem, but both happen today.

### How the reproduction works

- `plugin/` is a minimal vfox plugin with one version, `nightly`, returned as `{ version = "nightly", rolling = true, checksum = <asset sha256> }` from `Available`, with the matching URL and `sha256` from `PreInstall`.
- `plugin/channel.txt` contains `1` or `2` and selects which asset `nightly` currently points at. The script flips it to simulate the upstream channel moving, then clears the mise cache, standing in for the cache expiring after an upstream move.
- `assets/` holds the two tiny tarballs. Each contains a `repro-tool` script that prints its number. `repro.sh` serves them over localhost HTTP, standing in for the publisher's download server.
- The control case disables the lockfile in a temporary copy of `mise.toml`.

## Why this is not the documented behavior

I know [`mise lock --bump` is documented](https://mise.en.dev/dev-tools/mise-lock.html) to keep the locked URL and checksum when the version does not change, even if the publisher rebuilt that version. A rolling version is different: the name is unchanged, but the changed checksum is mise's own signal that the channel moved, and `mise outdated` and `mise upgrade` act on it.

## Also observed

Control case, also in the script: without a lockfile, `mise upgrade` follows the channel from asset 1 to asset 2. The checksum mismatch appears only when a lockfile is present.

`mise install --force repro-tool@nightly` also downloads asset 2 and fails with the same checksum mismatch, and the previously installed asset 1 is removed by the failed reinstall. This may be a separate problem; a failed reinstall should not remove the version that was installed before it.
