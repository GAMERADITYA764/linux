#!/usr/bin/env bash
# =============================================================================
# ADITYA LINUX TOOLKIT
# One-file Linux installer and server manager
# Created by Gamer Aditya
# Supports: Ubuntu 22.04/24.04, Debian 12/13 (amd64/arm64)
# =============================================================================

set -Eeuo pipefail
IFS=$'\n\t'
umask 077

APP_NAME="Aditya Linux Toolkit"
APP_VERSION="1.0.0"
AUTHOR="Gamer Aditya"
STATE_DIR="/var/lib/aditya-linux-toolkit"
BACKUP_DIR="/var/backups/aditya-linux-toolkit"
LOG_DIR="/var/log/aditya-linux-toolkit"
LOG_FILE="${LOG_DIR}/toolkit.log"
SYSTEMD_DIR="/etc/systemd/system"
CLOUDFLARED_BIN="/usr/bin/cloudflared"
WINGS_BIN="/usr/local/bin/wings"
WINGS_CONFIG="/etc/pterodactyl/config.yml"
WINGS_SERVICE="${SYSTEMD_DIR}/wings.service"
CLOUDFLARED_SERVICE_PREFIX="aditya-cloudflared-"

# ------------------------------- UI / logging -------------------------------

if [[ -t 1 ]]; then
  RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'
  BLUE=$'\033[0;34m'; CYAN=$'\033[0;36m'; MAGENTA=$'\033[0;35m'
  BOLD=$'\033[1m'; DIM=$'\033[2m'; RESET=$'\033[0m'
else
  RED=""; GREEN=""; YELLOW=""; BLUE=""; CYAN=""; MAGENTA=""
  BOLD=""; DIM=""; RESET=""
fi

mkdir -p "$LOG_DIR" 2>/dev/null || true

log() {
  local level="$1"; shift
  local msg="$*"
  printf '[%s] [%s] %s\n' "$(date '+%F %T')" "$level" "$msg" >> "$LOG_FILE" 2>/dev/null || true
}
info()    { printf '%s[i]%s %s\n' "$BLUE" "$RESET" "$*"; log INFO "$*"; }
success() { printf '%s[+]%s %s\n' "$GREEN" "$RESET" "$*"; log OK "$*"; }
warn()    { printf '%s[!]%s %s\n' "$YELLOW" "$RESET" "$*"; log WARN "$*"; }
error()   { printf '%s[x]%s %s\n' "$RED" "$RESET" "$*" >&2; log ERROR "$*"; }
line()    { printf '%s\n' "${DIM}------------------------------------------------------------${RESET}"; }
pause()   { echo; read -r -p "Press Enter to continue..." _ || true; }
ask_yes_no() {
  local prompt="$1" answer
  while true; do
    read -r -p "$prompt [y/N]: " answer || return 1
    case "${answer,,}" in
      y|yes) return 0 ;;
      n|no|"") return 1 ;;
      *) echo "Please answer y or n." ;;
    esac
  done
}
read_secret() {
  local prompt="$1" value
  read -r -s -p "$prompt" value
  echo
  printf '%s' "$value"
}
need_root() {
  if [[ "${EUID}" -ne 0 ]]; then
    error "This operation needs root. Run: sudo bash install.sh"
    return 1
  fi
}
have() { command -v "$1" >/dev/null 2>&1; }
valid_name() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,62}$ ]]; }

on_error() {
  local code=$?
  error "A command failed (exit ${code}, line ${BASH_LINENO[0]:-unknown}). See ${LOG_FILE}."
  return "$code"
}
trap on_error ERR

# ------------------------------- OS detection -------------------------------

detect_os() {
  [[ -r /etc/os-release ]] || { error "Cannot identify this Linux distribution."; return 1; }
  # shellcheck disable=SC1091
  . /etc/os-release
  OS_ID="${ID:-unknown}"
  OS_VERSION="${VERSION_ID:-unknown}"
  OS_CODENAME="${VERSION_CODENAME:-}"
  ARCH="$(dpkg --print-architecture 2>/dev/null || uname -m)"
  case "$OS_ID:$OS_VERSION" in
    ubuntu:22.04|ubuntu:24.04|debian:12|debian:13) ;;
    *)
      error "Unsupported OS: ${PRETTY_NAME:-$OS_ID $OS_VERSION}"
      echo "Supported: Ubuntu 22.04/24.04 and Debian 12/13."
      return 1
      ;;
  esac
  case "$ARCH" in amd64|arm64) ;; *) error "Unsupported architecture: $ARCH (supported: amd64, arm64)"; return 1 ;; esac
}
init_state() {
  need_root || return 1
  mkdir -p "$STATE_DIR" "$BACKUP_DIR" "$LOG_DIR"
  chmod 700 "$STATE_DIR" "$BACKUP_DIR"
  touch "$LOG_FILE"
  chmod 600 "$LOG_FILE"
}
apt_update() {
  need_root || return 1
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
}
apt_install() {
  need_root || return 1
  export DEBIAN_FRONTEND=noninteractive
  apt-get install -y --no-install-recommends "$@"
}
base_dependencies() {
  info "Installing basic toolkit dependencies..."
  apt_update
  apt_install ca-certificates curl wget gnupg lsb-release apt-transport-https \
    software-properties-common tar gzip xz-utils unzip jq openssl procps \
    iproute2 dnsutils net-tools lsof
  success "Base dependencies are ready."
}

