# CardputerZero OS

A console-first Raspberry Pi OS image for the CardputerZero handheld, built with
[pi-gen](https://github.com/RPI-Distro/pi-gen) on Debian trixie. The device boots
to a splash screen, a login prompt, and a full-screen themed launcher on the
320×170 panel (53×14 text console) — no desktop required.

This repository is the development home of CardputerZero OS: board support,
the launcher and its `cz-*` tools, the image build, and the host-side test
suite all live here.

## What's in the image

The launcher (`cz-menu-theme`, started by `cz` after login) is the front door
to everything. Full shortcut reference: [docs/KEYMAP.md](docs/KEYMAP.md).

| Key | Function |
|-----|----------|
| 1 | Camera (`cz-camera`) |
| 2 | Music (cmus) |
| 3 | News (newsboat via `cz-news`) |
| 4 | Recorder (`cz-record`) |
| 5 | IR — receive, record and replay remote buttons (`cz-ir`) |
| 6 | System — audio, display, screen timeout, hostname, calculator, power |
| 7 | CLI — tmux session; `Alt+B` returns to the launcher |
| 8 | Network — WiFi, wired Ethernet tool, Net Recon, SSH client |
| 9 | Files — web-based file transfer (`cz-files`) |
| d | DJI 4G — SMS and dongle hub (`dji4ghub compact`, vendored) |
| 0 | Logout |

Global keys: `Alt+P` / `Alt+M` switch between panel and monitor at the kernel
level (works even when userspace looks frozen); the panel blanks after an idle
timeout and wakes with any key, then `TAB`+`ENTER` to resume.

## Repository layout

| Path | Contents |
|------|----------|
| `stage2/05-cardputerzero/` | Board support: kernel modules, device-tree overlay, console/panel setup |
| `stage2/06-cpz-features/` | Launcher, `cz-*` tools, vendored third-party sources (with `UPSTREAM` pins) |
| `export-image/` | Image export, sizing and trimming |
| `tests/` | Host-side shell test suite (no device needed for most) |
| `docs/` | Design notes, keymap, versioning, diagnostics |
| `config.example` | Build configuration template |
| `preflight.sh` | Pre-build sanity check — silence means good |

## Building an image

On a Debian-based host (see `depends` for the full tool list):

```bash
cp config.example config   # then edit: hostname, locale, WiFi country, ...
./preflight.sh             # must print nothing
sudo ./build.sh
```

Finished images land in `deploy/` as
`cardputerzero-<version>-console-<hash>-lite.img.xz`. The version comes from
the tracked `VERSION` file; bump rules are in
[docs/VERSIONING.md](docs/VERSIONING.md). The build cache (`work/`) is
version-independent, so a version bump does not force a full rebuild.

## Documentation

- [docs/KEYMAP.md](docs/KEYMAP.md) — every launcher shortcut and global key
- [docs/VERSIONING.md](docs/VERSIONING.md) — image versioning and bump rules
- [docs/CARDPUTERZERO-IMAGE-DESIGN.md](docs/CARDPUTERZERO-IMAGE-DESIGN.md) — board/image design notes
- [docs/hdmi-behaviour.md](docs/hdmi-behaviour.md) — dual-display (panel + monitor) behaviour
- [docs/verify-image.md](docs/verify-image.md) — verifying a built or flashed image
- [docs/dji4g-diagnostics.md](docs/dji4g-diagnostics.md) — DJI 4G dongle diagnostics
- [docs/upstream-pi-gen.md](docs/upstream-pi-gen.md) — the original pi-gen build reference

## Upstream and licenses

Based on [RPI-Distro/pi-gen](https://github.com/RPI-Distro/pi-gen)
(BSD-3-Clause, see `LICENSE`). Vendored third-party components keep their own
licenses and exact upstream commit pins in `UPSTREAM` files next to their
sources under `stage2/06-cpz-features/files/`.
