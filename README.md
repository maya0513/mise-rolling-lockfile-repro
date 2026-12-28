# mise-rolling-lockfile-repro

mise supports rolling versions: a version name such as `nightly` or `rc` stays the same while its target moves. A plugin returns the name with `rolling = true` and the checksum of the current target, and `mise upgrade` follows the channel when the checksum changes.

Combined with `mise.lock`, however, a rolling channel breaks as soon as it moves: the locked entry neither pins nor can be refreshed. A locked install downloads from the new URL but checks it against the old locked checksum, so it always fails, and no `mise lock` command updates the entry to the new target.

```sh
mise lock              # locks rc at 1.0.0-rc2: its URL and checksum
# the channel moves to 1.0.0-rc3
mise install --locked  # downloads rc3, checks it against rc2's checksum, fails
mise lock --bump       # succeeds, but the entry still records rc2
```

I found this while developing my own mise plugin, [vfox-moonbit](https://github.com/maya0513/vfox-moonbit), which has an `rc` channel pointing at the newest MoonBit prerelease. This repository reproduces the same behavior with a small stand-in plugin: a `nightly` channel pointing at two tiny local archives, asset 1 and asset 2.

## Setup

The plugin declares one version, `nightly`, with `rolling = true`. `mise.toml` declares the plugin from `./plugin`, requests `repro-tool = "nightly"`, and enables the lockfile:

```toml
[plugins]
repro-tool = "./plugin"

[tools]
repro-tool = "nightly"

[settings]
lockfile = true
```

The channel points at asset 1. `mise install` installs it, and `mise lock` records asset 1's URL and checksum under the version name `nightly`. mise writes seven platform tables, all identical here; one of them is:

```toml
[[tools.repro-tool]]
version = "nightly"
backend = "vfox:repro-tool"
specifiers = ["nightly"]

[tools.repro-tool."platforms.linux-x64"]
checksum = "sha256:d5bb0d01d6a13337c38fe83cee55797c5a95d38ea29fbde87a8dfa55fe159bae"
url = "http://127.0.0.1:<port>/repro-tool-1.tar.gz"
```

Then the channel moves to asset 2 (a different URL and checksum under the same name `nightly`). `mise outdated` reports `repro-tool`, so mise sees the move.

## Steps

```sh
./repro.sh
```

Requires `mise`, `bash`, and `python3`. The script runs everything in a temporary directory with isolated mise state and prints a pass/fail line for each step. It exits 0 when the problem reproduces as described below. A pass means the behavior below was observed; if the problem is fixed, the checks fail and the script exits 1. Verified with mise 2026.12.20 linux-x64 (2026-12-27). The script prints the version it runs against.

The script checks the same entry two ways. First, it tries to refresh the lock after the move with `mise lock --bump`. Second, it runs `mise install --locked` in a fresh environment with that lockfile, as on another machine or in CI. The script also checks the items under "Also observed" below.

## Expected

One of two consistent behaviors: the lock is refreshed to asset 2, or a locked install uses the locked URL as well as the locked checksum and installs asset 1.

## Actual

In a fresh environment with that lockfile, `mise install --locked` downloads asset 2 and fails with a checksum mismatch against the old locked checksum. The locked URL is not used.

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

## Why this is not the documented behavior

I know [`mise lock --bump` is documented](https://mise.en.dev/dev-tools/mise-lock.html) to keep the locked URL and checksum when the version does not change, even if the publisher rebuilt that version. A rolling version is different: the name is unchanged, but the changed checksum is mise's own signal that the channel moved, and `mise outdated` and `mise upgrade` act on it.

So the fix I would prefer is for `mise lock --bump` (or `mise upgrade`, which already installs the new target) to refresh the locked URL and checksum to asset 2. Failing that, a locked install could use the locked URL as well as the locked checksum and install asset 1. At minimum, if rolling channels and lockfiles are not meant to combine, mise should warn or error instead of silently leaving a broken state. The current mixture — new URL, old checksum, and no command that refreshes the entry — leaves hand-editing `mise.lock` as the only way out. In any case, there should be a supported way to refresh a rolling entry without editing `mise.lock` by hand.

## Also observed

Control case, also in the script: without a lockfile, `mise upgrade` follows the channel from asset 1 to asset 2. The rolling channel itself works; only the lockfile combination is broken.

`mise install --force repro-tool@nightly` also downloads asset 2 and fails with the same checksum mismatch, and the previously installed asset 1 is removed by the failed reinstall. This may be a separate problem; a failed reinstall should not remove the working installation.

## How the reproduction works

- `plugin/` is a minimal vfox plugin with one version, `nightly`, returned as `{ version = "nightly", rolling = true, checksum = <asset sha256> }` from `Available`, with the matching URL and `sha256` from `PreInstall`.
- `plugin/channel.txt` contains `1` or `2` and selects which asset `nightly` currently points at. The script flips it to simulate the upstream channel moving, then clears the mise cache, standing in for the cache expiring after an upstream move.
- `assets/` holds the two tiny tarballs. Each contains a `repro-tool` script that prints its number. `repro.sh` serves them over localhost HTTP, standing in for the publisher's download server.
- `mise.toml` declares the plugin from `./plugin`, requests `repro-tool = "nightly"`, and enables the lockfile. The control case disables the lockfile in its temporary copy.
