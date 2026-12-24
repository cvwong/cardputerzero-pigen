# Image versioning

The release version is `MAJOR.MINOR`, kept in the tracked `VERSION` file at the
repo root. `build.sh` reads it into `CZ_VERSION`, refuses to build if it is not
two dot-separated integers, and substitutes it for the `%v` placeholder in
`IMG_NAME`.

```
VERSION                1.0
config  IMG_NAME       cardputerzero-%v-console
artifact               2026-12-24-cardputerzero-1.0-console-<hash>-lite.img
.info                  CardputerZero version: 1.0
on the device          /etc/cz/version  ->  1.0
```

`config` cannot hold the version: it is gitignored, so a version kept there
would not travel with the repo and every build machine would drift. The git hash
stays in the filename alongside the version, so two builds of the same version
are still distinguishable and a rebuild replaces only its own output.

## What the cache deliberately ignores

`WORK_DIR` is derived from `IMG_NAME` with `%v` removed and the leftover dash
squeezed, giving the stable `work/cardputerzero-console`. It must not follow the
version: pi-gen caches every stage's rootfs there, so a version bump that moved
the cache directory would discard it and turn a ~12 minute build into a full
debootstrap-plus-downloads run. `tests/cz-image-naming.sh` asserts the cache name
is identical across versions.

The first build after the placeholder was introduced needs the existing cache
renamed into place once, or it rebuilds from scratch:

```sh
sudo mv work/cardputerzero-v5-console work/cardputerzero-console
```

## Artifact pruning spans versions

`IMG_NAME_GLOB` is the same template with `*` in place of `%v`
(`cardputerzero-*-console`), and both stale-artifact scans use it:
`export-image/prerun.sh` for working copies, and the retention block in
`export-image/05-finalise` for `deploy/`. Scanning on the *resolved* `IMG_NAME`
instead would make them version-specific, so every bump would orphan the previous
release's images rather than prune them — which is how 12 GiB of `deploy/`
artifacts and 8 GiB of working copies accumulated on 2026-12-24.

The expansion must stay **unquoted** in both loops. Quoting it turns the `*`
inside the value into a literal character, the pattern then matches nothing, and
pruning stops silently — that is exactly what the first attempt at this did, and
both tests caught it. `tests/cz-export-prune.sh` and
`tests/cz-deploy-retention.sh` each carry a fixture from a different version so a
regression to version-scoped matching fails.

### Protecting an image with `deploy/.keep`

Retention ranks by mtime alone, so an image currently written to a card is not
special — once three newer builds land, it is the next to go. Pin it:

```sh
echo 2026-12-24-cardputerzero-1.1-console-ca55b4f-lite >> deploy/.keep
```

One stem per line. `#` starts a comment, blank lines are ignored, and a leading
`image_` or a trailing `.img` / `.bmap` / `.info` / `.sbom` / `.zip` / `.img.xz`
is stripped, so pasting a whole filename works. Pinned sets are **never** pruned
and do **not** count against `DEPLOY_KEEP`, so the directory holds the
`DEPLOY_KEEP` newest sets plus whatever is pinned. An entry that matches no
artifact prints a `WARNING` rather than silently protecting nothing — a typo
would otherwise look like a pin.

`deploy/` is gitignored, so `.keep` is per-machine state, not repo content.
Remove a line to un-pin; the next build then treats that set normally.

## Bump rule

**Minor — `1.0` → `1.1`.** Anything additive or corrective that keeps the
on-device contract intact: a new menu entry or `cz-*` tool, a bug fix, package
updates from a `dist-upgrade`, a re-vendored upstream (dj4ghub, CV-Recon), build
plumbing that does not change what lands on the card.

**Major — `1.x` → `2.0`.** Anything that breaks what a user or a script can rely
on:

- removing or renaming a `cz-*` command, a menu key, or a menu section
- changing the display/console stack (fbcon mapping, splash, panel re-init,
  getty layout)
- changing first-boot provisioning or the account model
- a new Debian release or kernel series
- anything that needs a reflash-and-reprovision rather than an in-place patch

When in doubt, treat it as minor; a major bump should be a decision, not a
default.

## Who bumps it

The version is edited by hand as part of the change that warrants it, and the
proposed bump is named in that commit's message so it can be corrected before it
is pushed. Nothing infers a bump from the diff — no tool can tell a new menu
entry from a removed one. `tests/cz-version.sh` checks the file's shape and that
every surface reads it, not whether the number moved.
