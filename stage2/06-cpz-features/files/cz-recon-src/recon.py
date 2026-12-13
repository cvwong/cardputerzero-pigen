#!/usr/bin/env python3
"""
CyberVaras Recon - recon & quick-audit engine for CardputerZero / motor de reconocimiento.

Stdlib + nmap only. EDUCATIONAL / DEFENSIVE use: scan only networks you own or are
authorized to test. / USO EDUCATIVO Y DEFENSIVO: solo redes propias o autorizadas.

  recon.py info
  recon.py discover [CIDR]
  recon.py host IP [--profile quick|services|audit|...]
  recon.py audit IP
  recon.py hosts
  recon.py report [file.json] [--lang es|en]
  recon.py scope [add CIDR | list | clear]
  recon.py lang [es|en]
"""
import argparse
import datetime as dt
import ipaddress
import json
import os
import re
import subprocess
import sys
import xml.etree.ElementTree as ET

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from i18n import t, get_lang, set_lang, LANGS  # noqa: E402

VERSION = "1.3.10"
HOME = os.environ.get("RECON_HOME") or os.path.join(os.path.expanduser("~"), ".config", "CyberVarasRecon")
DATA = os.path.join(HOME, "data")
SCOPE_FILE = os.path.join(HOME, "scope.txt")

# ----------------------------------------------------------------- perfiles
PROFILES = {
    "quick": ["-Pn", "-T4", "--top-ports", "100", "--max-retries", "2",
              "--host-timeout", "90s"],
    "services": ["-Pn", "-T4", "-sV", "--version-light", "--top-ports", "1000",
                 "--max-retries", "2", "--host-timeout", "240s"],
    "audit": ["-Pn", "-T4", "-sV", "--version-light", "--top-ports", "1000",
              "--max-retries", "2", "--host-timeout", "420s",
              "--script-timeout", "60s", "--script",
              "ssh2-enum-algos,ssl-cert,ssl-enum-ciphers,ftp-anon,"
              "smb-security-mode,smb2-security-mode,vnc-info,"
              "http-title,http-methods,http-headers"],
    # ---- escaneos especificos (un host elegido; -Pn porque el usuario ya lo eligio)
    "all": ["-Pn", "-T4", "-p-", "--max-retries", "1", "--host-timeout", "20m"],
    "os": ["-Pn", "-T4", "-O", "--osscan-guess", "-F", "--max-retries", "2",
           "--host-timeout", "5m"],
    "web": ["-Pn", "-T4", "-p", "80,443,8000,8008,8080,8443,8888", "-sV", "--version-light",
            "--host-timeout", "5m", "--script-timeout", "60s", "--script",
            "http-title,http-headers,http-methods,ssl-cert,ssl-enum-ciphers"],
    "ssh": ["-Pn", "-T4", "-p", "22,2222", "-sV", "--host-timeout", "3m",
            "--script-timeout", "60s", "--script", "ssh2-enum-algos,ssh-hostkey"],
    "smb": ["-Pn", "-T4", "-p", "139,445", "--host-timeout", "3m",
            "--script-timeout", "60s", "--script", "smb-security-mode,smb2-security-mode,smb-os-discovery"],
    "udp": ["-Pn", "-sU", "-T4", "--top-ports", "20", "--max-retries", "1",
            "--host-timeout", "6m"],
    "vuln": ["-Pn", "-T4", "-sV", "--version-light", "--top-ports", "100",
             "--host-timeout", "20m", "--script-timeout", "120s", "--script", "vuln"],
}

RISKY_PORTS = {
    21: ("FTP", "alta", "r.ftp"),
    23: ("Telnet", "critica", "r.telnet"),
    69: ("TFTP", "media", "r.tftp"),
    110: ("POP3", "media", "r.pop3"),
    139: ("NetBIOS", "media", "r.netbios"),
    143: ("IMAP", "media", "r.imap"),
    445: ("SMB", "media", "r.smb"),
    512: ("rexec", "critica", "r.rsvc"),
    513: ("rlogin", "critica", "r.rsvc"),
    514: ("rsh", "critica", "r.rsvc"),
    1433: ("MSSQL", "media", "r.db"),
    3306: ("MySQL", "media", "r.db"),
    3389: ("RDP", "media", "r.rdp"),
    5432: ("PostgreSQL", "media", "r.db"),
    5900: ("VNC", "alta", "r.vnc"),
    6379: ("Redis", "alta", "r.redis"),
    27017: ("MongoDB", "alta", "r.mongo"),
}
UDP_RISKY = {
    69: ("TFTP", "media", "r.tftp"),
    161: ("SNMP", "media", "r.snmp"),
}
WEAK_SSH = ["diffie-hellman-group1-sha1", "ssh-dss", "arcfour", "3des-cbc",
            "blowfish-cbc", "cast128-cbc", "hmac-md5", "hmac-sha1-96"]