# --------------------------------- branding ----------------------------------

banner() {
  clear 2>/dev/null || true
  printf '%s' "$CYAN"
  cat <<'BANNER'
    █████╗ ██████╗ ██╗████████╗██╗   ██╗ █████╗
   ██╔══██╗██╔══██╗██║╚══██╔══╝╚██╗ ██╔╝██╔══██╗
   ███████║██║  ██║██║   ██║    ╚████╔╝ ███████║
   ██╔══██║██║  ██║██║   ██║     ╚██╔╝  ██╔══██║
   ██║  ██║██████╔╝██║   ██║      ██║   ██║  ██║
BANNER
  printf '%s%s%s\n' "$RESET" "$BOLD" "                 ADITYA LINUX TOOLKIT"
  printf '%s       All-in-One Linux Installer & Server Manager%s\n' "$DIM" "$RESET"
  printf '%s                 Created by Gamer Aditya%s\n' "$MAGENTA" "$RESET"
  printf '%s                 Version ${APP_VERSION}%s\n' "$DIM" "$RESET"
  line
  printf ' OS: %s | Architecture: %s\n' "${PRETTY_NAME:-unknown}" "${ARCH:-unknown}"
  line
}

# ----------------------------- common installers ----------------------------

install_fastfetch() { apt_install fastfetch; success "Fastfetch installed."; }
install_monitor() {
  apt_install btop htop
  success "btop and htop installed."
}
install_git_tools() {
  apt_install git gh
  success "Git and GitHub CLI installed."
  info "Authenticate GitHub when needed with: gh auth login"
}
install_python() {
  apt_install python3 python3-pip python3-venv python3-dev build-essential
  python3 --version
  success "Python environment installed."
  info "Use virtual environments; system-wide pip installs may be blocked by Debian/Ubuntu policy."
}
install_node() {
  echo "Choose Node.js version:"
  echo "  1) 20 LTS   2) 22 LTS   3) 24 Current/LTS track   4) Distribution package"
  read -r -p "Choice [1-4]: " choice
  local major
  case "$choice" in 1) major=20 ;; 2) major=22 ;; 3) major=24 ;; 4) apt_install nodejs npm; success "Distribution Node.js installed."; return ;; *) warn "Cancelled."; return ;; esac
  need_root || return 1
  install -d -m 0755 /etc/apt/keyrings
  curl -fsSL "https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key" |
    gpg --dearmor --yes -o /etc/apt/keyrings/nodesource.gpg
  chmod 0644 /etc/apt/keyrings/nodesource.gpg
  echo "deb [arch=${ARCH} signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_${major}.x nodistro main" \
    > /etc/apt/sources.list.d/nodesource.list
  apt_update
  apt_install nodejs
  node --version; npm --version
  success "Node.js ${major}.x installed."
}
install_java() {
  echo "Choose Java version:"
  echo "  1) Java 17   2) Java 21   3) Java 25   4) Show available OpenJDK packages"
  read -r -p "Choice [1-4]: " choice
  case "$choice" in
    1) apt_install openjdk-17-jdk ;;
    2) apt_install openjdk-21-jdk ;;
    3) apt_install openjdk-25-jdk ;;
    4) apt-cache search '^openjdk-[0-9]+-jdk$'; return ;;
    *) warn "Cancelled."; return ;;
  esac
  java -version
  success "Java installed."
}
install_ffmpeg() { apt_install ffmpeg; ffmpeg -version | head -n 1; success "FFmpeg installed."; }
install_editors() { apt_install nano vim; success "Nano and Vim installed."; }

# ---------------------------------- Docker -----------------------------------

install_docker() {
  need_root || return 1
  info "Installing Docker Engine from Docker's official APT repository."
  apt_install ca-certificates curl
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL "https://download.docker.com/linux/${OS_ID}/gpg" |
    gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg
  chmod a+r /etc/apt/keyrings/docker.gpg
  local suite
  suite="${OS_CODENAME:-$(. /etc/os-release && echo "$VERSION_CODENAME")}"
  echo "deb [arch=${ARCH} signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/${OS_ID} ${suite} stable" \
    > /etc/apt/sources.list.d/docker.list
  apt_update
  apt_install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  systemctl enable --now docker
  docker --version
  docker compose version
  success "Docker and Docker Compose plugin installed."
  warn "To allow a non-root user to run Docker, add them to the docker group only if you understand that this grants root-equivalent access."
}

