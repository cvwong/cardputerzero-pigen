# CardputerZero launcher keymap

Complete shortcut reference for the launcher. Applies to `cz-menu-theme` (the
default, started by `cz` after login on the panel, tty1). Keys are single
presses — no ENTER needed, except where text is typed (hostname, IR button
names). The plain fallback `cz-menu` is documented at the bottom.

## Main screen

| Key | Function | What runs |
|-----|----------|-----------|
| `1` | Camera | `cz-camera` (only when a camera is detected) |
| `2` | Music | `cmus` |
| `3` | News | `cz-news` (newsboat) |
| `4` | Recorder | `cz-record` |
| `5` | IR submenu | receive / record / replay IR buttons |
| `6` | System submenu | audio, display, timeout, hostname, calculator, power |
| `7` | CLI | tmux session `main` (`/etc/cz-tmux.conf`) |
| `8` | Network submenu | WiFi, Eth Tool, Net Recon, SSH |
| `9` | Files | `cz-files` (web transfer, gated by login session) |
| `d` / `D` | DJI 4G | `dji4ghub compact` |
| `0` | Logout | confirm `y/N`, then ends the session |

## Global keys (work anywhere)

| Key | Action |
|-----|--------|
| `Alt+B` | Detach tmux and return to the launcher (CLI session keeps running) |
| `Alt+P` | Switch to the panel (tty1) — kernel keymap level, works even if userspace looks frozen |
| `Alt+M` | Switch to the monitor (tty2) — same kernel-level guarantee |
| any key | While the panel is blanked (standby): wake to the STANDBY notice |
| `TAB` then `ENTER` | Resume from the STANDBY notice — returns to the **main** screen, not the submenu you left |
| `y` / `Y` | Yes in confirmation dialogs (logout, reboot); any other key = no |

Standby: the panel blanks after the configured idle timeout (System → Screen
timeout). Waking shows the notice; if nothing is pressed it re-blanks on the
same timeout. A pocket keypress cannot resume the menu — only `TAB`+`ENTER`.

## Menu navigation

- Number keys select the matching row; `0` = Back (on the main screen, Logout).
- Idle timeout in any menu drops into standby; resuming lands on the main screen.

## Submenus (path from the main screen)

### `5` IR

| Key | Function |
|-----|----------|
| `1` | Devices (ir-keytable) |
| `2` | Receive 5 s |
| `3` | Record button (type a name, then press the remote button) |
| `4` | Replay button (type a saved name) |
| `5` | Saved buttons |
| `6` | All protocols |
| `0` | Back |

### `6` System

| Key | Function |
|-----|----------|
| `1` | Audio submenu |
| `2` | Display submenu |
| `3` | Screen timeout picker |
| `4` | Hostname (type a new name + ENTER; blank = back) |
| `5` | Calculator (`cz-calc`) |
| `6` | Power submenu |
| `0` | Back |

#### `6` → `1` Audio

| Key | Function |
|-----|----------|
| `1` | Volume +5% |
| `2` | Volume −5% |
| `3` | Mute toggle |
| `4` | Speaker test |
| `5` | Save levels (persists across reboot) |
| `0` | Back |

#### `6` → `2` Display

| Key | Function |
|-----|----------|
| `1` | Backlight + |
| `2` | Backlight − |
| `3` | Output: monitor (tty2) |
| `4` | Output: panel (tty1) |
| `0` | Back |

#### `6` → `3` Screen timeout

| Key | Function |
|-----|----------|
| `1` | 1 min |
| `2` | 5 min |
| `3` | 10 min |
| `4` | 30 min |
| `0` | Back |

The current setting is marked `(current)` and moves immediately on selection.

#### `6` → `6` Power

| Key | Function |
|-----|----------|
| `1` | Battery detail |
| `2` | CPU / thermal |
| `3` | Uptime / load |
| `4` | Reboot (confirm `y/N`) |
| `0` | Back |

### `8` Network

| Key | Function |
|-----|----------|
| `1` | WiFi submenu |
| `2` | Eth Tool submenu |
| `3` | Net Recon (`cz-recon`) |
| `4` | SSH client (`cz-ssh`) |
| `0` | Back |

#### `8` → `1` WiFi

| Key | Function |
|-----|----------|
| `1` | Radio on/off |
| `2` | Scan and join → numbered adapter list |
| `3` | Hidden network → numbered adapter list |
| `4` | IP / routes |
| `0` | Back |

#### `8` → `2` Eth Tool

| Key | Function |
|-----|----------|
| `1` | Status |
| `2` | Link |
| `3` | DHCP lease |
| `4` | Switch LLDP |
| `5` | Internet check (ping + DNS + trace) |
| `6` | ARP sweep |
| `7` | TCP ports |
| `0` | Back |

### `7` CLI (tmux)

| Key | Action |
|-----|--------|
| `Alt+B` | Detach back to the launcher; the session survives and is reattached next time |
| `Ctrl+B` | Standard tmux prefix (unchanged) for windows, panes, copy mode, etc. |

## Plain fallback (`cz-menu`)

Same digit keys and submenus, with three differences:

- No `d` key — DJI 4G is only in the themed launcher.
- System has no Screen timeout row: `1` Audio, `2` Display, `3` Hostname,
  `4` Calculator, `5` Power.
- No standby / screen blanking.

Interactive tools opened from the launcher (camera, cmus, newsboat, recorder,
calculator, SSH, Net Recon, DJI 4G, Files) have their own in-app keys; this
document covers the launcher and the system-wide keys only.
