#!/usr/bin/env python3
"""AFTERLIFE VPN monitor: colorful, read-only terminal views.

Measurements are labeled by their actual provenance. No changes to VPN services,
firewall, authentication, logging, user records or connection limits.
"""
import collections
import datetime as dt
import json
import os
import pwd
import re
import shutil
import subprocess
import sys
from pathlib import Path

try:
    from colorama import Fore, Style, init
    init(autoreset=False)
except ImportError:
    class Fore:
        CYAN = "\033[96m"
        GREEN = "\033[92m"
        YELLOW = "\033[93m"
        RED = "\033[91m"
        MAGENTA = "\033[95m"
        BLUE = "\033[94m"
        WHITE = "\033[97m"
    class Style:
        BRIGHT = "\033[1m"
        RESET_ALL = "\033[0m"

ANSI = re.compile(r"\x1b\[[0-9;]*m")
USE_COLOR = sys.stdout.isatty() and os.environ.get("NO_COLOR") is None
W = min(102, max(38, shutil.get_terminal_size(fallback=(84, 24)).columns - 1))
INNER = W - 4


def color(value, shade):
    return shade + str(value) + Style.RESET_ALL if USE_COLOR else str(value)


def visible(text):
    return ANSI.sub("", str(text))


def truncate(text, limit):
    raw = visible(text)
    if len(raw) <= limit:
        return str(text)
    return raw[:max(0, limit - 1)] + ("…" if limit > 1 else "")


def frame_line(text=""):
    raw = truncate(str(text), INNER)
    pad = max(0, INNER - len(visible(raw)))
    return color("║", Fore.CYAN) + " " + raw + " " * pad + " " + color("║", Fore.CYAN)


def box(title, rows, tint=Fore.CYAN):
    # A single consistent terminal-width frame, including narrow mobile terminals.
    print(color("╔" + "═" * (W - 2) + "╗", tint))
    print(frame_line(color(title[:INNER], tint + Style.BRIGHT)))
    print(color("╟" + "─" * (W - 2) + "╢", tint))
    for line in rows:
        print(frame_line(line))
    print(color("╚" + "═" * (W - 2) + "╝", tint))
    print()


