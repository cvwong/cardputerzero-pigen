#!/usr/bin/env python3
"""
Idioma / Language support for CyberVaras Recon (ES / EN).

  t("key", *args)       -> texto en el idioma activo (formato % si hay args)
  get_lang() / set_lang("es"|"en")
Orden de decision: variable CYBERRECON_LANG > config.json > locale del sistema.
"""
import json
import os

LANGS = ("es", "en")
HOME = os.environ.get("RECON_HOME") or os.path.join(os.path.expanduser("~"), ".config", "CyberVarasRecon")
CONFIG = os.path.join(HOME, "config.json")
_lang = None


# ----------------------------------------------------------------- configuracion
def load_config():
    try:
        with open(CONFIG) as f:
            data = json.load(f)
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


def save_config(cfg):
    try:
        os.makedirs(HOME, exist_ok=True)
        with open(CONFIG, "w") as f:
            json.dump(cfg, f, indent=2)
        return True
    except OSError:
        return False


def configured_lang():
    v = load_config().get("lang")
    return v if v in LANGS else None


def _locale_files():
    """LANG=... de /etc/default/locale o /etc/locale.conf (sudo puede limpiar el entorno)."""
    for path in ("/etc/default/locale", "/etc/locale.conf"):
        try:
            for line in open(path):
                k, _, v = line.strip().partition("=")
                if k in ("LC_ALL", "LC_MESSAGES", "LANG") and v.strip('"\''):
                    return v.strip('"\'')
        except OSError:
            pass
    return ""


def system_lang():
    vals = [os.environ.get(v, "") for v in ("LC_ALL", "LC_MESSAGES", "LANGUAGE", "LANG")]
    vals.append(_locale_files())
    for val in vals:
        if val and val not in ("C", "POSIX", "C.UTF-8"):
            return "es" if val.lower().startswith("es") else "en"
    return "en"


def get_lang():
    global _lang
    if _lang is None:
        env = os.environ.get("CYBERRECON_LANG", "").lower()
        _lang = env if env in LANGS else (configured_lang() or system_lang())
    return _lang


def set_lang(lang, persist=True):
    global _lang
    if lang not in LANGS:
        return False
    _lang = lang
    if persist:
        cfg = load_config()
        cfg["lang"] = lang
        save_config(cfg)
    return True


def t(key, *args):
    entry = S.get(key)
    if entry is None:
        return key
    txt = entry.get(get_lang()) or entry["en"]
    return txt % args if args else txt


