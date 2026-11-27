# AFTERLIFE VPN

**Multi-protocol VPN server installer and management dashboard**

**Ubuntu** 20.04 / 22.04 / 24.04 LTS and **Debian** 12 / 13 (Ubuntu 24.04 recommended) · Hysteria2 · SlowDNS (dnstt) · Xray (VMess · VLESS · Trojan · Reality · Shadowsocks 2022) · SSH · WireGuard · Port 53 multiplexer

> **Use a fresh VPS.** Installation changes packages, services, nginx and firewall rules. Back up an existing machine before proceeding.

---

## ✅ Supported operating systems

| Operating system | Versions | Notes |
| --- | --- | --- |
| **Ubuntu** | 24.04 LTS | ⭐ Recommended |
| **Ubuntu** | 22.04 LTS, 20.04 LTS | Fully supported |
| **Debian** | 13 (Trixie) | Fully supported |
| **Debian** | 12 (Bookworm) | Fully supported |

Both **x86_64 (AMD64)** and **ARM64** servers work. The installer checks your system at the start and stops with a clear message on anything else — no half-finished installs.

## 🚀 Install in 3 easy steps

### Step 1 — Point your domain to the server (Cloudflare)

In your Cloudflare DNS, add one record:

```
Type: A      Name: vpn (or your subdomain)      IPv4: <your server's public IP>      Proxy: DNS only (grey cloud)
```

So your domain — for example `vpn.example.com` — points to your server.
Keep it **DNS only (grey cloud)** while installing: the free SSL certificate cannot be issued through the orange-cloud proxy.

*Optional, for SlowDNS:* if you also want a SlowDNS nameserver (for example `ns.vpn.example.com`), delegate it as an NS record to the same domain. You can skip this completely and set SlowDNS up later from the dashboard.

### Step 2 — Connect to your server in Termius

Create a new host in the **Termius** app:

- **Address:** your server's public IP
- **Port:** 22
- **Username / password or key:** the login your VPS provider gave you

Connect, and accept the host key prompt.

### Step 3 — Paste this one command

```bash
wget -qO- https://raw.githubusercontent.com/Avatar-tf/afterlifevpn/main/install.sh | sudo bash
```

That's it. The installer will ask you **only two questions**:

1. **Your domain** — the one from Step 1 (e.g. `vpn.example.com`)
2. **SlowDNS nameserver** — optional. Press **Enter** to skip.

Then it installs everything by itself: updates, SSL certificate, Xray, Hysteria2, WireGuard, proxies and the management dashboard. It also checks your domain really points at the server before starting, and warns you if it doesn't.

When it finishes, open the dashboard with:

```bash
menu
```

*(or `afterlife` — both work)*

---

## What you need

- A VPS with a **public IPv4**, root/sudo access, and one of the supported systems above (Ubuntu 20.04/22.04/24.04 LTS or Debian 12/13)
- A **domain** pointed at the server (Step 1)
- Your cloud firewall / security group allowing the ports in the table below (on Oracle Cloud, AWS, etc.). If everything is open already, you're fine.

## What gets installed

- **Hysteria2** on UDP **4430**, with a user manager in the dashboard
- **Xray**: VMess, VLESS and Trojan over WebSocket (via nginx on 443), VLESS **Reality** on 8443, **Shadowsocks 2022** on 10010
- **SSH** (OpenSSH) + **Dropbear** on port **109**, SSH-over-WebSocket
- **SlowDNS (dnstt)** — installed automatically if you gave a nameserver, or later via the dashboard
- **WireGuard** on UDP **2048**
- **Squid** and **Dante (SOCKS)** proxies, **BadVPN UDP gateway** on 7300 (local)
- A **dashboard** (`menu`) to create users, manage protocols and set up Port 53 modes

## After installing

1. Type `menu` to open the dashboard.
2. Create your users there — Hysteria, Xray and SSH users are all managed from the menus. Use the connection links the dashboard generates.
3. Want SlowDNS sharing on port 53? Open **Option 11** in the dashboard (see "Port 53 modes" below).

