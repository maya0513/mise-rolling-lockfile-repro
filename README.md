# mise-rolling-lockfile-repro

mise supports rolling versions: a version name such as `nightly` or `rc` stays the same while its target moves. To support this, a plugin returns the name with `rolling = true` and the checksum of the current target, so `mise upgrade` can follow the channel whenever the checksum changes.

However, combined with `mise.lock`, a rolling channel breaks as soon as it moves, because the locked entry neither pins nor can be refreshed. On the one hand, a locked install downloads from the new URL but checks it against the old locked checksum, so it always fails. On the other hand, no `mise lock` command updates the entry to the new target.

I found this while developing my own mise plugin, [vfox-moonbit](https://github.com/maya0513/vfox-moonbit), which has an `rc` channel pointing at the newest MoonBit prerelease. So that the problem can be checked on its own, this repository reproduces the same behavior with a small stand-in plugin: a `nightly` channel pointing at two tiny local archives, asset 1 and asset 2.

## Setup

First, the plugin declares one version, `nightly`, with `rolling = true`. Alongside it, `mise.toml` declares the plugin from `./plugin`, requests `repro-tool = "nightly"`, and enables the lockfile.

At first, the channel points at asset 1. `mise install` therefore installs asset 1, and `mise lock` then records asset 1's URL and checksum under the version name `nightly`. In doing so, mise writes seven platform tables, all identical here; one of them is:

```toml
[[tools.repro-tool]]
version = "nightly"
backend = "vfox:repro-tool"
specifiers = ["nightly"]

[tools.repro-tool."platforms.linux-x64"]
checksum = "sha256:d5bb0d01d6a13337c38fe83cee55797c5a95d38ea29fbde87a8dfa55fe159bae"
url = "http://127.0.0.1:<port>/repro-tool-1.tar.gz"
```

After that, the channel moves to asset 2, which means a different URL and checksum under the same name `nightly`. At this point `mise outdated` reports `repro-tool`, so mise does see the move.

## Steps

```sh
./repro.sh
```

This requires `mise`, `bash`, and `python3`. The script runs everything in a temporary directory with isolated mise state, and prints a pass/fail line for each step. It exits 0 when the problem reproduces as described below; in other words, a pass means the behavior below was observed, whereas if the problem is fixed, the checks fail and the script exits 1. This was verified with mise 2026.12.20 linux-x64 (2026-12-27), and the script also prints the version it runs against.

The script checks the same entry two ways. First, it tries to refresh the lock after the move with `mise lock --bump`. Then, with that lockfile in place, it runs `mise install --locked` in a fresh environment, as on another machine or in CI. In addition, the script checks the items under "Also observed" below.

## Expected

Either of two consistent behaviors would do: either the lock is refreshed to asset 2, or a locked install uses the locked URL as well as the locked checksum and installs asset 1.

## Actual

In a fresh environment with that lockfile, `mise install --locked` downloads asset 2 instead, and therefore fails with a checksum mismatch against the old locked checksum. In other words, the locked URL is not used at all.

```text
Checksum mismatch for file .../repro-tool-2.tar.gz:
Expected: d5bb0d01d6a13337c38fe83cee55797c5a95d38ea29fbde87a8dfa55fe159bae
Actual:   15bc8498d23f22e6025b6ec31200cb88ffd2317380bb0b92295a188fddc23ade
```

Nor does any `mise lock` form change the entry: `mise lock`, `mise lock --bump`, `mise lock repro-tool`, `mise lock --bump repro-tool`, and `mise lock repro-tool@nightly` all leave it unchanged.

Meanwhile, `mise upgrade` does install asset 2, but `mise.lock` still records asset 1 even after that. As a result, the only recovery I found is deleting the entry from `mise.lock` by hand and running `mise lock` again.

## Why this is not the documented behavior

Admittedly, [`mise lock --bump` is documented](https://mise.en.dev/dev-tools/mise-lock.html) to keep the locked URL and checksum when the version does not change, even if the publisher rebuilt that version. A rolling version is different, though: the name is unchanged, but the changed checksum is mise's own signal that the channel moved, and indeed `mise outdated` and `mise upgrade` act on it.

That is why the fix I would prefer is for `mise lock --bump` (or `mise upgrade`, which already installs the new target) to refresh the locked URL and checksum to asset 2. Failing that, a locked install could instead use the locked URL as well as the locked checksum and install asset 1. And if rolling channels and lockfiles are not meant to combine at all, then mise should at least warn or error, rather than silently leaving a broken state. As things stand, the current mixture — new URL, old checksum, and no command that refreshes the entry — leaves hand-editing `mise.lock` as the only way out. In any case, there should be a supported way to refresh a rolling entry without editing `mise.lock` by hand.

## Also observed

As a control case, also in the script, without a lockfile `mise upgrade` follows the channel from asset 1 to asset 2 as expected. So the rolling channel itself works; it is only the lockfile combination that is broken.

Similarly, `mise install --force repro-tool@nightly` also downloads asset 2 and fails with the same checksum mismatch, and worse, the previously installed asset 1 is removed by the failed reinstall. This may be a separate problem, since a failed reinstall should not remove the working installation.

## How the reproduction works

- `plugin/` is a minimal vfox plugin with one version, `nightly`, returned as `{ version = "nightly", rolling = true, checksum = <asset sha256> }` from `Available`, with the matching URL and `sha256` from `PreInstall`.
- `plugin/channel.txt` contains `1` or `2` and selects which asset `nightly` currently points at. The script flips it to simulate the upstream channel moving, then clears the mise cache, standing in for the cache expiring after an upstream move.
- `assets/` holds the two tiny tarballs. Each contains a `repro-tool` script that prints its number. `repro.sh` serves them over localhost HTTP, standing in for the publisher's download server.
- `mise.toml` declares the plugin from `./plugin`, requests `repro-tool = "nightly"`, and enables the lockfile. The control case disables the lockfile in its temporary copy.