WEAK_TLS = ["SSLv3", "TLSv1.0", "TLSv1.1"]
INFO_PORTS = {
    5000: "i.airplay", 7000: "i.airplay", 62078: "i.iphone", 1900: "i.upnp",
    5353: "i.mdns", 8008: "i.chromecast", 8009: "i.chromecast", 9100: "i.jetdirect",
    631: "i.ipp", 22: "i.ssh", 80: "i.http", 443: "i.https",
}
PRIVATE_MAC = "private-mac"  # id interno; se traduce al mostrar (ver vendor_label)
SEV_ORDER = {"critica": 0, "alta": 1, "media": 2, "baja": 3, "info": 4}


# ----------------------------------------------------------------- utilidades
def run(cmd, timeout=None):
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
        return p.returncode, p.stdout, p.stderr
    except FileNotFoundError:
        sys.exit(t("cli.nonmap", cmd[0]))
    except subprocess.TimeoutExpired:
        return 124, "", "timeout"


NMAP_CAP = "/usr/lib/cybervaras-recon/nmap-cap"  # copia de nmap con capabilities (el paquete trae un archivo vacio; postinst lo llena)


def _size(path):
    try:
        return os.path.getsize(path)
    except OSError:
        return 0


_CAPS_OK = None


def _caps_work():
    """True si la copia con capabilities realmente da raw sockets en este entorno.

    En un sandbox (bubblewrap, no_new_privs, user namespace) las capabilities de archivo
    no se aplican: nmap con --privileged falla en silencio y no encuentra hosts. Se
    comprueba una vez con un SYN a 127.0.0.1 y, si falla, se usa el modo limitado."""
    global _CAPS_OK
    if _CAPS_OK is not None:
        return _CAPS_OK
    ok = False
    try:
        nnp = [l for l in open("/proc/self/status") if l.startswith("NoNewPrivs:")]
        blocked = bool(nnp) and nnp[0].split()[1] == "1"
    except OSError:
        blocked = False
    if not blocked:
        rc, out, err = run([NMAP_CAP, "--privileged", "-sS", "-Pn", "-n", "-p", "1",
                            "--max-retries", "0", "--host-timeout", "3s", "127.0.0.1"], 10)
        txt = (out + err).lower()
        ok = rc == 0 and not any(w in txt for w in ("raw socket", "not permitted", "dnet", "requires root"))
    _CAPS_OK = ok
    return ok


def nmap_base():
    """Comando nmap. Sin root: copia con cap_net_raw/cap_net_admin + --privileged."""
    env = os.environ.get("CYBERRECON_NMAP")
    if env:
        return [env]
    if os.geteuid() != 0 and os.access(NMAP_CAP, os.X_OK) and _size(NMAP_CAP) > 0 and _caps_work():
        return [NMAP_CAP, "--privileged"]
    return ["nmap"]


def nmap_mode():
    """'root' | 'caps' | 'limited' (sin raw sockets: SYN/-O/ARP no disponibles)."""
    if os.geteuid() == 0:
        return "root"
    return "caps" if nmap_base()[0] == NMAP_CAP else "limited"


# Sin raw sockets nmap no puede hacer ARP: se prueban conexiones TCP a puertos comunes
# (un RST tambien indica host vivo) y despues se completa con la tabla ARP del kernel,
# que se llena sola cuando esas conexiones intentan alcanzar cada IP.
LIMITED_PING = "22,23,53,80,135,139,443,445,3389,8080"


def discover_args(target):
    if nmap_mode() == "limited":
        return ["-sn", "-T4", "-PS" + LIMITED_PING, target]
    return ["-sn", "-T4", target]


def read_arp():
    """{ip: mac} de las entradas completas de /proc/net/arp."""
    res = {}
    try:
        lines = open("/proc/net/arp").read().splitlines()[1:]
    except OSError:
        return res
    for ln in lines:
        f = ln.split()
        if len(f) >= 4 and f[2] == "0x2" and f[3] != "00:00:00:00:00:00":
            res[f[0]] = f[3].upper()
    return res


