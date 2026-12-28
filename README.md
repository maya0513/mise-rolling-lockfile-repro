# mise-rolling-lockfile-repro

A minimal reproduction of a problem with rolling versions and `mise.lock`:
once a rolling channel moves, the lockfile entry cannot be refreshed, and
reinstalling fails with a checksum mismatch.

This was found through the `rc` channel of
[vfox-moonbit](https://github.com/maya0513/vfox-moonbit), which points at the
newest MoonBit prerelease. This repository removes MoonBit from the picture.

## What I was trying to do

Use a rolling channel (`nightly`) in a project that also uses `mise.lock`,
and move to the channel's new target after it changes, the same way
`mise upgrade` follows the channel when there is no lockfile.

## What I ran

```sh
./repro.sh
```

Requires `mise`, `bash`, and `python3`. The script runs everything in a
temporary directory with isolated mise state and prints a pass/fail line for
each step. It exits 0 when the problem reproduces as described below.

## What happens

1. The channel points at asset 1. `mise install` installs it, and
   `mise lock` records asset 1's URL and checksum under the version name
   `nightly`:

   ```toml
   [[tools.repro-tool]]
   version = "nightly"
   # ...
   checksum = "sha256:d5bb0d01d6a13337c38fe83cee55797c5a95d38ea29fbde87a8dfa55fe159bae"
   url = "http://127.0.0.1:<port>/repro-tool-1.tar.gz"
   ```

2. The channel moves to asset 2 (a different URL and checksum under the
   same name `nightly`).
3. `mise lock` leaves the entry unchanged. `mise lock --bump` also leaves
   it unchanged.
4. `mise install --force repro-tool@nightly` downloads asset 2 and fails:

   ```
   Checksum mismatch for file .../repro-tool-2.tar.gz:
   Expected: d5bb0d01d6a13337c38fe83cee55797c5a95d38ea29fbde87a8dfa55fe159bae
   Actual:   15bc8498d23f22e6025b6ec31200cb88ffd2317380bb0b92295a188fddc23ade
   ```

   The previously installed asset 1 is removed by the failed reinstall.
5. The only recovery I found is deleting the entry from `mise.lock` by
   hand and running `mise lock` again.

Control case, also in the script: without a lockfile, `mise upgrade`
follows the channel from asset 1 to asset 2. The rolling channel itself
works; only the lockfile combination is broken.

## What I expected

`mise lock --bump` re-resolves the `nightly` request and updates the locked
URL and checksum to asset 2, after which installing succeeds. At minimum,
there should be a supported way to refresh a rolling entry without editing
`mise.lock` by hand, and a failed reinstall should not remove the working
installation.

## How the reproduction works

- `plugin/` is a minimal vfox plugin with one version, `nightly`, returned
  as `{ version = "nightly", rolling = true, checksum = <asset sha256> }`
  from `Available`, with the matching URL and `sha256` from `PreInstall`.
- `plugin/channel.txt` contains `1` or `2` and selects which asset
  `nightly` currently points at. The script flips it to simulate the
  upstream channel moving, then clears the mise cache.
- `assets/` holds the two tiny tarballs. Each contains a `repro-tool`
  script that prints its number. `repro.sh` serves them over localhost
  HTTP, standing in for the publisher's download server.
- `mise.toml` declares the plugin from `./plugin`, requests
  `repro-tool = "nightly"`, and enables the lockfile. The control case
  disables the lockfile in its temporary copy.

## Version

Verified with mise 2026.12.19 linux-x64 (2026-12-26). The script prints the
version it runs against.