# -------------------------------- Databases ----------------------------------

install_mariadb() {
  apt_update; apt_install mariadb-server mariadb-client
  systemctl enable --now mariadb
  success "MariaDB installed. Run 'mariadb-secure-installation' to review hardening options."
}
install_postgres() {
  apt_update; apt_install postgresql postgresql-contrib
  systemctl enable --now postgresql
  success "PostgreSQL installed."
}
install_redis() {
  apt_update; apt_install redis-server
  systemctl enable --now redis-server
  success "Redis installed. Review bind/protected-mode settings before remote access."
}

# ------------------------------- Web services --------------------------------
# User removed the Web Servers category; no Nginx/Apache installer is exposed.

# -------------------------------- Cloudflare ---------------------------------

cloudflared_package_install() {
  need_root || return 1
  local url
  case "$ARCH" in
    amd64) url="https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64.deb" ;;
    arm64) url="https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-arm64.deb" ;;
  esac
  local tmp
  tmp="$(mktemp -d)"
  info "Downloading cloudflared package for ${ARCH}..."
  curl -fL --retry 3 --connect-timeout 20 --output "${tmp}/cloudflared.deb" "$url"
  dpkg -i "${tmp}/cloudflared.deb" || { apt-get install -f -y; dpkg -i "${tmp}/cloudflared.deb"; }
  rm -rf "$tmp"
  have cloudflared || { error "cloudflared command not found after installation."; return 1; }
  cloudflared --version
  success "cloudflared installed."
}
cloudflare_login() {
  have cloudflared || cloudflared_package_install
  info "Cloudflare login opens a one-time URL to authorize this machine."
  warn "Complete authorization in your browser. Do not share the generated certificate."
  cloudflared tunnel login
}
cloudflare_list() {
  have cloudflared || { warn "Install cloudflared first."; return; }
  cloudflared tunnel list
}
cloudflare_create() {
  have cloudflared || cloudflared_package_install
  if [[ ! -f /root/.cloudflared/cert.pem && ! -f "$HOME/.cloudflared/cert.pem" ]]; then
    warn "Cloudflare login may be required first."
    ask_yes_no "Run Cloudflare login now?" && cloudflare_login || return
  fi
  local name
  read -r -p "New tunnel name: " name
  valid_name "$name" || { error "Invalid name. Use letters, digits, dot, underscore or dash."; return 1; }
  cloudflared tunnel create "$name"
  success "Tunnel '${name}' created."
  info "Next: configure a public hostname in Cloudflare Zero Trust, or use the route-DNS helper."
}
cloudflare_route_dns() {
  local name hostname
  read -r -p "Tunnel name or UUID: " name
  read -r -p "Hostname (example: app.example.com): " hostname
  [[ "$hostname" == *.* && "$hostname" != *" "* ]] || { error "Enter a valid hostname."; return 1; }
  cloudflared tunnel route dns "$name" "$hostname"
}
cloudflare_service_start() {
  need_root || return 1
  local name
  read -r -p "Tunnel name or UUID to run: " name
  [[ -n "$name" ]] || return
  valid_name "$name" || [[ "$name" =~ ^[0-9a-fA-F-]{36}$ ]] || { error "Invalid tunnel name/UUID."; return 1; }
  local unit="${CLOUDFLARED_SERVICE_PREFIX}${name}.service"
  local path="/etc/systemd/system/${unit}"
  if [[ -e "$path" ]]; then
    systemctl start "$unit"
    systemctl status "$unit" --no-pager
    return
  fi
  cat > "$path" <<EOF
[Unit]
Description=Aditya Linux Toolkit Cloudflare Tunnel ${name}
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
ExecStart=${CLOUDFLARED_BIN} tunnel run ${name}
Restart=on-failure
RestartSec=5s
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now "$unit"
  success "Tunnel service started: ${unit}"
}
cloudflare_service_stop() {
  need_root || return 1
  local name unit
  read -r -p "Tunnel name: " name
  unit="${CLOUDFLARED_SERVICE_PREFIX}${name}.service"
  if systemctl list-unit-files "$unit" --no-legend 2>/dev/null | grep -q "$unit"; then
    systemctl disable --now "$unit" || true
    rm -f "/etc/systemd/system/${unit}"
    systemctl daemon-reload
    success "Tunnel service stopped and its toolkit service unit removed."
  else
    warn "No toolkit-managed service found for ${name}."
    info "For a manually started tunnel, stop its terminal process."
  fi
}
cloudflare_delete() {
  have cloudflared || { warn "Install cloudflared first."; return; }
  local name unit
  read -r -p "Tunnel name or UUID to DELETE: " name
  [[ -n "$name" ]] || return
  warn "Deleting a tunnel is destructive and may remove its Cloudflare tunnel configuration."
  ask_yes_no "Are you absolutely sure you want to delete '${name}'?" || return
  unit="${CLOUDFLARED_SERVICE_PREFIX}${name}.service"
  systemctl disable --now "$unit" 2>/dev/null || true
  rm -f "/etc/systemd/system/${unit}"
  systemctl daemon-reload
  cloudflared tunnel delete "$name"
  success "Delete command completed for ${name}."
}
cloudflare_menu() {
  while true; do
    banner
    echo "${BOLD}CLOUDFLARE TUNNEL MANAGER${RESET}"
    echo " 1) Install / update cloudflared"
    echo " 2) Login / authorize this machine"
    echo " 3) Create tunnel"
    echo " 4) List tunnels"
    echo " 5) Start tunnel as a system service"
    echo " 6) Stop toolkit-managed tunnel service"
    echo " 7) Route DNS hostname to tunnel"
    echo " 8) Delete tunnel"
    echo " 0) Back"
    read -r -p "Select: " c
    case "$c" in
      1) cloudflared_package_install; pause ;;
      2) cloudflare_login; pause ;;
      3) cloudflare_create; pause ;;
      4) cloudflare_list; pause ;;
      5) cloudflare_service_start; pause ;;
      6) cloudflare_service_stop; pause ;;
      7) cloudflare_route_dns; pause ;;
      8) cloudflare_delete; pause ;;
      0) return ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