def mac_vendor(mac):
    pre = mac.replace(":", "").upper()[:6]
    if is_private_mac(mac):
        return PRIVATE_MAC
    try:
        with open("/usr/share/nmap/nmap-mac-prefixes", errors="replace") as f:
            for ln in f:
                if ln.startswith(pre):
                    return ln[6:].strip()
    except OSError:
        pass
    return None


def parse_discovery(xml_text, target):
    """parse_xml + (modo limitado) hosts vistos solo en la tabla ARP de la red escaneada."""
    hosts = parse_xml(xml_text)
    if nmap_mode() != "limited":
        return hosts
    try:
        net = ipaddress.ip_network(target, strict=False)
    except ValueError:
        return hosts
    have = {h["ip"]: h for h in hosts}
    for ip, mac in read_arp().items():
        try:
            inside = ipaddress.ip_address(ip) in net
        except ValueError:
            continue
        if not inside:
            continue
        if ip in have:
            have[ip]["mac"] = have[ip]["mac"] or mac
            have[ip]["vendor"] = have[ip]["vendor"] or mac_vendor(mac)
        else:
            hosts.append({"ip": ip, "mac": mac, "vendor": mac_vendor(mac), "hostname": None,
                          "os": None, "ports": [], "hostscripts": {}})
    hosts.sort(key=lambda h: ipaddress.ip_address(h["ip"]))
    return hosts


def now():
    return dt.datetime.now().strftime("%Y%m%d-%H%M%S")


def ensure_dirs():
    os.makedirs(DATA, exist_ok=True)


def local_networks():
    """Devuelve [(iface, ipv4/cidr)] usando `ip -j`/`ip -br`."""
    rc, out, _ = run(["ip", "-4", "-o", "addr", "show", "scope", "global"])
    nets = []
    for line in out.splitlines():
        m = re.search(r"^\d+:\s+(\S+)\s+inet\s+(\S+)", line)
        if m:
            nets.append((m.group(1), m.group(2)))
    return nets


def is_private_mac(mac):
    """Bit 'administrada localmente' del primer octeto (iOS/Android/macOS WiFi privado)."""
    try:
        return bool(int(mac.split(":")[0], 16) & 0x02)
    except (ValueError, AttributeError):
        return False


def local_ips():
    return [ipaddress.ip_interface(a).ip.compressed for _, a in local_networks()]


def default_gateway():
    rc, out, _ = run(["ip", "route", "show", "default"])
    m = re.search(r"default via (\S+)", out)
    return m.group(1) if m else None


# ----------------------------------------------------------------- alcance
def load_scope():
    if not os.path.exists(SCOPE_FILE):
        return []
    nets = []
    for line in open(SCOPE_FILE):
        line = line.split("#")[0].strip()
        if line:
            try:
                nets.append(ipaddress.ip_network(line, strict=False))
            except ValueError:
                pass
    return nets


def in_scope(target):
    try:
        t = ipaddress.ip_network(target, strict=False)
    except ValueError:
        return False
    return any(t.version == n.version and t.subnet_of(n) for n in load_scope())


def check_scope(target, assume_yes=False):
    """Guardia de alcance: el objetivo debe estar autorizado."""
    if in_scope(target):
        return True
    print(t("cli.scope.notin", target))
    if assume_yes:
        print(t("cli.scope.yes"))
        ok = True
    else:
        r = input(t("cli.scope.ask", target))
        ok = r.strip().lower() in ("s", "si", "sí", "y", "yes")
    if ok:
        ensure_dirs()
        with open(SCOPE_FILE, "a") as f:
            f.write("%s  # authorized %s\n" % (target, dt.datetime.now().isoformat(timespec="seconds")))
        return True
    print(t("cli.abort"))
    return False


# ----------------------------------------------------------------- nmap + XML
def nmap_xml(args, timeout=None):
    cmd = ["nmap", "-oX", "-"] + args
    rc, out, err = run(nmap_base() + cmd[1:], timeout)
    if not out.strip().startswith("<?xml"):
        sys.exit(t("cli.nmaperr", rc, (err or out).strip()[:300]))
    return out, " ".join(cmd)