## Ports your cloud firewall must allow

| Traffic | Purpose |
| --- | --- |
| TCP 22 | SSH administration |
| TCP 80 | SSL certificate issue/renewal (Let's Encrypt) |
| TCP 443 | Nginx TLS / WebSocket services |
| TCP 109 | Dropbear (SlowDNS SSH target) |
| UDP 53 | Port 53 modes / Hysteria direct mode |
| UDP 4430 | Hysteria2 |
| UDP 2048 | WireGuard |
| UDP 20000–40000 | Optional Hysteria port hopping (only if you enable it) |

> **Do not open UDP 5300 or UDP 7300 to the public.** They are local backends (SlowDNS and BadVPN). Opening a port in your cloud panel does not change Linux iptables — the installer and dashboard manage the host side.

## Update an existing server

Type `menu`, then choose **U — Update AFTERLIFE**. It downloads the latest dashboard scripts only — it does **not** rerun the full installer or rewrite your certificates or Hysteria config. Back up `/etc/hysteria` and `/usr/local/afterlifevpn` first if the server is in production.

## Troubleshooting

**SSL certificate failed during install**
Your domain must resolve to this server and TCP 80 must be reachable. Check: the Cloudflare A record points to the server IP and is **DNS only (grey cloud)**, your cloud firewall allows TCP 80, and no other web server is using port 80. Fix it, then run the install command again.

**Check the services**

```bash
systemctl is-active nginx xray dropbear
systemctl is-active hysteria-server || systemctl is-active hysteria
```

**Useful logs**

```bash
journalctl -u hysteria-server -n 50 --no-pager
journalctl -u dnstt -n 40 --no-pager
```

---

## Reference (advanced)

### Port 53 modes — dashboard Option 11

| Mode | What happens |
| --- | --- |
| 1. SlowDNS only | UDP/53 → dnstt :5300 |
| 2. Hysteria only | Hysteria binds UDP/53 directly |
| 3. Shared HY | Short packets → dnstt :5300; rest → Hysteria :4430 |
| 4. Shared UDP | Short packets → dnstt :5300; rest → UDP Custom :7300 |
| **5. Shared ALL** | 0–300 bytes → :5300; 301–1199 → :7300; remaining → :4430 |
| 6. Reset | Remove the managed routing and restore the default |
| 7. Counters | Inspect the routing counters |
| 8. SlowDNS repair | Install or repair dnstt |

Suggested Shared ALL setup: finish installing → confirm Hysteria runs on 4430 → install SlowDNS via **Option 11 → 8** if needed → open **Option 11 → 5**, review the warning and confirm → check **Option 11 → 7** counters → test each protocol with a real client.

> **Shared ALL is experimental.** Splitting is by packet size, not true protocol detection: some real Hysteria packets can land in the 301–1199 range and be sent to UDP Custom, and DNS packets over 300 bytes can be misrouted. Shared ALL also turns **off** Hysteria Salamander obfuscation, so client settings must match. If a connection fails, check the counters and packet arrival (`tcpdump -ni any 'udp dst port 53'`) before changing firewall rules.

### Key paths

```
/usr/local/afterlifevpn/config.conf        Main config (domain)
/usr/local/afterlifevpn/nameserver.conf    SlowDNS nameserver
/usr/local/afterlifevpn/menu/menu.sh       Dashboard
/usr/local/afterlifevpn/setup/             Setup & user scripts
/usr/local/afterlifevpn/users/hysteria_users.txt
/etc/hysteria/config.yaml                  Hysteria2 config
/etc/afterlifevpn/cert/                    SSL certificate & key
```

## Support

Repository: https://github.com/Avatar-tf/afterlifevpn

For legitimate, authorized privacy and server administration. Operators are responsible for their own deployment, cloud costs, and applicable laws.