# -------------------------------- Tailscale ----------------------------------

install_tailscale() {
  need_root || return 1
  info "Installing Tailscale using its official Debian/Ubuntu package repository."
  curl -fsSL https://tailscale.com/install.sh -o /tmp/aditya-tailscale-install.sh
  bash /tmp/aditya-tailscale-install.sh
  rm -f /tmp/aditya-tailscale-install.sh
  systemctl enable --now tailscaled
  success "Tailscale installed."
  if ask_yes_no "Connect this machine to your tailnet now?"; then
    info "A browser login URL may be displayed. You can also paste an auth key."
    if ask_yes_no "Use an authentication key? (No = browser login)"; then
      local key
      key="$(read_secret 'Paste Tailscale auth key (input hidden): ')"
      [[ -n "$key" ]] || { warn "Empty key; cancelled."; return; }
      tailscale up --auth-key="$key" --accept-dns=false
      unset key
    else
      tailscale up --accept-dns=false
    fi
  fi
  tailscale status || true
}
tailscale_menu() {
  while true; do
    banner
    echo "${BOLD}TAILSCALE${RESET}"
    echo " 1) Install and optionally authenticate"
    echo " 2) Status"
    echo " 3) Connect / login"
    echo " 4) Disconnect this machine"
    echo " 5) IP addresses"
    echo " 0) Back"
    read -r -p "Select: " c
    case "$c" in
      1) install_tailscale; pause ;;
      2) tailscale status; pause ;;
      3) tailscale up --accept-dns=false; pause ;;
      4) ask_yes_no "Disconnect this device from Tailscale?" && tailscale down; pause ;;
      5) tailscale ip -4; tailscale ip -6 2>/dev/null || true; pause ;;
      0) return ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

# -------------------------------- LocaltoNet ---------------------------------

localtonet_menu() {
  banner
  echo "${BOLD}LOCALTONET${RESET}"
  echo "LocaltoNet distribution URLs and install procedures can change."
  echo "This toolkit does not execute an unverified third-party install script."
  echo
  echo "1) Open the LocaltoNet download page in your browser (if a browser is installed)"
  echo "2) Check for an existing localtonet executable"
  echo "0) Back"
  read -r -p "Select: " c
  case "$c" in
    1) info "Visit https://localtonet.com/ and download the Linux build for your architecture." ;;
    2) if have localtonet; then localtonet --version 2>/dev/null || command -v localtonet; else warn "localtonet is not installed."; fi ;;
    0) return ;;
    *) warn "Invalid selection." ;;
  esac
  pause
}

# ------------------------------- Network tools -------------------------------

dns_diagnostics() {
  local domain
  read -r -p "Domain to check (example.com): " domain
  [[ "$domain" == *.* && "$domain" != *" "* ]] || { error "Invalid domain."; return 1; }
  echo
  echo "A records:"; dig +short A "$domain" || true
  echo "AAAA records:"; dig +short AAAA "$domain" || true
  echo "MX records:"; dig +short MX "$domain" || true
  echo "NS records:"; dig +short NS "$domain" || true
  echo "TXT records:"; dig +short TXT "$domain" || true
  echo "Resolver:"; resolvectl status 2>/dev/null | head -n 20 || cat /etc/resolv.conf
}
network_diagnostics() {
  echo "${BOLD}Interfaces${RESET}"; ip -brief address
  echo; echo "${BOLD}Routes${RESET}"; ip route
  echo; echo "${BOLD}Listening sockets${RESET}"; ss -tulpen | head -n 40
  echo; echo "${BOLD}Connectivity${RESET}"
  ping -c 2 -W 2 1.1.1.1 || true
  ping -c 2 -W 2 cloudflare.com || true
}