def parse_xml(xml_text):
    """Parsea la salida XML de nmap a una estructura simple (JSON-able)."""
    root = ET.fromstring(xml_text)
    hosts = []
    for h in root.findall("host"):
        st = h.find("status")
        if st is not None and st.get("state") != "up":
            continue
        host = {"ip": None, "mac": None, "vendor": None, "hostname": None,
                "os": None, "ports": [], "hostscripts": {}}
        for a in h.findall("address"):
            if a.get("addrtype") in ("ipv4", "ipv6") and not host["ip"]:
                host["ip"] = a.get("addr")
            elif a.get("addrtype") == "mac":
                host["mac"] = a.get("addr")
                host["vendor"] = a.get("vendor")
                if not host["vendor"] and is_private_mac(host["mac"]):
                    host["vendor"] = PRIVATE_MAC
        hn = h.find("hostnames/hostname")
        if hn is not None:
            host["hostname"] = hn.get("name")
        om = h.find("os/osmatch")
        if om is not None:
            host["os"] = om.get("name")
        for p in h.findall("ports/port"):
            state = p.find("state")
            if state is None or state.get("state") != "open":
                continue
            svc = p.find("service")
            port = {
                "port": int(p.get("portid")),
                "proto": p.get("protocol"),
                "service": svc.get("name") if svc is not None else None,
                "product": svc.get("product") if svc is not None else None,
                "version": svc.get("version") if svc is not None else None,
                "scripts": {s.get("id"): s.get("output", "") for s in p.findall("script")},
            }
            host["ports"].append(port)
        for s in h.findall("hostscript/script"):
            host["hostscripts"][s.get("id")] = s.get("output", "")
        hosts.append(host)
    return hosts


# ----------------------------------------------------------------- hallazgos
# Un hallazgo es neutro al idioma: {"severity","host","port","id","params"}.
# Los informes antiguos guardaban "title"/"detail" ya redactados; se siguen mostrando.
def finding(sev, host, port, fid, *params):
    return {"severity": sev, "host": host, "port": port, "id": fid, "params": list(params)}


def vendor_label(v):
    if v in (PRIVATE_MAC, "MAC privada/aleatoria"):
        return t("mac.private")
    return v or ""


def render_finding(f):
    """(titulo, detalle) en el idioma activo."""
    fid, p = f.get("id"), f.get("params", [])
    if not fid:  # formato antiguo
        return f.get("title", ""), f.get("detail", "")
    if fid == "risky":
        return t("f.risky.title", p[0], p[1], p[2]), t(p[3])
    if fid == "nse":
        return t("f.nse.title", p[0]), (p[1] + " - " if p[1] else "") + t("f.nse.detail")
    if fid in ("sshweak", "tlsold"):
        return t("f.%s.title" % fid), t("f.%s.detail" % fid, ", ".join(p[0]))
    if fid in ("certexp", "certsoon"):
        return t("f.%s.title" % fid), t("f.%s.detail" % fid, p[0], p[1])
    if fid == "httpm":
        return t("f.httpm.title"), p[0]
    if fid == "httph":
        return t("f.httph.title"), ", ".join(p[0])
    if fid == "info":
        return t("f.info.title", t(p[0])), t("f.info.detail", p[1], p[2])
    if fid == "surface":
        return (t("f.surface1.title") if p[0] == 1 else t("f.surface.title", p[0])), p[1]
    return t("f.%s.title" % fid), t("f.%s.detail" % fid)