def table(headers, rows, widths=None):
    """Fixed-width columns; mobile terminals get fewer columns instead of overflow."""
    count = len(headers)
    spaces = (count - 1) * 2
    if widths is None:
        widths = [max(4, (INNER - spaces) // count)] * count
    widths = list(widths)
    while sum(widths) + spaces > INNER and max(widths) > 4:
        index = max(range(count), key=lambda i: widths[i])
        widths[index] -= 1
    if sum(widths) + spaces > INNER:
        # This occurs only on exceptionally narrow terminals.
        widths = [max(1, (INNER - spaces) // count)] * count

    def fmt(items):
        return "  ".join(truncate(x, n).ljust(n) for x, n in zip(items, widths))
    output = [color(fmt(headers), Fore.WHITE + Style.BRIGHT),
              color("─" * min(INNER, sum(widths) + spaces), Fore.BLUE)]
    if not rows:
        output.append(color("No records available.", Fore.YELLOW))
    else:
        for row in rows:
            output.append(fmt([str(v) for v in row]))
    return output


def run(*args, timeout=5):
    try:
        return subprocess.run(args, check=False, capture_output=True,
                              text=True, timeout=timeout).stdout
    except (OSError, subprocess.TimeoutExpired):
        return ""


def service(name):
    return "ACTIVE" if run("systemctl", "is-active", name).strip() == "active" else "OFFLINE"


def human(number):
    if number is None:
        return "N/A"
    value = float(number)
    for unit in ("B", "KiB", "MiB", "GiB", "TiB"):
        if abs(value) < 1024 or unit == "TiB":
            return f"{value:.1f}{unit}" if unit != "B" else f"{int(value)}B"
        value /= 1024
    return "N/A"


def elapsed(seconds):
    if seconds is None or seconds < 0:
        return "N/A"
    seconds = int(seconds)
    if seconds >= 86400:
        return f"{seconds // 86400}d{seconds % 86400 // 3600}h"
    if seconds >= 3600:
        return f"{seconds // 3600}h{seconds % 3600 // 60}m"
    return f"{seconds // 60}m{seconds % 60}s"


def process_age(pid):
    if not pid:
        return None
    # Approximate socket session duration using owning process lifetime.
    ps = run("ps", "-o", "etimes=", "-p", str(pid)).strip()
    try:
        return int(ps)
    except ValueError:
        return None


def parse_address(endpoint):
    # Covers IPv4, bracketed IPv6, and IPv4-mapped IPv6.
    if ":" not in endpoint:
        return endpoint, ""
    address, port = endpoint.rsplit(":", 1)
    return address.strip("[]"), port


def ssh_sockets():
    # ss -i exports current TCP per-socket counters only on supported kernels.
    # They reset at connection close and must never be called lifetime usage.
    output = run("ss", "-Htinp", "state", "established", timeout=7)
    sockets = []
    current = None
    for line in output.splitlines():
        if not line.strip():
            continue
        stripped = line.strip()
        # ss prints one unindented socket row followed by indented TCP metrics.
        if line[0] not in " \t":
            current = None
            parts = stripped.split()
            if len(parts) < 4:
                continue
            local_ip, port = parse_address(parts[2])
            remote_ip, _ = parse_address(parts[3])
            if port in ("22", "109") and remote_ip:
                pid_match = re.search(r"pid=(\d+)", stripped)
                current = {
                    "type": "SSH" if port == "22" else "Dropbear",
                    "ip": remote_ip,
                    "pid": pid_match.group(1) if pid_match else None,
                    "rx": None, "tx": None,
                }
                sockets.append(current)
            continue
        if current is not None:
            rx = re.search(r"\bbytes_received:(\d+)", stripped)
            tx = re.search(r"\bbytes_acked:(\d+)", stripped)
            if rx:
                current["rx"] = int(rx.group(1))
            if tx:
                current["tx"] = int(tx.group(1))
    return sockets


def socket_user(pid, ip, who_map):
    """Best-effort account name for one established SSH/Dropbear socket."""
    if pid:
        try:
            cmdline = Path(f"/proc/{pid}/cmdline").read_bytes().replace(b"\0", b" ").decode("utf-8", "ignore")
            match = re.search(r"sshd:\s*([A-Za-z0-9._-]+)[@\s\[]", cmdline)
            if match and match.group(1) not in ("root", "sshd"):
                return match.group(1)
        except OSError:
            pass
        try:
            for line in Path(f"/proc/{pid}/status").read_text().splitlines():
                if line.startswith("Uid:"):
                    uid = int(line.split()[1])
                    if uid >= 1000:
                        return pwd.getpwuid(uid).pw_name
                    break
        except (OSError, ValueError, KeyError):
            pass
    return who_map.get(ip, "\u2014")


def ssh_rows():
    who_map = {}
    for line in run("who").splitlines():
        match = re.search(r"^(\S+)\s+\S+.*\(([\d.]+)\)\s*$", line.strip())
        if match:
            who_map[match.group(2)] = match.group(1)
    groups = {}
    for socket in ssh_sockets():
        user = socket_user(socket["pid"], socket["ip"], who_map)
        key = (user, socket["type"], socket["ip"])
        group = groups.setdefault(key, {"age": None, "rx": 0, "tx": 0,
                                        "rx_all": True, "tx_all": True, "count": 0})
        group["count"] += 1
        age = process_age(socket["pid"])
        if age is not None:
            group["age"] = max(group["age"] or 0, age)
        for field in ("rx", "tx"):
            if socket[field] is None:
                group[field + "_all"] = False
            else:
                group[field] += socket[field]
    records = []
    for (user, kind, ip), values in sorted(groups.items()):
        rx = values["rx"] if values["rx_all"] else None
        tx = values["tx"] if values["tx_all"] else None
        total = rx + tx if rx is not None and tx is not None else None
        records.append({"user": user, "type": kind, "ip": ip, "age": elapsed(values["age"]),
                        "rx": human(rx), "tx": human(tx),
                        "total": human(total), "count": values["count"]})
    return records


def xray_rows():
    path = Path("/var/log/xray/access.log")
    if not path.is_file() or not os.access(path, os.R_OK):
        return [], False
    # Bound CPU and memory: inspect last 4,000 lines only.
    lines = run("tail", "-n", "4000", str(path), timeout=6)
    now = dt.datetime.now()
    users = {}
    for line in lines.splitlines():
        if "accepted" not in line.lower():
            continue
        user = re.search(r"\bemail:\s*(\S+)", line)
        origin = re.search(r"\bfrom\s+(\[[\da-fA-F:]+\]|[\d.]+):\d+", line)
        stamp = re.search(r"\b(\d{4})[-/](\d\d)[-/](\d\d)[ T](\d\d):(\d\d)", line)
        if user and origin:
            key = (user.group(1), origin.group(1).strip("[]"))
            entry = users.setdefault(key, {"last": "N/A", "hits": 0, "when": None})
            entry["hits"] += 1
            if stamp:
                when = dt.datetime(int(stamp.group(1)), int(stamp.group(2)),
                                   int(stamp.group(3)), int(stamp.group(4)),
                                   int(stamp.group(5)))
                if entry["when"] is None or when > entry["when"]:
                    entry["when"] = when
                    entry["last"] = when.strftime("%H:%M")
    out = []
    for (u, ip), data in users.items():
        online = data["when"] is not None and (now - data["when"]) <= dt.timedelta(minutes=5)
        out.append({"user": u, "ip": ip, "last": data["last"],
                    "hits": data["hits"], "online": online})
    return out, True


def count_users(path):
    try:
        return sum(1 for row in Path(path).open(encoding="utf-8", errors="replace") if row.strip())
    except OSError:
        return 0


def server_traffic():
    iface = None
    route = run("ip", "-4", "route", "show", "default")
    match = re.search(r"\bdev\s+(\S+)", route)
    if match:
        iface = match.group(1)
    if not iface or not re.fullmatch(r"[\w.:-]+", iface):
        return None
    root = Path("/sys/class/net") / iface / "statistics"
    try:
        rx = int((root / "rx_bytes").read_text().strip())
        tx = int((root / "tx_bytes").read_text().strip())
    except (OSError, ValueError):
        return None
    return iface, rx, tx


def screen():
    if sys.stdout.isatty():
        sys.stdout.write("\033[2J\033[H")
        sys.stdout.flush()


def header(label):
    screen()
    print(color("  AFTERLIFE VPN SCRIPT  /  USER MONITOR", Fore.CYAN + Style.BRIGHT))
    print(color("  " + label.upper(), Fore.WHITE + Style.BRIGHT))
    print(color("  Monitor-only  |  No blocking  |  No config changes", Fore.GREEN))
    print()


def view_ssh():
    entries = ssh_rows()
    info = [
        f"OpenSSH: {service('ssh')}    Dropbear: {service('dropbear')}",
        f"People online now: {len(entries)}",
    ]
    if INNER >= 76:
        cols = ["USERNAME", "SERVICE", "REMOTE IP", "AGE~", "RX~", "TX~", "TOTAL~"]
        widths = [15, 10, 20, 8, 9, 9, 10]
        rows = [[e["user"], e["type"], e["ip"], e["age"], e["rx"], e["tx"], e["total"]] for e in entries]
    else:
        cols = ["USER / IP", "AGE~", "TOTAL~"]
        widths = [max(20, INNER - 24), 8, 12]
        rows = [[f"{e['user']}  {e['ip']}", e["age"], e["total"]] for e in entries]
    box("SSH / DROPBEAR \u00b7 CURRENT SOCKETS",
        info + [""] + table(cols, rows, widths)
        + ["", "USERNAME = the account logged in on that connection.",
           "AGE~ = owning process age (estimate).",
           "RX~/TX~ = socket TCP counters, if available.",
           "TOTAL~ = current TCP connections only; NOT account quota.",
           "WS-proxied peers may appear as localhost."], Fore.GREEN)


def view_xray():
    entries, available = xray_rows()
    entries = sorted(entries, key=lambda e: (not e["online"], e["user"], e["ip"]))
    online_users = {e["user"] for e in entries if e["online"]}
    info = [f"Xray: {service('xray')}    Log: {'readable' if available else 'not available'}",
            f"Online now (active in last 5 min): {len(online_users)} user(s)",
            f"Historical account/IP pairs in sampled logs: {len(entries)}"]
    if INNER >= 76:
        cols, widths = ["ACCOUNT", "IP", "STATUS", "LAST LOG"], [21, 22, 11, 12]
        rows = [[e["user"], e["ip"], "\u25cf ONLINE" if e["online"] else "history", e["last"]] for e in entries]
    else:
        cols, widths = ["ACCOUNT", "IP", "STATUS"], [max(11, INNER // 3), max(12, INNER // 2), 11]
        rows = [[e["user"], e["ip"], "\u25cf ONLINE" if e["online"] else "history"] for e in entries]
    box("XRAY \u00b7 VMESS / VLESS / TROJAN",
        info + [""] + table(cols, rows, widths)
        + ["", "\u25cf ONLINE = this account connected within the last 5 minutes.",
           "Rows marked 'history' are past connections, not current ones.",
           "Session uptime and per-IP bytes: N/A until instrumented."], Fore.MAGENTA)


HY_STATS_SECRET = Path("/usr/local/afterlifevpn/hysteria-stats.secret")
HY_STATS_URL = "http://127.0.0.1:9999"


def hy_stats(endpoint):
    try:
        secret = HY_STATS_SECRET.read_text().strip()
    except OSError:
        return None
    if not secret:
        return None
    out = run("curl", "-fsS", "-m", "2", "-H", f"Authorization: {secret}",
              HY_STATS_URL + endpoint, timeout=4)
    if not out:
        return None
    try:
        data = json.loads(out)
    except ValueError:
        return None
    return data if isinstance(data, dict) else None


def hy_name(raw):
    # Stats keys are account names; never display anything after a ':'
    # (defensive: an auth string must never leak into the monitor).
    return str(raw).split(":", 1)[0] or "\u2014"


def view_hysteria():
    count = count_users("/usr/local/afterlifevpn/users/hysteria_users.txt")
    info = [
        f"Hysteria service:  {service('hysteria-server')}",
        f"SlowDNS service:   {service('dnstt')}",
        f"Registered HY2 accounts: {count}",
    ]
    online = hy_stats("/online")
    if online is None:
        box("HYSTERIA 2 / SLOWDNS", info + [
            "",
            "Online users: the Hysteria stats API is not enabled on this",
            "server yet, so live names are unavailable in this view.",
            "To switch it on: Hysteria 2 menu -> Reinstall Hysteria",
            "(or a fresh install). This monitor changed nothing.",
        ], Fore.YELLOW)
        return
    traffic = hy_stats("/traffic") or {}
    tmap = {}
    for raw, values in traffic.items():
        if isinstance(values, dict):
            tmap[hy_name(raw)] = values
    devices = {}
    for raw, conns in online.items():
        name = hy_name(raw)
        devices[name] = devices.get(name, 0) + (conns if isinstance(conns, int) else 0)
    rows = []
    for name in sorted(devices):
        t = tmap.get(name, {})
        rows.append([name, str(devices[name]), human(t.get("tx")), human(t.get("rx"))])
    info.append(f"Online now: {len(rows)} user(s), {sum(devices.values())} device(s)")
    box("HYSTERIA 2 / SLOWDNS \u00b7 ONLINE NOW",
        info + [""] + table(["USERNAME", "DEVICES", "UP (TX)", "DOWN (RX)"],
                            rows, [24, 9, 12, 12])
        + ["", "Live from the Hysteria traffic-stats API (localhost only).",
           "UP/DOWN = traffic since the Hysteria service last started.",
           "SlowDNS/dnstt does not report per-user sessions."], Fore.YELLOW)


def view_wireguard():
    out = run("wg", "show", "wg0", "dump", timeout=4)
    lines = [line for line in out.splitlines() if line.strip()]
    now = dt.datetime.now().timestamp()
    rows = []
    online = 0
    for line in lines[1:]:
        parts = line.split("\t")
        if len(parts) < 7:
            continue
        pubkey, endpoint, handshake = parts[0], parts[2], parts[4]
        try:
            hs = int(handshake)
        except ValueError:
            hs = 0
        age = (now - hs) if hs else None
        is_online = age is not None and age <= 180
        if is_online:
            online += 1
        ip = "\u2014"
        if endpoint and endpoint != "(none)":
            ip = endpoint.rsplit(":", 1)[0].strip("[]")
        try:
            total = human(int(parts[5]) + int(parts[6]))
        except ValueError:
            total = "N/A"
        rows.append([pubkey[:12] + "\u2026", ip, elapsed(age),
                     "\u25cf ONLINE" if is_online else "offline", total])
    if lines:
        info = [f"Peers configured: {len(rows)}    Online now (handshake < 3 min): {online}"]
    else:
        info = ["WireGuard interface wg0 not found, or no peers configured yet."]
    box("WIREGUARD \u00b7 PEERS",
        info + [""] + table(["PEER KEY", "ENDPOINT IP", "LAST SEEN", "STATUS", "TOTAL"],
                            rows, [15, 20, 11, 10, 10])
        + ["", "WireGuard peers have no account names in this script yet,",
           "so peers are shown by public key and endpoint IP."], Fore.CYAN)


def view_server():
    traffic = server_traffic()
    if traffic:
        iface, rx, tx = traffic
        values = [[iface, human(rx), human(tx), human(rx + tx)]]
        uptime = None
        try:
            uptime = float(Path("/proc/uptime").read_text().split()[0])
        except (OSError, ValueError):
            pass
        info = [f"Server uptime: {elapsed(uptime)}",
                "Network counters since interface initialization.",
                "Includes all traffic, not just VPN subscribers."]
    else:
        values = []
        info = ["Network interface/counters unavailable."]
    box("SERVER-WIDE BANDWIDTH", info + [""] +
        table(["INTERFACE", "RECEIVED", "SENT", "TOTAL"], values,
              [max(10, INNER // 4), max(10, INNER // 4), max(10, INNER // 4), max(10, INNER // 4)]) +
        ["", "Interface RX/TX are host-wide, not per-user traffic."], Fore.CYAN)


def pause():
    try:
        input(color("  Press ENTER to return to the previous menu...", Fore.GREEN))
    except (EOFError, KeyboardInterrupt):
        pass


VIEWS = {
    "1": ("SSH / DROPBEAR", (view_ssh,)),
    "2": ("XRAY", (view_xray,)),
    "3": ("HYSTERIA / SLOWDNS", (view_hysteria,)),
    "4": ("SERVER TRAFFIC", (view_server,)),
    "5": ("WIREGUARD", (view_wireguard,)),
    "6": ("ALL PROTOCOLS", (view_ssh, view_xray, view_hysteria, view_wireguard, view_server)),
}


def main():
    while True:
        header("DASHBOARD")
        box("LIVE STATUS", [
            "SSH: {}   Dropbear: {}".format(service("ssh"), service("dropbear")),
            "Xray: {}   Hysteria: {}".format(service("xray"), service("hysteria-server")),
            "SlowDNS: {}".format(service("dnstt")),
        ])
        box("SELECT MONITORING PAGE", [
            "1)  SSH / Dropbear          Who is online: names + IPs",
            "2)  Xray (V2Ray)           Accounts, IPs + online now",
            "3)  Hysteria + SlowDNS     Online users (live) + accounts",
            "4)  Server-wide Traffic   Upload / download / totals",
            "5)  WireGuard              Peers + last handshake",
            "6)  View All               Separate boxed tables",
            "0)  Return to AfterlifeVPN",
        ])
        try:
            answer = input(color("  Select [0-6]: ", Fore.YELLOW)).strip()
        except (EOFError, KeyboardInterrupt):
            return
        if answer == "0":
            return
        if answer in VIEWS:
            label, pages = VIEWS[answer]
            header(label)
            for page in pages:
                try:
                    page()
                except Exception as error:
                    # Monitoring must not crash the VPN menu or interfere with services.
                    box("MONITORING VIEW UNAVAILABLE",
                        [f"Unable to read monitoring data: {type(error).__name__}"],
                        Fore.RED)
            pause()


if __name__ == "__main__":
    main()