# ----------------------------- Security / SSH --------------------------------

security_menu() {
  while true; do
    banner
    echo "${BOLD}SECURITY TOOLS${RESET}"
    echo " 1) Install UFW"
    echo " 2) UFW status"
    echo " 3) Enable UFW with SSH safety check"
    echo " 4) Install Fail2ban"
    echo " 5) Fail2ban status"
    echo " 6) SSH configuration backup and review"
    echo " 0) Back"
    read -r -p "Select: " c
    case "$c" in
      1) apt_install ufw; pause ;;
      2) ufw status verbose 2>/dev/null || warn "UFW not installed."; pause ;;
      3)
        if ! have ufw; then apt_install ufw; fi
        local sshport
        sshport="$(sshd -T 2>/dev/null | awk '$1=="port"{print $2; exit}')"
        sshport="${sshport:-22}"
        warn "Before enabling UFW, allowing SSH on TCP ${sshport}."
        ufw allow "${sshport}/tcp"
        ufw allow OpenSSH 2>/dev/null || true
        if ask_yes_no "Enable UFW now? Keep your current SSH session open."; then ufw --force enable; ufw status verbose; fi
        pause ;;
      4) apt_install fail2ban; systemctl enable --now fail2ban; success "Fail2ban installed."; pause ;;
      5) fail2ban-client status 2>/dev/null || warn "Fail2ban is not active."; pause ;;
      6)
        need_root || { pause; continue; }
        mkdir -p "$BACKUP_DIR/ssh"
        cp -a /etc/ssh/sshd_config "$BACKUP_DIR/ssh/sshd_config.$(date +%Y%m%d-%H%M%S).bak"
        sshd -t && success "SSH config syntax is valid." || error "SSH config syntax check failed."
        info "Review /etc/ssh/sshd_config manually. This tool does not change SSH settings."
        pause ;;
      0) return ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

# ---------------------------- Pterodactyl Wings ------------------------------

install_wings_binary() {
  need_root || return 1
  local url tmp
  case "$ARCH" in
    amd64) url="https://github.com/pterodactyl/wings/releases/latest/download/wings_linux_amd64" ;;
    arm64) url="https://github.com/pterodactyl/wings/releases/latest/download/wings_linux_arm64" ;;
  esac
  tmp="$(mktemp)"
  info "Downloading the latest Wings binary from the official Pterodactyl GitHub releases."
  curl -fL --retry 3 --connect-timeout 20 -o "$tmp" "$url"
  install -o root -g root -m 0755 "$tmp" "$WINGS_BIN"
  rm -f "$tmp"
  "$WINGS_BIN" version || "$WINGS_BIN" --version || true
  success "Wings binary installed at ${WINGS_BIN}."
}
wings_setup_service() {
  need_root || return 1
  [[ -x "$WINGS_BIN" ]] || { warn "Install Wings binary first."; return 1; }
  mkdir -p /etc/pterodactyl
  if [[ ! -f "$WINGS_CONFIG" ]]; then
    warn "Wings config.yml is missing."
    echo "Generate the node configuration in your Pterodactyl Panel and place it at:"
    echo "  ${WINGS_CONFIG}"
    echo "The toolkit will not invent or generate panel credentials."
    ask_yes_no "Continue and create the systemd service anyway?" || return
  fi
  cat > "$WINGS_SERVICE" <<'EOF'
[Unit]
Description=Pterodactyl Wings Daemon
After=docker.service
Requires=docker.service
PartOf=docker.service

[Service]
User=root
WorkingDirectory=/etc/pterodactyl
LimitNOFILE=4096
PIDFile=/var/run/wings/daemon.pid
ExecStart=/usr/local/bin/wings
Restart=on-failure
StartLimitInterval=180
StartLimitBurst=30
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable wings
  if [[ -f "$WINGS_CONFIG" ]]; then systemctl restart wings; else warn "Service enabled but not started because config.yml is missing."; fi
  success "Wings systemd service configured."
}
wings_menu() {
  while true; do
    banner
    echo "${BOLD}PTERODACTYL WINGS MANAGER${RESET}"
    echo " 1) Install / update Wings binary"
    echo " 2) Install Docker prerequisite"
    echo " 3) Configure / enable Wings systemd service"
    echo " 4) Start Wings"
    echo " 5) Stop Wings"
    echo " 6) Restart Wings"
    echo " 7) Wings status"
    echo " 8) View Wings logs"
    echo " 9) Validate Wings config file exists"
    echo "10) Uninstall Wings service and binary"
    echo " 0) Back"
    read -r -p "Select: " c
    case "$c" in
      1) install_wings_binary; pause ;;
      2) install_docker; pause ;;
      3) wings_setup_service; pause ;;
      4) systemctl start wings; pause ;;
      5) systemctl stop wings; pause ;;
      6) systemctl restart wings; pause ;;
      7) systemctl status wings --no-pager; pause ;;
      8) journalctl -u wings -n 100 --no-pager; pause ;;
      9) if [[ -s "$WINGS_CONFIG" ]]; then success "Config file exists."; else warn "Missing: $WINGS_CONFIG"; fi; pause ;;
      10)
        warn "This removes the Wings service and binary, not the Panel node or Docker containers."
        if ask_yes_no "Uninstall Wings service and binary?"; then
          systemctl disable --now wings 2>/dev/null || true
          rm -f "$WINGS_SERVICE" "$WINGS_BIN"
          systemctl daemon-reload
          success "Wings service and binary removed."
        fi
        pause ;;
      0) return ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