def analyze(hosts):
    out = []
    for h in hosts:
        ip = h["ip"]
        for p in h["ports"]:
            n = p["port"]
            if n in RISKY_PORTS and p["proto"] == "tcp":
                name, sev, why = RISKY_PORTS[n]
                out.append(finding(sev, ip, n, "risky", name, n, "tcp", why))
            if n in UDP_RISKY and p["proto"] == "udp":
                name, sev, why = UDP_RISKY[n]
                out.append(finding(sev, ip, n, "risky", name, n, "udp", why))
            sc = p["scripts"]
            for sid, txt in sc.items():
                if re.search(r"State:\s*(LIKELY\s+)?VULNERABLE", txt):
                    ids = re.search(r"IDs?:\s*(\S+)", txt)
                    out.append(finding("alta", ip, n, "nse", sid, ids.group(1) if ids else ""))
            if "ftp-anon" in sc and "Anonymous FTP login allowed" in sc["ftp-anon"]:
                out.append(finding("alta", ip, n, "ftpanon"))
            if "ssh2-enum-algos" in sc:
                weak = [w for w in WEAK_SSH if w in sc["ssh2-enum-algos"]]
                if weak:
                    out.append(finding("media", ip, n, "sshweak", weak))
            if "ssl-enum-ciphers" in sc:
                txt = sc["ssl-enum-ciphers"]
                weak = [w for w in WEAK_TLS if w in txt]
                if weak:
                    out.append(finding("media", ip, n, "tlsold", weak))
                if re.search(r"least strength:\s*[DEF]", txt):
                    out.append(finding("media", ip, n, "tlsweak"))
            if "ssl-cert" in sc:
                m = re.search(r"Not valid after:\s*(\d{4}-\d{2}-\d{2})", sc["ssl-cert"])
                if m:
                    exp = dt.datetime.strptime(m.group(1), "%Y-%m-%d").date()
                    days = (exp - dt.date.today()).days
                    if days < 0:
                        out.append(finding("alta", ip, n, "certexp", str(exp), -days))
                    elif days <= 30:
                        out.append(finding("baja", ip, n, "certsoon", str(exp), days))
                subj = re.search(r"Subject:\s*(.+)", sc["ssl-cert"])
                issu = re.search(r"Issuer:\s*(.+)", sc["ssl-cert"])
                if "self-signed" in sc["ssl-cert"].lower() or (
                        subj and issu and subj.group(1) == issu.group(1)):
                    out.append(finding("baja", ip, n, "certself"))
            if "vnc-info" in sc and "None" in sc["vnc-info"]:
                out.append(finding("critica", ip, n, "vncnone"))
            if p["service"] in ("http", "http-alt") and "http-methods" in sc:
                if re.search(r"\b(PUT|DELETE|TRACE)\b", sc["http-methods"]) and \
                        "potentially risky" in sc["http-methods"].lower():
                    out.append(finding("media", ip, n, "httpm",
                                       sc["http-methods"].strip().splitlines()[-1]))
            if "http-headers" in sc:
                low = sc["http-headers"].lower()
                missing = [x for x in ("x-frame-options", "x-content-type-options",
                                       "content-security-policy") if x not in low]
                if missing and p["service"] in ("http", "http-alt", "https"):
                    out.append(finding("baja", ip, n, "httph", missing))
        flagged = {f["port"] for f in out if f["host"] == ip}
        for p in h["ports"]:
            if p["port"] in INFO_PORTS and p["port"] not in flagged:
                out.append(finding("info", ip, p["port"], "info", INFO_PORTS[p["port"]],
                                   p["port"], p["proto"]))
        if h["ports"]:
            out.append(finding("info", ip, None, "surface", len(h["ports"]),
                               ", ".join(str(p["port"]) for p in h["ports"])))
        hs = h["hostscripts"]
        for sid in ("smb-security-mode", "smb2-security-mode"):
            if sid in hs and re.search(r"signing.*(disabled|not required)", hs[sid], re.I | re.S):
                out.append(finding("media", ip, 445, "smbsign"))
                break
    out.sort(key=lambda f: (SEV_ORDER[f["severity"]], f["host"], f["port"] or 0))
    return out


# ----------------------------------------------------------------- informes
def save_result(kind, target, cmd, hosts, findings):
    ensure_dirs()
    stamp = now()
    safe = re.sub(r"[^0-9A-Za-z._-]", "_", target)
    base = os.path.join(DATA, "%s_%s_%s" % (stamp, kind, safe))
    res = {"kind": kind, "target": target, "when": dt.datetime.now().isoformat(timespec="seconds"),
           "lang": get_lang(), "command": cmd, "hosts": hosts, "findings": findings}
    with open(base + ".json", "w") as f:
        json.dump(res, f, indent=2, ensure_ascii=False)
    with open(base + ".md", "w") as f:
        f.write(to_markdown(res))
    return base


