#!/bin/bash
# ==========================================================
# AFTERLIFE VPN SCRIPT - ULTIMATE MASTER INSTALLATION SCRIPT
# ==========================================================
# Interactive installer. You only need two things ready:
#   1) A domain pointed to this server (for example on Cloudflare)
#   2) (Optional) A SlowDNS nameserver, if you delegated one
# Everything else is automatic. Prompts read from /dev/tty, so the
# one-line "wget | bash" install stays interactive in Termius.
# Supported systems: Ubuntu 20.04 / 22.04 / 24.04 LTS and
# Debian 12 (Bookworm) / 13 (Trixie), x86_64 or ARM64.

# --- Must run as root -------------------------------------------
if [[ $EUID -ne 0 ]]; then
   if [[ -f "$0" ]] && command -v sudo >/dev/null 2>&1; then
       echo "AFTERLIFE VPN SCRIPT needs root. Re-running with sudo..."
       exec sudo bash "$0" "$@"
   fi
   echo -e "\033[0;31mError: This script must be run as root.\033[0m"
   echo "Run it with:"
   echo "  wget -qO- https://raw.githubusercontent.com/Avatar-tf/afterlifevpn/main/install.sh | sudo bash"
   exit 1
fi

# --- Detect the operating system --------------------------------
# Supported: Ubuntu 20.04 / 22.04 / 24.04 LTS, Debian 12 / 13.
SUPPORTED_SYSTEMS="Ubuntu 20.04, 22.04 or 24.04 LTS, or Debian 12 (Bookworm) or 13 (Trixie)"
OS_ID="unknown"; OS_VERSION="unknown"; OS_NAME="Unknown Linux"
if [[ -r /etc/os-release ]]; then
    . /etc/os-release
    OS_ID="${ID:-unknown}"
    OS_VERSION="${VERSION_ID:-unknown}"
    OS_NAME="${PRETTY_NAME:-$OS_ID $OS_VERSION}"
fi
case "$OS_ID:$OS_VERSION" in
    ubuntu:20.04|ubuntu:22.04|ubuntu:24.04|debian:12|debian:13) ;;
    *)
        echo -e "\033[0;31mError: Unsupported operating system: $OS_NAME\033[0m"
        echo "AFTERLIFE VPN SCRIPT runs on: $SUPPORTED_SYSTEMS."
        exit 1
        ;;
esac
export AFTERLIFE_OS_ID="$OS_ID" AFTERLIFE_OS_VERSION="$OS_VERSION"

# --- Prompt helper (works even when the script is piped) --------
ask() {
    local _prompt="$1" _var="$2" _answer=""
    if [[ -r /dev/tty ]]; then
        read -r -p "$_prompt" _answer < /dev/tty || true
    else
        read -r -p "$_prompt" _answer || true
    fi
    printf -v "$_var" '%s' "$_answer"
}