# ------------------------------ Backup / restore -----------------------------

backup_create() {
  need_root || return 1
  mkdir -p "$BACKUP_DIR"
  local stamp archive
  stamp="$(date +%Y%m%d-%H%M%S)"
  archive="${BACKUP_DIR}/system-config-${stamp}.tar.gz"
  info "This backs up selected system configuration directories, not full disks or databases."
  tar --ignore-failed-read -czpf "$archive" \
    --absolute-names /etc/ssh /etc/cloudflared /root/.cloudflared \
    /etc/pterodactyl /etc/ufw /etc/fail2ban /etc/systemd/system \
    2>"${LOG_DIR}/backup-${stamp}.warnings" || {
      error "Backup failed. Check ${LOG_DIR}/backup-${stamp}.warnings"
      return 1
    }
  chmod 600 "$archive"
  success "Backup created: ${archive}"
  warn "This archive may contain credentials and private keys. Keep it secure."
}
backup_restore() {
  need_root || return 1
  shopt -s nullglob
  local files=("$BACKUP_DIR"/*.tar.gz)
  shopt -u nullglob
  if ((${#files[@]} == 0)); then warn "No backups found in ${BACKUP_DIR}."; return; fi
  echo "Available backups:"
  local i=1 f
  for f in "${files[@]}"; do printf ' %d) %s\n' "$i" "$(basename "$f")"; ((i+=1)); done
  read -r -p "Choose backup number: " choice
  [[ "$choice" =~ ^[0-9]+$ ]] && ((choice>=1 && choice<=${#files[@]})) || { error "Invalid selection."; return 1; }
  local archive="${files[$((choice-1))]}"
  echo "Archive: $archive"
  warn "Restore overwrites matching files. A current-state backup will be made first."
  ask_yes_no "Continue with restore?" || return
  local pre="${BACKUP_DIR}/pre-restore-$(date +%Y%m%d-%H%M%S).tar.gz"
  tar --ignore-failed-read -czpf "$pre" --absolute-names \
    /etc/ssh /etc/cloudflared /root/.cloudflared /etc/pterodactyl \
    /etc/ufw /etc/fail2ban /etc/systemd/system 2>/dev/null || true
  tar -xzpf "$archive" -C /
  systemctl daemon-reload
  success "Restore completed. Review affected services before restarting them."
}
backup_menu() {
  while true; do
    banner
    echo "${BOLD}LOCAL BACKUP & RESTORE${RESET}"
    echo " 1) Create configuration backup"
    echo " 2) List backups"
    echo " 3) Restore backup"
    echo " 4) Show backup directory size"
    echo " 0) Back"
    read -r -p "Select: " c
    case "$c" in
      1) backup_create; pause ;;
      2) ls -lh "$BACKUP_DIR" 2>/dev/null || true; pause ;;
      3) backup_restore; pause ;;
      4) du -sh "$BACKUP_DIR" 2>/dev/null || true; pause ;;
      0) return ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

# ----------------------------- Server diagnostics ----------------------------

vps_diagnostics() {
  banner
  echo "${BOLD}VPS DIAGNOSTICS${RESET}"
  echo "Hostname: $(hostname)"
  echo "Uptime: $(uptime -p 2>/dev/null || uptime)"
  echo "Kernel: $(uname -r)"
  echo "OS: ${PRETTY_NAME:-unknown}"
  echo "Architecture: ${ARCH:-unknown}"
  echo
  echo "CPU:"; lscpu 2>/dev/null | grep -E 'Model name|CPU\(s\)|Architecture' | head -n 5 || true
  echo
  echo "Memory:"; free -h
  echo
  echo "Disk:"; df -hT -x tmpfs -x devtmpfs
  echo
  echo "Top processes:"; ps -eo pid,comm,%cpu,%mem --sort=-%cpu | head -n 12
}
monitor_menu() {
  while true; do
    banner
    echo "${BOLD}MONITORING${RESET}"
    echo " 1) CPU / RAM / disk summary"
    echo " 2) Live btop"
    echo " 3) Live htop"
    echo " 4) Disk usage by top-level directory"
    echo " 0) Back"
    read -r -p "Select: " c
    case "$c" in
      1) free -h; df -hT; uptime; pause ;;
      2) if have btop; then btop; else warn "Install btop first."; pause; fi ;;
      3) if have htop; then htop; else warn "Install htop first."; pause; fi ;;
      4) du -xhd1 / 2>/dev/null | sort -h | tail -n 20; pause ;;
      0) return ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}
logs_menu() {
  while true; do
    banner
    echo "${BOLD}LOG VIEWER${RESET}"
    echo " 1) Toolkit log"
    echo " 2) System journal (last 100 lines)"
    echo " 3) SSH service log"
    echo " 4) Docker service log"
    echo " 5) Wings service log"
    echo " 0) Back"
    read -r -p "Select: " c
    case "$c" in
      1) tail -n 150 "$LOG_FILE" 2>/dev/null || true; pause ;;
      2) journalctl -n 100 --no-pager; pause ;;
      3) journalctl -u ssh -n 100 --no-pager; pause ;;
      4) journalctl -u docker -n 100 --no-pager; pause ;;
      5) journalctl -u wings -n 100 --no-pager; pause ;;
      0) return ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}
service_menu() {
  while true; do
    banner
    echo "${BOLD}SERVICE MANAGER${RESET}"
    echo " 1) List running services"
    echo " 2) Check service status"
    echo " 3) Start service"
    echo " 4) Stop service"
    echo " 5) Restart service"
    echo " 6) Enable service at boot"
    echo " 7) Disable service at boot"
    echo " 0) Back"
    read -r -p "Select: " c
    case "$c" in
      1) systemctl list-units --type=service --state=running --no-pager; pause ;;
      2|3|4|5|6|7)
        read -r -p "Service name (example: docker): " svc
        [[ "$svc" =~ ^[A-Za-z0-9_.@:-]+$ ]] || { error "Invalid service name."; pause; continue; }
        case "$c" in
          2) systemctl status "$svc" --no-pager ;;
          3) systemctl start "$svc" ;;
          4) ask_yes_no "Stop ${svc}?" && systemctl stop "$svc" ;;
          5) ask_yes_no "Restart ${svc}?" && systemctl restart "$svc" ;;
          6) systemctl enable "$svc" ;;
          7) ask_yes_no "Disable ${svc} at boot?" && systemctl disable "$svc" ;;
        esac
        pause ;;
      0) return ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

# --------------------------- SSL / RDP / cleanup ------------------------------

ssl_diagnostics() {
  local domain
  read -r -p "Domain to inspect: " domain
  [[ "$domain" == *.* && "$domain" != *" "* ]] || { error "Invalid domain."; return 1; }
  echo | openssl s_client -servername "$domain" -connect "${domain}:443" 2>/dev/null |
    openssl x509 -noout -subject -issuer -dates -ext subjectAltName 2>/dev/null ||
    warn "Could not retrieve a TLS certificate from ${domain}:443."
}
rdp_diagnostics() {
  echo "RDP-related diagnostics (does not install or expose a remote desktop service):"
  echo
  if have xrdp; then systemctl status xrdp --no-pager || true; else info "xrdp is not installed."; fi
  echo
  ss -lntp 2>/dev/null | grep -E ':(3389|3390)\b' || info "No listener detected on common RDP ports."
  echo
  info "For security, do not expose RDP publicly without a secure access design."
}
system_cleanup() {
  need_root || return 1
  warn "This removes cached package files and unused dependencies; it does not delete user files."
  ask_yes_no "Run apt cleanup?" || return
  apt-get autoremove -y
  apt-get clean
  success "Package cleanup completed."
}

# --------------------------- Bulk install / updates ---------------------------

confirm_install() {
  local label="$1" fn="$2"
  echo
  printf '%sInstall: %s?%s\n' "$BOLD" "$label" "$RESET"
  if ask_yes_no "Continue"; then
    "$fn"
  else
    info "Skipped: ${label}"
  fi
}
bulk_install() {
  banner
  echo "${BOLD}BULK INSTALLATION${RESET}"
  echo "Each tool will ask for confirmation before installation."
  local -a labels=(
    "Fastfetch" "btop and htop" "Git and GitHub CLI" "Python and pip"
    "Node.js (version selection)" "Java (version selection)" "FFmpeg"
    "Nano and Vim" "Docker and Docker Compose" "MariaDB" "PostgreSQL"
    "Redis" "UFW" "Fail2ban" "Cloudflared" "Tailscale"
  )
  local -a funcs=(
    install_fastfetch install_monitor install_git_tools install_python
    install_node install_java install_ffmpeg install_editors install_docker
    install_mariadb install_postgres install_redis install_ufw install_fail2ban
    cloudflared_package_install install_tailscale
  )
  local i
  for i in "${!labels[@]}"; do
    confirm_install "${labels[$i]}" "${funcs[$i]}"
  done
  success "Bulk installation selections finished."
}
install_ufw() { apt_install ufw; success "UFW installed. It has NOT been enabled."; }
install_fail2ban() { apt_install fail2ban; systemctl enable --now fail2ban; success "Fail2ban installed and started."; }

# --------------------------------- Menus --------------------------------------

network_menu() {
  while true; do
    banner
    echo "${BOLD}NETWORK TOOLS${RESET}"
    echo " 1) DNS diagnostics"
    echo " 2) Network diagnostics"
    echo " 3) SSL certificate diagnostics"
    echo " 4) LocaltoNet helper"
    echo " 0) Back"
    read -r -p "Select: " c
    case "$c" in
      1) dns_diagnostics; pause ;;
      2) network_diagnostics; pause ;;
      3) ssl_diagnostics; pause ;;
      4) localtonet_menu ;;
      0) return ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}
programming_menu() {
  while true; do
    banner
    echo "${BOLD}PROGRAMMING ENVIRONMENTS${RESET}"
    echo " 1) Python / pip / venv"
    echo " 2) Node.js / npm (choose version)"
    echo " 3) Java (choose version)"
    echo " 4) FFmpeg"
    echo " 0) Back"
    read -r -p "Select: " c
    case "$c" in
      1) install_python; pause ;;
      2) install_node; pause ;;
      3) install_java; pause ;;
      4) install_ffmpeg; pause ;;
      0) return ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}
database_menu() {
  while true; do
    banner
    echo "${BOLD}DATABASE INSTALLERS${RESET}"
    echo " 1) MariaDB / MySQL-compatible"
    echo " 2) PostgreSQL"
    echo " 3) Redis"
    echo " 0) Back"
    read -r -p "Select: " c
    case "$c" in
      1) confirm_install "MariaDB" install_mariadb; pause ;;
      2) confirm_install "PostgreSQL" install_postgres; pause ;;
      3) confirm_install "Redis" install_redis; pause ;;
      0) return ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}
utilities_menu() {
  while true; do
    banner
    echo "${BOLD}LINUX UTILITIES${RESET}"
    echo " 1) Fastfetch"
    echo " 2) btop / htop"
    echo " 3) Git / GitHub CLI"
    echo " 4) Nano / Vim"
    echo " 0) Back"
    read -r -p "Select: " c
    case "$c" in
      1) install_fastfetch; pause ;;
      2) install_monitor; pause ;;
      3) install_git_tools; pause ;;
      4) install_editors; pause ;;
      0) return ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}
main_menu() {
  while true; do
    banner
    echo "${BOLD}MAIN MENU${RESET}"
    echo " 1) Cloudflare Tunnel Manager"
    echo " 2) Tailscale"
    echo " 3) Network & DNS Diagnostics"
    echo " 4) Programming Environments"
    echo " 5) Docker & Compose"
    echo " 6) Database Installers"
    echo " 7) Security (UFW / Fail2ban / SSH)"
    echo " 8) Pterodactyl Wings Manager"
    echo " 9) VPS Diagnostics"
    echo "10) Backup & Restore"
    echo "11) Service Manager"
    echo "12) Log Viewer"
    echo "13) Monitoring (CPU / RAM / Disk)"
    echo "14) RDP Diagnostics"
    echo "15) System Cleanup"
    echo "16) Bulk Install (confirm each tool)"
    echo "17) System Information"
    echo "18) Update Toolkit Dependencies"
    echo " 0) Exit"
    line
    read -r -p "Select an option: " choice
    case "$choice" in
      1) cloudflare_menu ;;
      2) tailscale_menu ;;
      3) network_menu ;;
      4) programming_menu ;;
      5) confirm_install "Docker and Docker Compose" install_docker; pause ;;
      6) database_menu ;;
      7) security_menu ;;
      8) wings_menu ;;
      9) vps_diagnostics; pause ;;
      10) backup_menu ;;
      11) service_menu ;;
      12) logs_menu ;;
      13) monitor_menu ;;
      14) rdp_diagnostics; pause ;;
      15) system_cleanup; pause ;;
      16) bulk_install; pause ;;
      17) fastfetch 2>/dev/null || { uname -a; free -h; df -h; }; pause ;;
      18) base_dependencies; pause ;;
      0) echo "Thank you for using ${APP_NAME}."; exit 0 ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

# ----------------------------------- Main -------------------------------------

main() {
  detect_os
  need_root
  init_state
  base_dependencies
  main_menu
}
main "$@"