def to_markdown(r):
    L = ["# " + t("md.title"), "",
         "- **%s:** `%s`" % (t("md.target"), r["target"]),
         "- **%s:** %s" % (t("md.type"), r["kind"]),
         "- **%s:** %s" % (t("md.date"), r["when"]),
         "- **%s:** `%s`" % (t("md.cmd"), r["command"]),
         "- **%s:** %s" % (t("md.scope"), ", ".join(str(n) for n in load_scope())),
         "", "## " + t("md.hosts", len(r["hosts"])), ""]
    for h in r["hosts"]:
        L.append("### %s%s" % (h["ip"], " (%s)" % h["hostname"] if h["hostname"] else ""))
        if h["mac"]:
            v = vendor_label(h["vendor"])
            L.append("- MAC: %s %s" % (h["mac"], "(%s)" % v if v else ""))
        if h["os"]:
            L.append("- %s: %s" % (t("md.os"), h["os"]))
        if h["ports"]:
            L += ["", "| %s | %s | %s |" % (t("md.port"), t("md.service"), t("md.version")), "|---|---|---|"]
            for p in h["ports"]:
                ver = " ".join(x for x in (p["product"], p["version"]) if x)
                L.append("| %d/%s | %s | %s |" % (p["port"], p["proto"], p["service"] or "", ver))
        L.append("")
    if r["findings"]:
        L += ["## " + t("md.findings", len(r["findings"])), "",
              "| %s | Host | %s | %s | %s |" % (t("md.sev"), t("md.port"), t("md.finding"), t("md.detail")),
              "|---|---|---|---|---|"]
        for f in r["findings"]:
            title, detail = render_finding(f)
            L.append("| %s | %s | %s | %s | %s |" % (
                t("sev." + f["severity"]), f["host"], f["port"] or "-", title,
                detail.replace("|", "/").replace("\n", " ")))
    L.append("")
    return "\n".join(L)


def print_findings(findings):
    if not findings:
        print(t("cli.nofind"))
        return
    print("\n" + t("cli.findings", len(findings)))
    for f in findings:
        title, detail = render_finding(f)
        print("[%-8s] %s:%s  %s - %s" % (t("sev." + f["severity"]), f["host"],
                                         f["port"] or "-", title, detail))


