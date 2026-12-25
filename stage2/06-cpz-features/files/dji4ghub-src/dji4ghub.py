#!/usr/bin/env python3
"""
dj4ghub - DJI 4G dongle manager for small Linux single-board computers.

A single-file, standard-library-only front-end for the `dji4g` toolbox
(https://github.com/flxxyz/dji-4g-modem).  It replaces the three shell
scripts this project used to ship with one implementation:

    dji4ghub.py install --target raspberry-pi --apn diginet   # deploy GUI hub
    dji4ghub.py install --target cardputer-zero               # deploy CLI menu
    dji4ghub.py gui                                          # run the GUI
    dji4ghub.py menu                                         # run the CLI menu
    dji4ghub.py apn --show | --set X [--apply]               # manage the APN
    dji4ghub.py ecm                                          # first-time ECM setup

Distribution: download then run (the script asks for the APN on stdin, which
does not survive `curl ... | python3 -`):

    curl -fsSL https://raw.githubusercontent.com/cvwong/dj4ghub/main/dji4ghub.py \
        -o install.py && sudo python3 install.py install

Licence: MIT.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import pwd
import secrets
import select
import shutil
import socket
import subprocess
import sys
import termios
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path

__version__ = "2.11.0"

# --------------------------------------------------------------------------- #
# Configuration
# --------------------------------------------------------------------------- #

APP_NAME = "dji4g-hub"
APP_DIR = Path("/opt") / APP_NAME
BIN_DIR = Path("/usr/local/bin")
SUDOERS_DIR = Path("/etc/sudoers.d")
SYSTEM_APPS = Path("/usr/share/applications")

APP_SCRIPT = APP_DIR / "dji4ghub.py"
ICON_FILE = APP_DIR / "icon.svg"
GUI_WRAPPER = BIN_DIR / "dji4g-gui"
MENU_WRAPPER = BIN_DIR / "dji4g-menu"
CLI_WRAPPER = BIN_DIR / "dji4ghub"
SUDOERS_FILE = SUDOERS_DIR / APP_NAME
SYSTEM_DESKTOP = SYSTEM_APPS / f"{APP_NAME}.desktop"
UDEV_RULE = Path("/etc/udev/rules.d/99-dji4g-hub.rules")

DEFAULT_APN = "diginet"
DJI4G_INSTALL_URL = "https://dji-4g-modem.sao.sh/install.sh"
QTEL_USBID = "11388,293"  # 0x2C7C:0x0125 - Quectel EC25, so cdc_ether binds
DJI_USB_VID = "2ca3"
DJI_USB_PID = "4006"
DJI4G_PATCH_MARKER = "DJI4GHUB_AT_PORT_ORDER"
DJI4G_HELPER_MARKER = "DJI4GHUB_AT_HELPER"
DJI4G_SMS_MARKER = "DJI4GHUB_SMS_HELPER"
CARD_LAUNCHER = Path("/usr/local/bin/cz-menu-theme")
CARD_LAUNCHER_MARKER = "DJI4GHUB_LAUNCHER"

# APN syntax used by the modem's PDP context command.
APN_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9.-]{0,62}")

# Malaysian carriers, resolved by IMSI prefix (MCC 502).
# Order matters: longer prefixes must precede shorter ones, as in the original
# shell `case`, so a 502150 SIM is Tune Talk rather than falling through to Digi.
# MVNOs that share a host network's MNC resolve to the host - override manually.
TELCO_APNS: tuple[tuple[str, str, tuple[str, ...]], ...] = (
    ("Tune Talk", "tunetalk", ("502150",)),
    ("Yes", "yesnet", ("502152",)),
    ("unifi", "Unifi", ("502153",)),
    ("Digi", "diginet", ("50210", "50216")),
    ("Maxis", "internet", ("50212", "50217")),
    ("Celcom", "celcom3g", ("50213", "50219")),
    ("U Mobile", "my3g", ("50218",)),
)

APN_EXAMPLES = (
    "CelcomDigi=diginet  Celcom=celcom3g  Maxis=internet\n"
    "            U Mobile=my3g  Yes=yesnet  Unifi=Unifi  Tune Talk=tunetalk"
)

# dji4g v2 runs a foreground reconnect watchdog unless --no-reconnect is
# given, which would block the menu until its command timeout.  Connect
# one-shot from the UI; the watchdog can be started from a shell when wanted.
CONNECT_ARGS = ["connect", "--route", "--no-reconnect"]

# Long-running dji4g actions need well over the 20 s default ceiling.
# `connect --route --no-reconnect` ends in a DHCP lease on the ECM interface
# (tens of seconds when the module gets no offer), a `ping -c 2 -W 3` and a
# `curl --connect-timeout 5` probe; `debug connectivity` is a 15-step sweep
# that repeats the same bring-up and adds seven AT exchanges. Worst cases
# derived from dji4g v2.0.0 are ~85 s and ~100 s, so these leave about 2x
# headroom while still bounding the wait. The ceiling matters most on the
# failure path - a missing offer or slow registration is exactly when a
# diagnostic needs to finish rather than time out, and a timeout here kills
# only the sudo child, leaving the root-owned dji4g running underneath it.
CONNECT_TIMEOUT = 180
DIAGNOSTIC_TIMEOUT = 240

# Neither menu can show progress while the child runs, so a silent three-minute
# wait reads as a freeze and invites someone to pull power mid-configuration.
# The two long actions therefore announce themselves on one line under the
# "--- Executing ---" banner. Kept short: the compact card targets a 53-column
# console, and the hint is written on its own line.
CONNECT_HINT = "(up to a minute; Ctrl-C aborts)"
DIAGNOSTIC_HINT = "(15 steps, several minutes; Ctrl-C aborts)"


def action_hint(args) -> str | None:
    """Note for the actions whose wait is long enough to look like a hang.

    Keyed on the argument vector like the timeouts, so it keeps working when the
    menus are regrouped and the dispatching function never sees the key pressed.
    """
    head = list(args)
    if head[:1] == ["connect"]:
        return CONNECT_HINT
    if head[:2] == ["debug", "connectivity"]:
        return DIAGNOSTIC_HINT
    return None

ICON_SVG = """\
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128" width="128" height="128">
  <!-- Rounded rectangle background -->
  <rect x="4" y="4" width="120" height="120" rx="20" fill="#0a2a4a" stroke="#1e90ff" stroke-width="3"/>
  <!-- Text "4G" -->
  <text x="64" y="80" font-family="Arial, sans-serif" font-size="48" font-weight="bold"
        fill="#1e90ff" text-anchor="middle">4G</text>
  <!-- Signal bars -->
  <rect x="24" y="88" width="10" height="16" fill="#1e90ff" opacity="0.4"/>
  <rect x="40" y="80" width="10" height="24" fill="#1e90ff" opacity="0.6"/>
  <rect x="56" y="72" width="10" height="32" fill="#1e90ff" opacity="0.8"/>
  <rect x="72" y="64" width="10" height="40" fill="#1e90ff"/>
  <rect x="88" y="56" width="10" height="48" fill="#1e90ff"/>
