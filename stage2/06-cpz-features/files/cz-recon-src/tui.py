#!/usr/bin/env python3
"""
CyberVaras Recon - console UI (TUI) for CardputerZero (320x170 screen) / interfaz de consola.

Uses recon.py (same directory) as engine. Stdlib only. ES/EN (menu: Idioma / Language).
Keys:  f / k / Up = up     x / j / Down = down  (also ; and .)
       c / Enter = accept  z / q / Backspace / Esc = back
Test with a small screen:
  adb shell -t 'stty cols 40 rows 10; cybervaras-recon'
"""
import curses
import datetime as dt
import ipaddress
import json
import os
import re
import subprocess
import sys
import tempfile
import textwrap
import time

os.environ.setdefault("ESCDELAY", "25")
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import recon  # noqa: E402
from i18n import t, get_lang, set_lang, load_config, save_config  # noqa: E402

UP = (curses.KEY_UP, ord("k"), ord(";"), ord("f"), ord("4"))
DOWN = (curses.KEY_DOWN, ord("j"), ord("."), ord("x"), ord("5"))
PGUP = (curses.KEY_PPAGE, ord("K"), ord(","), ord("u"))
PGDN = (curses.KEY_NPAGE, ord("J"), ord("/"), ord("d"))
ENTER = (10, 13, curses.KEY_ENTER)
OK = ENTER + (ord("c"), ord("6"))
BACK = (27, curses.KEY_BACKSPACE, 127, 8, ord("q"), ord("z"), ord("7"))

SLOT_X = (49, 105, 161, 217, 273)  # centros (px de 320) de las teclas 4..8 bajo la pantalla
SLOTS = {
    "list": ("slot.up", "slot.down", "slot.ok", "slot.back", ""),
    "menu": ("slot.up", "slot.down", "slot.ok", "slot.exit", ""),
    "scroll": ("slot.up", "slot.down", "", "slot.back", ""),
    "confirm": ("", "", "slot.yes", "slot.no", ""),
    "cancel": ("", "", "", "slot.cancel", ""),
    "view": ("slot.up", "slot.down", "slot.view", "slot.back", ""),
}


def fs(name):
    return tuple(t(k) if k else "" for k in SLOTS[name])


SEV_LETTER = {"critica": "C", "alta": "A", "media": "M", "baja": "B", "info": "i"}


def curs(n):
    """curs_set falla en algunas consolas (p.ej. la del LCD): se ignora."""
    try:
        curses.curs_set(n)
    except curses.error:
        pass