# ----------------------------------------------------------------- hosts recientes
def recent_hosts(hours=72, exclude=()):
    """Hosts vistos en los escaneos guardados, del mas reciente al mas antiguo."""
    if not os.path.isdir(DATA):
        return []
    now_ = dt.datetime.now()
    seen, out = {}, []
    for f in sorted(os.listdir(DATA), reverse=True):  # nombres empiezan con fecha
        if not f.endswith(".json"):
            continue
        try:
            d = json.load(open(os.path.join(DATA, f)))
            when = dt.datetime.fromisoformat(d["when"])
        except (OSError, ValueError, KeyError):
            continue
        if (now_ - when).total_seconds() > hours * 3600:
            break
        for h in d.get("hosts", []):
            ip = h.get("ip")
            if not ip or ip in exclude:
                continue
            r = seen.get(ip)
            if r is None:
                r = {"ip": ip, "when": when, "mac": h.get("mac"), "vendor": h.get("vendor"),
                     "hostname": h.get("hostname"), "os": h.get("os"),
                     "ports": list(h.get("ports", []))}
                seen[ip] = r
                out.append(r)
            else:
                for k in ("mac", "vendor", "hostname", "os"):
                    if not r[k]:
                        r[k] = h.get(k)
                if not r["ports"] and h.get("ports"):
                    r["ports"] = list(h["ports"])

    def key(r):
        a = ipaddress.ip_address(r["ip"])
        return (-int(r["when"].timestamp()) // 60, a.version, int(a))
    out.sort(key=key)
    return out


# ----------------------------------------------------------------- comandos
def cmd_info(a):
    print("// " + t("cli.net"))
    for iface, addr in local_networks():
        print("  %-8s %s" % (iface, addr))
    print("  gateway  %s" % (default_gateway() or "-"))
    print("// " + t("cli.scope", ", ".join(str(n) for n in load_scope()) or t("empty")))


def cmd_discover(a):
    target = a.target
    if not target:
        nets = local_networks()
        if not nets:
            sys.exit(t("cli.nonet"))
        target = str(ipaddress.ip_interface(nets[0][1]).network)
    if not check_scope(target, a.yes):
        return 1
    dargs = discover_args(target)
    print("> nmap %s" % " ".join(dargs))
    xml, cmd = nmap_xml(dargs, timeout=300)
    hosts = parse_discovery(xml, target)
    mine, gw = local_ips(), default_gateway()
    for h in hosts:
        tag = t("cli.self") if h["ip"] in mine else t("cli.gwtag") if h["ip"] == gw else ""
        print("  %-15s %-17s %-22s %s%s" % (h["ip"], h["mac"] or "-",
                                            vendor_label(h["vendor"])[:22], h["hostname"] or "", tag))
    print(t("cli.live", len(hosts)))
    print(t("cli.saved", save_result("discover", target, cmd, hosts, []) + ".{json,md}"))


def cmd_host(a, profile=None):
    profile = profile or a.profile
    if not check_scope(a.target, a.yes):
        return 1
    args = list(PROFILES[profile])
    if a.os and profile != "quick":
        args.append("-O")
    args.append(a.target)
    print("> nmap %s" % " ".join(args))
    xml, cmd = nmap_xml(args, timeout=1800)
    hosts = parse_xml(xml)
    print(t("cli.profile", profile))
    if profile == "quick":
        print(t("cli.quicknote"))
    if not hosts:
        print(t("cli.noopen"))
    for h in hosts:
        print("\n// %s %s" % (h["ip"], h["hostname"] or ""))
        for p in h["ports"]:
            ver = " ".join(x for x in (p["product"], p["version"]) if x)
            print("  %-9s %-14s %s" % ("%d/%s" % (p["port"], p["proto"]), p["service"] or "", ver))
    findings = analyze(hosts)
    print_findings(findings)
    print("\n" + t("cli.saved", save_result(profile, a.target, cmd, hosts, findings) + ".{json,md}"))


def cmd_audit(a):
    a.profile = "audit"
    return cmd_host(a, "audit")


def cmd_report(a):
    ensure_dirs()
    path = a.file
    if not path:
        files = sorted(f for f in os.listdir(DATA) if f.endswith(".json"))
        if not files:
            sys.exit(t("cli.noreports"))
        path = os.path.join(DATA, files[-1])
    print(to_markdown(json.load(open(path))))


def cmd_hosts(a):
    hs = recent_hosts(exclude=local_ips())
    for h in hs:
        print("%-15s %s  %-17s %s %s" % (h["ip"], h["when"].strftime("%m-%d %H:%M"),
                                         h["mac"] or "-", vendor_label(h["vendor"]), h["hostname"] or ""))
    print(t("cli.recent", len(hs)))


def cmd_scope(a):
    ensure_dirs()
    if a.action == "add" and a.cidr:
        ipaddress.ip_network(a.cidr, strict=False)
        with open(SCOPE_FILE, "a") as f:
            f.write("%s  # %s\n" % (a.cidr, dt.datetime.now().isoformat(timespec="seconds")))
    elif a.action == "clear":
        open(SCOPE_FILE, "w").close()
    print("\n".join(str(n) for n in load_scope()) or t("empty"))


def cmd_lang(a):
    if a.value:
        if not set_lang(a.value):
            sys.exit(t("cli.langbad"))
    print(t("cli.lang", get_lang()))


def main():
    # --lang es|en antes de procesar (afecta solo esta ejecucion)
    if "--lang" in sys.argv:
        i = sys.argv.index("--lang")
        if i + 1 < len(sys.argv) and sys.argv[i + 1] in LANGS:
            set_lang(sys.argv[i + 1], persist=False)
            del sys.argv[i:i + 2]
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sp = ap.add_subparsers(dest="cmd", required=True)
    sp.add_parser("info").set_defaults(fn=cmd_info)

    d = sp.add_parser("discover"); d.add_argument("target", nargs="?")
    d.add_argument("--yes", action="store_true"); d.set_defaults(fn=cmd_discover)

    h = sp.add_parser("host"); h.add_argument("target")
    h.add_argument("--profile", choices=PROFILES, default="quick")
    h.add_argument("--os", action="store_true", help=t("cli.help.host"))
    h.add_argument("--yes", action="store_true"); h.set_defaults(fn=cmd_host)

    au = sp.add_parser("audit"); au.add_argument("target")
    au.add_argument("--os", action="store_true"); au.add_argument("--yes", action="store_true")
    au.set_defaults(fn=cmd_audit)

    sp.add_parser("hosts").set_defaults(fn=cmd_hosts)

    r = sp.add_parser("report"); r.add_argument("file", nargs="?"); r.set_defaults(fn=cmd_report)

    s = sp.add_parser("scope"); s.add_argument("action", nargs="?", default="list",
                                               choices=["add", "list", "clear"])
    s.add_argument("cidr", nargs="?"); s.set_defaults(fn=cmd_scope)

    lg = sp.add_parser("lang"); lg.add_argument("value", nargs="?", choices=LANGS)
    lg.set_defaults(fn=cmd_lang)

    a = ap.parse_args()
    sys.exit(a.fn(a) or 0)


if __name__ == "__main__":
    main()