</svg>
"""


# --------------------------------------------------------------------------- #
# Terminal output
# --------------------------------------------------------------------------- #


def _colour(code: str, text: str) -> str:
    if sys.stdout.isatty() and os.environ.get("NO_COLOR") is None:
        return f"\033[{code}m{text}\033[0m"
    return text


def info(message: str) -> None:
    print(f"{_colour('32', '[INFO]')}  {message}", flush=True)


def warn(message: str) -> None:
    print(f"{_colour('33', '[WARN]')}  {message}", flush=True)


def error(message: str) -> None:
    print(f"{_colour('31', '[ERROR]')} {message}", file=sys.stderr, flush=True)


class InstallError(RuntimeError):
    """A deploy step failed; the installer aborts with this message."""


# --------------------------------------------------------------------------- #
# APN logic (pure functions, unit-tested)
# --------------------------------------------------------------------------- #


def valid_apn(value: str) -> bool:
    """True if *value* is a plausible APN token."""
    return bool(APN_RE.fullmatch(value.strip()))


def parse_imsi(output: str) -> str | None:
    """Extract an IMSI from `dji4g at AT+CIMI` output, or None.

    The modem answers with plain digits or `+CIMI: 50216...`, often wrapped in
    echo and `OK`, so strip anything that is not a digit and sanity-check the
    Malaysian MCC 502 prefix.
    """
    digits = re.sub(r"\D", "", output)
    if re.fullmatch(r"502\d{4,}", digits):
        return digits
    return None


def imsi_to_apn(imsi: str) -> tuple[str, str] | None:
    """Map an IMSI to `(telco, apn)`, or None when the carrier is unknown."""
    for telco, apn, prefixes in TELCO_APNS:
        if any(imsi.startswith(prefix) for prefix in prefixes):
            return telco, apn
    return None


def detect_sim_apn(interactive: bool = False) -> tuple[str, str] | None:
    """Best-effort: ask the dongle for its IMSI and suggest a carrier APN."""
    result = run_dji4g_at("AT+CIMI", timeout=20, noninteractive=not interactive)
    if result.rc != 0 or not result.out.strip():
        return None
    imsi = parse_imsi(result.out)
    return imsi_to_apn(imsi) if imsi else None


# --------------------------------------------------------------------------- #
# Process helpers
# --------------------------------------------------------------------------- #


@dataclass
class Result:
    rc: int
    out: str

    @property
    def ok(self) -> bool:
        return self.rc == 0


def run(
    cmd: list[str],
    timeout: float = 60,
    input_text: str | None = None,
    cwd: Path | None = None,
) -> Result:
    """Run *cmd*, returning (rc, combined output) without ever raising.

    Mirrors the shell version's `timeout 10 dji4g ...` and `|| true` idioms:
    a timeout is reported as rc 124 and a missing binary as rc 127, so callers
    decide what is fatal.
    """
    try:
        proc = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=timeout,
            input=input_text,
            cwd=str(cwd) if cwd else None,
        )
    except subprocess.TimeoutExpired:
        return Result(124, f"Error: command timed out ({timeout:g}s): {' '.join(cmd)}")
    except FileNotFoundError:
        return Result(127, f"Error: command not found: {cmd[0]}")
    except OSError as exc:
        return Result(126, f"Error: could not run {cmd[0]}: {exc}")
    return Result(proc.returncode, (proc.stdout or "") + (proc.stderr or ""))


def is_root() -> bool:
    return os.geteuid() == 0


def dji4g_prefix(noninteractive: bool = False) -> list[str]:
    """Prefix for dji4g calls: escalate unless we are already root.

    `-n` (noninteractive) is used for GUI calls, which have no terminal to
    prompt on; the installer's sudoers rule makes it succeed silently.
    """
    if is_root():
        return []
    return ["sudo", "-n"] if noninteractive else ["sudo"]


def run_dji4g(args: list[str], timeout: float = 20, noninteractive: bool = False) -> Result:
    return run(dji4g_prefix(noninteractive) + ["dji4g"] + args, timeout=timeout)


def run_dji4g_checked(args: list[str], timeout: float = 60) -> Result:
    result = run_dji4g(args, timeout=timeout)
    if not result.ok:
        raise InstallError(result.out.strip() or f"dji4g {' '.join(args)} failed")
    return result


# dji4g's own AT-port discovery hangs on devices with several ttyUSB nodes:
# its timed reader can outlive the timeout and keep the command-substitution
# pipe open (observed on the Cardputer Zero / QDC507).  We find the port
# ourselves and pass --port, which skips that code path entirely.

_AT_PORT: str | None = None


def _configure_raw(fd: int) -> None:
    try:
        iflag, oflag, cflag, lflag, ispeed, ospeed, cc = termios.tcgetattr(fd)
        iflag &= ~(termios.IGNBRK | termios.BRKINT | termios.PARMRK
                   | termios.ISTRIP | termios.INLCR | termios.IGNCR
                   | termios.ICRNL | termios.IXON)
        oflag &= ~termios.OPOST
        lflag &= ~(termios.ECHO | termios.ECHONL | termios.ICANON
                   | termios.ISIG | termios.IEXTEN)
        cflag &= ~(termios.CSIZE | termios.PARENB)
        cflag |= termios.CS8 | termios.CREAD | termios.CLOCAL
        cc[termios.VMIN] = 0
        cc[termios.VTIME] = 0
        termios.tcsetattr(
            fd, termios.TCSANOW, [iflag, oflag, cflag, lflag, ispeed, ospeed, cc]
        )
        termios.tcflush(fd, termios.TCIOFLUSH)
    except termios.error:
        pass


def _open_at_port(port: str) -> int | None:
    try:
        fd = os.open(port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    except OSError:
        return None
    _configure_raw(fd)
    return fd


def _read_until(fd: int, timeout: float, stop_tokens: tuple[bytes, ...]) -> str:
    deadline = time.monotonic() + timeout
    chunks: list[bytes] = []
    while time.monotonic() < deadline:
        ready, _, _ = select.select([fd], [], [], max(0.0, deadline - time.monotonic()))
        if not ready:
            continue
        try:
            data = os.read(fd, 512)
        except OSError:
            break
        if not data:
            break
        chunks.append(data)
        joined = b"".join(chunks)
        if any(token in joined for token in stop_tokens):
            break
    return b"".join(chunks).decode("utf-8", "replace")


def at_exchange(port: str, command: str, timeout: float = 3.0) -> str:
    """Send one AT command on *port* and return the response text.

    The port is held open across the write and read: dji4g's own helper opens,
    writes, closes and reopens, which loses the response on fast modems (and
    its timed background reader can keep the port busy).  Returns as soon as
    OK or ERROR appears instead of waiting out the whole timeout.
    """
    fd = _open_at_port(port)
    if fd is None:
        return ""
    try:
        os.write(fd, (command + "\r").encode("utf-8", "replace"))
        return _read_until(fd, timeout, (b"OK", b"ERROR"))
    finally:
        try:
            os.close(fd)
        except OSError:
            pass


def sms_send(port: str, phone: str, message: str,
             timeout: float = 15.0) -> tuple[bool, str]:
    """Send an SMS, holding the port open for the whole CMGS exchange.

    dji4g's original implementation writes AT+CMGS, closes the port, reopens
    it to write the body and reopens it again to read the reply - the modem
    sends the message but the +CMGS:/OK reply is lost, so it reports failure.
    Returns (success, text); on success *text* is the modem reply.
    """
    setup = at_exchange(port, "AT+CMGF=1", 3.0)
    if "OK" not in setup:
        return False, "ERROR: Failed to set text mode"
    fd = _open_at_port(port)
    if fd is None:
        return False, "ERROR: Could not open the AT port"
    try:
        os.write(fd, ('AT+CMGS="' + phone + '"\r').encode("utf-8", "replace"))
        prompt = _read_until(fd, min(timeout, 5.0), (b">", b"ERROR"))
        if "ERROR" in prompt:
            return False, "ERROR: SMS send failed (check phone number format)"
        os.write(fd, (message + "\x1a\r").encode("utf-8", "replace"))
        response = _read_until(fd, timeout, (b"OK", b"ERROR"))
        if "+CMGS:" in response:
            return True, response
        if "ERROR" in response:
            return False, "ERROR: SMS send failed (check phone number format)"
        return False, "ERROR: No response from modem"
    finally:
        try:
            os.close(fd)
        except OSError:
            pass


@dataclass
class SmsMessage:
    index: int | None
    status: str
    sender: str
    timestamp: str
    body: str


def _split_at_fields(text: str) -> list[str]:
    """Split an AT response header on commas, respecting quoted fields."""
    fields: list[str] = []
    current: list[str] = []
    in_quotes = False
    i = 0
    while i < len(text):
        ch = text[i]
        if ch == '"':
            if in_quotes and i + 1 < len(text) and text[i + 1] == '"':
                current.append('"')
                i += 1
            else:
                in_quotes = not in_quotes
        elif ch == "," and not in_quotes:
            fields.append("".join(current).strip())
            current = []
        else:
            current.append(ch)
        i += 1
    fields.append("".join(current).strip())
    return fields


def _sms_response_lines(response: str) -> list[str]:
    lines = response.replace("\r", "").split("\n")
    while lines and not lines[-1].strip():
        lines.pop()
    if lines:
        last = lines[-1].strip()
        if (last in ("OK", "ERROR") or last.startswith("+CMS ERROR")
                or last.startswith("+CME ERROR")):
            lines.pop()
    return lines


def _maybe_decode_sms_body(body: str) -> str:
    """Decode the UCS-2 hex some modules return in text mode (e.g. Chinese)."""
    compact = "".join(body.split())
    if len(compact) >= 8 and len(compact) % 4 == 0:
        try:
            text = bytes.fromhex(compact).decode("utf-16-be")
        except (ValueError, UnicodeDecodeError):
            return body
        if (text and any(ord(ch) > 127 for ch in text)
                and all(ch.isprintable() or ch in "\r\n\t" for ch in text)):
            return text
    return body


def parse_cmgl(response: str) -> list[SmsMessage]:
    """Parse the text-mode reply to AT+CMGL (one or more messages)."""
    messages: list[SmsMessage] = []
    current: SmsMessage | None = None
    body: list[str] = []

    for line in _sms_response_lines(response):
        if line.startswith("+CMGL:"):
            if current is not None:
                current.body = _maybe_decode_sms_body("\n".join(body).strip())
                messages.append(current)
            fields = _split_at_fields(line[len("+CMGL:"):].strip())
            try:
                index = int(fields[0]) if fields else None
            except ValueError:
                index = None
            current = SmsMessage(
                index=index,
                status=fields[1] if len(fields) > 1 else "",
                sender=fields[2] if len(fields) > 2 else "",
                timestamp=(fields[4] if len(fields) > 4 else
                           (fields[3] if len(fields) > 3 else "")),
                body="",
            )
            body = []
        elif current is not None:
            body.append(line)
    if current is not None:
        current.body = _maybe_decode_sms_body("\n".join(body).strip())
        messages.append(current)
    return messages


def parse_cmgr(response: str, index: int | None = None) -> SmsMessage | None:
    """Parse the text-mode reply to AT+CMGR."""
    current: SmsMessage | None = None
    body: list[str] = []
    for line in _sms_response_lines(response):
        if line.startswith("+CMGR:"):
            fields = _split_at_fields(line[len("+CMGR:"):].strip())
            current = SmsMessage(
                index=index,
                status=fields[0] if fields else "",
                sender=fields[1] if len(fields) > 1 else "",
                timestamp=fields[3] if len(fields) > 3 else "",
                body="",
            )
        elif current is not None:
            body.append(line)
    if current is None:
        return None
    current.body = _maybe_decode_sms_body("\n".join(body).strip())
    return current


def _collect_at_quiet(fd: int, timeout: float = 10.0, quiet: float = 0.8) -> str:
    """Read until the modem goes quiet, without stopping on a body 'OK'."""
    deadline = time.monotonic() + timeout
    last_data = time.monotonic()
    chunks: list[bytes] = []
    while time.monotonic() < deadline:
        ready, _, _ = select.select([fd], [], [], 0.2)
        if ready:
            try:
                data = os.read(fd, 512)
            except OSError:
                break
            if not data:
                break
            chunks.append(data)
            last_data = time.monotonic()
        elif chunks and time.monotonic() - last_data >= quiet:
            break
    return b"".join(chunks).decode("utf-8", "replace")


def _sms_terminal(response: str) -> str | None:
    lines = [line.strip() for line in response.replace("\r", "").split("\n")
             if line.strip()]
    if not lines:
        return None
    last = lines[-1]
    if last == "OK":
        return "ok"
    if (last == "ERROR" or last.startswith("+CMS ERROR")
            or last.startswith("+CME ERROR")):
        return "error"
    return None


def _read_at_cmd(fd: int, command: str, timeout: float = 3.0) -> str:
    os.write(fd, (command + "\r").encode("utf-8", "replace"))
    return _read_until(fd, timeout, (b"OK", b"ERROR"))


def _parse_cpms(response: str) -> list[str]:
    for line in response.replace("\r", "").split("\n"):
        if line.startswith("+CPMS:"):
            return _split_at_fields(line[len("+CPMS:"):].strip())
    return []


def sms_at_command(command: str, timeout: float = 10.0) -> tuple[bool, str, str]:
    """Run an SMS AT command directly on the AT port (text mode).

    Received messages live in the CPMS <mem3> storage (often ME), while the
    default read storage (<mem1>) may be a full/unreadable SIM store.  Switch
    <mem1> to <mem3> for the command and restore the previous value afterwards.
    """
    port = find_at_port()
    if not port:
        return False, "", "No AT port found (is the dongle connected?)"
    fd = _open_at_port(port)
    if fd is None:
        return False, "", f"Could not open {port} (check the dialout group)"
    original_mem: str | None = None
    try:
        setup = _read_at_cmd(fd, "AT+CMGF=1", 3.0)
        if "OK" not in setup:
            return False, setup, "Could not put the modem in SMS text mode"
        fields = _parse_cpms(_read_at_cmd(fd, "AT+CPMS?", 3.0))
        if len(fields) >= 9:
            current_mem, incoming_mem = fields[0], fields[6]
            if incoming_mem and incoming_mem != current_mem:
                _read_at_cmd(fd, f'AT+CPMS="{incoming_mem}"', 3.0)
                original_mem = current_mem
        os.write(fd, (command + "\r").encode("utf-8", "replace"))
        response = _collect_at_quiet(fd, timeout=timeout, quiet=0.8)
        terminal = _sms_terminal(response)
        if terminal == "error":
            return False, response, "Modem returned an error while handling SMS"
        if terminal != "ok":
            return False, response, "No complete response from the modem"
        return True, response, ""
    finally:
        if original_mem:
            try:
                _read_at_cmd(fd, f'AT+CPMS="{original_mem}"', 2.0)
            except OSError:
                pass
        try:
            os.close(fd)
        except OSError:
            pass


def fetch_sms_list(unread: bool = False) -> tuple[bool, list[SmsMessage], str]:
    command = 'AT+CMGL="REC UNREAD"' if unread else 'AT+CMGL="ALL"'
    ok, response, err = sms_at_command(command, timeout=15.0)
    if not ok:
        return False, [], err
    return True, parse_cmgl(response), ""


def fetch_sms_message(index: int) -> tuple[bool, SmsMessage | None, str]:
    ok, response, err = sms_at_command(f"AT+CMGR={index}", timeout=15.0)
    if not ok:
        return False, None, err
    message = parse_cmgr(response, index)
    if message is None:
        return False, None, "Could not parse the SMS response"
    return True, message, ""


def sms_delete(index: int) -> tuple[bool, str]:
    """Delete one message from the receive store (same store CMGL reads)."""
    ok, _response, err = sms_at_command(f"AT+CMGD={index}", timeout=15.0)
    if not ok:
        return False, err
    return True, ""


def sms_preview(message: SmsMessage, limit: int = 48) -> str:
    body = " ".join(message.body.split())
    return body if len(body) <= limit else body[:limit - 3] + "..."


SMS_INBOX_PAGE_SIZE = 8


def sms_page_slice(messages: list[SmsMessage], page: int,
                   page_size: int = SMS_INBOX_PAGE_SIZE
                   ) -> tuple[list[SmsMessage], int, int]:
    """Return (messages on page, clamped page, page count)."""
    pages = max(1, (len(messages) + page_size - 1) // page_size)
    page = max(0, min(page, pages - 1))
    start = page * page_size
    return messages[start:start + page_size], page, pages


def sms_inbox_line(message: SmsMessage, width: int = 52) -> str:
    """One line per message, sized for the 53-column Cardputer console."""
    timestamp = message.timestamp[:14].replace(",", " ")
    prefix = f" {message.index:>2} {message.sender} {timestamp} "
    remaining = max(4, width - len(prefix))
    return (prefix + sms_preview(message, remaining))[:width]


def sms_inbox_prompt() -> int:
    """Interactive, paged inbox used by the text and compact menus."""
    ok, messages, err = fetch_sms_list()
    if not ok:
        print("ERROR: " + err)
        return 1
    if not messages:
        print("No SMS messages.")
        return 0
    page = 0
    redraw = True
    while True:
        page_messages, page, pages = sms_page_slice(messages, page)
        if redraw:
            if sys.stdout.isatty():
                print("\033[2J\033[H", end="")
            print(f"SMS inbox: {len(messages)} message(s)  [page {page + 1}/{pages}]")
            for message in page_messages:
                print(sms_inbox_line(message))
            if pages > 1:
                print(" n) next page   p) previous page")
            redraw = False
        try:
            choice = input("Read #, n/p page, d delete, Enter=back: ").strip()
        except (EOFError, KeyboardInterrupt):
            print()
            return 0
        if not choice:
            return 0
        low = choice.lower()
        if low in ("n", "next"):
            if page + 1 < pages:
                page += 1
                redraw = True
            else:
                print("Already on the last page.")
            continue
        if low in ("p", "prev", "previous"):
            if page > 0:
                page -= 1
                redraw = True
            else:
                print("Already on the first page.")
            continue
        if low in ("d", "delete"):
            try:
                target = input("Message # to delete (Enter to cancel): ").strip()
            except (EOFError, KeyboardInterrupt):
                print()
                return 0
            if not target:
                continue
            try:
                delete_index = int(target)
            except ValueError:
                print("Invalid message number.")
                continue
            target_message = next(
                (m for m in messages if m.index == delete_index), None)
            if target_message is None:
                print("No such message.")
                continue
            print(f"Delete message #{delete_index} from {target_message.sender}?")
            print(" " + sms_preview(target_message, 60))
            try:
                answer = input("Type 'yes' to delete: ").strip().lower()
            except (EOFError, KeyboardInterrupt):
                print()
                return 0
            if answer not in ("y", "yes"):
                print("Not deleted.")
                continue
            ok, err = sms_delete(delete_index)
            if not ok:
                print("ERROR: " + err)
                continue
            print(f"Deleted message #{delete_index}.")
            wait_key("press any key to return to the inbox")
            ok, messages, err = fetch_sms_list()
            if not ok:
                print("ERROR: " + err)
                return 1
            if not messages:
                print("No SMS messages.")
                return 0
            redraw = True
            continue
        try:
            index = int(choice)
        except ValueError:
            print("Invalid option.")
            continue
        ok, message, err = fetch_sms_message(index)
        if not ok or message is None:
            print("ERROR: " + err)
            continue
        print(f"\nFrom: {message.sender}")
        print(f"Status: {message.status}")
        print(f"Date: {message.timestamp}")
        print("Message:")
        print(message.body)
        print()
        wait_key("press any key to return to the inbox")
        redraw = True


def sms_send_prompt() -> int:
    """Prompt for a recipient and message, send via dji4g, print the result."""
    try:
        number = input("Enter recipient phone number (e.g., +60123456789): ").strip()
        message = input("Enter message text: ")
    except (EOFError, KeyboardInterrupt):
        print()
        return 0
    print(f"--- Executing: sudo dji4g sms send {number} ---")
    result = run_dji4g(["sms", "send", number, message], timeout=60)
    print(result.out.strip() or "(no output)")
    print("---------------------------------")
    return 0 if result.ok else 1


def sms_delete_cli(index: int, yes: bool = False) -> int:
    """Delete one SMS from the CLI; require confirmation unless --yes."""
    if not yes:
        if not sys.stdin.isatty():
            error("Refusing to delete without confirmation; pass --yes.")
            return 2
        ok, message, err = fetch_sms_message(index)
        if not ok or message is None:
            error(err)
            return 1
        print(f"Message #{index}")
        print(f"Status: {message.status}")
        print(f"From: {message.sender}")
        print(f"Date: {message.timestamp}")
        print("Message:")
        print(message.body)
        try:
            answer = input(f"Delete message #{index}? [y/N]: ").strip().lower()
        except (EOFError, KeyboardInterrupt):
            print()
            return 0
        if answer not in ("y", "yes"):
            print("Not deleted.")
            return 0
    ok, err = sms_delete(index)
    if not ok:
        error(err)
        return 1
    print(f"Deleted message #{index}.")
    return 0


def sms_command(args) -> int:
    if args.action == "list":
        ok, messages, err = fetch_sms_list(unread=args.unread)
        if not ok:
            error(err)
            return 1
        if not messages:
            print("No SMS messages.")
            return 0
        for message in messages:
            print(f"[{message.index}] {message.status} {message.sender} "
                  f"{message.timestamp}")
            if message.body:
                print("    " + sms_preview(message, 64))
        return 0
    if args.action == "delete":
        if args.index is None:
            error("usage: dji4ghub sms delete INDEX")
            return 2
        return sms_delete_cli(args.index, yes=args.yes)
    if args.index is None:
        error("usage: dji4ghub sms read INDEX")
        return 2
    ok, message, err = fetch_sms_message(args.index)
    if not ok or message is None:
        error(err)
        return 1
    print(f"Message #{message.index}")
    print(f"Status: {message.status}")
    print(f"From: {message.sender}")
    print(f"Date: {message.timestamp}")
    print("Message:")
    print(message.body)
    return 0


def probe_at(port: str, timeout: float = 0.8) -> bool:
    """True if *port* answers a bare AT command with OK.  Never raises."""
    return "OK" in at_exchange(port, "AT", timeout)


def find_at_port(force: bool = False) -> str | None:
    """Locate the modem's AT port; cached once found.

    A negative result is not cached, so a dongle plugged in after the tool
    starts is still picked up.
    """
    global _AT_PORT
    if _AT_PORT and not force:
        return _AT_PORT
    # Highest-numbered first: on Quectel-type modules the AT ports are the
    # higher interfaces, and opening the diagnostic interfaces can block for
    # several seconds before timing out.
    for candidate in sorted(Path("/dev").glob("ttyUSB*"), reverse=True):
        if probe_at(str(candidate)):
            _AT_PORT = str(candidate)
            return _AT_PORT
    _AT_PORT = None
    return None


def run_dji4g_at(
    cmd: str,
    timeout: float = 20,
    noninteractive: bool = False,
    port: str | None = None,
) -> Result:
    """Send a raw AT command via `dji4g at --port`, avoiding auto-discovery."""
    port = port or find_at_port()
    args = ["at"]
    if port:
        args += ["--port", port]
    args.append(cmd)
    return run_dji4g(args, timeout=timeout, noninteractive=noninteractive)


def dji4g_installed() -> bool:
    return shutil.which("dji4g") is not None


def dongle_usb_path() -> str | None:
    """sysfs device name (e.g. '4-1') of the DJI dongle, or None if unplugged."""
    for vendor_file in Path("/sys/bus/usb/devices").glob("*/idVendor"):
        try:
            if vendor_file.read_text(encoding="utf-8").strip() != DJI_USB_VID:
                continue
            product = vendor_file.with_name("idProduct").read_text(encoding="utf-8").strip()
        except OSError:
            continue
        if product == DJI_USB_PID:
            return vendor_file.parent.name
    return None


def dongle_net_state() -> tuple[str, str] | None:
    """`(iface, ipv4)` for the dongle's network interface, or None.

    The IPv4 string is "" when the interface exists but has no address yet.
    """
    usb_path = dongle_usb_path()
    if not usb_path:
        return None
    marker = f"/{usb_path}/"
    for net in Path("/sys/class/net").glob("*"):
        try:
            device = (net / "device").resolve()
        except OSError:
            continue
        if marker not in str(device):
            continue
        result = run(["ip", "-4", "-o", "addr", "show", "dev", net.name], timeout=3)
        match = re.search(r"inet (\d+(?:\.\d+){3})", result.out)
        return net.name, match.group(1) if match else ""
    return None


def dongle_summary() -> str:
    """One-line dongle/connection state for the GUI and menu (no AT access)."""
    if not dongle_usb_path():
        return "Dongle: NOT DETECTED"
    state = dongle_net_state()
    if state is None:
        return "Dongle: detected (no network interface yet)"
    iface, address = state
    if address:
        return f"Dongle: connected - {iface} {address}"
    return f"Dongle: detected - {iface} has no IP yet"


_AT_HELPER_TEMPLATE = """_at_send_raw() {
    local port="$1" cmd="$2" t="${3:-3}"  # __MARKER__
    if command -v python3 >/dev/null 2>&1 && [ -f /opt/dji4g-hub/dji4ghub.py ]; then
        python3 /opt/dji4g-hub/dji4ghub.py _at-send "$port" "$cmd" "$t" 2>/dev/null
        return $?
    fi
    stty -F "$port" 115200 raw -echo -echoe -echok -echoctl 2>/dev/null || true
    exec 3<>"$port" 2>/dev/null || return 1
    printf '%s\\r' "$cmd" >&3
    local end=$((SECONDS + t)) line
    while [ "$SECONDS" -lt "$end" ]; do
        if IFS= read -r -t 1 line <&3; then
            printf '%s\\n' "$line"
            case "$line" in *OK*|*ERROR*) break ;; esac
        fi
    done
    exec 3>&- 3<&-
}
"""


def _patch_scan_order(text: str) -> str:
    match = re.search(r"find_at_port\(\) \{.*?\n\}", text, re.S)
    if not match:
        return text
    body = match.group(0)
    needle = "for port in /dev/ttyUSB*; do"
    if needle not in body:
        return text
    replacement = (
        "for port in $(printf '%s\\n' /dev/ttyUSB* | sort -Vr); do "
        "# " + DJI4G_PATCH_MARKER
    )
    return text.replace(body, body.replace(needle, replacement, 1), 1)


_SMS_HELPER_TEMPLATE = """_at_send_sms() {
    local port="$1" phone="$2" msg="$3" t="${4:-15}"  # __MARKER__
    if command -v python3 >/dev/null 2>&1 && [ -f /opt/dji4g-hub/dji4ghub.py ]; then
        python3 /opt/dji4g-hub/dji4ghub.py _sms-send "$port" "$phone" "$msg" "$t" 2>/dev/null
        return $?
    fi
    _at_send_sms_fallback "$port" "$phone" "$msg" "$t"
}
"""


def _patch_sms_helper(text: str) -> str:
    match = re.search(r"_at_send_sms\(\) \{.*?\n\}", text, re.S)
    if not match:
        return text
    original = match.group(0)
    fallback = original.replace("_at_send_sms()", "_at_send_sms_fallback()", 1)
    replacement = _SMS_HELPER_TEMPLATE.replace("__MARKER__", DJI4G_SMS_MARKER) + "\n" + fallback
    return text.replace(original, replacement, 1)


def _patch_at_helper(text: str) -> str:
    match = re.search(r"_at_send_raw\(\) \{.*?\n\}", text, re.S)
    if not match:
        return text
    replacement = _AT_HELPER_TEMPLATE.replace("__MARKER__", DJI4G_HELPER_MARKER)
    return text.replace(match.group(0), replacement, 1)


def patch_dji4g_source(text: str) -> str:
    """Patch dji4g's AT handling for reliability (idempotent).

    Two changes:
    * find_at_port scans higher ttyUSB numbers first (lower diagnostic ports
      can block for seconds in the kernel on some boards).
    * _at_send_raw uses a single held-open fd (delegating to this script's
      _at-send helper when available) and returns as soon as OK/ERROR arrives,
      instead of open/write/close/reopen plus a full-timeout sleep.
    """
    if DJI4G_PATCH_MARKER not in text:
        text = _patch_scan_order(text)
    if DJI4G_HELPER_MARKER not in text:
        text = _patch_at_helper(text)
    if DJI4G_SMS_MARKER not in text:
        text = _patch_sms_helper(text)
    return text


# --------------------------------------------------------------------------- #
# APN persistence - shared by the GUI and both menus
# --------------------------------------------------------------------------- #


def real_user() -> str:
    """The invoking user, even when running under sudo."""
    return os.environ.get("SUDO_USER") or os.environ.get("USER") or "root"


def real_home() -> Path:
    """Home directory of the invoking user.

    Under sudo, HOME is the superuser's, so prefer the SUDO_USER account; when
    running unprivileged, honour HOME so an override (and XDG_CONFIG_HOME)
    behaves as the user expects.
    """
    if not is_root():
        env_home = os.environ.get("HOME")
        if env_home:
            return Path(env_home)
    if is_root() and os.environ.get("SUDO_USER"):
        try:
            return Path(pwd.getpwnam(os.environ["SUDO_USER"]).pw_dir)
        except KeyError:
            pass
    return Path(os.environ.get("HOME") or "/root")


def apn_config_path() -> Path:
    """`$XDG_CONFIG_HOME/dji4g-hub/apn`, defaulting to ~/.config - as the shell did."""
    xdg = os.environ.get("XDG_CONFIG_HOME")
    base = Path(xdg) if xdg else real_home() / ".config"
    return base / "dji4g-hub" / "apn"


def load_saved_apn(path: Path | None = None) -> str | None:
    path = path or apn_config_path()
    try:
        saved = path.read_text(encoding="utf-8").strip().splitlines()[0].strip()
    except (OSError, IndexError):
        return None
    return saved if valid_apn(saved) else None


def save_apn(apn: str, path: Path | None = None) -> bool:
    """Persist *apn* for the invoking user.  Returns False if it could not be stored."""
    path = path or apn_config_path()
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(apn + "\n", encoding="utf-8")
        if is_root():
            try:
                account = pwd.getpwnam(real_user())
            except KeyError:
                account = None
            if account is not None:
                os.chown(path, account.pw_uid, account.pw_gid)
                os.chown(path.parent, account.pw_uid, account.pw_gid)
        return True
    except OSError:
        return False


def resolve_apn(explicit: str | None, ask: bool = False) -> str:
    """Pick the APN: explicit flag > saved value > SIM suggestion > default."""
    if explicit:
        if not valid_apn(explicit):
            warn(f"Invalid APN '{explicit}' - using {DEFAULT_APN} instead.")
            return DEFAULT_APN
        return explicit.strip()

    saved = load_saved_apn()
    if saved:
        return saved

    suggestion = DEFAULT_APN
    detected = detect_sim_apn(interactive=ask)
    if detected:
        telco, apn = detected
        info(f"Detected {telco} SIM - suggesting APN: {apn}")
        suggestion = apn

    if not ask or not sys.stdin.isatty():
        return suggestion

    print(f"  Examples: {APN_EXAMPLES}")
    try:
        answer = input(f"APN [{suggestion}]: ").strip()
    except EOFError:
        answer = ""
    if not answer:
        return suggestion
    if not valid_apn(answer):
        warn(f"Invalid APN '{answer}' - using {suggestion}.")
        return suggestion
    return answer


# --------------------------------------------------------------------------- #
# Wi-Fi hotspot (share the 4G connection via NetworkManager shared mode)
# --------------------------------------------------------------------------- #

HOTSPOT_PROFILE = "dji4ghub-hotspot"
HOTSPOT_ADDRESS = "10.42.0.1/24"


def hotspot_config_path() -> Path:
    return apn_config_path().parent / "hotspot.json"


def load_hotspot_settings() -> dict:
    try:
        data = json.loads(hotspot_config_path().read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def save_hotspot_settings(settings: dict) -> bool:
    path = hotspot_config_path()
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(settings, indent=2) + "\n", encoding="utf-8")
        if is_root():
            try:
                account = pwd.getpwnam(real_user())
            except KeyError:
                account = None
            if account is not None:
                os.chown(path, account.pw_uid, account.pw_gid)
                os.chown(path.parent, account.pw_uid, account.pw_gid)
        return True
    except OSError:
        return False


def valid_ssid(value: str) -> bool:
    if not value or "\n" in value or "\r" in value:
        return False
    return len(value.encode("utf-8")) <= 32


def valid_hotspot_password(value: str) -> bool:
    return 8 <= len(value) <= 63 and all(32 <= ord(ch) < 127 for ch in value)


def generate_hotspot_password(length: int = 12) -> str:
    alphabet = "abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"
    return "".join(secrets.choice(alphabet) for _ in range(length))


def default_hotspot_ssid() -> str:
    host = re.sub(r"[^A-Za-z0-9_-]+", "-", socket.gethostname()).strip("-") or "device"
    return ("DJI4G-" + host)[:32]


def _tool_exists(name: str) -> bool:
    if shutil.which(name):
        return True
    return any((Path(directory) / name).exists()
               for directory in ("/usr/sbin", "/usr/bin", "/sbin", "/bin"))


def nmcli_available() -> bool:
    return _tool_exists("nmcli")


def _nmcli_failed(result: Result) -> bool:
    """nmcli can exit 0 while printing an authorization/activation error."""
    if not result.ok:
        return True
    low = result.out.lower()
    return (low.lstrip().startswith("error")
            or "not authorized" in low
            or "insufficient privileges" in low)


def run_nmcli(args: list[str], timeout: float = 60, escalate: bool = False,
              noninteractive: bool = False) -> Result:
    """Run nmcli; if it is not authorised directly, retry through sudo.

    Returns a non-zero Result when nmcli exits 0 but reports an error such as
    "not authorized", so callers do not treat a silent failure as success.
    """
    result = run(["nmcli"] + args, timeout=timeout)
    if _nmcli_failed(result) and escalate and not is_root():
        prefix = ["sudo", "-n"] if noninteractive else ["sudo"]
        result = run(prefix + ["nmcli"] + args, timeout=timeout)
    if _nmcli_failed(result):
        return Result(1, result.out)
    return result


def parse_wifi_devices(output: str) -> list[dict]:
    devices = []
    for line in output.splitlines():
        parts = line.split(":", 2)
        if len(parts) != 3:
            continue
        name, dtype, state = parts
        if dtype == "wifi":
            devices.append({"name": name, "state": state})
    return devices


def wifi_devices() -> list[dict]:
    result = run(["nmcli", "-t", "-f", "DEVICE,TYPE,STATE", "device"], timeout=15)
    return parse_wifi_devices(result.out)


def wifi_ap_supported(iface: str) -> bool:
    result = run(["nmcli", "-f", "WIFI-PROPERTIES.AP", "device", "show", iface], timeout=15)
    match = re.search(r"WIFI-PROPERTIES\.AP:\s*(\S+)", result.out)
    return bool(match and match.group(1).lower() == "yes")


def pick_hotspot_iface(force: bool = False) -> tuple[str | None, str | None]:
    """Choose an AP-capable Wi-Fi interface, preferring an unused one."""
    if not nmcli_available():
        return None, "NetworkManager (nmcli) is not installed."
    devices = [d for d in wifi_devices() if wifi_ap_supported(d["name"])]
    if not devices:
        return None, "No AP-capable Wi-Fi interface found."
    free = [d for d in devices if d["state"] == "disconnected"]
    if free:
        return free[0]["name"], None
    if force:
        return devices[0]["name"], None
    summary = ", ".join(f"{d['name']} ({d['state']})" for d in devices)
    return None, ("No free Wi-Fi interface: " + summary +
                  ". Use --iface <name> --force to take it over (drops its current connection).")


def iface_ipv4(iface: str) -> str | None:
    result = run(["ip", "-4", "-o", "addr", "show", "dev", iface], timeout=5)
    match = re.search(r"inet (\d+(?:\.\d+){3})", result.out)
    return match.group(1) if match else None


def parse_hotspot_active(output: str) -> tuple[bool, str | None]:
    for line in output.splitlines():
        parts = line.split(":")
        if len(parts) >= 2 and parts[0] == HOTSPOT_PROFILE:
            return True, parts[1]
    return False, None


def hotspot_state() -> tuple[bool, str | None]:
    if not nmcli_available():
        return False, None
    result = run(["nmcli", "-t", "-f", "NAME,DEVICE", "connection", "show", "--active"],
                 timeout=15)
    return parse_hotspot_active(result.out)


def default_route_dev() -> str | None:
    result = run(["ip", "route", "show", "default"], timeout=5)
    match = re.search(r"dev (\S+)", result.out)
    return match.group(1) if match else None


def hotspot_summary() -> str:
    active, iface = hotspot_state()
    if not active:
        return "Hotspot: off"
    ip = iface_ipv4(iface) if iface else None
    return f"Hotspot: on ({iface} {ip or '?'})"


def _wait_hotspot_state(want_active: bool, timeout: float = 3.0) -> bool:
    deadline = time.monotonic() + timeout
    while True:
        if hotspot_state()[0] == want_active:
            return True
        if time.monotonic() >= deadline:
            return False
        time.sleep(0.25)


def hotspot_short() -> str:
    active, iface = hotspot_state()
    return f"on ({iface})" if active else "off"


def hotspot_start(ssid: str | None = None, password: str | None = None,
                  iface: str | None = None, band: str | None = None,
                  channel: int | None = None, force: bool = False,
                  noninteractive: bool = False, emit=None) -> int:
    emit = emit or (lambda line: print(line))
    if not nmcli_available():
        emit("ERROR: NetworkManager (nmcli) is not installed.")
        return 1
    if not _tool_exists("dnsmasq"):
        emit("WARNING: dnsmasq not found; NetworkManager shared mode may fail "
             "(install dnsmasq-base).")
    settings = load_hotspot_settings()
    ssid = (ssid or settings.get("ssid") or default_hotspot_ssid()).strip()
    if not valid_ssid(ssid):
        emit(f"ERROR: invalid SSID {ssid!r} (1-32 bytes, no newlines).")
        return 2
    password = password or settings.get("password") or generate_hotspot_password()
    if not valid_hotspot_password(password):
        emit("ERROR: Wi-Fi password must be 8-63 printable ASCII characters.")
        return 2
    if iface:
        devices = {d["name"]: d for d in wifi_devices()}
        device = devices.get(iface)
        if device is None:
            emit(f"ERROR: {iface} is not a Wi-Fi interface.")
            return 1
        if not wifi_ap_supported(iface):
            emit(f"ERROR: {iface} does not support AP mode.")
            return 1
        if device["state"] != "disconnected" and not force:
            emit(f"ERROR: {iface} is {device['state']}; switching it to a hotspot "
                 "will drop its current connection. Pass --force to continue.")
            return 1
    else:
        iface, error = pick_hotspot_iface(force=force)
        if error:
            emit("ERROR: " + error)
            return 1
    if band is not None and band not in ("bg", "a"):
        emit("ERROR: --band must be bg or a.")
        return 2
    if channel is not None and not (1 <= channel <= 165):
        emit("ERROR: invalid channel.")
        return 2
    uplink = default_route_dev()
    if uplink and not uplink.startswith("usb"):
        emit(f"WARNING: default route is via {uplink}, not the 4G dongle; "
             f"hotspot clients will use {uplink} for internet.")
    if run_nmcli(["connection", "show", HOTSPOT_PROFILE], timeout=15).ok:
        run_nmcli(["connection", "down", HOTSPOT_PROFILE], timeout=30,
                  escalate=True, noninteractive=noninteractive)
        run_nmcli(["connection", "delete", HOTSPOT_PROFILE], timeout=30,
                  escalate=True, noninteractive=noninteractive)
    add = [
        "connection", "add", "type", "wifi", "ifname", iface,
        "con-name", HOTSPOT_PROFILE, "connection.autoconnect", "no",
        "wifi.mode", "ap", "wifi.ssid", ssid,
        "wifi-sec.key-mgmt", "wpa-psk", "wifi-sec.psk", password,
        "ipv4.method", "shared", "ipv4.addresses", HOTSPOT_ADDRESS,
        "ipv6.method", "ignore",
    ]
    if band:
        add += ["802-11-wireless.band", band]
    if channel:
        add += ["802-11-wireless.channel", str(channel)]
    result = run_nmcli(add, timeout=60, escalate=True, noninteractive=noninteractive)
    if not result.ok:
        emit("ERROR: could not create hotspot profile: " + result.out.strip())
        return 1
    result = run_nmcli(["connection", "up", HOTSPOT_PROFILE], timeout=90,
                       escalate=True, noninteractive=noninteractive)
    if not result.ok:
        emit("ERROR: could not start hotspot: " + result.out.strip())
        return 1
    if not _wait_hotspot_state(True):
        emit("ERROR: NetworkManager did not activate the hotspot.")
        return 1
    save_hotspot_settings({"ssid": ssid, "password": password, "iface": iface,
                           "band": band or "", "channel": str(channel or "")})
    emit("Hotspot started.")
    emit(f"  SSID: {ssid}")
    emit(f"  Password: {password}")
    emit(f"  Interface: {iface}")
    emit(f"  Address: {HOTSPOT_ADDRESS} (clients get 10.42.0.x)")
    uplink_note = "" if uplink and uplink.startswith("usb") else " (not the 4G dongle!)"
    emit(f"  Uplink: {uplink or 'unknown'}{uplink_note}")
    return 0


def hotspot_stop(noninteractive: bool = False, emit=None) -> int:
    emit = emit or (lambda line: print(line))
    if not nmcli_available():
        emit("ERROR: NetworkManager (nmcli) is not installed.")
        return 1
    active, iface = hotspot_state()
    if not active:
        emit("Hotspot is not active.")
        return 0
    result = run_nmcli(["connection", "down", HOTSPOT_PROFILE], timeout=60,
                       escalate=True, noninteractive=noninteractive)
    if result.ok and not _wait_hotspot_state(False):
        result = Result(1, result.out or "hotspot is still active")
    if not result.ok:
        emit("ERROR: could not stop hotspot: " + result.out.strip())
        emit("Hint: NetworkManager may require root, e.g. sudo dji4ghub hotspot stop.")
        return 1
    emit(f"Hotspot stopped ({iface or 'unknown interface'}).")
    return 0


def hotspot_status_command() -> int:
    active, iface = hotspot_state()
    settings = load_hotspot_settings()
    print("Hotspot: " + ("active" if active else "off"))
    if settings.get("ssid"):
        print(f"  SSID: {settings['ssid']}")
    if settings.get("password"):
        print(f"  Password: {settings['password']}")
    if active:
        print(f"  Interface: {iface}")
        ip = iface_ipv4(iface) if iface else None
        print(f"  Address: {ip or '?'}")
    print(f"  Default route: {default_route_dev() or 'none'}")
    print(f"  {dongle_summary()}")
    return 0


def hotspot_set(ssid: str | None = None, password: str | None = None, emit=None) -> int:
    """Save hotspot SSID/password without starting the AP."""
    emit = emit or (lambda line: print(line))
    settings = load_hotspot_settings()
    if ssid is None and password is None:
        return hotspot_settings_prompt()
    if ssid is not None:
        ssid = ssid.strip()
        if not valid_ssid(ssid):
            emit(f"ERROR: invalid SSID {ssid!r} (1-32 bytes, no newlines).")
            return 2
        settings["ssid"] = ssid
    if password is not None:
        if not valid_hotspot_password(password):
            emit("ERROR: Wi-Fi password must be 8-63 printable ASCII characters.")
            return 2
        settings["password"] = password
    if not settings.get("ssid"):
        settings["ssid"] = default_hotspot_ssid()
    if not settings.get("password"):
        settings["password"] = generate_hotspot_password()
    if not save_hotspot_settings(settings):
        emit("ERROR: could not save hotspot settings.")
        return 1
    emit(f"Saved hotspot settings: SSID '{settings['ssid']}', password '{settings['password']}'.")
    active, _ = hotspot_state()
    emit("Hotspot is running; restart it to apply." if active else
         "Run 'dji4ghub hotspot start' to use them.")
    return 0


def hotspot_settings_prompt() -> int:
    settings = load_hotspot_settings()
    ssid = settings.get("ssid") or default_hotspot_ssid()
    password = settings.get("password") or ""
    print(f"Current hotspot SSID: {ssid}")
    if password:
        print(f"Current hotspot password: {password}")
    try:
        answer = input(f"Hotspot SSID [{ssid}]: ").strip()
    except (EOFError, KeyboardInterrupt):
        return 0
    if answer:
        if not valid_ssid(answer):
            print("Invalid SSID (1-32 bytes, no newlines).")
            return 2
        ssid = answer
    try:
        if password:
            answer = input(f"Hotspot password [{password}]: ").strip()
        else:
            answer = input("Hotspot password (8-63 chars, blank = generate): ").strip()
    except (EOFError, KeyboardInterrupt):
        return 0
    if answer:
        if not valid_hotspot_password(answer):
            print("Invalid password (8-63 printable ASCII characters).")
            return 2
        password = answer
    elif not password:
        password = generate_hotspot_password()
    settings.update({"ssid": ssid, "password": password})
    if not save_hotspot_settings(settings):
        print("ERROR: could not save hotspot settings.")
        return 1
    print(f"Saved hotspot settings: SSID '{ssid}', password '{password}'.")
    print("Use 'h' to start the hotspot (restart it if it is already running).")
    return 0


def hotspot_command(args) -> int:
    noninteractive = not sys.stdin.isatty()
    if args.action == "start":
        return hotspot_start(ssid=args.ssid, password=args.password, iface=args.iface,
                             band=args.band, channel=args.channel, force=args.force,
                             noninteractive=noninteractive)
    if args.action == "stop":
        return hotspot_stop(noninteractive=noninteractive)
    if args.action == "set":
        return hotspot_set(args.ssid, args.password)
    return hotspot_status_command()


# --------------------------------------------------------------------------- #
# File renderers (pure functions, unit-tested)
# --------------------------------------------------------------------------- #


def render_sudoers(user: str) -> str:
    """NOPASSWD rules scoped to dji4g and the hotspot start/stop commands."""
    return (
        f"# Allow {user} to run dji4g without a password so the GUI works smoothly\n"
        f"{user} ALL=(ALL) NOPASSWD: /usr/local/bin/dji4g, /usr/bin/dji4g\n"
        f"# Allow the GUI hotspot button to start/stop the NetworkManager hotspot\n"
        f"{user} ALL=(ALL) NOPASSWD: /usr/local/bin/dji4ghub hotspot start, "
        f"/usr/local/bin/dji4ghub hotspot stop, "
        f"/usr/local/bin/dji4ghub hotspot start --force\n"
    )


def render_desktop(apn: str) -> str:
    return (
        "[Desktop Entry]\n"
        "Type=Application\n"
        "Name=DJI 4G Hub\n"
        f"Comment=Manage DJI 4G Dongle Connection (APN: {apn})\n"
        f"Exec={GUI_WRAPPER}\n"
        f"Icon={ICON_FILE}\n"
        "Terminal=false\n"
        "Categories=Network;Utility;\n"
        "StartupNotify=true\n"
    )


def render_gui_wrapper() -> str:
    """Thin python launcher, so no shell quoting is involved."""
    return (
        "#!/usr/bin/env python3\n"
        '"""Launch the DJI 4G Management Hub GUI."""\n'
        "import runpy\n"
        "import sys\n\n"
        f"sys.argv = [{str(APP_SCRIPT)!r}, 'gui'] + sys.argv[1:]\n"
        f"runpy.run_path({str(APP_SCRIPT)!r}, run_name='__main__')\n"
    )


def render_menu_wrapper() -> str:
    return (
        "#!/usr/bin/env python3\n"
        '"""Launch the DJI 4G text menu."""\n'
        "import runpy\n"
        "import sys\n\n"
        f"sys.argv = [{str(APP_SCRIPT)!r}, 'menu'] + sys.argv[1:]\n"
        f"runpy.run_path({str(APP_SCRIPT)!r}, run_name='__main__')\n"
    )


def render_udev_rule() -> str:
    """Expose the module's AT ports at plug/boot, without `dji4g connect`.

    dji4g only registers 2ca3:4006 with the option driver during connect, so
    on a fresh boot there are no ttyUSB nodes and AT-dependent features (APN
    detection, status, ECM setup) have nothing to talk to.
    """
    return (
        "# dj4ghub: expose the DJI 4G module's AT ports without running dji4g connect\n"
        'ACTION=="add", SUBSYSTEM=="usb", ATTR{idVendor}=="2ca3", ATTR{idProduct}=="4006", '
        "RUN+=\"/bin/sh -c 'modprobe option; echo 2ca3 4006 ff > "
        "/sys/bus/usb-serial/drivers/option1/new_id'\"\n"
    )


def render_cli_wrapper() -> str:
    """`dji4ghub <subcommand>` for the deployed copy."""
    return (
        "#!/usr/bin/env python3\n"
        '"""Run the installed dj4ghub toolkit."""\n'
        "import runpy\n"
        "import sys\n\n"
        f"sys.argv = [{str(APP_SCRIPT)!r}] + sys.argv[1:]\n"
        f"runpy.run_path({str(APP_SCRIPT)!r}, run_name='__main__')\n"
    )


# --------------------------------------------------------------------------- #
# Installer
# --------------------------------------------------------------------------- #

APT_PACKAGES_GUI = ("python3-tk", "curl", "socat", "network-manager", "usbutils",
                    "dnsmasq-base", "nftables")
APT_PACKAGES_MENU = ("curl", "socat", "network-manager", "usbutils",
                     "dnsmasq-base", "nftables")


class Installer:
    def __init__(self, apn: str | None, with_gui: bool, target: str,
                 dry_run: bool = False, apply_apn_now: bool = False,
                 ask: bool = True) -> None:
        self.apn = apn
        self.with_gui = with_gui
        self.target = target
        self.dry_run = dry_run
        self.apply_apn_now = apply_apn_now
        self.ask = ask
        self.steps: list[tuple[str, object]] = []

    # -- helpers ---------------------------------------------------------- #

    def _write(self, path: Path, content: str, mode: int, owner: str | None = None) -> None:
        """Write a root-owned file atomically, creating parents as needed."""
        if self.dry_run:
            info(f"[dry-run] would write {path} (mode {oct(mode)})")
            return
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        os.chmod(path, mode)
        if owner:
            try:
                account = pwd.getpwnam(owner)
            except KeyError:
                return
            os.chown(path, account.pw_uid, account.pw_gid)

    def _apt_install(self, packages: tuple[str, ...]) -> None:
        missing = [p for p in packages if not self._dpkg_installed(p)]
        if not missing:
            info("All system packages already present, skipping apt.")
            return
        if self.dry_run:
            info(f"[dry-run] would apt-get install {' '.join(missing)}")
            return
        info(f"Installing: {' '.join(missing)}")
        apt = ["apt-get", "-y", "-qq"]
        if not run(["apt-get", "update", "-qq"], timeout=600).ok:
            warn("apt-get update failed; trying install anyway.")
        result = run(apt + ["install"] + missing, timeout=900)
        if not result.ok:
            raise InstallError(f"apt-get install failed:\n{result.out.strip()}")

    @staticmethod
    def _dpkg_installed(package: str) -> bool:
        return run(["dpkg-query", "-W", "-f=${Status}", package], timeout=20).out.strip() == (
            "install ok installed"
        )

    # -- steps ------------------------------------------------------------ #

    def step_signature(self) -> None:
        info(f"dj4ghub {__version__} - target: {self.target}")
        info(f"Front-end: {'Tkinter GUI + CLI' if self.with_gui else 'CLI menu'}")
        if self.apn:
            info(f"APN: {self.apn}")
        info(f"Invoking user: {real_user()} ({real_home()})")

    def step_dependencies(self) -> None:
        packages = APT_PACKAGES_GUI if self.with_gui else APT_PACKAGES_MENU
        self._apt_install(packages)
        # dji4g's preflight expects the ModemManager package, but the daemon
        # grabs the modem's AT ports and breaks `dji4g at`/`status`; stop it.
        self._apt_install(("modemmanager",))
        self._disable_modemmanager()

    def _disable_modemmanager(self) -> None:
        if self.dry_run:
            info("[dry-run] would stop and disable ModemManager")
            return
        if not shutil.which("systemctl"):
            return
        result = run(["systemctl", "disable", "--now", "ModemManager"], timeout=60)
        if result.ok:
            info("Stopped and disabled ModemManager (it holds the modem's AT ports).")
        else:
            warn("Could not stop ModemManager; if AT commands fail, run: "
                 "sudo systemctl disable --now ModemManager")

    def step_dji4g(self) -> None:
        if dji4g_installed():
            info("dji4g already installed, skipping.")
        elif self.dry_run:
            info(f"[dry-run] would install dji4g from {DJI4G_INSTALL_URL}")
        else:
            info("Installing the dji4g backend ...")
            script = run(["curl", "-fsSL", DJI4G_INSTALL_URL], timeout=120)
            if not script.ok or not script.out.strip():
                raise InstallError(
                    "Could not download the dji4g installer. "
                    f"Install it manually:\n  curl -fsSL {DJI4G_INSTALL_URL} | sh"
                )
            result = run(["sh"], timeout=600, input_text=script.out)
            if not result.ok or not dji4g_installed():
                raise InstallError(
                    "dji4g installation failed. Check the network and install it manually:\n"
                    f"  curl -fsSL {DJI4G_INSTALL_URL} | sh"
                )
        self._install_at_port_support()
        self._patch_dji4g_at_port_order()

    def _patch_dji4g_at_port_order(self) -> None:
        """Make dji4g itself prefer the higher ttyUSB ports for AT."""
        if self.dry_run:
            info("[dry-run] would patch dji4g's AT-port scan order")
            return
        location = shutil.which("dji4g")
        if not location:
            warn("dji4g not found; skipping the AT-port scan patch.")
            return
        path = Path(location).resolve()
        try:
            original = path.read_text(encoding="utf-8")
        except OSError as exc:
            warn(f"Could not read {path}: {exc}")
            return
        if (DJI4G_PATCH_MARKER in original and DJI4G_HELPER_MARKER in original
                and DJI4G_SMS_MARKER in original):
            info("dji4g AT handling already patched.")
            return
        patched = patch_dji4g_source(original)
        if patched == original:
            warn("Could not patch dji4g's AT handling (unrecognised version); "
                 "status/info/signal may be slow or inconsistent.")
            return
        try:
            mode = path.stat().st_mode
            path.write_text(patched, encoding="utf-8")
            os.chmod(path, mode)
        except OSError as exc:
            warn(f"Could not patch dji4g: {exc}")
            return
        info("Patched dji4g AT/SMS handling (port scan order + single-fd helpers).")

    def _install_at_port_support(self) -> None:
        """Make the AT ports appear on this boot and every boot after."""
        if self.dry_run:
            info(f"[dry-run] would write {UDEV_RULE} and load the option driver")
            return
        UDEV_RULE.parent.mkdir(parents=True, exist_ok=True)
        UDEV_RULE.write_text(render_udev_rule(), encoding="utf-8")
        os.chmod(UDEV_RULE, 0o644)
        run(["udevadm", "control", "--reload-rules"], timeout=30)
        run(["modprobe", "option"], timeout=30)
        try:
            Path("/sys/bus/usb-serial/drivers/option1/new_id").write_text(
                "2ca3 4006 ff\n", encoding="utf-8")
        except OSError:
            warn("Could not register 2ca3:4006 with the option driver; "
                 "run `dji4g connect` once to load the AT ports.")

    def step_apn(self) -> None:
        if self.apn is None:
            self.apn = resolve_apn(None, ask=self.ask)
        info(f"APN: {self.apn}")
        if self.dry_run:
            info(f"[dry-run] would save APN '{self.apn}' to {apn_config_path()}")
        elif save_apn(self.apn):
            info(f"Saved APN '{self.apn}' to {apn_config_path()}")
        else:
            warn(f"Could not save the APN to {apn_config_path()}; "
                 "the front-end will still default to it.")

        if not self.apply_apn_now:
            return
        if not dji4g_installed():
            warn("dji4g not found, skipping APN application.")
            return
        if self.dry_run:
            info(f"[dry-run] would apply APN '{self.apn}' and reboot the module")
            return
        info(f"Applying APN '{self.apn}' to the module ...")
        result = run_dji4g_at(f'AT+QICSGP=1,1,"{self.apn}","","",0', timeout=45)
        if not result.ok:
            warn("Could not set the APN via AT command; set it later with: "
                 f"dji4ghub.py apn --set {self.apn} --apply")
            return
        info("Rebooting the module to apply the APN ...")
        run_dji4g_at("AT+CFUN=1,1", timeout=45)
        time.sleep(5)

    def step_deploy(self) -> None:
        source = Path(__file__).resolve()
        if source == APP_SCRIPT:
            info("Already running from the installed location, skipping copy.")
            return
        if self.dry_run:
            info(f"[dry-run] would install {source} -> {APP_SCRIPT}")
            return
        APP_DIR.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, APP_SCRIPT)
        os.chmod(APP_SCRIPT, 0o755)
        wrappers = [(MENU_WRAPPER, render_menu_wrapper()),
                    (CLI_WRAPPER, render_cli_wrapper())]
        if self.with_gui:
            wrappers.insert(0, (GUI_WRAPPER, render_gui_wrapper()))
        for path, content in wrappers:
            path.write_text(content, encoding="utf-8")
            os.chmod(path, 0o755)
        if self.target == "cardputer-zero":
            self._patch_cardputer_launcher()
        info(f"Installed application to {APP_DIR}")

    def step_sudoers(self, user: str) -> None:
        if not self.with_gui:
            info("CLI-only install: no passwordless sudo rule needed.")
            return
        if self.dry_run:
            info(f"[dry-run] would write {SUDOERS_FILE}")
            return
        SUDOERS_DIR.mkdir(parents=True, exist_ok=True)
        # Validate in a temp file before touching the real one, so a syntax
        # error can never leave the system with a broken sudoers.d entry.
        handle, temp_name = tempfile.mkstemp(dir=SUDOERS_DIR, prefix=".dji4g-hub.")
        os.close(handle)
        temp = Path(temp_name)
        try:
            temp.write_text(render_sudoers(user), encoding="utf-8")
            os.chmod(temp, 0o440)
            check = run(["visudo", "-cf", str(temp)], timeout=30)
            if not check.ok:
                warn("sudoers syntax check failed; not installing the rule.")
                return
            os.replace(temp, SUDOERS_FILE)
        finally:
            temp.unlink(missing_ok=True)
        info(f"Installed scoped sudo rule for '{user}' ({SUDOERS_FILE}).")

    def _patch_cardputer_launcher(self) -> None:
        if self.dry_run:
            info("[dry-run] would add a DJI 4G entry to the Cardputer launcher")
            return
        if not CARD_LAUNCHER.exists():
            return
        try:
            original = CARD_LAUNCHER.read_text(encoding="utf-8")
        except OSError as exc:
            warn(f"Could not read {CARD_LAUNCHER}: {exc}")
            return
        if CARD_LAUNCHER_MARKER in original:
            info("Cardputer launcher already has the DJI 4G entry.")
            return
        patched = patch_cardputer_launcher_source(original)
        if patched == original:
            warn("Cardputer launcher not recognised; not adding a DJI 4G entry.")
            return
        try:
            mode = CARD_LAUNCHER.stat().st_mode
            CARD_LAUNCHER.write_text(patched, encoding="utf-8")
            os.chmod(CARD_LAUNCHER, mode)
        except OSError as exc:
            warn(f"Could not update {CARD_LAUNCHER}: {exc}")
            return
        info("Added DJI 4G (key d) to the Cardputer launcher.")

    def step_icons(self, user: str) -> None:
        if not self.with_gui:
            return
        self._write(ICON_FILE, ICON_SVG, 0o644, owner=user)

    def step_desktop(self, user: str) -> None:
        if not self.with_gui:
            return
        desktop = real_home() / "Desktop" / f"{APP_NAME}.desktop"
        self._write(desktop, render_desktop(self.apn), 0o755, owner=user)
        self._write(SYSTEM_DESKTOP, render_desktop(self.apn), 0o644)
        if not self.dry_run:
            info(f"Installed desktop launcher: {desktop}")

    def run_all(self) -> None:
        user = real_user()
        self.step_signature()
        for label, action in (
            ("Step 1/6: system dependencies", self.step_dependencies),
            ("Step 2/6: dji4g backend", self.step_dji4g),
            ("Step 3/6: application payload", self.step_deploy),
            ("Step 4/6: APN configuration", self.step_apn),
            ("Step 5/6: passwordless sudo", lambda: self.step_sudoers(user)),
            ("Step 6/6: icon and desktop entry", lambda: self._icons_and_desktop(user)),
        ):
            info(label)
            action()
        self.report()

    def _icons_and_desktop(self, user: str) -> None:
        self.step_icons(user)
        self.step_desktop(user)

    def report(self) -> None:
        print()
        info("Deployment complete.")
        print()
        print("  Usage:")
        if self.with_gui:
            print("    - Double-click the desktop icon 'DJI 4G Hub'")
            print("    - Or run: dji4g-gui")
            print("    - Or search 'DJI 4G Hub' in the application menu")
        print("    - Text menu: dji4g-menu   (or dji4ghub menu)")
        print()
        print(f"  APN: {self.apn}")
        print()
        print("  GUI command mapping:")
        print(f"    Connect     -> sudo dji4g {' '.join(CONNECT_ARGS)}")
        print("    Disconnect  -> sudo dji4g disconnect")
        print("    Status      -> sudo dji4g status")
        print("    Device Info -> sudo dji4g info")
        print("    Signal      -> sudo dji4g signal")
        print()
        if self.with_gui:
            print("  Note: the passwordless sudo rule applies ONLY to the dji4g")
            print("        command and the dji4ghub hotspot start/stop commands;")
            print("        it does not expand privileges for anything else.")
            print()
        if self.apply_apn_now:
            info("The module was rebooted to apply the APN.")
        info("First time here? Run the ECM setup once, then replug the dongle:")
        print("    sudo dji4ghub ecm     (or System -> First-Time Setup (ECM) in the text menu)")


# --------------------------------------------------------------------------- #
# Modem operations shared by the GUI and the menu
# --------------------------------------------------------------------------- #


def ecm_setup(
    reader=None,
    noninteractive: bool = False,
    set_usbid: bool = False,
) -> Result:
    """Switch the dongle out of DJI's private USB mode into ECM.

    `reader` is an optional callable receiving each progress line, so the GUI
    can stream output while the menu prints it.  `noninteractive` makes the
    sudo calls fail fast instead of waiting for a password on a dead terminal.

    The USB ID is left alone by default: dji4g v2 only recognises `2ca3:4006`,
    and `AT+QCFG="usbnet",1` is enough to get the ECM interface.  Pass
    `set_usbid=True` (CLI: `dji4ghub ecm --usbid`) for the older
    `2C7C:0125` community setup when not using dji4g v2.
    """
    emit = reader or (lambda line: print(line))
    steps: list[tuple[str, str]] = [('AT+QCFG="usbnet",1', "Set USB mode to ECM")]
    if set_usbid:
        steps.append((f'AT+QCFG="usbid",{QTEL_USBID}',
                      "Set USB ID to Quectel EC25 (2C7C:0125)"))
    steps.append(("AT+CFUN=1,1", "Reboot module"))

    emit("--- First-Time ECM Setup ---")
    emit("USB ID left unchanged (dji4g v2 expects 2ca3:4006)." if not set_usbid
         else "Setting USB ID to 2C7C:0125 (dji4g v2 will no longer find it).")
    last = Result(0, "")
    total = len(steps)
    for index, (command, label) in enumerate(steps, 1):
        emit(f"[{index}/{total}] {label} ...")
        last = run_dji4g_at(command, timeout=45, noninteractive=noninteractive)
        emit(last.out.strip() or "(no output)")
        if not last.ok and index == 1:
            emit("ERROR: Could not switch to ECM mode. Is the dongle connected?")
            return last
        if not last.ok and "usbid" in command:
            emit("WARNING: Could not set the USB ID; you may need to do it manually.")
    emit("Setup commands sent.")
    emit("If the dongle does not reappear on its own, physically unplug and "
         "replug it so the system re-detects it in ECM mode.")
    return last


def apply_apn(apn: str, emit=None) -> bool:
    """Set the PDP context APN and reboot the module.  True on success."""
    emit = emit or (lambda line: print(line))
    emit(f'[1/2] Setting APN to "{apn}" ...')
    result = run_dji4g_at(f'AT+QICSGP=1,1,"{apn}","","",0', timeout=45)
    emit(result.out.strip() or "(no output)")
    if not result.ok:
        emit("ERROR: Could not set the APN.")
        return False
    emit("[2/2] Rebooting module to apply ...")
    result = run_dji4g_at("AT+CFUN=1,1", timeout=45)
    emit(result.out.strip() or "(no output)")
    emit("APN set. The module is rebooting - wait about 10 seconds, then connect.")
    return True


# --------------------------------------------------------------------------- #
# Compact single-key menu for the Cardputer Zero 53x14 console
# --------------------------------------------------------------------------- #

CARD_INNER = 51  # inner width; the Cardputer console is 53 columns including borders
_C_BLUE = "\033[34m"
_C_CYAN = "\033[1;36m"
_C_YELLOW = "\033[1;33m"
_C_WHITE = "\033[1;37m"
_C_DIM = "\033[90m"
_C_RESET = "\033[0m"


def _card_row(plain: str, coloured: str | None = None) -> str:
    if len(plain) > CARD_INNER:
        plain = plain[:CARD_INNER]
        coloured = None
    pad = " " * (CARD_INNER - len(plain))
    content = coloured if coloured is not None else plain
    return f"{_C_BLUE}\u2551{_C_RESET}{content}{pad}{_C_BLUE}\u2551{_C_RESET}"


def _compact_pair(left: tuple[str, str] | None,
                  right: tuple[str, str] | None,
                  colw: int = 26) -> tuple[str, str]:
    inner = CARD_INNER
    ln, ll = left if left else ("", "")
    rn, rl = right if right else ("", "")
    ll = ll[:colw - 3]
    rl = rl[:max(3, inner - colw - 3)]
    left_plain = f" {ln} {ll}" if ln else ""
    right_plain = f" {rn} {rl}" if rn else ""
    lpad = " " * (colw - len(left_plain))
    rpad = " " * (inner - colw - len(right_plain))
    plain = left_plain + lpad + right_plain + rpad
    left_col = (f" {_C_YELLOW}{ln}{_C_RESET} {_C_WHITE}{ll}{_C_RESET}"
                if ln else "")
    right_col = (f" {_C_YELLOW}{rn}{_C_RESET} {_C_WHITE}{rl}{_C_RESET}"
                 if rn else "")
    coloured = left_col + lpad + right_col + rpad
    return plain, coloured


def _compact_header(title: str, subtitle: str | None = None) -> list[str]:
    inner = CARD_INNER
    hline = "\u2550" * inner
    left_pad = (inner - len(title)) // 2
    title_plain = " " * left_pad + title + " " * (inner - left_pad - len(title))
    title_col = (" " * left_pad + f"{_C_CYAN}{title}{_C_RESET}"
                 + " " * (inner - left_pad - len(title)))
    lines = [
        f"{_C_BLUE}\u2554{hline}\u2557{_C_RESET}",
        _card_row(title_plain, title_col),
    ]
    if subtitle is not None:
        lines.append(_card_row(f" {subtitle}"))
    lines.append(f"{_C_BLUE}\u2560{hline}\u2563{_C_RESET}")
    return lines


def render_compact_screen(apn: str, summary: str,
                          hotspot: str | None = None) -> str:
    """Return the 53-column Cardputer main menu (no trailing newline)."""
    inner = CARD_INNER
    hline = "\u2550" * inner
    lines = _compact_header("DJI 4G DONGLE", summary)
    left = [
        ("1", "Connect"), ("3", "SMS"), ("5", "System"),
        ("8", f"Set APN ({apn})"),
    ]
    right = [
        ("2", "Disconnect"), ("4", "Hotspot"), ("7", "Diagnostic"),
        ("9", "Back"),
    ]
    for pair in zip(left, right):
        plain, coloured = _compact_pair(*pair)
        lines.append(_card_row(plain, coloured))
    if hotspot is not None:
        text = f" Hotspot: {hotspot}"
        lines.append(_card_row(text, f"{_C_DIM}{text}{_C_RESET}"))
    hint = "  press a key to select"
    lines += [
        f"{_C_BLUE}\u2560{hline}\u2563{_C_RESET}",
        _card_row(hint, f"{_C_DIM}{hint}{_C_RESET}"),
        f"{_C_BLUE}\u255a{hline}\u255d{_C_RESET}",
    ]
    return "\n".join(lines)


def render_compact_submenu(title: str, subtitle: str,
                           items: list[tuple[str, str]]) -> str:
    """Return a 53-column grouped submenu (SMS / Hotspot / System)."""
    inner = CARD_INNER
    hline = "\u2550" * inner
    lines = _compact_header(title, subtitle)
    for i in range(0, len(items), 2):
        left = items[i] if i < len(items) else None
        right = items[i + 1] if i + 1 < len(items) else None
        plain, coloured = _compact_pair(left, right, colw=25)
        lines.append(_card_row(plain, coloured))
    hint = "  press a key to select"
    lines += [
        f"{_C_BLUE}\u2560{hline}\u2563{_C_RESET}",
        _card_row(hint, f"{_C_DIM}{hint}{_C_RESET}"),
        f"{_C_BLUE}\u255a{hline}\u255d{_C_RESET}",
    ]
    return "\n".join(lines)


def read_key() -> str:
    """Read one keypress without waiting for Enter (line fallback on a pipe)."""
    if not sys.stdin.isatty():
        line = sys.stdin.readline()
        return line[:1] if line else ""
    import tty
    fd = sys.stdin.fileno()
    old = termios.tcgetattr(fd)
    try:
        tty.setraw(fd)
        return os.read(fd, 1).decode("utf-8", "replace")
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, old)


def wait_key(message: str = "press any key") -> None:
    sys.stdout.write(f"\n{message} ... ")
    sys.stdout.flush()
    read_key()
    sys.stdout.write("\n")
    sys.stdout.flush()


def patch_cardputer_launcher_source(text: str) -> str:
    """Add a 'd' DJI 4G entry to the Cardputer Zero launcher (idempotent)."""
    if CARD_LAUNCHER_MARKER in text:
        return text
    anchor_line = "      0) do_logout ;;\n"
    if anchor_line not in text:
        return text
    entry = ("      d|D) need dji4ghub && dji4ghub compact ;;  # "
             + CARD_LAUNCHER_MARKER + "\n")
    text = text.replace(anchor_line, entry + anchor_line, 1)
    text = text.replace("  press a number to select",
                        "  press a number, or d for DJI 4G")
    return text


def compact_menu(apn: str | None = None) -> int:
    """Single-key menu for the Cardputer Zero launcher."""
    if not dji4g_installed():
        error("dji4g is not installed.")
        return 1
    current = apn or load_saved_apn() or DEFAULT_APN
    out = sys.stdout

    def run_dji4g_action(args: list[str], timeout: float = 20) -> None:
        out.write(f"\033[2J\033[H--- Executing: sudo dji4g {' '.join(args)} ---\n")
        hint = action_hint(args)
        if hint:
            out.write(hint + "\n")
        out.flush()
        result = run_dji4g(args, timeout=timeout)
        out.write((result.out.strip() or "(no output)") + "\n")
        out.flush()
        wait_key()

    def sms_inbox_action() -> None:
        out.write("\033[2J\033[H")
        out.flush()
        sms_inbox_prompt()
        wait_key()

    def sms_send_action() -> None:
        out.write("\033[2J\033[H")
        out.flush()
        sms_send_prompt()
        wait_key()

    def hotspot_toggle_action() -> None:
        out.write("\033[2J\033[H")
        out.flush()
        active, _ = hotspot_state()
        emit = lambda line: (out.write(line + "\n"), out.flush())
        if active:
            hotspot_stop(emit=emit, noninteractive=not sys.stdin.isatty())
        else:
            hotspot_start(emit=emit, noninteractive=not sys.stdin.isatty())
        wait_key()

    def hotspot_settings_action() -> None:
        out.write("\033[2J\033[H")
        out.flush()
        hotspot_settings_prompt()
        wait_key()

    def ecm_action() -> None:
        out.write("\033[2J\033[H")
        out.flush()
        ecm_setup(reader=lambda line: (out.write(line + "\n"), out.flush()))
        wait_key()

    def run_submenu(title: str, subtitle, items, actions) -> None:
        while True:
            sub = subtitle() if callable(subtitle) else subtitle
            out.write("\033[2J\033[H"
                      + render_compact_submenu(title, sub, items) + "\n")
            out.flush()
            key = read_key()
            if key in ("9", "q", "Q", "\x03", ""):
                return
            action = actions.get(key)
            if action is not None:
                action()

    while True:
        out.write("\033[2J\033[H"
                  + render_compact_screen(current, dongle_summary(), hotspot_short())
                  + "\n")
        out.flush()
        key = read_key()
        if key in ("9", "q", "Q", "\x03", ""):
            out.write("\n")
            out.flush()
            return 0
        if key in {"1", "2", "7"}:
            args, timeout = {
                "1": (CONNECT_ARGS, CONNECT_TIMEOUT),
                "2": (["disconnect"], 30),
                "7": (["debug", "connectivity"], DIAGNOSTIC_TIMEOUT),
            }[key]
            run_dji4g_action(args, timeout)
        elif key == "3":
            run_submenu(
                "DJI 4G - SMS",
                "Inbox / Send SMS",
                [("1", "SMS Inbox"), ("2", "Send SMS"), ("9", "Back")],
                {"1": sms_inbox_action, "2": sms_send_action},
            )
        elif key == "4":
            run_submenu(
                "DJI 4G - HOTSPOT",
                lambda: f"Hotspot: {hotspot_short()}",
                [("1", "Hotspot (start/stop)"),
                 ("2", "Hotspot (SSID/password)"),
                 ("9", "Back")],
                {"1": hotspot_toggle_action, "2": hotspot_settings_action},
            )
        elif key == "5":
            run_submenu(
                "DJI 4G - SYSTEM",
                "Status / Info / Signal / Setup",
                [("1", "Check Status"), ("2", "Device Info"),
                 ("3", "Signal Strength"), ("4", "First-Time Setup (ECM)"),
                 ("9", "Back")],
                {
                    "1": lambda: run_dji4g_action(["status"]),
                    "2": lambda: run_dji4g_action(["info"]),
                    "3": lambda: run_dji4g_action(["signal"]),
                    "4": ecm_action,
                },
            )
        elif key == "8":
            out.write("\033[2J\033[H")
            out.write(f"Current APN: {current}\n\n")
            out.flush()
            suggestion = current
            detected = detect_sim_apn(interactive=True)
            if detected:
                telco, detected_apn = detected
                suggestion = detected_apn
                out.write(f"Detected {telco} SIM - suggesting APN: {detected_apn}\n")
                out.flush()
            current = ask_apn(suggestion)
            if not save_apn(current):
                out.write("  (Could not save the APN; it applies for this session only.)\n")
            apply_apn(current, emit=lambda line: (out.write(line + "\n"), out.flush()))
            wait_key()


# --------------------------------------------------------------------------- #
# CLI menu
# --------------------------------------------------------------------------- #


def ask_apn(default: str) -> str:
    print(f"  Examples: {APN_EXAMPLES}")
    try:
        answer = input(f"APN [{default}]: ").strip()
    except EOFError:
        answer = ""
    if not answer:
        return default
    if not valid_apn(answer):
        print(f"  Invalid APN '{answer}' - using {default}.")
        return default
    return answer


def menu_ask_apn_init() -> str:
    saved = load_saved_apn()
    if saved:
        return saved
    suggestion = DEFAULT_APN
    detected = detect_sim_apn(interactive=True)
    if detected:
        telco, apn = detected
        suggestion = apn
        print(f"Detected {telco} SIM - suggesting APN: {apn}")
    chosen = ask_apn(suggestion)
    if not save_apn(chosen):
        print(f"  (Could not save the APN; it applies for this session only.)")
    return chosen


def _submenu_header(title: str, status: str | None = None) -> None:
    if sys.stdin.isatty():
        print("\033[2J\033[H", end="")
    print("=========================================")
    print(f"{title:^41}")
    print("=========================================")
    if status:
        print(f" {status}")


def _text_run_dji4g(args, timeout: float = 20) -> None:
    print(f"--- Executing: sudo dji4g {' '.join(args)} ---")
    hint = action_hint(args)
    if hint:
        print(hint)
    result = run_dji4g(args, timeout=timeout)
    print(result.out.strip() or "(no output)")
    print("---------------------------------")


def text_sms_menu() -> None:
    while True:
        _submenu_header("SMS")
        print(" 1) SMS Inbox")
        print(" 2) Send SMS")
        print(" 9) Back")
        print("=========================================")
        try:
            choice = input("Select an option [1-9]: ").strip()
        except (EOFError, KeyboardInterrupt):
            print()
            return
        if choice == "1":
            sms_inbox_prompt()
            _pause()
        elif choice == "2":
            sms_send_prompt()
            _pause()
        elif choice in ("9", "q", "Q"):
            return
        else:
            print("Invalid option. Please try again.")


def text_hotspot_menu() -> None:
    while True:
        _submenu_header("HOTSPOT", f"Hotspot: {hotspot_short()}")
        print(" 1) Hotspot (start/stop)")
        print(" 2) Hotspot (SSID/password)")
        print(" 9) Back")
        print("=========================================")
        try:
            choice = input("Select an option [1-9]: ").strip()
        except (EOFError, KeyboardInterrupt):
            print()
            return
        if choice == "1":
            active, _ = hotspot_state()
            if active:
                hotspot_stop()
            else:
                hotspot_start(noninteractive=not sys.stdin.isatty())
            _pause()
        elif choice == "2":
            hotspot_settings_prompt()
            _pause()
        elif choice in ("9", "q", "Q"):
            return
        else:
            print("Invalid option. Please try again.")


def text_system_menu() -> None:
    while True:
        _submenu_header("SYSTEM", dongle_summary())
        print(" 1) Check Status")
        print(" 2) Device Info")
        print(" 3) Signal Strength")
        print(" 4) First-Time Setup (ECM)")
        print(" 9) Back")
        print("=========================================")
        try:
            choice = input("Select an option [1-9]: ").strip()
        except (EOFError, KeyboardInterrupt):
            print()
            return
        if choice in {"1", "2", "3"}:
            args = {
                "1": ["status"],
                "2": ["info"],
                "3": ["signal"],
            }[choice]
            _text_run_dji4g(args)
            _pause()
        elif choice == "4":
            ecm_setup()
            _pause()
        elif choice in ("9", "q", "Q"):
            return
        else:
            print("Invalid option. Please try again.")


def menu_loop(apn: str | None = None) -> int:
    if not dji4g_installed():
        error("dji4g is not installed.")
        print(f"  Install it with:\n    curl -fsSL {DJI4G_INSTALL_URL} | sh", file=sys.stderr)
        return 1

    current = apn or menu_ask_apn_init()
    interactive = sys.stdin.isatty()

    while True:
        if interactive:
            print("\033[2J\033[H", end="")
        print("=========================================")
        print("      DJI 4G DONGLE CONTROL PANEL        ")
        print("=========================================")
        print(f" {dongle_summary()}")
        print(" 1) Connect (Set as Default Route)")
        print(" 2) Disconnect")
        print(" 3) SMS")
        print(" 4) Hotspot")
        print(" 5) System")
        print(" 7) Run Diagnostic Test")
        print(f" 8) Set APN ({current}) & Reboot Module")
        print(" 9) Exit")
        print("=========================================")

        if _usb_mode_state() is False:
            print(" !  Hint: the dongle may not be in ECM mode.")
            print("    If commands fail, use System -> First-Time Setup.")

        try:
            choice = input("Select an option [1-9]: ").strip()
        except (EOFError, KeyboardInterrupt):
            print()
            return 0

        if choice == "3":
            text_sms_menu()
        elif choice == "4":
            text_hotspot_menu()
        elif choice == "5":
            text_system_menu()
        elif choice in {"1", "2", "7"}:
            args, timeout = {
                "1": (CONNECT_ARGS, CONNECT_TIMEOUT),
                "2": (["disconnect"], 30),
                "7": (["debug", "connectivity"], DIAGNOSTIC_TIMEOUT),
            }[choice]
            _text_run_dji4g(args, timeout)
            _pause()
        elif choice == "8":
            print(f"\nCurrent APN: {current}")
            suggestion = current
            detected = detect_sim_apn(interactive=True)
            if detected:
                telco, apn = detected
                suggestion = apn
                print(f"Detected {telco} SIM.")
            current = ask_apn(suggestion)
            if not save_apn(current):
                print("  (Could not save the APN; it applies for this session only.)")
            apply_apn(current)
            _pause()
        elif choice == "9":
            print("Exiting. Goodbye!")
            return 0
        else:
            print("Invalid option. Please try again.")


def _pause() -> None:
    if not sys.stdin.isatty():
        return
    try:
        input("\nPress ENTER to return to the menu...")
    except (EOFError, KeyboardInterrupt):
        pass


def _usb_mode_state() -> bool | None:
    """Probe `AT+QCFG="usbnet"` for ECM mode: True, False, or None if unknown.

    None means sudo could not run without a password or no AT port was found,
    so we cannot tell - in that case the menu stays quiet rather than printing
    a misleading hint.
    """
    port = find_at_port()
    if not port:
        return None
    result = run_dji4g_at('AT+QCFG="usbnet"', timeout=15,
                          noninteractive=True, port=port)
    if not result.ok:
        return None
    return bool(re.search(r'usbnet.*\b1\b', result.out))


# --------------------------------------------------------------------------- #
# Tkinter GUI
# --------------------------------------------------------------------------- #


def run_gui(apn: str | None = None) -> int:
    try:
        import tkinter as tk
        from tkinter import messagebox, scrolledtext, ttk
    except ImportError:
        error("Tkinter is not installed. Install it with: sudo apt-get install python3-tk")
        return 1

    # Make sure the backend is on PATH even under a minimal desktop session.
    os.environ["PATH"] = "/usr/local/bin:/usr/bin:/bin:" + os.environ.get("PATH", "")
    default_apn = apn or load_saved_apn() or DEFAULT_APN

    class DJI4GHub:
        def __init__(self, root):
            self.root = root
            self.root.title("DJI 4G Management Hub")
            self.root.geometry("620x640")
            self.root.minsize(520, 560)

            style = ttk.Style()
            style.theme_use("clam")

            ttk.Label(root, text="DJI 4G Dongle Control Panel",
                      font=("Arial", 15, "bold")).pack(pady=(12, 6))

            self.state_var = tk.StringVar(value=dongle_summary())
            self.state_label = tk.Label(root, textvariable=self.state_var,
                                        font=("Arial", 10, "bold"))
            self.state_label.pack(pady=(0, 4))

            btn_frame = ttk.Frame(root)
            btn_frame.pack(pady=6)
            buttons = [
                ("Connect", self.on_connect, 0, 0),
                ("Disconnect", self.on_disconnect, 0, 1),
                ("Clear Log", self.clear_log, 0, 2),
                ("SMS", self.on_sms_menu, 1, 0),
                ("Hotspot", self.on_hotspot_menu, 1, 1),
                ("System", self.on_system_menu, 1, 2),
            ]
            for text, cmd, row, col in buttons:
                ttk.Button(btn_frame, text=text, command=cmd, width=14).grid(
                    row=row, column=col, padx=4, pady=4)

            apn_frame = ttk.Frame(root)
            apn_frame.pack(pady=(8, 0))
            ttk.Label(apn_frame, text="APN:").grid(row=0, column=0, padx=(0, 4))
            self.apn_var = tk.StringVar(value=default_apn)
            ttk.Entry(apn_frame, textvariable=self.apn_var, width=20).grid(
                row=0, column=1, padx=4)
            ttk.Button(apn_frame, text="Set APN", command=self.on_set_apn,
                       width=12).grid(row=0, column=2, padx=4)

            tk.Label(
                root,
                text="Examples - CelcomDigi: diginet . Celcom legacy: celcom3g . "
                     "Maxis: internet / unet . U Mobile: my3g . Yes: yesnet . "
                     "unifi: Unifi . Tune Talk: tunetalk",
                font=("Arial", 8), fg="#555555", wraplength=560, justify="left",
            ).pack(pady=(2, 0))

            self.log_area = scrolledtext.ScrolledText(
                root, wrap=tk.WORD, width=72, height=16,
                font=("Courier", 9), state="normal")
            self.log_area.pack(pady=(8, 10), padx=12, fill=tk.BOTH, expand=True)
            self._append_log("DJI 4G Hub ready. Click a button above to begin.")
            self._last_state: str | None = None
            self._refresh_state()

        # -- output ---------------------------------------------------- #

        def _append_log(self, text: str) -> None:
            self.log_area.insert(tk.END, text.rstrip("\n") + "\n")
            self.log_area.see(tk.END)

        def _log_main(self, text: str) -> None:
            self.root.after(0, self._append_log, text)

        def _refresh_state(self) -> None:
            summary = dongle_summary()
            if summary != self._last_state:
                self._last_state = summary
                self._append_log(summary)
            self.state_var.set(summary)
            if "NOT DETECTED" in summary:
                colour = "#b00000"
            elif "connected" in summary:
                colour = "#0a5a0a"
            else:
                colour = "#b06000"
            self.state_label.config(fg=colour)
            self.root.after(3000, self._refresh_state)

        # -- command execution ----------------------------------------- #

        def _run_command(self, args, timeout=20):
            return run_dji4g(args, timeout=timeout, noninteractive=True)

        def _execute(self, args, timeout=20):
            result = self._run_command(args, timeout=timeout)
            self._log_main(result.out.strip() or "(Command executed, no output)")

        def _run_async(self, args, timeout=20):
            self._append_log(f"--- Executing: sudo dji4g {' '.join(args)} ---")
            import threading
            threading.Thread(target=self._execute, args=(args, timeout),
                             daemon=True).start()

        def _run_in_thread(self, fn, *args):
            import threading
            threading.Thread(target=fn, args=args, daemon=True).start()

        def _open_action_menu(self, title, items, subtitle=None):
            dialog = tk.Toplevel(self.root)
            dialog.title(title)
            dialog.transient(self.root)
            dialog.resizable(False, False)
            tk.Label(dialog, text=title, font=("Arial", 13, "bold")).pack(
                padx=24, pady=(12, 4))
            if subtitle:
                ttk.Label(dialog, text=subtitle).pack(padx=24, pady=(0, 8))

            def close_then(callback):
                def run():
                    dialog.destroy()
                    callback()
                return run

            for text, callback in items:
                ttk.Button(dialog, text=text, command=close_then(callback),
                           width=28).pack(padx=24, pady=3)
            ttk.Button(dialog, text="Close", command=dialog.destroy,
                       width=28).pack(padx=24, pady=(8, 12))

        # -- APN ------------------------------------------------------- #

        def on_set_apn(self):
            apn = self.apn_var.get().strip()
            if not valid_apn(apn):
                messagebox.showerror(
                    "Set APN",
                    "Enter a valid APN - letters, digits, dots or hyphens only.\n"
                    "Example: diginet", parent=self.root)
                return
            if not messagebox.askyesno(
                "Set APN",
                f'Set the APN to "{apn}" and reboot the module?', parent=self.root):
                return
            self._run_in_thread(self._run_apn_sequence, apn)

        def _run_apn_sequence(self, apn):
            self._log_main(f'--- Set APN: {apn} ---')
            ok = apply_apn(apn, emit=self._log_main)
            save_apn(apn)
            if ok:
                self.root.after(0, lambda: messagebox.showinfo(
                    "Set APN",
                    f'APN set to "{apn}".\n\n'
                    "The module is rebooting - wait about 10 seconds, then click Connect.",
                    parent=self.root))
            else:
                self.root.after(0, lambda: messagebox.showerror(
                    "Set APN",
                    "Could not set the APN.\n\n"
                    "Check that the dongle is connected:\n  sudo dji4g status",
                    parent=self.root))

        # -- hotspot --------------------------------------------------- #

        def on_hotspot_menu(self):
            self._open_action_menu(
                "Hotspot",
                [
                    ("Hotspot (start/stop)",
                     lambda: self._run_in_thread(self._run_hotspot)),
                    ("Hotspot (SSID/password)", self._open_hotspot_settings),
                ],
                subtitle=f"Hotspot: {hotspot_short()}",
            )

        def _open_hotspot_settings(self):
            settings = load_hotspot_settings()
            dialog = tk.Toplevel(self.root)
            dialog.title("Hotspot SSID/Password")
            dialog.transient(self.root)
            dialog.resizable(False, False)

            ttk.Label(dialog, text="SSID:").grid(row=0, column=0, padx=(10, 4),
                                                 pady=(10, 4), sticky="e")
            ssid_var = tk.StringVar(value=settings.get("ssid") or default_hotspot_ssid())
            ttk.Entry(dialog, textvariable=ssid_var, width=30).grid(
                row=0, column=1, padx=(4, 10), pady=(10, 4))
            ttk.Label(dialog, text="Password:").grid(row=1, column=0, padx=(10, 4),
                                                     pady=4, sticky="e")
            password_var = tk.StringVar(
                value=settings.get("password") or generate_hotspot_password())
            ttk.Entry(dialog, textvariable=password_var, width=30, show="*").grid(
                row=1, column=1, padx=(4, 10), pady=4)
            tk.Label(dialog, text="8-63 printable characters", font=("Arial", 8),
                     fg="#555555").grid(row=2, column=1, sticky="w", padx=4)

            def cancel():
                dialog.destroy()

            def save():
                ssid = ssid_var.get().strip()
                password = password_var.get()
                if not valid_ssid(ssid):
                    messagebox.showerror(
                        "Hotspot", "SSID must be 1-32 bytes, no newlines.", parent=dialog)
                    return
                if not valid_hotspot_password(password):
                    messagebox.showerror(
                        "Hotspot", "Password must be 8-63 printable ASCII characters.",
                        parent=dialog)
                    return
                updated = dict(settings)
                updated.update({"ssid": ssid, "password": password})
                if not save_hotspot_settings(updated):
                    messagebox.showerror(
                        "Hotspot", "Could not save hotspot settings.", parent=dialog)
                    return
                dialog.destroy()
                active, _ = hotspot_state()
                message = "Hotspot settings saved."
                if active:
                    message += " Restart the hotspot to apply."
                self._log_main(message)

            buttons = ttk.Frame(dialog)
            buttons.grid(row=3, column=0, columnspan=2, pady=(8, 10))
            ttk.Button(buttons, text="Save", command=save, width=12).grid(
                row=0, column=0, padx=4)
            ttk.Button(buttons, text="Cancel", command=cancel, width=12).grid(
                row=0, column=1, padx=4)
            dialog.grab_set()

        def _run_hotspot(self):
            active, _ = hotspot_state()
            action = "stop" if active else "start"
            helper = "/usr/local/bin/dji4ghub"
            if os.path.exists(helper):
                result = run(["sudo", "-n", helper, "hotspot", action], timeout=120)
                if result.ok:
                    self._log_main(result.out.strip() or f"Hotspot {action}.")
                    return
                if action == "start" and "No free Wi-Fi interface" in result.out:
                    self.root.after(0, self._ask_force_hotspot)
                    return
            # Fallback: do it in-process (works as root or in an authorised
            # local desktop session).
            if active:
                hotspot_stop(emit=self._log_main, noninteractive=True)
            else:
                hotspot_start(emit=self._log_main, noninteractive=True)

        def _ask_force_hotspot(self):
            if not messagebox.askyesno(
                    "Hotspot",
                    "No free Wi-Fi interface. Starting the hotspot on the "
                    "currently connected Wi-Fi interface will drop that "
                    "connection.\n\nContinue?",
                    icon="warning", parent=self.root):
                return
            self._run_in_thread(self._run_force_hotspot)

        def _run_force_hotspot(self):
            helper = "/usr/local/bin/dji4ghub"
            result = run(["sudo", "-n", helper, "hotspot", "start", "--force"],
                         timeout=120)
            if result.ok:
                self._log_main(result.out.strip() or "Hotspot started.")
            else:
                self._log_main("ERROR: " + (result.out.strip()
                                            or "could not start hotspot"))

        # -- SMS ------------------------------------------------------- #

        def on_sms_menu(self):
            self._open_action_menu(
                "SMS",
                [
                    ("SMS Inbox", self._open_sms_inbox),
                    ("Send SMS", self._open_send_sms_dialog),
                ],
            )

        def _open_send_sms_dialog(self):
            dialog = tk.Toplevel(self.root)
            dialog.title("Send SMS")
            dialog.transient(self.root)
            dialog.resizable(False, False)

            ttk.Label(dialog, text="To:").grid(row=0, column=0, padx=(10, 4),
                                               pady=(10, 4), sticky="e")
            phone_var = tk.StringVar()
            ttk.Entry(dialog, textvariable=phone_var, width=32).grid(
                row=0, column=1, padx=(4, 10), pady=(10, 4))
            ttk.Label(dialog, text="Message:").grid(row=1, column=0, padx=(10, 4),
                                                    pady=4, sticky="e")
            message_var = tk.StringVar()
            ttk.Entry(dialog, textvariable=message_var, width=32).grid(
                row=1, column=1, padx=(4, 10), pady=4)
            tk.Label(dialog, text="Example: +60123456789", font=("Arial", 8),
                     fg="#555555").grid(row=2, column=1, sticky="w", padx=4)

            def cancel():
                dialog.destroy()

            def send():
                phone = phone_var.get().strip()
                message = message_var.get().strip()
                if not phone:
                    messagebox.showerror(
                        "Send SMS", "Enter a phone number.", parent=dialog)
                    return
                if not message:
                    messagebox.showerror(
                        "Send SMS", "Enter a message.", parent=dialog)
                    return
                dialog.destroy()
                self._log_main(f"--- Sending SMS to {phone} ---")
                self._run_in_thread(self._send_sms_worker, phone, message)

            buttons = ttk.Frame(dialog)
            buttons.grid(row=3, column=0, columnspan=2, pady=(8, 10))
            ttk.Button(buttons, text="Send", command=send, width=12).grid(
                row=0, column=0, padx=4)
            ttk.Button(buttons, text="Cancel", command=cancel, width=12).grid(
                row=0, column=1, padx=4)
            dialog.grab_set()

        def _send_sms_worker(self, phone, message):
            result = self._run_command(["sms", "send", phone, message], timeout=60)
            self._log_main(result.out.strip() or "(no output)")

        def _open_sms_inbox(self):
            dialog = tk.Toplevel(self.root)
            dialog.title("SMS Inbox")
            dialog.transient(self.root)
            dialog.geometry("600x400")
            dialog.columnconfigure(0, weight=1)
            dialog.rowconfigure(0, weight=1)
            dialog.rowconfigure(1, weight=1)

            list_frame = ttk.Frame(dialog)
            list_frame.grid(row=0, column=0, sticky="nsew", padx=10, pady=(10, 4))
            list_frame.columnconfigure(0, weight=1)
            list_frame.rowconfigure(0, weight=1)
            listbox = tk.Listbox(list_frame, height=8)
            listbox.grid(row=0, column=0, sticky="nsew")
            list_scroll = ttk.Scrollbar(list_frame, orient="vertical",
                                        command=listbox.yview)
            list_scroll.grid(row=0, column=1, sticky="ns")
            listbox.configure(yscrollcommand=list_scroll.set)
            body_frame = ttk.Frame(dialog)
            body_frame.grid(row=1, column=0, sticky="nsew", padx=10, pady=4)
            body_frame.columnconfigure(0, weight=1)
            body_frame.rowconfigure(0, weight=1)
            body = tk.Text(body_frame, height=6, wrap=tk.WORD)
            body.grid(row=0, column=0, sticky="nsew")
            body_scroll = ttk.Scrollbar(body_frame, orient="vertical",
                                        command=body.yview)
            body_scroll.grid(row=0, column=1, sticky="ns")
            body.configure(yscrollcommand=body_scroll.set)
            status = tk.Label(dialog, text="Loading...", anchor="w")
            status.grid(row=2, column=0, sticky="ew", padx=10, pady=(0, 4))
            messages: list[SmsMessage] = []

            def show_selected(_event=None):
                selection = listbox.curselection()
                if not selection:
                    return
                message = messages[selection[0]]
                body.delete("1.0", tk.END)
                body.insert(tk.END, f"From: {message.sender}\n"
                                    f"Status: {message.status}\n"
                                    f"Date: {message.timestamp}\n\n"
                                    f"{message.body}\n")

            def populate(ok, fetched, err):
                messages.clear()
                messages.extend(fetched)
                listbox.delete(0, tk.END)
                body.delete("1.0", tk.END)
                if not ok:
                    status.config(text="ERROR: " + err)
                    return
                if not fetched:
                    status.config(text="No SMS messages.")
                    return
                for message in fetched:
                    preview = sms_preview(message, 60)
                    listbox.insert(
                        tk.END,
                        f"[{message.index}] {message.status} {message.sender} "
                        f"{message.timestamp} - {preview}")
                status.config(text=f"{len(fetched)} message(s)")

            def refresh():
                status.config(text="Loading SMS...")

                def worker():
                    ok, fetched, err = fetch_sms_list()
                    self.root.after(0, populate, ok, fetched, err)

                self._run_in_thread(worker)

            def delete_selected():
                selection = listbox.curselection()
                if not selection:
                    messagebox.showinfo(
                        "Delete SMS", "Select a message first.", parent=dialog)
                    return
                message = messages[selection[0]]
                if not messagebox.askyesno(
                        "Delete SMS",
                        f"Delete message #{message.index} from {message.sender}?",
                        parent=dialog):
                    return
                status.config(text=f"Deleting message #{message.index}...")

                def worker():
                    ok, err = sms_delete(message.index)
                    if not ok:
                        self.root.after(
                            0, lambda: status.config(text="ERROR: " + err))
                        return
                    ok2, fetched, err2 = fetch_sms_list()
                    self.root.after(0, populate, ok2, fetched, err2)

                self._run_in_thread(worker)

            def close():
                dialog.destroy()

            listbox.bind("<<ListboxSelect>>", show_selected)
            buttons = ttk.Frame(dialog)
            buttons.grid(row=3, column=0, pady=(2, 8))
            ttk.Button(buttons, text="Refresh", command=refresh,
                       width=10).grid(row=0, column=0, padx=4)
            ttk.Button(buttons, text="Delete", command=delete_selected,
                       width=10).grid(row=0, column=1, padx=4)
            ttk.Button(buttons, text="Close", command=close,
                       width=10).grid(row=0, column=2, padx=4)
            refresh()

        # -- ECM setup ------------------------------------------------- #

        def on_ecm_setup(self):
            if not messagebox.askyesno(
                "First-Time ECM Setup",
                "Switch the dongle into ECM mode?\n\n"
                "This sends two AT commands:\n"
                '  AT+QCFG="usbnet",1          (ECM mode)\n'
                "  AT+CFUN=1,1                 (reboot module)\n\n"
                "The USB ID is left at 2ca3:4006, which dji4g v2 expects.\n"
                "Run this only once per dongle; unplug and replug the dongle "
                "afterwards if it does not reappear on its own.",
                icon="warning", parent=self.root):
                return
            self._run_in_thread(self._run_ecm_sequence)

        def _run_ecm_sequence(self):
            ok = ecm_setup(reader=self._log_main, noninteractive=True).ok
            if ok:
                self.root.after(0, lambda: messagebox.showinfo(
                    "ECM Setup",
                    "Setup commands sent.\n\n"
                    "IMPORTANT: unplug and replug the DJI dongle now so the "
                    "system re-detects it in ECM mode.", parent=self.root))
            else:
                self.root.after(0, lambda: messagebox.showerror(
                    "ECM Setup",
                    "Could not switch the dongle to ECM mode.\n\n"
                    "Check the connection and try again:\n"
                    "  sudo dji4g status\n  lsusb", parent=self.root))

        # -- buttons --------------------------------------------------- #

        def on_system_menu(self):
            self._open_action_menu(
                "System",
                [
                    ("Check Status", self.on_status),
                    ("Device Info", self.on_info),
                    ("Signal Strength", self.on_signal),
                    ("First-Time Setup (ECM)", self.on_ecm_setup),
                ],
            )

        def on_connect(self):
            self._run_async(CONNECT_ARGS, CONNECT_TIMEOUT)

        def on_disconnect(self):
            self._run_async(["disconnect"], 30)

        def on_status(self):
            self._run_async(["status"])

        def on_info(self):
            self._run_async(["info"])

        def on_signal(self):
            self._run_async(["signal"])

        def clear_log(self):
            self.log_area.delete(1.0, tk.END)

    try:
        root = tk.Tk()
    except tk.TclError as exc:
        error(f"Cannot open a display: {exc}")
        error("The GUI needs a graphical session. Use the text menu instead:")
        error("  dji4ghub.py menu")
        return 1
    try:
        DJI4GHub(root)
        root.mainloop()
    except KeyboardInterrupt:
        return 0
    return 0


# --------------------------------------------------------------------------- #
# Command line
# --------------------------------------------------------------------------- #


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="dji4ghub.py",
        description="Manage a DJI 4G dongle on Linux (front-end for dji4g).",
        epilog="Run 'dji4ghub.py install' once, then 'dji4g-gui' or 'dji4g-menu'.",
    )
    parser.add_argument("--version", action="version", version=f"dj4ghub {__version__}")
    sub = parser.add_subparsers(dest="command", metavar="COMMAND")

    install = sub.add_parser("install", help="deploy the hub to /opt/dji4g-hub")
    install.add_argument("--target", choices=("generic", "raspberry-pi", "cardputer-zero"),
                         default="generic", help="preset for the target device")
    install.add_argument("--apn", help=f"APN to configure (default: {DEFAULT_APN})")
    install.add_argument("--apply-apn", action="store_true",
                         help="push the APN to the modem now (CelcomDigi preset did this)")
    install.add_argument("--gui", dest="with_gui", action="store_true", default=None,
                         help="deploy the Tkinter GUI (default, except cardputer-zero)")
    install.add_argument("--no-gui", dest="with_gui", action="store_false",
                         help="deploy the CLI menu only")
    install.add_argument("--dry-run", action="store_true",
                         help="print the plan without changing anything")
    install.add_argument("--yes", "-y", action="store_true",
                         help="never prompt; use defaults")

    gui = sub.add_parser("gui", help="run the Tkinter GUI")
    gui.add_argument("--apn", help="initial APN shown in the box")

    menu = sub.add_parser("menu", help="run the text menu")
    menu.add_argument("--apn", help="skip the APN prompt")

    compact = sub.add_parser("compact",
                             help="single-key menu for the Cardputer Zero launcher")
    compact.add_argument("--apn", help="initial APN shown in the menu")

    apn_cmd = sub.add_parser("apn", help="show or set the APN")
    group = apn_cmd.add_mutually_exclusive_group()
    group.add_argument("--set", metavar="APN", help="set and save a new APN")
    group.add_argument("--show", action="store_true", help="print the current APN")
    apn_cmd.add_argument("--apply", action="store_true",
                         help="push the APN to the modem and reboot it")
    apn_cmd.add_argument("--detect", action="store_true",
                         help="read the SIM and suggest an APN")

    hotspot = sub.add_parser("hotspot",
                             help="share the 4G connection over Wi-Fi (NetworkManager hotspot)")
    hotspot.add_argument("action", choices=("start", "stop", "status", "set"))
    hotspot.add_argument("--iface", help="Wi-Fi interface (default: auto-pick a free AP-capable one)")
    hotspot.add_argument("--ssid", help="hotspot SSID (default: DJI4G-<hostname>)")
    hotspot.add_argument("--password", help="WPA2 password (8-63 chars; generated if absent)")
    hotspot.add_argument("--band", choices=("bg", "a"))
    hotspot.add_argument("--channel", type=int)
    hotspot.add_argument("--force", action="store_true",
                         help="use an interface that is currently connected (drops that connection)")

    sms_cmd = sub.add_parser("sms", help="list, read or delete received SMS")
    sms_cmd.add_argument("action", choices=("list", "read", "delete"))
    sms_cmd.add_argument("index", nargs="?", type=int,
                         help="message index for 'read' or 'delete'")
    sms_cmd.add_argument("--unread", action="store_true",
                         help="only list unread messages")
    sms_cmd.add_argument("--yes", "-y", action="store_true",
                         help="delete without asking for confirmation")

    ecm_cmd = sub.add_parser("ecm", help="switch the dongle into ECM mode (first-time setup)")
    ecm_cmd.add_argument("--usbid", action="store_true",
                         help="also rewrite the USB ID to 2C7C:0125 "
                              "(old community setup; dji4g v2 will stop finding the dongle)")
    return parser


def cmd_install(args) -> int:
    if not args.dry_run and not is_root():
        if not shutil.which("sudo"):
            error("install must run as root.")
            return 1
        info("Re-running with sudo ...")
        script = os.path.abspath(sys.argv[0])
        os.execvp("sudo", ["sudo", sys.executable, script, *sys.argv[1:]])
        return 1  # unreachable

    with_gui = args.with_gui
    if with_gui is None:
        with_gui = args.target != "cardputer-zero"

    try:
        # --apn wins; otherwise reuse the saved APN, and if there is none let
        # step_apn detect the SIM once dji4g and the AT ports are in place.
        apn = resolve_apn(args.apn, ask=False) if args.apn else load_saved_apn()
        installer = Installer(apn=apn, with_gui=with_gui, target=args.target,
                              dry_run=args.dry_run, apply_apn_now=args.apply_apn,
                              ask=not args.yes)
        installer.run_all()
    except InstallError as exc:
        error(str(exc))
        return 1
    except PermissionError as exc:
        error(f"Permission denied: {exc}")
        error("Run the installer with sudo.")
        return 1
    except KeyboardInterrupt:
        print()
        warn("Installation cancelled.")
        return 130
    return 0


def cmd_apn(args) -> int:
    if args.detect:
        detected = detect_sim_apn(interactive=sys.stdin.isatty())
        if not detected:
            warn("Could not identify the SIM; no suggestion available.")
            return 1
        telco, apn = detected
        info(f"Detected {telco} SIM - suggested APN: {apn}")
        return 0

    if args.set:
        if not valid_apn(args.set):
            error(f"Invalid APN '{args.set}'.")
            return 2
        if not save_apn(args.set):
            warn("Could not save the APN for this user.")
        else:
            info(f"Saved APN '{args.set}' to {apn_config_path()}")
        if args.apply and not apply_apn(args.set):
            return 1
        return 0

    current = load_saved_apn() or DEFAULT_APN
    print(current)
    if args.apply and not apply_apn(current):
        return 1
    return 0


def main(argv: list[str] | None = None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    if argv and argv[0] == "_at-send":
        # Internal helper used by the patched dji4g script.
        if len(argv) < 3:
            error("usage: dji4ghub.py _at-send PORT COMMAND [TIMEOUT]")
            return 2
        timeout = float(argv[3]) if len(argv) > 3 else 3.0
        sys.stdout.write(at_exchange(argv[1], argv[2], timeout))
        sys.stdout.flush()
        return 0

    if argv and argv[0] == "_sms-send":
        # Internal helper used by the patched dji4g SMS path.
        if len(argv) < 4:
            error("usage: dji4ghub.py _sms-send PORT PHONE MESSAGE [TIMEOUT]")
            return 2
        timeout = float(argv[4]) if len(argv) > 4 else 15.0
        success, text = sms_send(argv[1], argv[2], argv[3], timeout)
        if success:
            match = re.search(r"\+CMGS:\s*(\S+)", text)
            sys.stdout.write("OK +CMGS: " + (match.group(1) if match else "?") + "\n")
        else:
            sys.stdout.write(text + "\n")
        sys.stdout.flush()
        return 0 if success else 1

    parser = build_parser()
    args = parser.parse_args(argv)
    command = args.command or "menu"
    # Subcommand options are absent when no command was given.
    apn = getattr(args, "apn", None)

    if command == "install":
        return cmd_install(args)
    if command == "gui":
        return run_gui(apn)
    if command == "menu":
        return menu_loop(apn)
    if command == "compact":
        return compact_menu(apn)
    if command == "apn":
        return cmd_apn(args)
    if command == "hotspot":
        return hotspot_command(args)
    if command == "sms":
        return sms_command(args)
    if command == "ecm":
        return 0 if ecm_setup(set_usbid=args.usbid).ok else 1
    parser.print_help()
    return 0


if __name__ == "__main__":
    sys.exit(main())