# ----------------------------------------------------------------- catalogo
_RAW = [
    # --- pie de pantalla / comunes
    ("foot.list", "f/x mover  c/Enter ok  z atrás", "f/x move  c/Enter ok  z back"),
    ("foot.menu", "f/x mover  c/Enter ok  q salir", "f/x move  c/Enter ok  q quit"),
    ("foot.scroll", "f/x scroll  z/q atrás", "f/x scroll  z/q back"),
    ("foot.confirm", "[s] sí   [n] no", "[y] yes   [n] no"),
    ("foot.prompt", "Enter ok   Esc cancelar", "Enter ok   Esc cancel"),
    ("foot.cancel", "q = cancelar", "q = cancel"),
    ("foot.detail", "c detalle  z atrás", "c details  z back"),
    ("foot.pick", "c elegir  z atrás", "c select  z back"),
    ("foot.scan", "c escanear  z atrás", "c scan  z back"),
    ("foot.open", "c abrir  z atrás", "c open  z back"),
    ("empty", "(vacío)", "(empty)"),
    ("scanning", "escaneando... %ds", "scanning... %ds"),
    ("back", "Volver", "Back"),
    ("err.title", "ERROR", "ERROR"),
    # --- menu principal
    ("app.title", "CYBERVARAS RECON", "CYBERVARAS RECON"),
    ("m.net", "Escanear mi red", "Scan my network"),
    ("m.host", "Escanear host", "Scan host"),
    ("m.audit", "Auditar host", "Audit host"),
    ("m.reports", "Informes", "Reports"),
    ("m.scope", "Alcance", "Scope"),
    ("m.info", "Red / info", "Network / info"),
    ("m.discover", "Descubrir otra red", "Discover another network"),
    ("m.keys", "Probar teclas", "Key test"),
    ("m.lang", "Idioma / Language", "Idioma / Language"),
    ("m.quit", "Salir", "Quit"),
    # --- idioma
    ("lang.title", "IDIOMA / LANGUAGE", "IDIOMA / LANGUAGE"),
    ("lang.es", "Español", "Español"),
    ("lang.en", "English", "English"),
    # --- alcance
    ("scope.title", "ALCANCE", "SCOPE"),
    ("scope.notin", "%s no está en el alcance autorizado.", "%s is not in the authorized scope."),
    ("scope.ask", "¿Tiene autorización para escanearlo?", "Do you have authorization to scan it?"),
    ("scope.add", "+ Agregar red", "+ Add network"),
    ("scope.clear", "! Vaciar alcance", "! Clear scope"),
    ("scope.newnet", "Nueva red (CIDR):", "New network (CIDR):"),
    ("scope.clearq", "¿Vaciar el alcance autorizado?", "Clear the authorized scope?"),
    ("err.cidr", "CIDR inválido: %s", "Invalid CIDR: %s"),
    ("err.ip", "IP inválida: %s", "Invalid IP: %s"),
    # --- info
    ("info.title", "RED / INFO", "NETWORK / INFO"),
    ("info.net", "RED", "NETWORK"),
    ("info.scope", "ALCANCE AUTORIZADO", "AUTHORIZED SCOPE"),
    # --- descubrir
    ("disc.title", "DESCUBRIR", "DISCOVER"),
    ("disc.prompt", "Red (CIDR):", "Network (CIDR):"),
    ("disc.net", "Red: %s", "Network: %s"),
    ("hosts.title", "HOSTS (%d)", "HOSTS (%d)"),
    # --- escaneos por host
    ("scan.quick", "Rápido (top 100)", "Quick (top 100)"),
    ("scan.services", "Servicios (-sV)", "Services (-sV)"),
    ("scan.audit", "Auditoría", "Audit"),
    ("scan.ports", "Puertos específicos...", "Specific ports..."),
    ("scan.os", "Detectar SO", "Detect OS"),
    ("scan.web", "Web (80/443/8080..)", "Web (80/443/8080..)"),
    ("scan.ssh", "SSH (algoritmos)", "SSH (algorithms)"),
    ("scan.smb", "SMB / Windows", "SMB / Windows"),
    ("scan.all", "Todos los puertos (lento)", "All ports (slow)"),
    ("scan.udp", "UDP comunes (lento)", "Common UDP (slow)"),
    ("scan.vuln", "Vulnerabilidades NSE", "NSE vulnerabilities"),
    ("host.title", "HOST %s", "HOST %s"),
    ("warn.slow.title", "LENTO", "SLOW"),
    ("warn.slow.1", "Este escaneo puede tardar varios minutos en este equipo.",
     "This scan can take several minutes on this device."),
    ("warn.slow.2", "q lo cancela mientras corre.", "q cancels it while running."),
    ("warn.continue", "¿Continuar?", "Continue?"),
    ("warn.vuln.title", "VULNERABILIDADES", "VULNERABILITIES"),
    ("warn.vuln.1", "Corre scripts NSE de categoría vuln. Es lento y más ruidoso.",
     "Runs NSE scripts of the vuln category. Slow and noisier."),
    ("warn.vuln.2", "Use solo en equipos propios o autorizados.",
     "Use only on your own or authorized hosts."),
    ("ports.title", "PUERTOS", "PORTS"),
    ("ports.prompt", "Puertos (ej: 22,80,8000-8100):", "Ports (e.g. 22,80,8000-8100):"),
    ("ports.bad", "Formato inválido: %s", "Invalid format: %s"),
    ("ports.hint", "Use números, comas y rangos.", "Use numbers, commas and ranges."),
    ("run.target", "Objetivo: %s", "Target: %s"),
    ("run.profile", "Perfil: %s", "Profile: %s"),
    # --- selector de host
    ("pick.title", "ELEGIR HOST", "PICK HOST"),
    ("pick.audit", "AUDITAR", "AUDIT"),
    ("pick.write", "Escribir una IP", "Type an IP"),
    ("pick.scannet", "Escanear mi red", "Scan my network"),
    ("pick.known", "Equipos conocidos (%d)", "Known hosts (%d)"),
    ("pick.ip", "IP", "IP"),
    ("pick.ipprompt", "IP del host:", "Host IP:"),
    # --- escaneo de red
    ("net.step1", "RED 1/2 HOSTS", "NET 1/2 HOSTS"),
    ("net.step2", "RED 2/2 PUERTOS", "NET 2/2 PORTS"),
    ("net.looking", "Buscando hosts activos", "Looking for live hosts"),
    ("net.limited", " (limitada a /24)", " (limited to /24)"),
    ("net.nohosts", "No se encontraron otros hosts.", "No other hosts found."),
    ("net.isolation", "¿Hay clientes conectados? Algunas redes aíslan a los clientes.",
     "Are there clients connected? Some networks isolate clients."),
    ("net.cap", "Mostrando solo %d de %d hosts.", "Showing only %d of %d hosts."),
    ("net.ports100", "%d hosts, top 100 puertos", "%d hosts, top 100 ports"),
    ("net.choose", "ELEGIR RED", "PICK NETWORK"),
    ("net.title", "RED %s (%d)", "NET %s (%d)"),
    ("nonet.title", "SIN RED", "NO NETWORK"),
    ("nonet.1", "No hay red conectada.", "No network connected."),
    ("nonet.2", "WiFi: conéctelo desde Ajustes o con nmcli.", "WiFi: connect it from Settings or with nmcli."),
    ("nonet.3", "Cable: ponga el interruptor USB en Host y conecte el cable.",
     "Cable: set the USB switch to Host and plug in the cable."),
    # --- resultados
    ("res.network", "%s: %d hosts, %d con puertos", "%s: %d hosts, %d with ports"),
    ("res.noports", "   (sin puertos abiertos)", "   (no open ports)"),
    ("res.os", "SO: %s", "OS: %s"),
    ("res.findings", "-- HALLAZGOS (%d)", "-- FINDINGS (%d)"),
    ("res.finding", "HALLAZGO", "FINDING"),
    ("res.hostport", "Host: %s  Puerto: %s", "Host: %s  Port: %s"),
    ("res.noresp.title", "SIN RESPUESTA", "NO RESPONSE"),
    ("mac.private", "MAC privada", "Private MAC"),
    ("tag.me", "*yo*", "*me*"),
    ("tag.gw", "gw", "gw"),
    # --- informes
    ("reports.title", "INFORMES (%d)", "REPORTS (%d)"),
    ("reports.one", "INFORME", "REPORT"),
    ("reports.err", "No se pudo abrir el informe.", "Could not open the report."),
    # --- errores de nmap
    ("err.nonmap.1", "No se encontró nmap.", "nmap not found."),
    ("err.nonmap.2", "Instale: apt install nmap", "Install: apt install nmap"),
    ("err.nmapout", "Salida inválida de nmap.", "Invalid nmap output."),
    # --- prueba de teclas
    ("kt.title", "PROBAR TECLAS", "KEY TEST"),
    ("kt.foot", "presione teclas.  qqq = salir", "press keys.  qqq = quit"),
    ("kt.head", "Código | nombre", "Code | name"),
    # --- 1.1: estado, progreso, resultados por host, ajustes, ayuda
    ("m.settings", "Ajustes", "Settings"),
    ("set.title", "AJUSTES", "SETTINGS"),
    ("set.help", "Ayuda", "Help"),
    ("set.about", "Acerca de", "About"),
    ("status.nonet", "STATUS: sin red", "STATUS: no network"),
    ("status.line", "%s %s", "%s %s"),
    ("status.scope.ok", "alcance ok", "scope ok"),
    ("status.scope.no", "alcance sin autorizar", "scope not authorized"),
    ("status.hosts", "%d hosts", "%d hosts"),
    ("prog.hosts", "hosts: %d", "hosts: %d"),
    ("prog.hosts.of", "hosts: %d/%d", "hosts: %d/%d"),
    ("prog.eta", "faltan ~%s", "~%s left"),
    ("prog.working", "trabajando...", "working..."),
    ("hl.title", "RED %s", "NET %s"),
    ("hl.summary", "%s | %d hosts", "%s | %d hosts"),
    ("hl.nofind", "sin hallazgos", "no findings"),
    ("hl.foot", "c ver host  z atrás", "c open host  z back"),
    ("hl.ports", "%dp", "%dp"),
    ("help.title", "AYUDA", "HELP"),
    ("help.1", "// TECLAS", "// KEYS"),
    ("help.2", "f o 4: subir   x o 5: bajar", "f or 4: up   x or 5: down"),
    ("help.3", "Las teclas 4-8 estan bajo la pantalla", "Keys 4-8 sit under the screen"),
    ("help.5", "z, q, 7 o Esc: volver", "z, q, 7 or Esc: back"),
    ("help.6", "Texto: Sym + tecla = punto/símbolos", "Text: Sym + key = dot/symbols"),
    ("help.7", "// USO", "// USAGE"),
    ("help.8", "Escanear mi red: hosts y puertos.", "Scan my network: hosts and ports."),
    ("help.9", "Solo redes propias/autorizadas.", "Only own/authorized networks."),
    ("about.title", "ACERCA DE", "ABOUT"),
    ("about.1", "CyberVaras Recon %s", "CyberVaras Recon %s"),
    ("about.2", "Track Ciberseguridad - CITT DUOC UC", "Cybersecurity Track - CITT DUOC UC"),
    ("about.3", "Licencia MIT - nmap + Python", "MIT license - nmap + Python"),
    ("about.4", "github.com/nicsanchezr/cyberrecon-cardputerzero", "github.com/nicsanchezr/cyberrecon-cardputerzero"),
    ("about.5", "Uso educativo y defensivo.", "Educational and defensive use only."),
    ("slot.up", "SUBIR", "UP"), ("slot.down", "BAJAR", "DOWN"), ("slot.ok", "OK", "OK"),
    ("slot.back", "ATRÁS", "BACK"), ("slot.exit", "SALIR", "EXIT"), ("slot.view", "VER", "VIEW"),
    ("slot.yes", "SI", "YES"), ("slot.no", "NO", "NO"), ("slot.cancel", "PARAR", "STOP"),
    ("info.mode.root", "completo (root)", "full (root)"),
    ("info.mode.caps", "completo (capabilities)", "full (capabilities)"),
    ("info.mode.limited", "LIMITADO (sin raw sockets)", "LIMITED (no raw sockets)"),
    ("status.limited", "AVISO: modo limitado - ver Ajustes", "WARN: limited mode - see Settings"),
    ("set.limited", "Modo limitado", "Limited mode"),
    ("limited.title", "MODO LIMITADO", "LIMITED MODE"),
    ("limited.1", "// QUE PASA", "// WHAT IS GOING ON"),
    # LOCAL PATCH (CardputerZero): limited.2, limited.8 and limited.9 are rewritten
    # for this image; every other string here is upstream verbatim. Upstream blames
    # an app sandbox and says to turn off "Isolation" in a Gh0st OS settings menu
    # that does not exist here. On this image limited mode means nmap's file
    # capabilities are absent - normally because an nmap upgrade replaced the
    # binary and dropped them - and the fix is to re-grant them. See UPSTREAM.
    # Spanish stays ASCII-only, matching the rest of this table.
    ("limited.2", "nmap no tiene capacidades de raw sockets, asi que escanea en modo limitado.",
     "nmap has no raw-socket capabilities, so it scans in limited mode."),
    ("limited.3", "// QUE FUNCIONA", "// WHAT WORKS"),
    ("limited.4", "Descubrir hosts (TCP + tabla ARP), puertos, servicios y scripts.",
     "Host discovery (TCP + ARP table), ports, services and scripts."),
    ("limited.5", "// QUE NO FUNCIONA", "// WHAT DOES NOT WORK"),
    ("limited.6", "Detectar SO y escaneos UDP.", "OS detection and UDP scans."),
    ("limited.7", "// COMO ACTIVAR EL MODO COMPLETO", "// HOW TO GET FULL MODE"),
    ("limited.8", "Concedelas: sudo /usr/sbin/setcap cap_net_raw,cap_net_admin,cap_net_bind_service+eip /usr/bin/nmap",
     "Grant them: sudo /usr/sbin/setcap cap_net_raw,cap_net_admin,cap_net_bind_service+eip /usr/bin/nmap"),
    ("limited.9", "Actualizar nmap quita esas capacidades; repite el comando para volver al modo completo.",
     "Upgrading nmap drops those caps; re-run that command to restore full mode."),
    ("limited.full", "Modo completo: nmap usa raw sockets (SYN, SO, ARP, UDP).",
     "Full mode: nmap uses raw sockets (SYN, OS, ARP, UDP)."),
    ("scan.na.title", "NO DISPONIBLE", "NOT AVAILABLE"),
    ("scan.na.1", "Detectar SO y UDP necesitan raw sockets, que el modo limitado no tiene.",
     "OS detection and UDP need raw sockets, which limited mode does not have."),
    ("scan.na.2", "Mira Ajustes > Modo limitado para activarlos.", "See Settings > Limited mode to enable them."),
    ("help.4", "c, 6 o Enter: aceptar", "c, 6 or Enter: accept"),
    # --- severidades
    ("sev.critica", "CRÍTICA", "CRITICAL"),
    ("sev.alta", "ALTA", "HIGH"),
    ("sev.media", "MEDIA", "MEDIUM"),
    ("sev.baja", "BAJA", "LOW"),
    ("sev.info", "INFO", "INFO"),
    # --- informe markdown
    ("md.title", "Informe de reconocimiento", "Reconnaissance report"),
    ("md.target", "Objetivo", "Target"),
    ("md.type", "Tipo", "Type"),
    ("md.date", "Fecha", "Date"),
    ("md.cmd", "Comando", "Command"),
    ("md.scope", "Alcance autorizado", "Authorized scope"),
    ("md.hosts", "Hosts (%d)", "Hosts (%d)"),
    ("md.os", "SO probable", "Likely OS"),
    ("md.port", "Puerto", "Port"),
    ("md.service", "Servicio", "Service"),
    ("md.version", "Versión", "Version"),
    ("md.findings", "Hallazgos (%d)", "Findings (%d)"),
    ("md.sev", "Sev.", "Sev."),
    ("md.finding", "Hallazgo", "Finding"),
    ("md.detail", "Detalle", "Detail"),
    # --- CLI
    ("cli.net", "RED", "NETWORK"),
    ("cli.scope", "ALCANCE autorizado: %s", "Authorized SCOPE: %s"),
    ("cli.scope.notin", "// ALCANCE  %s no está en el alcance autorizado.",
     "// SCOPE  %s is not in the authorized scope."),
    ("cli.scope.yes", "// --yes: se agrega al alcance bajo su responsabilidad.",
     "// --yes: added to the scope under your responsibility."),
    ("cli.scope.ask", "> ¿Tiene autorización para escanear %s ? [s/N] ",
     "> Do you have authorization to scan %s ? [y/N] "),
    ("cli.abort", "// ABORTADO  objetivo no autorizado.", "// ABORT  target not authorized."),
    ("cli.nonmap", "ERROR: no se encontró '%s'. Instale con: apt install nmap",
     "ERROR: '%s' not found. Install with: apt install nmap"),
    ("cli.nmaperr", "ERROR nmap (rc=%s): %s", "nmap ERROR (rc=%s): %s"),
    ("cli.nonet", "ERROR: sin red. Conecte WiFi/Ethernet.", "ERROR: no network. Connect WiFi/Ethernet."),
    ("cli.live", "STATUS: %d hosts activos", "STATUS: %d live hosts"),
    ("cli.saved", "// guardado: %s", "// saved: %s"),
    ("cli.profile", "// PERFIL: %s", "// PROFILE: %s"),
    ("cli.quicknote", "// NOTA: quick mira 100 puertos y no identifica versiones. Use --profile services o audit.",
     "// NOTE: quick checks 100 ports and does not identify versions. Use --profile services or audit."),
    ("cli.noopen", "STATUS: sin puertos abiertos en este escaneo (o el host no responde)",
     "STATUS: no open ports in this scan (or the host does not respond)"),
    ("cli.nofind", "STATUS: sin hallazgos con las comprobaciones actuales.",
     "STATUS: no findings with the current checks."),
    ("cli.findings", "// HALLAZGOS (%d)", "// FINDINGS (%d)"),
    ("cli.noreports", "No hay resultados guardados.", "No saved results."),
    ("cli.recent", "STATUS: %d hosts recientes", "STATUS: %d recent hosts"),
    ("cli.self", " (este equipo)", " (this device)"),
    ("cli.gwtag", " (gateway)", " (gateway)"),
    ("cli.lang", "Idioma: %s", "Language: %s"),
    ("cli.langbad", "Idioma no válido. Use: es | en", "Invalid language. Use: es | en"),
    ("cli.help.host", "detectar SO (-O, más lento)", "detect OS (-O, slower)"),
    # --- hallazgos
    ("f.risky.title", "%s expuesto (%d/%s)", "%s exposed (%d/%s)"),
    ("r.ftp", "FTP transmite credenciales en claro. Use SFTP/FTPS.",
     "FTP sends credentials in clear text. Use SFTP/FTPS."),
    ("r.telnet", "Telnet sin cifrado. Reemplazar por SSH.", "Unencrypted Telnet. Replace it with SSH."),
    ("r.tftp", "TFTP sin autenticación.", "TFTP has no authentication."),
    ("r.pop3", "POP3 sin cifrado. Use POP3S.", "Unencrypted POP3. Use POP3S."),
    ("r.netbios", "NetBIOS/SMB expuesto.", "NetBIOS/SMB exposed."),
    ("r.imap", "IMAP sin cifrado. Use IMAPS.", "Unencrypted IMAP. Use IMAPS."),
    ("r.smb", "SMB expuesto. Restringir por firewall.", "SMB exposed. Restrict it with a firewall."),
    ("r.rsvc", "Servicio r* heredado.", "Legacy r* service."),
    ("r.db", "Base de datos expuesta en la red.", "Database exposed on the network."),
    ("r.rdp", "RDP expuesto. Exigir NLA/VPN.", "RDP exposed. Require NLA/VPN."),
    ("r.vnc", "VNC suele tener cifrado débil o ninguno.", "VNC usually has weak or no encryption."),
    ("r.redis", "Redis sin autenticación por defecto.", "Redis has no authentication by default."),
    ("r.mongo", "MongoDB expuesto.", "MongoDB exposed."),
    ("r.snmp", "SNMP expuesto: revise las community strings y use SNMPv3.",
     "SNMP exposed: review the community strings and use SNMPv3."),
    ("f.nse.title", "NSE %s: VULNERABLE", "NSE %s: VULNERABLE"),
    ("f.nse.detail", "Revise la salida completa del script en el informe JSON.",
     "Check the full script output in the JSON report."),
    ("f.ftpanon.title", "FTP anónimo permitido", "Anonymous FTP allowed"),
    ("f.ftpanon.detail", "Cualquiera puede listar/leer archivos sin credenciales.",
     "Anyone can list/read files without credentials."),
    ("f.sshweak.title", "Algoritmos SSH débiles", "Weak SSH algorithms"),
    ("f.sshweak.detail", "Soporta: %s", "Supports: %s"),
    ("f.tlsold.title", "Protocolos TLS obsoletos", "Obsolete TLS protocols"),
    ("f.tlsold.detail", "Habilitados: %s", "Enabled: %s"),
    ("f.tlsweak.title", "Cifrados TLS débiles", "Weak TLS ciphers"),
    ("f.tlsweak.detail", "El conjunto de cifrados más débil es de grado D/E/F.",
     "The weakest cipher set is grade D/E/F."),
    ("f.certexp.title", "Certificado TLS vencido", "Expired TLS certificate"),
    ("f.certexp.detail", "Venció el %s (hace %d días).", "Expired on %s (%d days ago)."),
    ("f.certsoon.title", "Certificado TLS por vencer", "TLS certificate expiring soon"),
    ("f.certsoon.detail", "Vence el %s (en %d días).", "Expires on %s (in %d days)."),
    ("f.certself.title", "Certificado autofirmado", "Self-signed certificate"),
    ("f.certself.detail", "No lo respalda una CA de confianza.", "Not backed by a trusted CA."),
    ("f.vncnone.title", "VNC sin autenticación", "VNC without authentication"),
    ("f.vncnone.detail", "Acceso remoto sin contraseña.", "Remote access without a password."),
    ("f.httpm.title", "Métodos HTTP riesgosos", "Risky HTTP methods"),
    ("f.httph.title", "Cabeceras de seguridad HTTP ausentes", "Missing HTTP security headers"),
    ("f.info.title", "Servicio visible: %s", "Visible service: %s"),
    ("f.info.detail", "Abierto en %d/%s. Verifique que sea intencional.",
     "Open on %d/%s. Verify that it is intentional."),
    ("f.surface.title", "Superficie expuesta: %d puertos abiertos", "Exposed surface: %d open ports"),
    ("f.surface1.title", "Superficie expuesta: 1 puerto abierto", "Exposed surface: 1 open port"),
    ("f.smbsign.title", "Firma SMB no obligatoria", "SMB signing not required"),
    ("f.smbsign.detail", "Permite ataques de retransmisión (relay).", "Allows relay attacks."),
    # --- etiquetas de servicios visibles
    ("i.airplay", "AirPlay/AirTunes (receptor de Apple)", "AirPlay/AirTunes (Apple receiver)"),
    ("i.iphone", "iPhone sync (lockdownd)", "iPhone sync (lockdownd)"),
    ("i.upnp", "UPnP/SSDP", "UPnP/SSDP"),
    ("i.mdns", "mDNS/Bonjour", "mDNS/Bonjour"),
    ("i.chromecast", "Chromecast", "Chromecast"),
    ("i.jetdirect", "Impresora (JetDirect)", "Printer (JetDirect)"),
    ("i.ipp", "Impresora (IPP/CUPS)", "Printer (IPP/CUPS)"),
    ("i.ssh", "SSH", "SSH"),
    ("i.http", "HTTP", "HTTP"),
    ("i.https", "HTTPS", "HTTPS"),
]

S = {k: {"es": es, "en": en} for k, es, en in _RAW}
