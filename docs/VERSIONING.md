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