# --- Typewriter effect for the welcome screen ---------------------
# Prints its stdin one character at a time (ANSI colour codes pass
# through instantly). Pressing any key skips to the full text. With
# no terminal available it degrades to a normal instant print.
type_block() {
    local _line _char _i _esc _skip=0 _type_key _tty=0
    # Open the terminal once, only for pacing/skip keys. If it cannot be
    # opened (no controlling terminal), print instantly with no errors.
    if { exec 9</dev/tty; } 2>/dev/null; then _tty=1; fi
    while IFS= read -r _line; do
        if [[ $_skip -eq 1 ]]; then
            printf '%s\n' "$_line"
            continue
        fi
        _i=0
        while [[ $_i -lt ${#_line} ]]; do
            _char="${_line:_i:1}"
            if [[ $_char == $'\033' ]]; then
                _esc="$_char"
                ((_i++))
                while [[ $_i -lt ${#_line} ]]; do
                    _esc+="${_line:_i:1}"
                    ((_i++))
                    [[ $_esc == *m ]] && break
                done
                printf '%s' "$_esc"
                continue
            fi
            printf '%s' "$_char"
            ((_i++))
            if [[ $_tty -eq 1 ]] && read -s -n 1 -t 0.004 _type_key <&9 2>/dev/null; then
                _skip=1
                printf '%s' "${_line:_i}"
                break
            fi
        done
        printf '\n'
    done
    [[ $_tty -eq 1 ]] && exec 9<&-
    return 0
}

# --- Colours for the installer screens ---------------------------
CYAN='\033[0;36m'; PURPLE='\033[0;35m'; GREEN='\033[0;32m'
YELLOW='\033[1;33m'; WHITE='\033[1;37m'; DIM='\033[2m'; NC='\033[0m'

clear 2>/dev/null || true
{
echo
echo -e "${CYAN}╔════════════════════════════════════════════════════════╗${NC}"
echo -e "${CYAN}║${NC} ${PURPLE}🛡️ AFTERLIFE VPN SCRIPT${NC}                      ${YELLOW}INSTALLER${NC} ${CYAN}║${NC}"
echo -e "${CYAN}╠────────────────────────────────────────────────────────╣${NC}"
echo -e "${CYAN}║${NC} ${WHITE}Welcome — your VPN server, installed automatically${NC}     ${CYAN}║${NC}"
echo -e "${CYAN}╚════════════════════════════════════════════════════════╝${NC}"
echo -e "  This installer sets up your VPN server automatically."
echo -e "  You will only be asked ${WHITE}TWO${NC} things:"
echo
echo -e "  ${GREEN}1)${NC} ${WHITE}Your domain${NC} - the address you pointed to THIS server"
echo -e "     ${DIM}(for example, on Cloudflare: an A record to this server's"
echo -e "     IP. Keep it \"DNS only\" / grey cloud while installing, so"
echo -e "     the free SSL certificate can be issued.)${NC}"
echo -e "  ${GREEN}2)${NC} ${WHITE}Your SlowDNS nameserver${NC} - OPTIONAL. Press Enter to skip"
echo -e "     ${DIM}and set it up later from the dashboard.${NC}"
echo
echo -e "  ${DIM}Everything else (packages, SSL, Xray, Hysteria2, WireGuard and"
echo -e "  the dashboard) is installed for you. Answer the two questions,"
echo -e "  then sit back.${NC}"
echo
echo -e "  ${CYAN}Detected system:${NC} $OS_NAME ${GREEN}✓${NC}"
echo -e "  ${DIM}Supported systems: $SUPPORTED_SYSTEMS.${NC}"
echo
} | type_block

DOMAIN=${1:-}
if [[ -z "$DOMAIN" ]]; then
    while true; do
        ask "Enter your domain (e.g., vpn.example.com): " DOMAIN
        [[ -n "$DOMAIN" ]] && break
        echo "A domain is required for SSL generation. Type it, or press Ctrl+C to quit."
    done
fi
if [[ ! "$DOMAIN" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]]; then
    echo "That does not look like a valid domain. Exiting."
    exit 1
fi

while true; do
    ask "SlowDNS nameserver (optional; press Enter to skip): " NS_HOST
    [[ -z "$NS_HOST" ]] && break
    [[ "$NS_HOST" =~ ^[A-Za-z0-9.-]+$ ]] && break
    echo "Invalid nameserver hostname - letters, numbers, dots and dashes only. Try again, or press Enter to skip."
done

# --- Pre-flight: does the domain point at this server? ----------
PUBLIC_IP=""
if command -v curl >/dev/null 2>&1; then
    PUBLIC_IP=$(curl -4fsS --max-time 8 https://api.ipify.org || true)
elif command -v wget >/dev/null 2>&1; then
    PUBLIC_IP=$(wget -qO- --timeout=8 https://api.ipify.org || true)
fi
if [[ -n "$PUBLIC_IP" ]]; then
    DOMAIN_IP=$(getent ahostsv4 "$DOMAIN" 2>/dev/null | awk 'NR==1{print $1}')
    if [[ -n "$DOMAIN_IP" && "$DOMAIN_IP" != "$PUBLIC_IP" ]]; then
        echo -e "\e[1;33mWarning:\e[0m $DOMAIN currently resolves to $DOMAIN_IP,"
        echo "but this server's public IP is $PUBLIC_IP."
        echo "The SSL certificate step will fail unless the domain points here."
        echo "On Cloudflare: set the A record to $PUBLIC_IP and keep it DNS only (grey cloud)."
        ask "Continue anyway? (y/N): " CONTINUE_INSTALL
        if [[ ! "$CONTINUE_INSTALL" =~ ^[Yy]$ ]]; then
            echo "Stopped. Fix the DNS record, give it a minute to update, then run the installer again."
            exit 1
        fi
    fi
fi

echo
echo -e "${CYAN}╭────────────────────────────────────────────────────────╮${NC}"
echo -e "${CYAN}│${NC} ${WHITE}📋 Installation Summary${NC}                                ${CYAN}│${NC}"
echo -e "${CYAN}╰────────────────────────────────────────────────────────╯${NC}"
echo -e "  ${WHITE}Domain:${NC}             ${GREEN}$DOMAIN${NC}"
echo -e "  ${WHITE}SlowDNS nameserver:${NC} ${NS_HOST:-<skipped - can be set later in the dashboard>}"
echo -e "  ${WHITE}System:${NC}             $OS_NAME"
echo -e "  ${WHITE}Server public IP:${NC}   ${PUBLIC_IP:-<unknown>}"
echo
ask "Press Enter to start, or Ctrl+C to cancel: " _START

echo -e "\n${PURPLE}▶ [1/8]${NC} ${WHITE}Updating System & Installing Dependencies...${NC}"
apt-get update -y || exit 1
apt-get install -y curl wget jq uuid-runtime qrencode apache2-utils dropbear squid dante-server python3 nginx socat cron wireguard iptables-persistent net-tools git golang-go || exit 1
# Optional Colorama package. The monitor falls back to ANSI colors if unavailable.
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq python3-colorama >/dev/null 2>&1 || true

mkdir -p /usr/local/afterlifevpn/{menu,setup,users,data}
mkdir -p /etc/afterlifevpn/cert
printf 'DOMAIN=%q\n' "$DOMAIN" > /usr/local/afterlifevpn/config.conf
if [[ -n "$NS_HOST" ]]; then
    PUBLIC_IP=$(curl -4fsS --max-time 8 https://api.ipify.org || true)
    printf 'NS_HOST="%s"\nNS_DOMAIN="%s"\nNS_IP="%s"\nDOMAIN="%s"\n' "$NS_HOST" "$NS_HOST" "$PUBLIC_IP" "$DOMAIN" > /usr/local/afterlifevpn/nameserver.conf
    echo "SlowDNS hostname saved. Confirm its DNS records with your provider."
fi
echo "8880" > /usr/local/afterlifevpn/ws-port.conf

echo -e "\n${PURPLE}▶ [2/8]${NC} ${WHITE}Generating SSL Certificates...${NC}"
curl -fsSL https://get.acme.sh | sh || exit 1
/root/.acme.sh/acme.sh --set-default-ca --server letsencrypt || exit 1
systemctl stop nginx 2>/dev/null || true
if ! /root/.acme.sh/acme.sh --issue -d "$DOMAIN" --standalone --force; then
    echo "Certificate issuance failed: verify main-domain DNS and inbound TCP 80."
    exit 1
fi
/root/.acme.sh/acme.sh --install-cert -d "$DOMAIN" \
    --fullchain-file /etc/afterlifevpn/cert/fullchain.crt \
    --key-file /etc/afterlifevpn/cert/private.key || exit 1
openssl x509 -in /etc/afterlifevpn/cert/fullchain.crt -noout -checkend 86400 >/dev/null || exit 1
chmod 600 /etc/afterlifevpn/cert/private.key
chmod 644 /etc/afterlifevpn/cert/fullchain.crt

echo -e "\n${PURPLE}▶ [3/8]${NC} ${WHITE}Configuring Nginx Reverse Proxy (Improved)...${NC}"

cat > /etc/nginx/sites-available/afterlifevpn << 'EOF'
map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      close;
}

server {
    listen 80;
    listen [::]:80;
    server_name _;

    location / {
        proxy_pass http://127.0.0.1:8880;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_buffering off;
        proxy_connect_timeout 10s;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
    }
}

server {
    listen 443 ssl http2;
    listen [::]:443 ssl http2;
    server_name _;

    ssl_certificate     /etc/afterlifevpn/cert/fullchain.crt;
    ssl_certificate_key /etc/afterlifevpn/cert/private.key;
    ssl_protocols       TLSv1.2 TLSv1.3;
    ssl_ciphers         HIGH:!aNULL:!MD5;
    ssl_prefer_server_ciphers on;

    # VMess
    location /vmess {
        if ($http_upgrade != "websocket") { return 404; }
        proxy_pass http://127.0.0.1:10001;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_buffering off;
        proxy_connect_timeout 10s;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
    }

    # VLESS
    location /vless {
        if ($http_upgrade != "websocket") { return 404; }
        proxy_pass http://127.0.0.1:10002;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_buffering off;
        proxy_connect_timeout 10s;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
    }

    # Trojan
    location /trojan {
        if ($http_upgrade != "websocket") { return 404; }
        proxy_pass http://127.0.0.1:10003;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_buffering off;
        proxy_connect_timeout 10s;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
    }

    # Default → SSH-WS (NetMod)
    location / {
        proxy_pass http://127.0.0.1:8880;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_buffering off;
        proxy_connect_timeout 10s;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
    }
}
EOF

ln -sf /etc/nginx/sites-available/afterlifevpn /etc/nginx/sites-enabled/
rm -f /etc/nginx/sites-enabled/default
nginx -t && systemctl restart nginx
systemctl enable nginx

echo -e "\n${PURPLE}▶ [4/8]${NC} ${WHITE}Installing Xray (VMess, VLess, Trojan, Reality, SS2022)...${NC}"
XRAY_INSTALLER=$(mktemp)
curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh -o "$XRAY_INSTALLER" || exit 1
bash "$XRAY_INSTALLER" install || exit 1
rm -f "$XRAY_INSTALLER"
command -v xray >/dev/null || { echo "Xray binary missing"; exit 1; }

REALITY_KEYS=$(xray x25519)
PRIVATE_KEY=$(echo "$REALITY_KEYS" | grep -i "Private" | awk '{print $NF}')
PUBLIC_KEY=$(echo "$REALITY_KEYS" | grep -i "Public" | awk '{print $NF}')
SERVER_KEY=$(openssl rand -base64 16)
USER_KEY=$(openssl rand -base64 16)
UUID=$(uuidgen)

echo "REALITY_PRIVATE=$PRIVATE_KEY" > /usr/local/afterlifevpn/reality.key
echo "REALITY_PUBLIC=$PUBLIC_KEY"  >> /usr/local/afterlifevpn/reality.key
echo "SS2022_KEY=$SERVER_KEY"      > /usr/local/afterlifevpn/ss2022.key

cat > /usr/local/etc/xray/config.json <<EOF
{
  "inbounds": [
    {
      "port": 10001,
      "listen": "127.0.0.1",
      "protocol": "vmess",
      "settings": { "clients": [ { "id": "$UUID", "alterId": 0 } ] },
      "streamSettings": { "network": "ws", "wsSettings": { "path": "/vmess" } }
    },
    {
      "port": 10002,
      "listen": "127.0.0.1",
      "protocol": "vless",
      "settings": { "clients": [ { "id": "$UUID", "email": "admin@vless" } ], "decryption": "none" },
      "streamSettings": { "network": "ws", "wsSettings": { "path": "/vless" } }
    },
    {
      "port": 10003,
      "listen": "127.0.0.1",
      "protocol": "trojan",
      "settings": { "clients": [ { "password": "$UUID", "email": "admin@trojan" } ] },
      "streamSettings": { "network": "ws", "wsSettings": { "path": "/trojan" } }
    },
    {
      "port": 8443,
      "protocol": "vless",
      "settings": {
        "clients": [ { "id": "$UUID", "flow": "xtls-rprx-vision" } ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "www.microsoft.com:443",
          "xver": 0,
          "serverNames": ["www.microsoft.com", "microsoft.com"],
          "privateKey": "$PRIVATE_KEY",
          "shortIds": [""]
        }
      }
    },
    {
      "port": 10010,
      "protocol": "shadowsocks",
      "settings": {
        "password": "$SERVER_KEY",
        "method": "2022-blake3-aes-128-gcm",
        "network": "tcp,udp",
        "clients": [ { "password": "$USER_KEY", "email": "ss2022@afterlife" } ]
      }
    }
  ],
  "outbounds": [ { "protocol": "freedom" } ]
}
EOF

if ! xray run -test -config /usr/local/etc/xray/config.json; then
    echo "Xray configuration validation failed; see errors above."
    exit 1
fi
systemctl restart xray || { journalctl -u xray -n 30 --no-pager; exit 1; }
systemctl enable xray
systemctl is-active --quiet xray || { journalctl -u xray -n 30 --no-pager; exit 1; }

echo -e "\n${PURPLE}▶ [5/8]${NC} ${WHITE}Installing Hysteria 2 (port 4430)...${NC}"
bash <(curl -fsSL https://get.hy2.sh/) || exit 1

# Hysteria traffic-stats API (localhost only): lets the dashboard and the
# User Monitor show who is online. The secret is generated once and reused.
mkdir -p /usr/local/afterlifevpn
HY_STATS_SECRET=""
if [[ -s /usr/local/afterlifevpn/hysteria-stats.secret ]]; then
    HY_STATS_SECRET=$(cat /usr/local/afterlifevpn/hysteria-stats.secret)
fi
if [[ -z $HY_STATS_SECRET ]]; then
    HY_STATS_SECRET=$(openssl rand -hex 16)
    printf '%s' "$HY_STATS_SECRET" > /usr/local/afterlifevpn/hysteria-stats.secret
    chmod 600 /usr/local/afterlifevpn/hysteria-stats.secret
fi

mkdir -p /etc/hysteria
cat > /etc/hysteria/config.yaml <<EOF
listen: :4430

tls:
  cert: /etc/afterlifevpn/cert/fullchain.crt
  key: /etc/afterlifevpn/cert/private.key

auth:
  type: command
  command: /etc/hysteria/auth.sh

masquerade:
  type: proxy
  proxy:
    url: https://www.microsoft.com
    rewriteHost: true

trafficStats:
  listen: 127.0.0.1:9999
  secret: $HY_STATS_SECRET
EOF

# Match the original Hysteria user manager's command-based authentication.
mkdir -p /usr/local/afterlifevpn/users
touch /usr/local/afterlifevpn/users/hysteria_users.txt
cat > /etc/hysteria/auth.sh <<'AUTH_SCRIPT'
#!/usr/bin/env python3
import sys
from datetime import datetime
auth = sys.argv[2] if len(sys.argv) > 2 else (sys.argv[1] if len(sys.argv) > 1 else "")
username = None
password = auth
if ":" in auth:
    username, password = auth.split(":", 1)
try:
    lines = open("/usr/local/afterlifevpn/users/hysteria_users.txt").read().splitlines()
except OSError:
    sys.exit(1)
for line in lines:
    fields = line.split("|")
    if len(fields) < 3:
        continue
    u, p, expires = fields[:3]
    if (username is None or u == username) and p == password:
        try:
            if datetime.now().date() <= datetime.strptime(expires, "%Y-%m-%d").date():
                print(u)
                sys.exit(0)
        except ValueError:
            pass
sys.exit(1)
AUTH_SCRIPT
chmod 755 /etc/hysteria/auth.sh
chmod 644 /etc/hysteria/config.yaml
# Give the actual service account read-only access to the TLS private key.
HY_SERVICE_USER=$(systemctl show -p User --value hysteria-server.service 2>/dev/null || true)
if [[ -n "$HY_SERVICE_USER" && "$HY_SERVICE_USER" != root ]]; then
    HY_SERVICE_GROUP=$(id -gn "$HY_SERVICE_USER") || exit 1
    chgrp "$HY_SERVICE_GROUP" /etc/afterlifevpn/cert/private.key
    chmod 640 /etc/afterlifevpn/cert/private.key
    chmod 755 /etc/afterlifevpn /etc/afterlifevpn/cert
fi
systemctl enable hysteria-server.service
systemctl restart hysteria-server.service || { journalctl -u hysteria-server -n 25 --no-pager; exit 1; }
systemctl is-active --quiet hysteria-server || { journalctl -u hysteria-server -n 25 --no-pager; exit 1; }

echo -e "\n${PURPLE}▶ [6/8]${NC} ${WHITE}Configuring Dropbear, BadVPN, WireGuard & Ports...${NC}"
touch /etc/default/dropbear
if grep -q '^DROPBEAR_PORT=' /etc/default/dropbear; then
    sed -i 's/^DROPBEAR_PORT=.*/DROPBEAR_PORT=109/' /etc/default/dropbear
else
    echo 'DROPBEAR_PORT=109' >> /etc/default/dropbear
fi
sed -i 's/DROPBEAR_EXTRA_ARGS=.*/DROPBEAR_EXTRA_ARGS="-p 109"/g' /etc/default/dropbear
grep -q "/bin/false" /etc/shells || echo "/bin/false" >> /etc/shells
# SSH authentication banner (Dropbear + OpenSSH).
# Preserve a user-customized banner on reinstall.
if [[ ! -s /etc/issue.net ]] || grep -Eq '^(Ubuntu|Debian)( |$)' /etc/issue.net; then
    cat > /etc/issue.net <<'BANNER'
=======================================
         AFTERLIFE VPN SCRIPT
=======================================
Authorized users only.
BANNER
fi
mkdir -p /etc/systemd/system/dropbear.service.d /etc/ssh/sshd_config.d
cat > /etc/systemd/system/dropbear.service.d/afterlife-banner.conf <<'DROPBEAR_UNIT'
[Service]
ExecStart=
ExecStart=/usr/sbin/dropbear -EF -p ${DROPBEAR_PORT} -W ${DROPBEAR_RECEIVE_WINDOW} -b /etc/issue.net
DROPBEAR_UNIT
printf 'Banner /etc/issue.net\n' > /etc/ssh/sshd_config.d/90-afterlife-banner.conf
systemctl daemon-reload
if ! sshd -t; then
    echo "OpenSSH banner configuration failed validation"; exit 1
fi
systemctl reload ssh || true
systemctl restart dropbear || { journalctl -u dropbear -n 20 --no-pager; exit 1; }

wget -qO /usr/bin/badvpn-udpgw "https://raw.githubusercontent.com/daybreakersx/premscript/master/badvpn-udpgw64"
chmod +x /usr/bin/badvpn-udpgw

cat > /etc/systemd/system/badvpn.service << 'EOF'
[Unit]
Description=BadVPN UDPGW Port 7300
After=network.target
[Service]
Type=simple
ExecStart=/usr/bin/badvpn-udpgw --listen-addr 127.0.0.1:7300 --max-clients 1000 --max-connections-for-client 10
Restart=always
[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable badvpn
systemctl start badvpn

cat > /etc/wireguard/wg0.conf <<EOF
[Interface]
PrivateKey = $(wg genkey)
Address = 10.66.66.1/24
ListenPort = 2048
SaveConfig = true
EOF

systemctl enable wg-quick@wg0
systemctl start wg-quick@wg0

# UDP 53 forwarding is exclusively managed by Option 11.
netfilter-persistent save 2>/dev/null || true

echo -e "\n${PURPLE}▶ [7/8]${NC} ${WHITE}Downloading and validating the complete AFTERLIFE repository...${NC}"
INSTALL_SOURCE_TMP=$(mktemp -d /tmp/afterlife-install.XXXXXX) || exit 1
INSTALL_ARCHIVE="$INSTALL_SOURCE_TMP/afterlifevpn-main.tar.gz"
SOURCE_DIR="$INSTALL_SOURCE_TMP/source"
mkdir -p "$SOURCE_DIR"

if ! curl -fLsS --retry 3 --connect-timeout 10 --max-time 180 \
    "https://codeload.github.com/Avatar-tf/afterlifevpn/tar.gz/refs/heads/main" \
    -o "$INSTALL_ARCHIVE"; then
    echo "Could not download the AFTERLIFE repository archive." >&2
    exit 1
fi
if ! tar -tzf "$INSTALL_ARCHIVE" >/dev/null 2>&1 ||
   ! tar -xzf "$INSTALL_ARCHIVE" --strip-components=1 -C "$SOURCE_DIR"; then
    echo "The AFTERLIFE repository archive is invalid or could not be extracted." >&2
    exit 1
fi

for required_file in \
    menu/menu.sh \
    setup/xray-user.sh \
    setup/hysteria-user.sh \
    setup/slowdns.sh \
    setup/dnstt-user.sh \
    setup/user-monitor.sh \
    setup/user-monitor.py \
    setup/add-host.sh \
    setup/squid.sh \
    setup/dante.sh \
    setup/xray-add-vless.sh \
    setup/xray-add-trojan.sh \
    setup/xray-online.sh \
    setup/xray-del.sh \
    setup/user-expire.sh \
    setup/ssh-ws.sh \
    setup/afterlife-port53-restore.sh \
    setup/afterlife-port53-restore.service; do
    if [[ ! -s "$SOURCE_DIR/$required_file" ]]; then
        echo "Required repository file missing: $required_file" >&2
        exit 1
    fi
done

while IFS= read -r -d '' script; do
    if ! bash -n "$script"; then
        echo "Bash syntax validation failed: $script" >&2
        exit 1
    fi
done < <(find "$SOURCE_DIR/menu" "$SOURCE_DIR/setup" -type f -name '*.sh' -print0)

cp -a "$SOURCE_DIR/menu/." /usr/local/afterlifevpn/menu/ || exit 1
cp -a "$SOURCE_DIR/setup/." /usr/local/afterlifevpn/setup/ || exit 1

for required_script in \
    /usr/local/afterlifevpn/menu/menu.sh \
    /usr/local/afterlifevpn/setup/hysteria-user.sh \
    /usr/local/afterlifevpn/setup/slowdns.sh \
    /usr/local/afterlifevpn/setup/dnstt-user.sh \
    /usr/local/afterlifevpn/setup/user-monitor.sh \
    /usr/local/afterlifevpn/setup/ssh-ws.sh; do
    if [[ ! -s "$required_script" ]] || ! bash -n "$required_script"; then
        echo "Install copy or syntax validation failed: $required_script" >&2
        exit 1
    fi
done

# Install independent legacy Port 53 restoration; do not alter nftables defaults.
mkdir -p /usr/local/afterlifevpn/bin
install -m 755 "$SOURCE_DIR/setup/afterlife-port53-restore.sh" /usr/local/afterlifevpn/bin/afterlife-port53-restore.sh || exit 1
install -m 644 "$SOURCE_DIR/setup/afterlife-port53-restore.service" /etc/systemd/system/afterlife-port53-restore.service || exit 1
bash -n /usr/local/afterlifevpn/bin/afterlife-port53-restore.sh || exit 1
chmod 755 /usr/local/afterlifevpn/bin/afterlife-port53-restore.sh
systemctl daemon-reload
systemctl enable afterlife-port53-restore.service || exit 1
# Do not run the service during install; users choose their mode from the dashboard.
rm -rf "$INSTALL_SOURCE_TMP"

chmod +x /usr/local/afterlifevpn/menu/menu.sh
chmod +x /usr/local/afterlifevpn/setup/*.sh

# Run extra setup scripts
bash /usr/local/afterlifevpn/setup/squid.sh
bash /usr/local/afterlifevpn/setup/dante.sh
bash /usr/local/afterlifevpn/setup/ssh-ws.sh   # installs the fixed WS-SSH
# When a nameserver was provided, configure dnstt automatically without
# reprompting. If skipped, leave SlowDNS for Option 11 > 8.
if [[ -n "$NS_HOST" ]]; then
    echo "Installing SlowDNS using the nameserver supplied at startup..."
    AFTERLIFE_SLOWDNS_AUTO=1 bash /usr/local/afterlifevpn/setup/slowdns.sh || {
        echo "SlowDNS setup failed. Other services remain installed; see output above."
        exit 1
    }
    systemctl is-active --quiet dnstt || { echo "SlowDNS service failed to start"; exit 1; }
fi

echo -e "\n${PURPLE}▶ [8/8]${NC} ${WHITE}Finalizing Setup & Automation...${NC}"
ln -sf /usr/local/afterlifevpn/menu/menu.sh /usr/bin/menu
ln -sf /usr/local/afterlifevpn/menu/menu.sh /usr/bin/afterlife

if ! crontab -l 2>/dev/null | grep -q "user-expire.sh"; then
    (crontab -l 2>/dev/null; echo "0 0 * * * bash /usr/local/afterlifevpn/setup/user-expire.sh") | crontab -
fi

echo
echo -e "${CYAN}╔════════════════════════════════════════════════════════╗${NC}"
echo -e "${CYAN}║${NC} ${GREEN}✓${NC} ${WHITE}AFTERLIFE VPN SCRIPT — Installation Complete!${NC}        ${CYAN}║${NC}"
echo -e "${CYAN}╚════════════════════════════════════════════════════════╝${NC}"
echo -e "  ${WHITE}Domain:${NC}  ${GREEN}$DOMAIN${NC}"
if [[ -n "$NS_HOST" ]]; then echo -e "  ${WHITE}SlowDNS:${NC} $NS_HOST"; fi
echo -e "  ${WHITE}Server:${NC}  ${PUBLIC_IP:-}"
echo
echo -e "  ${WHITE}Next steps:${NC}"
echo -e "  ${GREEN}1)${NC} Type ${WHITE}'menu'${NC} (or ${WHITE}'afterlife'${NC}) to open the dashboard."
echo -e "  ${GREEN}2)${NC} Create your first user from the dashboard menus"
echo -e "     (Hysteria, Xray and SSH users are all managed there)."
echo -e "  ${GREEN}3)${NC} Hysteria2 runs on UDP port 4430 by default."
echo -e "     Port 53 modes (SlowDNS sharing) are in the dashboard: Option 11."
echo
echo -e "  ${GREEN}Type 'menu' or 'afterlife' to launch the dashboard.${NC}"