class UI:
    def __init__(self, scr):
        self.s = scr
        curs(0)
        self.GREEN, self.RED = curses.A_BOLD, curses.A_BOLD
        self.YELLOW, self.CYAN = curses.A_BOLD, curses.A_NORMAL
        try:
            if curses.has_colors():
                curses.start_color()
                try:
                    curses.use_default_colors()
                    bg = -1
                except curses.error:
                    bg = curses.COLOR_BLACK
                for i, c in enumerate((curses.COLOR_GREEN, curses.COLOR_RED,
                                       curses.COLOR_YELLOW, curses.COLOR_CYAN), 1):
                    curses.init_pair(i, c, bg)
                self.GREEN = curses.color_pair(1)
                self.RED = curses.color_pair(2) | curses.A_BOLD
                self.YELLOW = curses.color_pair(3)
                self.CYAN = curses.color_pair(4)
        except curses.error:
            pass
        self.BOLD = curses.A_BOLD
        self.TITLE, self.SEL, self.FOOT = curses.A_REVERSE | curses.A_BOLD, curses.A_REVERSE, curses.A_NORMAL
        try:
            if curses.has_colors():
                curses.init_pair(5, curses.COLOR_BLACK, curses.COLOR_CYAN)
                curses.init_pair(6, curses.COLOR_BLACK, curses.COLOR_GREEN)
                self.TITLE = curses.color_pair(5) | curses.A_BOLD
                self.SEL = curses.color_pair(6) | curses.A_BOLD
                self.FOOT = self.CYAN
        except curses.error:
            pass
        self.SEV_ATTR = {"critica": self.RED, "alta": self.RED, "media": self.YELLOW,
                         "baja": self.CYAN, "info": self.GREEN}
        scr.keypad(True)

    # ---- primitivas
    def size(self):
        return self.s.getmaxyx()

    def put(self, y, x, text, attr=0):
        h, w = self.size()
        if 0 <= y < h and x < w:
            try:
                self.s.addstr(y, x, text[: max(0, w - x - 1)], attr)
            except curses.error:
                pass

    def slots(self, labels):
        """Etiquetas centradas sobre las teclas 4..8 (ultima fila)."""
        h, w = self.size()
        for lab, px in zip(labels, SLOT_X):
            if lab:
                x = max(0, int(round(px / 320.0 * w - len(lab) / 2.0)))
                self.put(h - 1, x, lab, self.FOOT | curses.A_BOLD)

    def frame(self, title, footer=""):
        self.s.erase()
        h, w = self.size()
        self.put(0, 0, (" // " + title).ljust(w - 1), self.TITLE)
        if isinstance(footer, (tuple, list)):
            self.slots(footer)
        elif footer:
            self.put(h - 1, 0, footer, self.FOOT)

    def key(self, timeout=-1):
        self.s.timeout(timeout)
        return self.s.getch()

    # ---- widgets
    def listview(self, title, rows, footer=None, idx=0, header=()):
        footer = footer or fs("list")
        """rows: [dict(text, attr=0, detail=None)]. Devuelve indice o None."""
        top = 0
        while True:
            h, w = self.size()
            body = max(1, h - 2 - len(header))
            if rows:
                idx = max(0, min(idx, len(rows) - 1))
            if idx < top:
                top = idx
            if idx >= top + body:
                top = idx - body + 1
            self.frame(title, footer)
            for hi, (htxt, hattr) in enumerate(header):
                self.put(1 + hi, 1, htxt, hattr)
            y0 = 1 + len(header)
            if not rows:
                self.put(y0 + 1, 2, t("empty"))
            for i, r in enumerate(rows[top: top + body]):
                n = top + i
                sel = n == idx
                prefix = ">" if sel else " "
                attr = r.get("attr", 0)
                if sel:
                    attr = self.SEL
                self.put(y0 + i, 0, (prefix + r["text"]).ljust(w - 1) if sel else prefix + r["text"], attr)
            k = self.key()
            if k in UP:
                idx = idx - 1 if idx > 0 else max(0, len(rows) - 1)
            elif k in DOWN:
                idx = idx + 1 if idx < len(rows) - 1 else 0
            elif k in PGUP:
                idx -= body
            elif k in PGDN:
                idx += body
            elif k in OK and rows:
                return idx
            elif k in BACK:
                return None

    def menu(self, title, labels, footer=None):
        return self.listview(title, [{"text": " " + l} for l in labels], footer)

    def pager(self, title, lines):
        h, w = self.size()
        wrapped = []
        for ln in lines:
            wrapped += textwrap.wrap(ln, max(10, w - 2)) or [""]
        top = 0
        while True:
            h, w = self.size()
            body = max(1, h - 2)
            self.frame(title, fs("scroll"))
            for i, ln in enumerate(wrapped[top: top + body]):
                self.put(1 + i, 1, ln)
            k = self.key()
            if k in UP:
                top = max(0, top - 1)
            elif k in DOWN:
                top = min(max(0, len(wrapped) - body), top + 1)
            elif k in PGUP:
                top = max(0, top - body)
            elif k in PGDN:
                top = min(max(0, len(wrapped) - body), top + body)
            elif k in BACK or k in OK:
                return

    def confirm(self, title, lines):
        while True:
            h, w = self.size()
            self.frame(title, fs("confirm"))
            y = 2
            for ln in lines:
                for part in textwrap.wrap(ln, max(10, w - 3)) or [""]:
                    self.put(y, 1, part)
                    y += 1
            k = self.key()
            if k in (ord("s"), ord("S"), ord("y"), ord("Y"), ord("6")):  # s/y/6
                return True
            if k in (ord("n"), ord("N")) or k in BACK:
                return False

    def prompt(self, title, label, initial=""):
        buf = initial
        curs(1)
        try:
            while True:
                self.frame(title, t("foot.prompt"))
                self.put(2, 1, label)
                self.put(4, 1, "> " + buf)
                try:
                    self.s.move(4, min(3 + len(buf), self.size()[1] - 2))
                except curses.error:
                    pass
                k = self.key()
                if k in ENTER:
                    return buf.strip()
                if k == 27:
                    return None
                if k in (curses.KEY_BACKSPACE, 127, 8):
                    buf = buf[:-1]
                elif 32 <= k < 127:
                    buf += chr(k)
        finally:
            curs(0)

    def message(self, title, lines):
        self.pager(title, lines)

    def run_nmap(self, title, lines, args, limit=1800, total=None):
        """Ejecuta nmap con barra de progreso; 'q' cancela. Devuelve (xml, cmd) o None."""
        base = ["nmap", "-oX", "-"] + args
        cmd = recon.nmap_base() + ["-oX", "-", "--stats-every", "2s"] + args
        tmp = tempfile.TemporaryFile()
        try:
            proc = subprocess.Popen(cmd, stdout=tmp, stderr=subprocess.PIPE)
        except FileNotFoundError:
            self.message(t("err.title"), [t("err.nonmap.1"), t("err.nonmap.2")])
            return None
        t0 = time.time()
        spin, i = "|/-\\", 0
        up, pct, eta, last = 0, None, None, 0.0
        while proc.poll() is None:
            el = int(time.time() - t0)
            if time.time() - last > 0.6:  # leer el avance del XML parcial
                last = time.time()
                try:
                    size = tmp.seek(0, 2)
                    tmp.seek(0)
                    data = tmp.read(size)
                    up = data.count(b'<status state="up"')
                    m = re.findall(rb'<taskprogress [^>]*percent="([\d.]+)"[^>]*remaining="(\d+)"', data)
                    if m:
                        pct, eta = float(m[-1][0]), int(m[-1][1])
                except (OSError, ValueError):
                    pass
            self.frame(title, fs("cancel"))
            h, w = self.size()
            y = 2
            for ln in lines:
                self.put(y, 1, ln)
                y += 1
            y += 1
            self.put(y, 1, "%s %s" % (spin[i % 4], t("scanning", el)), self.GREEN)
            bar_w = max(8, min(30, w - 12))
            if pct is not None:
                fill = int(bar_w * pct / 100.0)
                self.put(y + 1, 1, "[%s%s] %3d%%" % ("#" * fill, "-" * (bar_w - fill), pct), self.GREEN)
                if eta:
                    self.put(y + 2, 1, t("prog.eta", "%dm%02ds" % (eta // 60, eta % 60) if eta >= 60 else "%ds" % eta))
            else:
                pos = i % (2 * (bar_w - 3))
                pos = pos if pos < bar_w - 3 else 2 * (bar_w - 3) - pos
                self.put(y + 1, 1, "[%s###%s]" % ("-" * pos, "-" * (bar_w - 3 - pos)), self.GREEN)
            self.put(y + 3, 1, t("prog.hosts.of", up, total) if total else t("prog.hosts", up), self.YELLOW)
            i += 1
            k = self.key(150)
            if k in BACK or el > limit:
                proc.terminate()
                try:
                    proc.wait(3)
                except subprocess.TimeoutExpired:
                    proc.kill()
                return None
        tmp.seek(0)
        out = tmp.read().decode("utf-8", "replace")
        if not out.lstrip().startswith("<?xml"):
            err = proc.stderr.read().decode("utf-8", "replace").strip()
            self.message(t("err.title") + " nmap", [err or t("err.nmapout")])
            return None
        return out, " ".join(base)


# ---------------------------------------------------------------- flujos
def ensure_scope(ui, target):
    if recon.in_scope(target):
        return True
    ok = ui.confirm(t("scope.title"), [t("scope.notin", target), "", t("scope.ask")])
    if ok:
        recon.ensure_dirs()
        with open(recon.SCOPE_FILE, "a") as f:
            f.write("%s  # authorized %s\n" % (target, dt.datetime.now().isoformat(timespec="seconds")))
    return ok


def result_rows(ui, res):
    rows = []
    if res["kind"] == "network":
        withp = sum(1 for h in res["hosts"] if h["ports"])
        rows.append({"text": t("res.network", res["target"], len(res["hosts"]), withp),
                     "attr": ui.BOLD})
    for h in res["hosts"]:
        rows.append({"text": "== %s %s" % (h["ip"], h["hostname"] or ""), "attr": ui.BOLD})
        if h.get("vendor") or h.get("mac"):
            rows.append({"text": "   %s %s" % (h.get("mac") or "", recon.vendor_label(h.get("vendor")))})
        if h.get("os"):
            rows.append({"text": "   " + t("res.os", h["os"])})
        for p in h["ports"]:
            ver = " ".join(x for x in (p["product"], p["version"]) if x)
            rows.append({"text": "   %d %s %s" % (p["port"], p["service"] or "?", ver)})
        if not h["ports"] and res["kind"] != "discover":
            rows.append({"text": t("res.noports")})
    if res["findings"]:
        rows.append({"text": t("res.findings", len(res["findings"])), "attr": ui.BOLD})
    for f in res["findings"]:
        title, detail = recon.render_finding(f)
        rows.append({
            "text": "[%s] %s %s" % (SEV_LETTER[f["severity"]], f["port"] or "-", title),
            "attr": ui.SEV_ATTR[f["severity"]],
            "detail": ["%s  (%s)" % (title, t("sev." + f["severity"])),
                       t("res.hostport", f["host"], f["port"] or "-"), "", detail],
        })
    return rows


def host_counts(findings, ip):
    c = {}
    for f in findings:
        if f["host"] == ip and f["severity"] != "info":
            c[f["severity"]] = c.get(f["severity"], 0) + 1
    return c


def badge(counts):
    return "".join("%s%d" % (SEV_LETTER[s], counts[s]) for s in recon.SEV_ORDER if counts.get(s)) or "-"


def show_hosts(ui, res, title):
    """Lista de hosts ordenada por riesgo; Enter abre la ficha del host."""
    findings = res["findings"]
    items = []
    for h in res["hosts"]:
        c = host_counts(findings, h["ip"])
        worst = min((recon.SEV_ORDER[s] for s in c), default=9)
        items.append((worst, -sum(c.values()), ipaddress.ip_address(h["ip"]), h, c))
    items.sort(key=lambda x: x[:3])
    total = {}
    for f in findings:
        if f["severity"] != "info":
            total[f["severity"]] = total.get(f["severity"], 0) + 1
    summary = t("hl.summary", badge(total) if total else t("hl.nofind"), len(items))
    idx = 0
    while True:
        rows = []
        for worst, _, _, h, c in items:
            name = recon.vendor_label(h.get("vendor")) if not h.get("hostname") else h["hostname"]
            ports = (t("hl.ports", len(h["ports"])) + " ") if h["ports"] else ""
            chips = [(sv, c[sv]) for sv in recon.SEV_ORDER if c.get(sv)]
            rows.append({"ip": h["ip"], "name": name, "chips": chips,
                         "text": "%-14s %-8s %s%s" % (h["ip"], badge(c), ports, name[:16]),
                         "attr": ui.SEV_ATTR[next(s for s in recon.SEV_ORDER if recon.SEV_ORDER[s] == worst)] if worst < 9 else 0})
        idx = ui.listview(title, rows, fs("view"), idx or 0,
                          header=[(summary, ui.YELLOW if total else ui.GREEN)])
        if idx is None:
            return
        h = items[idx][3]
        one = {"kind": "host", "target": h["ip"], "hosts": [h],
               "findings": [f for f in findings if f["host"] == h["ip"]]}
        show_result(ui, one, t("host.title", h["ip"]))


def show_result(ui, res, title):
    if res["kind"] in ("network", "discover") and len(res["hosts"]) > 1:
        return show_hosts(ui, res, title)
    rows = result_rows(ui, res)
    idx = 0
    while True:
        idx = ui.listview(title, rows, fs("view"), idx or 0)
        if idx is None:
            return
        if rows[idx].get("detail"):
            ui.pager(t("res.finding"), rows[idx]["detail"])


def do_info(ui):
    lines = [t("info.net")]
    for iface, addr in recon.local_networks():
        lines.append("  %s  %s" % (iface, addr))
    lines.append("  gateway  %s" % (recon.default_gateway() or "-"))
    lines.append("  nmap     %s" % t("info.mode." + recon.nmap_mode()))
    if hasattr(ui, "keyname"):
        lines.append("  display  gfx 320x170")
    else:
        try:
            lines.append("  term     %s colors=%d" % (os.environ.get("TERM", "?"), curses.COLORS if curses.has_colors() else 0))
        except (curses.error, AttributeError):
            lines.append("  term     %s" % os.environ.get("TERM", "?"))
    lines += ["", t("info.scope")]
    scope = recon.load_scope()
    lines += ["  %s" % n for n in scope] or ["  " + t("empty")]
    ui.pager(t("info.title"), lines)


def do_discover(ui):
    nets = recon.local_networks()
    default = ""
    if nets:
        import ipaddress
        default = str(ipaddress.ip_interface(nets[0][1]).network)
    target = ui.prompt(t("disc.title"), t("disc.prompt"), default)
    if not target:
        return None
    try:
        recon.ipaddress.ip_network(target, strict=False)
    except ValueError:
        ui.message(t("err.title"), [t("err.cidr", target)])
        return None
    if not ensure_scope(ui, target):
        return None
    r = ui.run_nmap(t("disc.title"), [t("disc.net", target)], recon.discover_args(target), 300)
    if not r:
        return None
    xml, cmd = r
    hosts = recon.parse_discovery(xml, target)
    recon.save_result("discover", target, cmd, hosts, [])
    return hosts


# (clave i18n, perfil, aviso) - aviso: None | "lento" | "vuln"
HOST_SCANS = [
    ("scan.quick", "quick", None),
    ("scan.services", "services", None),
    ("scan.audit", "audit", None),
    ("scan.ports", "ports", None),
    ("scan.os", "os", None),
    ("scan.web", "web", None),
    ("scan.ssh", "ssh", None),
    ("scan.smb", "smb", None),
    ("scan.all", "all", "lento"),
    ("scan.udp", "udp", "lento"),
    ("scan.vuln", "vuln", "vuln"),
]


RAW_ONLY = ("os", "udp")  # necesitan raw sockets: no funcionan en modo limitado


def host_actions(ui, ip):
    idx = 0
    while True:
        limited = recon.nmap_mode() == "limited"
        labels = [t(x[0]) + (" (n/a)" if limited and x[1] in RAW_ONLY else "") for x in HOST_SCANS] + [t("back")]
        i = ui.listview(t("host.title", ip), [{"text": " " + l} for l in labels], None, idx)
        if i is None or i == len(HOST_SCANS):
            return
        idx = i
        label, profile, warn = HOST_SCANS[i]
        if limited and profile in RAW_ONLY:
            ui.message(t("scan.na.title"), [t("scan.na.1"), "", t("scan.na.2")])
            continue
        if warn == "lento" and not ui.confirm(t("warn.slow.title"), [
                t("warn.slow.1"), t("warn.slow.2"), "", t("warn.continue")]):
            continue
        if warn == "vuln" and not ui.confirm(t("warn.vuln.title"), [
                t("warn.vuln.1"), t("warn.vuln.2"), "", t("warn.continue")]):
            continue
        if profile == "ports":
            ports = ui.prompt(t("ports.title"), t("ports.prompt"))
            if not ports:
                continue
            if not re.fullmatch(r"[0-9]{1,5}([,-][0-9]{1,5})*", ports):
                ui.message(t("err.title"), [t("ports.bad", ports), t("ports.hint")])
                continue
            scan_host(ui, ip, "ports", ["-Pn", "-T4", "-p", ports, "-sV", "--version-light",
                                        "--host-timeout", "10m"])
        else:
            scan_host(ui, ip, profile)


def scan_host(ui, ip, profile, custom_args=None):
    if not ensure_scope(ui, ip):
        return
    args = list(custom_args if custom_args is not None else recon.PROFILES[profile]) + [ip]
    r = ui.run_nmap(profile.upper(), [t("run.target", ip), t("run.profile", profile)], args)
    if not r:
        return
    xml, cmd = r
    hosts = recon.parse_xml(xml)
    if not hosts:  # con -Pn nmap puede omitir el host si no hay puertos abiertos
        hosts = [{"ip": ip, "mac": None, "vendor": None, "hostname": None, "os": None,
                  "ports": [], "hostscripts": {}}]
    findings = recon.analyze(hosts)
    recon.save_result(profile, ip, cmd, hosts, findings)
    res = {"kind": profile, "target": ip, "hosts": hosts, "findings": findings}
    show_result(ui, res, "%s %s" % (profile.upper(), ip))


def age_str(when):
    m = int((dt.datetime.now() - when).total_seconds() // 60)
    return "%dm" % m if m < 60 else "%dh" % (m // 60) if m < 1440 else "%dd" % (m // 1440)


def pick_known(ui, title, hosts, gw):
    """Lista de hosts de escaneos previos. Devuelve una IP o None."""
    rows = []
    for h in hosts:
        name = h["hostname"] or recon.vendor_label(h["vendor"])
        tags = (" gw" if h["ip"] == gw else "") + (" %dp" % len(h["ports"]) if h["ports"] else "")
        rows.append({"text": "%-14s %3s%s %s" % (h["ip"], age_str(h["when"]), tags, name[:14])})
    i = ui.listview("%s (%d)" % (title, len(hosts)), rows, fs("view"))
    return None if i is None else hosts[i]["ip"]


def pick_host(ui, title=None):
    """Menu corto: equipos conocidos / escribir IP / escanear red. Devuelve una IP o None."""
    title = title or t("pick.title")
    gw = recon.default_gateway()
    while True:
        hosts = recon.recent_hosts(exclude=recon.local_ips())
        labels = ([t("pick.known", len(hosts))] if hosts else []) + [t("pick.write"), t("pick.scannet")]
        i = ui.menu(title, labels)
        if i is None:
            return None
        if hosts and i == 0:
            ip = pick_known(ui, title, hosts, gw)
            if ip:
                return ip
            continue
        if i == (1 if hosts else 0):
            ip = ui.prompt(t("pick.ip"), t("pick.ipprompt"), gw or "")
            if not ip:
                continue
            try:
                ipaddress.ip_address(ip)
                return ip
            except ValueError:
                ui.message(t("err.title"), [t("err.ip", ip)])
        else:
            scan_network(ui)


def do_host_menu(ui):
    ip = pick_host(ui)
    if ip:
        host_actions(ui, ip)


def do_audit_host(ui):
    ip = pick_host(ui, t("pick.audit"))
    if ip:
        scan_host(ui, ip, "audit")


def do_discover_flow(ui):
    hosts = do_discover(ui)
    if hosts is None:
        return
    mine, gw = recon.local_ips(), recon.default_gateway()
    while True:
        rows = []
        for h in hosts:
            tag = " " + t("tag.me") if h["ip"] in mine else " " + t("tag.gw") if h["ip"] == gw else ""
            rows.append({"text": "%s %s%s" % (h["ip"], recon.vendor_label(h["vendor"])[:16], tag)})
        i = ui.listview(t("hosts.title", len(hosts)), rows, fs("view"))
        if i is None:
            return
        host_actions(ui, hosts[i]["ip"])


def do_reports(ui):
    recon.ensure_dirs()
    while True:
        files = sorted((f for f in os.listdir(recon.DATA) if f.endswith(".json")), reverse=True)
        rows = []
        for f in files:
            try:
                d = json.load(open(os.path.join(recon.DATA, f)))
                rows.append({"text": "%s %s %s" % (d["when"][5:16].replace("T", " "), d["kind"][:4], d["target"])})
            except (OSError, ValueError, KeyError):
                rows.append({"text": f})
        i = ui.listview(t("reports.title", len(files)), rows, fs("view"))
        if i is None:
            return
        try:
            res = json.load(open(os.path.join(recon.DATA, files[i])))
            show_result(ui, res, t("reports.one"))
        except (OSError, ValueError, KeyError):
            ui.message(t("err.title"), [t("reports.err")])


def do_scope(ui):
    while True:
        scope = [str(n) for n in recon.load_scope()]
        i = ui.menu(t("scope.title"), scope + [t("scope.add"), t("scope.clear"), t("back")])
        if i is None or i == len(scope) + 2:
            return
        if i == len(scope):
            n = ui.prompt(t("scope.title"), t("scope.newnet"))
            if n:
                try:
                    recon.ipaddress.ip_network(n, strict=False)
                    recon.ensure_dirs()
                    with open(recon.SCOPE_FILE, "a") as f:
                        f.write("%s  # %s\n" % (n, dt.datetime.now().isoformat(timespec="seconds")))
                except ValueError:
                    ui.message(t("err.title"), [t("err.cidr", n)])
        elif i == len(scope) + 1:
            if ui.confirm(t("scope.title"), [t("scope.clearq")]):
                open(recon.SCOPE_FILE, "w").close()


MAX_HOSTS = 32  # tope de hosts para el escaneo de puertos (RAM limitada)


def pick_network(ui):
    """Detecta la(s) red(es) conectada(s). Devuelve (iface, ip, red, nota) o None."""
    opts = []
    for iface, addr in recon.local_networks():
        ifc = ipaddress.ip_interface(addr)
        net, note = ifc.network, ""
        if net.prefixlen < 24:
            net = ipaddress.ip_network("%s/24" % ifc.ip, strict=False)
            note = t("net.limited")
        opts.append((iface, str(ifc.ip), net, note))
    if not opts:
        ui.message(t("nonet.title"), [t("nonet.1"), "", t("nonet.2"), t("nonet.3")])
        return None
    if len(opts) == 1:
        return opts[0]
    i = ui.menu(t("net.choose"), ["%s  %s" % (o[0], o[2]) for o in opts])
    return None if i is None else opts[i]


def scan_network(ui):
    sel = pick_network(ui)
    if not sel:
        return
    iface, myip, net, note = sel
    target = str(net)
    if not ensure_scope(ui, target):
        return
    r = ui.run_nmap(t("net.step1"), ["%s  %s%s" % (iface, target, note), t("net.looking")],
                    recon.discover_args(target), 300)
    if not r:
        return
    xml, cmd = r
    found = recon.parse_discovery(xml, target)
    live = [h["ip"] for h in found if h["ip"] != myip]
    if not live:
        recon.save_result("discover", target, cmd, found, [])
        ui.message(t("net.title", target, 0).split(" (")[0], [t("net.nohosts"), "", t("net.isolation")])
        return
    extra = []
    if len(live) > MAX_HOSTS:
        extra = [t("net.cap", MAX_HOSTS, len(live))]
        live = live[:MAX_HOSTS]
    args = list(recon.PROFILES["quick"]) + live
    r2 = ui.run_nmap(t("net.step2"), [t("net.ports100", len(live))] + extra, args, 1800, total=len(live))
    by_ip = {h["ip"]: h for h in found}
    if r2:
        xml2, cmd2 = r2
        hosts = recon.parse_xml(xml2)
        for h in hosts:  # completar MAC/fabricante/nombre del paso 1
            d = by_ip.get(h["ip"])
            if d:
                for k in ("mac", "vendor", "hostname"):
                    h[k] = h[k] or d[k]
        seen = {h["ip"] for h in hosts}
        hosts += [by_ip[ip] for ip in live if ip not in seen]  # vivos sin puertos abiertos
        cmd = cmd2
    else:  # cancelado: se conservan los resultados del paso 1
        hosts = [by_ip[ip] for ip in live]
    findings = recon.analyze(hosts)
    recon.save_result("network", target, cmd, hosts, findings)
    res = {"kind": "network", "target": target, "hosts": hosts, "findings": findings}
    show_result(ui, res, t("net.title", target, len(hosts)))


def do_keytest(ui):
    """Muestra el codigo de cada tecla para mapear el teclado. qqq = salir."""
    hist, qs = [], 0
    while True:
        h, w = ui.size()
        ui.frame(t("kt.title"), t("kt.foot"))
        ui.put(1, 1, t("kt.head"))
        for i, (code, name) in enumerate(hist[-(h - 4):]):
            ui.put(2 + i, 1, "%5d  | %s" % (code, name))
        k = ui.key()
        try:
            name = ui.keyname(k) if hasattr(ui, "keyname") else curses.keyname(k).decode("ascii", "replace")
        except (ValueError, curses.error):
            name = "?"
        hist.append((k, name))
        qs = qs + 1 if k == ord("q") else 0
        if qs >= 3:
            return


def do_lang(ui):
    cur = 0 if get_lang() == "es" else 1
    i = ui.listview(t("lang.title"), [{"text": " " + t("lang.es")}, {"text": " " + t("lang.en")}],
                    None, cur)
    if i is not None:
        set_lang(("es", "en")[i])


def do_help(ui):
    ui.pager(t("help.title"), [t("help.%d" % n) for n in range(1, 10)])


def do_limited(ui):
    if recon.nmap_mode() != "limited":
        ui.message(t("limited.title"), [t("limited.full")])
        return
    ui.pager(t("limited.title"), [t("limited.%d" % n) for n in range(1, 10)])


def do_about(ui):
    ui.pager(t("about.title"), [t("about.1", recon.VERSION), t("about.2"), t("about.3"),
                                t("about.4"), "", t("about.5")])


def do_settings(ui):
    idx = 0
    while True:
        items = [(t("m.info"), do_info), (t("set.limited"), do_limited), (t("m.lang"), do_lang), (t("set.help"), do_help), (t("m.keys"), do_keytest),
                 (t("set.about"), do_about)]
        i = ui.menu(t("set.title"), [x[0] for x in items], None)
        if i is None:
            return
        items[i][1](ui)


def status_header(ui):
    """Una linea de estado para el menu principal."""
    nets = recon.local_networks()
    if not nets:
        return [(t("status.nonet"), ui.YELLOW)]
    iface, addr = nets[0]
    ifc = ipaddress.ip_interface(addr)
    net = ifc.network if ifc.network.prefixlen >= 24 else ipaddress.ip_network("%s/24" % ifc.ip, strict=False)
    ok = recon.in_scope(str(net))
    n = len(recon.recent_hosts(exclude=recon.local_ips()))
    txt = "%s %s  %s  %s" % (iface, ifc.ip, t("status.scope.ok") if ok else t("status.scope.no"),
                             t("status.hosts", n))
    if recon.nmap_mode() == "limited":
        return [(t("status.limited"), ui.YELLOW), (txt, ui.GREEN if ok else ui.YELLOW)]
    return [(txt, ui.GREEN if ok else ui.YELLOW)]


def main(scr):
    run_app(UI(scr))


def run_app(ui):
    ui.help = lambda: do_help(ui)
    cfg = load_config()
    if not cfg.get("help_seen"):
        do_help(ui)
        cfg["help_seen"] = True
        save_config(cfg)
    if recon.nmap_mode() == "limited" and not cfg.get("limited_seen"):
        do_limited(ui)
        cfg["limited_seen"] = True
        save_config(cfg)
    actions = [
        ("m.net", scan_network),
        ("m.host", do_host_menu),
        ("m.audit", do_audit_host),
        ("m.reports", do_reports),
        ("m.scope", do_scope),
        ("m.discover", do_discover_flow),
        ("m.settings", do_settings),
    ]
    idx = 0
    while True:
        labels = [t(a[0]) for a in actions]
        try:
            header = status_header(ui)
        except Exception:
            header = []
        i = ui.listview(t("app.title"), [{"text": " " + l} for l in labels], fs("menu"), idx,
                        header=header)
        if i is None:
            return
        idx = i
        try:
            actions[i][1](ui)
        except SystemExit as e:
            ui.message(t("err.title"), [str(e)])
        except Exception as e:  # la UI no debe morir por un error puntual
            ui.message(t("err.title"), ["%s: %s" % (type(e).__name__, e)])


def run_gfx():
    import signal
    import gfx
    ui = gfx.make_ui()
    log = os.path.join(os.path.expanduser("~"), ".config", "CyberVarasRecon", "error.log")

    def bye(*_):
        raise SystemExit(0)
    signal.signal(signal.SIGTERM, bye)
    try:
        run_app(ui)
    except SystemExit:
        raise
    except BaseException:  # sin terminal no hay donde ver el error: queda en error.log
        import traceback
        try:
            os.makedirs(os.path.dirname(log), exist_ok=True)
            with open(log, "a") as f:
                f.write("%s\n%s\n" % (time.strftime("%F %T"), traceback.format_exc()))
        except OSError:
            pass
        raise
    finally:
        ui.close()


def run_curses():
    sys.stdout.write("\x1b[?25l")  # ocultar el cursor (curs_set falla en la consola del LCD)
    sys.stdout.flush()
    try:
        curses.wrapper(main)
    finally:
        sys.stdout.write("\x1b[?25h")
        sys.stdout.flush()


def entry():
    # CYBERRECON_UI=gfx|curses fuerza el modo; por defecto: grafico si hay framebuffer LCD, si no curses
    mode = os.environ.get("CYBERRECON_UI", "auto")
    if mode == "curses":
        run_curses()
    else:
        try:
            run_gfx()
        except (RuntimeError, ImportError, OSError) as e:
            if mode == "gfx":
                raise
            sys.stderr.write("gfx unavailable (%s), using text UI\n" % e)
            run_curses()


if __name__ == "__main__":
    entry()
