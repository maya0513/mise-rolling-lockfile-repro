# mise-rolling-lockfile-repro

mise supports rolling versions: a version name such as `nightly` or `rc` stays the same while its target moves. A plugin returns the name with `rolling = true` and the checksum of the current target, and `mise upgrade` follows the channel when the checksum changes.

mise also supports a lockfile, `mise.lock`, which records the exact version, URL, and checksum that each request resolved to, so that other machines and CI install the same thing.

A locked rolling entry neither pins nor can be refreshed: after the channel moves, a locked install downloads from the new URL and checks it against the old locked checksum, so it always fails, and no `mise lock` command updates the entry.

I maintain [vfox-moonbit](https://github.com/maya0513/vfox-moonbit). On 2026-12-28 I added an `rc` channel to it, pointing at the newest MoonBit prerelease. I wanted to use a rolling channel in a project that also uses `mise.lock`, and move to the channel's new target after it changes, the same way `mise upgrade` follows the channel when there is no lockfile. Before recommending `rc` to lockfile users, I checked what happens when the channel moves. vfox-moonbit's README now tells lockfile users to pin an exact MoonBit version instead. This repository reproduces the same behavior without MoonBit, with a `nightly` channel standing in for `rc`.

## Setup

The plugin declares one version, `nightly`, with `rolling = true`. `mise.toml` declares the plugin from `./plugin`, requests `repro-tool = "nightly"`, and enables the lockfile.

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

No `mise lock` form changes the entry: `mise lock`, `mise lock --bump`, `mise lock repro-tool`, `mise lock --bump repro-tool`, and `mise lock repro-tool@nightly` all leave it unchanged.

`mise upgrade` installs asset 2, but `mise.lock` still records asset 1. The only recovery I found is deleting the entry from `mise.lock` by hand and running `mise lock` again.

## Why this is not the documented behavior

I know [`mise lock --bump` is documented](https://mise.en.dev/dev-tools/mise-lock.html) to keep the locked URL and checksum when the version does not change, even if the publisher rebuilt that version. A rolling version is different: the name is unchanged, but the changed checksum is mise's own signal that the channel moved, and `mise outdated` and `mise upgrade` act on it.

So the fix I would prefer is for `mise lock --bump` (or `mise upgrade`, which already installs the new target) to refresh the locked URL and checksum to asset 2. Failing that, a locked install could use the locked URL as well as the locked checksum and install asset 1. At minimum, if rolling channels and lockfiles are not meant to combine, mise should warn or error instead of silently leaving a broken state. The current mixture — new URL, old checksum, and no command that refreshes the entry — leaves hand-editing `mise.lock` as the only way out. At minimum, there should be a supported way to refresh a rolling entry without editing `mise.lock` by hand.

## Also observed

Control case, also in the script: without a lockfile, `mise upgrade` follows the channel from asset 1 to asset 2. The rolling channel itself works; only the lockfile combination is broken.

`mise install --force repro-tool@nightly` also downloads asset 2 and fails with the same checksum mismatch, and the previously installed asset 1 is removed by the failed reinstall. This may be a separate problem; a failed reinstall should not remove the working installation.

## How the reproduction works

- `plugin/` is a minimal vfox plugin with one version, `nightly`, returned as `{ version = "nightly", rolling = true, checksum = <asset sha256> }` from `Available`, with the matching URL and `sha256` from `PreInstall`.
- `plugin/channel.txt` contains `1` or `2` and selects which asset `nightly` currently points at. The script flips it to simulate the upstream channel moving, then clears the mise cache, standing in for the cache expiring after an upstream move.
- `assets/` holds the two tiny tarballs. Each contains a `repro-tool` script that prints its number. `repro.sh` serves them over localhost HTTP, standing in for the publisher's download server.
- `mise.toml` declares the plugin from `./plugin`, requests `repro-tool = "nightly"`, and enables the lockfile. The control case disables the lockfile in its temporary copy.
