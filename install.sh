#!/usr/bin/env bash
# =============================================================================
# ADITYA LINUX TOOLKIT (v2.0.0)
# All-in-One Linux Installer, Tunnel Manager & VPS Administration Toolkit
# Made by gamer_aditya764
# Supports: Ubuntu 22.04 / 24.04, Debian 12 / 13 (amd64 / arm64)
# =============================================================================

set -u
IFS=$'\n\t'
umask 077

APP_NAME="Aditya Linux Toolkit"
APP_VERSION="2.0.0"
AUTHOR="gamer_aditya764"

STATE_DIR="/var/lib/aditya-linux-toolkit"
DEPS_STAMP="${STATE_DIR}/.deps_ready"
BACKUP_DIR="/var/backups/aditya-linux-toolkit"
LOG_DIR="/var/log/aditya-linux-toolkit"
LOG_FILE="${LOG_DIR}/toolkit.log"
SYSTEMD_DIR="/etc/systemd/system"

PLAYIT_VERSION="v0.15.26"
PLAYIT_BIN="/usr/local/bin/playit"
PLAYIT_SERVICE="playit.service"
PLAYIT_FALLBACK_URL="https://raw.githubusercontent.com/JishnuTheGamer/Vps/refs/heads/main/playit-ins"

WINGS_BIN="/usr/local/bin/wings"
WINGS_CONFIG="/etc/pterodactyl/config.yml"
WINGS_SERVICE="${SYSTEMD_DIR}/wings.service"
CLOUDFLARED_SERVICE_PREFIX="aditya-cloudflared-"

# ------------------------------- UI / Logging -------------------------------

if [[ -t 1 ]]; then
  RED=$'\033[0;31m'
  GREEN=$'\033[0;32m'
  YELLOW=$'\033[1;33m'
  BLUE=$'\033[0;34m'
  CYAN=$'\033[0;36m'
  MAGENTA=$'\033[0;35m'
  WHITE=$'\033[1;37m'
  BOLD=$'\033[1m'
  DIM=$'\033[2m'
  RESET=$'\033[0m'
else
  RED=""; GREEN=""; YELLOW=""; BLUE=""; CYAN=""; MAGENTA=""
  WHITE=""; BOLD=""; DIM=""; RESET=""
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
line()    { printf '%s\n' "${DIM}----------------------------------------------------------------------${RESET}"; }
pause()   { echo; read -r -p "${DIM}Press Enter to continue...${RESET}" _ || true; }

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
  local prompt="$1" value=""
  read -r -s -p "$prompt" value || true
  echo >&2
  printf '%s' "$value"
}

have() { command -v "$1" >/dev/null 2>&1; }
valid_name() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,62}$ ]]; }
valid_domain() { [[ "$1" == *.* && "$1" != *" "* && ! "$1" =~ ^[-.] && "$1" =~ ^[A-Za-z0-9.-]+$ ]]; }

need_root() {
  if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    error "This operation requires root privileges."
    info "Run with: sudo bash $0"
    return 1
  fi
}

# Run a menu action safely without letting non-zero exit codes kill the UI.
run_action() {
  local fn="$1"
  shift
  if ! "$fn" "$@"; then
    log WARN "Action '${fn}' returned non-zero status."
  fi
  return 0
}

# Status badge helpers for richer menu details
badge_cmd() {
  local cmd="$1"
  if have "$cmd"; then
    printf '%s[Installed]%s' "$GREEN" "$RESET"
  else
    printf '%s[Not Installed]%s' "$DIM" "$RESET"
  fi
}

badge_service() {
  local unit="$1"
  if systemctl is-active --quiet "$unit" 2>/dev/null; then
    printf '%s[Running]%s' "$GREEN" "$RESET"
  elif systemctl list-unit-files "$unit" --no-legend 2>/dev/null | grep -q "^${unit}"; then
    printf '%s[Stopped]%s' "$YELLOW" "$RESET"
  else
    printf '%s[Not Configured]%s' "$DIM" "$RESET"
  fi
}

cloudflared_path() {
  command -v cloudflared 2>/dev/null || echo "/usr/bin/cloudflared"
}

playit_path() {
  command -v playit 2>/dev/null || echo "$PLAYIT_BIN"
}

# ------------------------------- OS Detection -------------------------------

OS_ID="unknown"
OS_VERSION="unknown"
OS_CODENAME=""
PRETTY_NAME="Linux"
ARCH="unknown"

detect_os() {
  if [[ ! -r /etc/os-release ]]; then
    error "Cannot identify this Linux distribution (/etc/os-release missing)."
    return 1
  fi

  # shellcheck disable=SC1091
  . /etc/os-release
  OS_ID="${ID:-unknown}"
  OS_VERSION="${VERSION_ID:-unknown}"
  OS_CODENAME="${VERSION_CODENAME:-}"
  PRETTY_NAME="${PRETTY_NAME:-$OS_ID $OS_VERSION}"

  local raw_arch
  raw_arch="$(dpkg --print-architecture 2>/dev/null || uname -m)"
  case "$raw_arch" in
    amd64|x86_64)  ARCH="amd64" ;;
    arm64|aarch64) ARCH="arm64" ;;
    *)
      error "Unsupported architecture: ${raw_arch} (supported: amd64, arm64)"
      return 1
      ;;
  esac

  case "${OS_ID}:${OS_VERSION}" in
    ubuntu:22.04|ubuntu:24.04|debian:12|debian:13)
      ;;
    ubuntu:*|debian:*)
      warn "Untested ${PRETTY_NAME} release. Officially tested on Ubuntu 22.04/24.04 & Debian 12/13."
      ;;
    *)
      error "Unsupported OS: ${PRETTY_NAME}"
      echo "Supported: Ubuntu 22.04 / 24.04 and Debian 12 / 13 (apt-based)."
      return 1
      ;;
  esac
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

pkg_available() {
  apt-cache show "$1" >/dev/null 2>&1
}

base_dependencies() {
  need_root || return 1
  info "Updating package lists and installing base dependencies..."
  apt_update || { error "apt-get update failed."; return 1; }

  # Note: software-properties-common is omitted because it was removed in Debian 13.
  local -a core_pkgs=(
    ca-certificates curl wget gnupg lsb-release apt-transport-https
    tar gzip xz-utils unzip jq openssl procps
    iproute2 dnsutils net-tools lsof
  )
  local -a install_list=()
  local pkg
  for pkg in "${core_pkgs[@]}"; do
    if pkg_available "$pkg"; then
      install_list+=("$pkg")
    else
      warn "Skipping unavailable package: ${pkg}"
    fi
  done

  if ((${#install_list[@]} > 0)); then
    apt_install "${install_list[@]}" || { error "Failed to install base dependencies."; return 1; }
  fi

  touch "$DEPS_STAMP"
  success "Base dependencies are ready."
}

ensure_dependencies_once() {
  local missing=0
  local cmd
  for cmd in curl wget jq openssl dig ip ss; do
    have "$cmd" || { missing=1; break; }
  done

  if [[ ! -f "$DEPS_STAMP" || "$missing" -eq 1 ]]; then
    base_dependencies
  fi
}

# --------------------------- System Info & Banner ---------------------------

get_mem_summary() {
  free -h 2>/dev/null | awk '/^Mem:/ {printf "%s / %s", $3, $2}' || echo "N/A"
}

get_disk_summary() {
  df -h / 2>/dev/null | awk 'NR==2 {printf "%s / %s (%s)", $3, $2, $5}' || echo "N/A"
}

get_ip_summary() {
  hostname -I 2>/dev/null | awk '{print $1}' || echo "N/A"
}

get_uptime_summary() {
  uptime -p 2>/dev/null | sed 's/^up //' || uptime 2>/dev/null || echo "N/A"
}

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
  printf '%s%s                   ADITYA LINUX TOOLKIT%s\n' "$RESET" "$BOLD" "$RESET"
  printf '%s        All-in-One Linux Installer & Server Manager%s\n' "$DIM" "$RESET"
  printf '%s                  Made by %s%s\n' "$MAGENTA" "$AUTHOR" "$RESET"
  printf '%s                   Version %s%s\n' "$DIM" "$APP_VERSION" "$RESET"
  line
  printf ' %sHost:%s %-18s %sOS:%s %s (%s)\n' \
    "$BOLD" "$RESET" "$(hostname 2>/dev/null || echo unknown)" \
    "$BOLD" "$RESET" "$PRETTY_NAME" "$ARCH"
  printf ' %sIP:%s   %-18s %sKernel:%s %s\n' \
    "$BOLD" "$RESET" "$(get_ip_summary)" \
    "$BOLD" "$RESET" "$(uname -r 2>/dev/null || echo unknown)"
  printf ' %sRAM:%s  %-18s %sDisk (/):%s %s\n' \
    "$BOLD" "$RESET" "$(get_mem_summary)" \
    "$BOLD" "$RESET" "$(get_disk_summary)"
  printf ' %sUp:%s   %s\n' "$BOLD" "$RESET" "$(get_uptime_summary)"
  line
}

# ----------------------------- Common Installers ----------------------------

install_fastfetch() {
  need_root || return 1
  if pkg_available fastfetch; then
    apt_install fastfetch && { success "Fastfetch installed via APT."; return 0; }
  fi

  info "Fastfetch not in default APT repos; downloading official GitHub release for ${ARCH}..."
  local ff_arch tmp deb_url
  case "$ARCH" in
    amd64) ff_arch="amd64" ;;
    arm64) ff_arch="aarch64" ;;
  esac
  tmp="$(mktemp -d)"
  deb_url="https://github.com/fastfetch-cli/fastfetch/releases/latest/download/fastfetch-linux-${ff_arch}.deb"
  if curl -fL --retry 3 --connect-timeout 20 -o "${tmp}/fastfetch.deb" "$deb_url"; then
    dpkg -i "${tmp}/fastfetch.deb" || { apt-get install -f -y && dpkg -i "${tmp}/fastfetch.deb"; }
    rm -rf "$tmp"
    have fastfetch && { fastfetch --version; success "Fastfetch installed."; return 0; }
  fi
  rm -rf "$tmp"
  error "Fastfetch installation failed."
  return 1
}

install_monitor() {
  need_root || return 1
  apt_install btop htop || { error "Failed to install btop/htop."; return 1; }
  success "btop and htop installed."
}

install_git_tools() {
  need_root || return 1
  apt_install git || { error "Failed to install git."; return 1; }

  if ! pkg_available gh; then
    info "Adding official GitHub CLI (gh) APT repository..."
    install -d -m 0755 /etc/apt/keyrings
    curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg |
      dd of=/etc/apt/keyrings/githubcli-archive-keyring.gpg status=none
    chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg
    echo "deb [arch=${ARCH} signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
      > /etc/apt/sources.list.d/github-cli.list
    apt_update || { error "Failed to refresh APT after adding GitHub CLI repo."; return 1; }
  fi

  apt_install gh || { error "Failed to install GitHub CLI (gh)."; return 1; }
  success "Git and GitHub CLI installed."
  info "Authenticate GitHub when needed with: gh auth login"
}

install_python() {
  need_root || return 1
  apt_install python3 python3-pip python3-venv python3-dev build-essential || {
    error "Failed to install Python packages."
    return 1
  }
  python3 --version
  success "Python environment installed."
  info "Tip: Use 'python3 -m venv myenv' for isolated project dependencies."
}

install_node() {
  need_root || return 1
  echo "Choose Node.js version:"
  echo "  1) 20 LTS"
  echo "  2) 22 LTS"
  echo "  3) 24 Current/LTS"
  echo "  4) Distribution default package"
  echo "  0) Cancel"
  read -r -p "Choice [0-4]: " choice
  local major=""
  case "$choice" in
    1) major=20 ;;
    2) major=22 ;;
    3) major=24 ;;
    4)
      apt_install nodejs npm || { error "Failed to install distro Node.js."; return 1; }
      node --version 2>/dev/null || true
      npm --version 2>/dev/null || true
      success "Distribution Node.js installed."
      return 0
      ;;
    0|"") warn "Cancelled."; return 0 ;;
    *) warn "Invalid selection."; return 1 ;;
  esac

  info "Installing Node.js ${major}.x from NodeSource..."
  install -d -m 0755 /etc/apt/keyrings
  curl -fsSL "https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key" |
    gpg --dearmor --yes -o /etc/apt/keyrings/nodesource.gpg || { error "Failed to fetch NodeSource GPG key."; return 1; }
  chmod 0644 /etc/apt/keyrings/nodesource.gpg
  echo "deb [arch=${ARCH} signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_${major}.x nodistro main" \
    > /etc/apt/sources.list.d/nodesource.list
  apt_update || return 1
  apt_install nodejs || return 1
  node --version
  npm --version
  success "Node.js ${major}.x installed."
}

install_java() {
  need_root || return 1
  echo "Choose Java OpenJDK version:"
  echo "  1) Java 17 $(pkg_available openjdk-17-jdk && printf '%s[Available]%s' "$GREEN" "$RESET" || printf '%s[Unavailable]%s' "$DIM" "$RESET")"
  echo "  2) Java 21 $(pkg_available openjdk-21-jdk && printf '%s[Available]%s' "$GREEN" "$RESET" || printf '%s[Unavailable]%s' "$DIM" "$RESET")"
  echo "  3) Java 25 $(pkg_available openjdk-25-jdk && printf '%s[Available]%s' "$GREEN" "$RESET" || printf '%s[Unavailable]%s' "$DIM" "$RESET")"
  echo "  4) List all available OpenJDK packages in APT"
  echo "  0) Cancel"
  read -r -p "Choice [0-4]: " choice
  local pkg=""
  case "$choice" in
    1) pkg="openjdk-17-jdk" ;;
    2) pkg="openjdk-21-jdk" ;;
    3) pkg="openjdk-25-jdk" ;;
    4) apt-cache search '^openjdk-[0-9]+-jdk$' || true; return 0 ;;
    0|"") warn "Cancelled."; return 0 ;;
    *) warn "Invalid selection."; return 1 ;;
  esac

  if ! pkg_available "$pkg"; then
    error "Package '${pkg}' is not available in your OS repositories (${PRETTY_NAME})."
    info "Run option 4 to view available OpenJDK versions."
    return 1
  fi

  apt_install "$pkg" || { error "Failed to install ${pkg}."; return 1; }
  java -version 2>&1 || true
  success "${pkg} installed."
}

install_ffmpeg() {
  need_root || return 1
  apt_install ffmpeg || { error "Failed to install FFmpeg."; return 1; }
  ffmpeg -version 2>/dev/null | head -n 1 || true
  success "FFmpeg installed."
}

install_editors() {
  need_root || return 1
  apt_install nano vim || { error "Failed to install Nano/Vim."; return 1; }
  success "Nano and Vim installed."
}

# ---------------------------------- Docker ----------------------------------

install_docker() {
  need_root || return 1
  info "Installing Docker Engine from Docker's official APT repository..."
  apt_install ca-certificates curl gnupg || return 1
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL "https://download.docker.com/linux/${OS_ID}/gpg" |
    gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg || { error "Failed to fetch Docker GPG key."; return 1; }
  chmod a+r /etc/apt/keyrings/docker.gpg

  local suite
  suite="${OS_CODENAME:-$(. /etc/os-release && echo "${VERSION_CODENAME:-}")}"
  if [[ -z "$suite" ]]; then
    error "Could not determine OS codename for Docker repository."
    return 1
  fi

  echo "deb [arch=${ARCH} signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/${OS_ID} ${suite} stable" \
    > /etc/apt/sources.list.d/docker.list
  apt_update || return 1
  apt_install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin || {
    error "Docker installation failed."
    return 1
  }
  systemctl enable --now docker || warn "Docker installed, but systemd failed to start it (check container virtualization limits)."
  docker --version 2>/dev/null || true
  docker compose version 2>/dev/null || true
  success "Docker and Docker Compose plugin installed."
}

# -------------------------------- Databases ---------------------------------

install_mariadb() {
  need_root || return 1
  apt_update && apt_install mariadb-server mariadb-client || return 1
  systemctl enable --now mariadb
  success "MariaDB installed. Run 'mariadb-secure-installation' to secure root access."
}

install_postgres() {
  need_root || return 1
  apt_update && apt_install postgresql postgresql-contrib || return 1
  systemctl enable --now postgresql
  success "PostgreSQL installed."
}

install_redis() {
  need_root || return 1
  apt_update && apt_install redis-server || return 1
  systemctl enable --now redis-server
  success "Redis installed. Review /etc/redis/redis.conf before exposing remotely."
}

# -------------------------------- Cloudflare --------------------------------

cloudflared_package_install() {
  need_root || return 1
  local url tmp deb_file
  case "$ARCH" in
    amd64) url="https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64.deb" ;;
    arm64) url="https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-arm64.deb" ;;
  esac

  tmp="$(mktemp -d)"
  deb_file="${tmp}/cloudflared.deb"

  info "Downloading cloudflared (.deb) for ${ARCH}..."
  info "Source: ${url}"
  if ! curl -fL --retry 3 --connect-timeout 20 --output "$deb_file" "$url"; then
    rm -rf "$tmp"
    error "Failed to download cloudflared.deb."
    return 1
  fi

  info "Installing cloudflared.deb via dpkg..."
  if ! dpkg -i "$deb_file"; then
    warn "Resolving missing dependencies with apt-get install -f..."
    apt-get install -f -y || { rm -rf "$tmp"; error "Dependency resolution failed."; return 1; }
    dpkg -i "$deb_file" || { rm -rf "$tmp"; error "dpkg installation failed."; return 1; }
  fi
  rm -rf "$tmp"

  if ! have cloudflared; then
    error "cloudflared command not found after installation."
    return 1
  fi

  cloudflared --version
  success "cloudflared installed at $(cloudflared_path)."
}

cloudflare_login() {
  have cloudflared || cloudflared_package_install || return 1
  info "Cloudflare login generates a one-time URL to authorize this machine."
  warn "Open the link in your browser and authorize your domain. Keep cert.pem private."
  cloudflared tunnel login
}

cloudflare_list() {
  have cloudflared || { warn "Install cloudflared first (option 1)."; return 1; }
  cloudflared tunnel list
}

cloudflare_token_service() {
  need_root || return 1
  have cloudflared || cloudflared_package_install || return 1
  info "Paste your Cloudflare Zero Trust Tunnel Token (from dash.teams.cloudflare.com)."
  info "Input is hidden for security."
  local token
  token="$(read_secret 'Tunnel Token: ')"
  if [[ -z "$token" ]]; then
    warn "Empty token; cancelled."
    return 1
  fi
  # Strip optional prefix if user pasted full 'cloudflared service install <token>'
  token="${token#cloudflared service install }"
  token="${token#sudo cloudflared service install }"

  if systemctl list-unit-files cloudflared.service --no-legend 2>/dev/null | grep -q '^cloudflared\.service'; then
    warn "Existing cloudflared.service detected. Reinstalling with new token..."
    cloudflared service uninstall 2>/dev/null || true
  fi

  cloudflared service install "$token" || {
    unset token
    error "Failed to install cloudflared token service."
    return 1
  }
  unset token
  systemctl enable --now cloudflared
  systemctl status cloudflared --no-pager || true
  success "Cloudflare Zero Trust token tunnel is installed and running."
}

cloudflare_create() {
  have cloudflared || cloudflared_package_install || return 1
  if [[ ! -f /root/.cloudflared/cert.pem && ! -f "${HOME:-/root}/.cloudflared/cert.pem" ]]; then
    warn "No Cloudflare cert.pem found. Login may be required first."
    if ask_yes_no "Run Cloudflare login now?"; then
      cloudflare_login || return 1
    else
      return 0
    fi
  fi
  local name
  read -r -p "New tunnel name: " name
  valid_name "$name" || { error "Invalid name. Use letters, digits, dot, underscore or dash."; return 1; }
  cloudflared tunnel create "$name" || return 1
  success "Tunnel '${name}' created."
  info "Next: route a DNS hostname (option 8) or configure ~/.cloudflared/config.yml."
}

cloudflare_route_dns() {
  have cloudflared || { warn "Install cloudflared first."; return 1; }
  local name hostname
  read -r -p "Tunnel name or UUID: " name
  [[ -n "$name" ]] || { warn "Cancelled."; return 0; }
  read -r -p "Hostname (example: mc.example.com): " hostname
  valid_domain "$hostname" || { error "Enter a valid hostname (example: app.example.com)."; return 1; }
  cloudflared tunnel route dns "$name" "$hostname"
}

cloudflare_service_start() {
  need_root || return 1
  have cloudflared || { warn "Install cloudflared first."; return 1; }
  local name
  read -r -p "Tunnel name or UUID to run: " name
  [[ -n "$name" ]] || return 0
  if ! valid_name "$name" && [[ ! "$name" =~ ^[0-9a-fA-F-]{36}$ ]]; then
    error "Invalid tunnel name/UUID."
    return 1
  fi

  local cf_bin unit path
  cf_bin="$(cloudflared_path)"
  unit="${CLOUDFLARED_SERVICE_PREFIX}${name}.service"
  path="${SYSTEMD_DIR}/${unit}"

  if [[ -e "$path" ]]; then
    systemctl start "$unit"
    systemctl status "$unit" --no-pager || true
    return 0
  fi

  cat > "$path" <<EOF
[Unit]
Description=Aditya Linux Toolkit Cloudflare Tunnel (${name})
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
ExecStart=${cf_bin} tunnel run ${name}
Restart=on-failure
RestartSec=5s
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now "$unit"
  systemctl status "$unit" --no-pager || true
  success "Tunnel service started: ${unit}"
}

cloudflare_service_stop() {
  need_root || return 1
  local name unit
  read -r -p "Tunnel name (or 'cloudflared' for token service): " name
  [[ -n "$name" ]] || return 0
  if [[ "$name" == "cloudflared" ]]; then
    systemctl disable --now cloudflared 2>/dev/null || true
    success "Stopped cloudflared token service."
    return 0
  fi
  valid_name "$name" || { error "Invalid tunnel name."; return 1; }
  unit="${CLOUDFLARED_SERVICE_PREFIX}${name}.service"
  if systemctl list-unit-files "$unit" --no-legend 2>/dev/null | grep -q "$unit"; then
    systemctl disable --now "$unit" || true
    rm -f "${SYSTEMD_DIR}/${unit}"
    systemctl daemon-reload
    success "Stopped and removed service ${unit}."
  else
    warn "No toolkit-managed service found for '${name}'."
  fi
}

cloudflare_status() {
  echo "${BOLD}Cloudflared Binary:${RESET} $(cloudflared_path) $(badge_cmd cloudflared)"
  if have cloudflared; then
    cloudflared --version 2>/dev/null || true
  fi
  echo
  echo "${BOLD}Token Service (cloudflared.service):${RESET} $(badge_service cloudflared.service)"
  systemctl status cloudflared.service --no-pager 2>/dev/null | head -n 12 || true
  echo
  echo "${BOLD}Toolkit Tunnel Services:${RESET}"
  systemctl list-units "${CLOUDFLARED_SERVICE_PREFIX}*.service" --all --no-pager 2>/dev/null || true
}

cloudflare_delete() {
  have cloudflared || { warn "Install cloudflared first."; return 1; }
  local name unit
  read -r -p "Tunnel name or UUID to DELETE: " name
  [[ -n "$name" ]] || return 0
  warn "Deleting a tunnel permanently removes its Cloudflare tunnel configuration."
  ask_yes_no "Are you sure you want to delete '${name}'?" || return 0
  unit="${CLOUDFLARED_SERVICE_PREFIX}${name}.service"
  systemctl disable --now "$unit" 2>/dev/null || true
  rm -f "${SYSTEMD_DIR}/${unit}"
  systemctl daemon-reload
  cloudflared tunnel delete "$name"
  success "Delete completed for '${name}'."
}

cloudflare_menu() {
  while true; do
    banner
    echo "${BOLD}CLOUDFLARE TUNNEL MANAGER${RESET}  $(badge_cmd cloudflared)"
    echo " 1) Install / Update cloudflared (.deb)"
    echo " 2) Connect Tunnel via Dashboard Token (Recommended) $(badge_service cloudflared.service)"
    echo " 3) Login / authorize this machine (cert.pem)"
    echo " 4) Create local tunnel"
    echo " 5) List tunnels"
    echo " 6) Start local tunnel as systemd service"
    echo " 7) Stop tunnel service"
    echo " 8) Route DNS hostname to tunnel"
    echo " 9) Check Cloudflare status & services"
    echo "10) Delete tunnel"
    echo " 0) Back"
    line
    read -r -p "Select: " c
    case "$c" in
      1) run_action cloudflared_package_install; pause ;;
      2) run_action cloudflare_token_service; pause ;;
      3) run_action cloudflare_login; pause ;;
      4) run_action cloudflare_create; pause ;;
      5) run_action cloudflare_list; pause ;;
      6) run_action cloudflare_service_start; pause ;;
      7) run_action cloudflare_service_stop; pause ;;
      8) run_action cloudflare_route_dns; pause ;;
      9) run_action cloudflare_status; pause ;;
      10) run_action cloudflare_delete; pause ;;
      0) return 0 ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

# --------------------------------- Playit.gg --------------------------------

playit_install_fallback() {
  need_root || return 1
  warn "Fallback installer will execute: bash <(curl -s ${PLAYIT_FALLBACK_URL})"
  info "Use this if the primary Playit binary release fails on your system."
  if ! ask_yes_no "Run the Playit fallback installer now?"; then
    warn "Fallback cancelled."
    return 0
  fi

  info "Running Playit fallback installer..."
  bash <(curl -s "$PLAYIT_FALLBACK_URL") || {
    error "Playit fallback installer failed."
    return 1
  }
  success "Playit fallback installer completed."
}

playit_install_binary() {
  need_root || return 1
  local playit_arch url tmp bin_tmp
  case "$ARCH" in
    amd64) playit_arch="amd64" ;;
    arm64) playit_arch="aarch64" ;;
  esac

  url="https://github.com/playit-cloud/playit-agent/releases/download/${PLAYIT_VERSION}/playit-linux-${playit_arch}"
  tmp="$(mktemp -d)"
  bin_tmp="${tmp}/playit-linux-${playit_arch}"

  info "Downloading Playit Agent (${PLAYIT_VERSION}) for ${ARCH}..."
  info "Source: ${url}"

  local downloaded=0
  if have wget; then
    if wget -q --show-progress -O "$bin_tmp" "$url"; then
      downloaded=1
    fi
  fi
  if [[ "$downloaded" -eq 0 ]] && have curl; then
    if curl -fL --retry 3 --connect-timeout 20 -o "$bin_tmp" "$url"; then
      downloaded=1
    fi
  fi

  if [[ "$downloaded" -eq 0 || ! -s "$bin_tmp" ]]; then
    rm -rf "$tmp"
    error "Primary Playit binary download failed."
    if ask_yes_no "Try the fallback Playit installer instead?"; then
      playit_install_fallback
      return $?
    fi
    return 1
  fi

  chmod +x "$bin_tmp"
  install -o root -g root -m 0755 "$bin_tmp" "$PLAYIT_BIN"
  rm -rf "$tmp"

  if ! "$PLAYIT_BIN" --version >/dev/null 2>&1 && ! "$PLAYIT_BIN" --help >/dev/null 2>&1; then
    error "Downloaded Playit binary failed to execute on this system."
    if ask_yes_no "Run the fallback Playit installer instead?"; then
      playit_install_fallback
      return $?
    fi
    return 1
  fi

  success "Playit installed at ${PLAYIT_BIN}."
  info "Version: $("$PLAYIT_BIN" --version 2>/dev/null || echo "${PLAYIT_VERSION}")"
  echo
  info "Next steps:"
  echo "  - Run option 4 (Run Playit interactively) to get your claim URL and link your account."
  echo "  - Or run option 5 (Start Playit as background systemd service) to keep tunnels alive 24/7."
}

playit_install_apt() {
  need_root || return 1
  info "Installing Playit via official packages.playit.gg repository..."
  curl -SsL https://playit-cloud.github.io/ppa/key.gpg | gpg --dearmor --yes -o /etc/apt/trusted.gpg.d/playit.gpg || {
    error "Failed to add Playit GPG key."
    return 1
  }
  echo "deb [signed-by=/etc/apt/trusted.gpg.d/playit.gpg] https://playit-cloud.github.io/ppa/data ./" \
    > /etc/apt/sources.list.d/playit-cloud.list
  apt_update || return 1
  apt_install playit || {
    error "APT Playit install failed."
    return 1
  }
  success "Playit installed from official APT repository."
}

playit_run_interactive() {
  local bin
  bin="$(playit_path)"
  if [[ ! -x "$bin" ]] && ! have playit; then
    warn "Playit is not installed yet."
    if ask_yes_no "Install Playit binary now?"; then
      playit_install_binary || return 1
      bin="$(playit_path)"
    else
      return 0
    fi
  fi

  info "Starting Playit interactively. Copy the claim URL if prompted."
  info "Press Ctrl+C when finished to return to ${APP_NAME}."
  line
  trap ':' INT
  "$bin" || true
  trap - INT
  echo
  info "Returned from Playit interactive session."
}

playit_service_setup() {
  need_root || return 1
  local bin
  bin="$(playit_path)"
  if [[ ! -x "$bin" ]] && ! have playit; then
    error "Playit binary not found. Install Playit first (option 1)."
    return 1
  fi

  cat > "${SYSTEMD_DIR}/${PLAYIT_SERVICE}" <<EOF
[Unit]
Description=Playit.gg Tunnel Agent (Aditya Linux Toolkit)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
ExecStart=${bin}
Restart=on-failure
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now "$PLAYIT_SERVICE"
  success "Playit background service started (${PLAYIT_SERVICE})."
  info "View claim link / logs anytime with: journalctl -u playit -f"
}

playit_service_stop() {
  need_root || return 1
  if systemctl list-unit-files "$PLAYIT_SERVICE" --no-legend 2>/dev/null | grep -q "$PLAYIT_SERVICE"; then
    systemctl stop "$PLAYIT_SERVICE" || true
    success "Playit service stopped."
  else
    warn "Playit systemd service is not configured."
  fi
}

playit_logs() {
  if systemctl list-unit-files "$PLAYIT_SERVICE" --no-legend 2>/dev/null | grep -q "$PLAYIT_SERVICE"; then
    journalctl -u "$PLAYIT_SERVICE" -n 80 --no-pager || true
  else
    warn "Playit systemd service is not configured yet."
  fi
}

playit_uninstall() {
  need_root || return 1
  if ! ask_yes_no "Stop Playit service and remove Playit binary?"; then
    return 0
  fi
  systemctl disable --now "$PLAYIT_SERVICE" 2>/dev/null || true
  rm -f "${SYSTEMD_DIR}/${PLAYIT_SERVICE}" "$PLAYIT_BIN"
  systemctl daemon-reload
  success "Playit removed."
}

playit_menu() {
  while true; do
    banner
    echo "${BOLD}PLAYIT.GG TUNNEL MANAGER${RESET}  $(badge_cmd playit) $(badge_service "$PLAYIT_SERVICE")"
    echo " 1) Install Playit binary (${PLAYIT_VERSION} - Recommended)"
    echo " 2) Fallback Playit installer (JishnuTheGamer script)"
    echo " 3) Install Playit via Official APT repo"
    echo " 4) Run Playit interactively (get claim link / test)"
    echo " 5) Start / enable Playit background service (24/7)"
    echo " 6) Stop Playit background service"
    echo " 7) View Playit service status & logs"
    echo " 8) Uninstall Playit"
    echo " 0) Back"
    line
    read -r -p "Select: " c
    case "$c" in
      1) run_action playit_install_binary; pause ;;
      2) run_action playit_install_fallback; pause ;;
      3) run_action playit_install_apt; pause ;;
      4) run_action playit_run_interactive; pause ;;
      5) run_action playit_service_setup; pause ;;
      6) run_action playit_service_stop; pause ;;
      7)
        systemctl status "$PLAYIT_SERVICE" --no-pager 2>/dev/null || true
        echo
        playit_logs
        pause
        ;;
      8) run_action playit_uninstall; pause ;;
      0) return 0 ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

# -------------------------------- Tailscale ---------------------------------

install_tailscale() {
  need_root || return 1
  info "Installing Tailscale from official package repository..."
  local tmp_ts
  tmp_ts="$(mktemp)"
  curl -fsSL https://tailscale.com/install.sh -o "$tmp_ts" || { rm -f "$tmp_ts"; error "Failed to download Tailscale installer."; return 1; }
  bash "$tmp_ts" || { rm -f "$tmp_ts"; error "Tailscale installation failed."; return 1; }
  rm -f "$tmp_ts"
  systemctl enable --now tailscaled
  success "Tailscale installed."

  if ask_yes_no "Connect this machine to your tailnet now?"; then
    if ask_yes_no "Use an authentication key? (No = browser login URL)"; then
      local key
      key="$(read_secret 'Paste Tailscale auth key (input hidden): ')"
      if [[ -z "$key" ]]; then
        warn "Empty key; cancelled."
        return 0
      fi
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
    echo "${BOLD}TAILSCALE MANAGER${RESET}  $(badge_cmd tailscale) $(badge_service tailscaled.service)"
    echo " 1) Install and optionally authenticate"
    echo " 2) Status"
    echo " 3) Connect / login"
    echo " 4) Disconnect this machine"
    echo " 5) Show Tailscale IP addresses"
    echo " 0) Back"
    line
    read -r -p "Select: " c
    case "$c" in
      1) run_action install_tailscale; pause ;;
      2) have tailscale && tailscale status || warn "Tailscale is not installed."; pause ;;
      3) have tailscale && tailscale up --accept-dns=false || warn "Install Tailscale first."; pause ;;
      4) have tailscale && ask_yes_no "Disconnect this device from Tailscale?" && tailscale down; pause ;;
      5) have tailscale && { tailscale ip -4 2>/dev/null || true; tailscale ip -6 2>/dev/null || true; } || warn "Install Tailscale first."; pause ;;
      0) return 0 ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

# -------------------------------- LocaltoNet --------------------------------

localtonet_menu() {
  banner
  echo "${BOLD}LOCALTONET HELPER${RESET}  $(badge_cmd localtonet)"
  echo "LocaltoNet binaries are distributed directly from their dashboard."
  echo
  echo " 1) Show download instructions"
  echo " 2) Check for existing localtonet executable"
  echo " 0) Back"
  read -r -p "Select: " c
  case "$c" in
    1) info "Visit https://localtonet.com/download and pick Linux (${ARCH})." ;;
    2) if have localtonet; then localtonet --version 2>/dev/null || command -v localtonet; else warn "localtonet is not installed."; fi ;;
    0) return 0 ;;
    *) warn "Invalid selection." ;;
  esac
  pause
}

# ------------------------------- Network Tools ------------------------------

dns_diagnostics() {
  local domain
  read -r -p "Domain to check (example.com): " domain
  valid_domain "$domain" || { error "Invalid domain."; return 1; }
  echo
  echo "${BOLD}A records:${RESET}";    dig +short A "$domain" || true
  echo "${BOLD}AAAA records:${RESET}"; dig +short AAAA "$domain" || true
  echo "${BOLD}MX records:${RESET}";   dig +short MX "$domain" || true
  echo "${BOLD}NS records:${RESET}";   dig +short NS "$domain" || true
  echo "${BOLD}TXT records:${RESET}";  dig +short TXT "$domain" || true
  echo "${BOLD}Resolver:${RESET}"
  resolvectl status 2>/dev/null | head -n 20 || cat /etc/resolv.conf
}

network_diagnostics() {
  echo "${BOLD}Interfaces${RESET}"; ip -brief address
  echo; echo "${BOLD}Routes${RESET}"; ip route
  echo; echo "${BOLD}Listening sockets${RESET}"; ss -tulpen 2>/dev/null | head -n 40 || ss -tuln | head -n 40
  echo; echo "${BOLD}Connectivity${RESET}"
  ping -c 2 -W 2 1.1.1.1 || true
  ping -c 2 -W 2 cloudflare.com || true
}

ssl_diagnostics() {
  local domain
  read -r -p "Domain to inspect: " domain
  valid_domain "$domain" || { error "Invalid domain."; return 1; }
  echo | openssl s_client -servername "$domain" -connect "${domain}:443" 2>/dev/null |
    openssl x509 -noout -subject -issuer -dates -ext subjectAltName 2>/dev/null ||
    warn "Could not retrieve a TLS certificate from ${domain}:443."
}

network_menu() {
  while true; do
    banner
    echo "${BOLD}NETWORK & DNS TOOLS${RESET}"
    echo " 1) DNS diagnostics"
    echo " 2) Network interfaces, routes & listening ports"
    echo " 3) SSL/TLS certificate diagnostics"
    echo " 4) LocaltoNet helper"
    echo " 0) Back"
    line
    read -r -p "Select: " c
    case "$c" in
      1) run_action dns_diagnostics; pause ;;
      2) run_action network_diagnostics; pause ;;
      3) run_action ssl_diagnostics; pause ;;
      4) localtonet_menu ;;
      0) return 0 ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

# ----------------------------- Security / SSH -------------------------------

install_ufw() {
  need_root || return 1
  apt_install ufw || return 1
  success "UFW installed. It has NOT been enabled yet."
}

install_fail2ban() {
  need_root || return 1
  apt_install fail2ban || return 1
  systemctl enable --now fail2ban
  success "Fail2ban installed and started."
}

security_menu() {
  while true; do
    banner
    echo "${BOLD}SECURITY TOOLS${RESET}  UFW: $(badge_cmd ufw)  Fail2ban: $(badge_service fail2ban.service)"
    echo " 1) Install UFW"
    echo " 2) UFW status"
    echo " 3) Enable UFW (with automatic SSH port safety rule)"
    echo " 4) Install & start Fail2ban"
    echo " 5) Fail2ban status"
    echo " 6) Backup & validate SSH config (/etc/ssh/sshd_config)"
    echo " 0) Back"
    line
    read -r -p "Select: " c
    case "$c" in
      1) run_action install_ufw; pause ;;
      2) ufw status verbose 2>/dev/null || warn "UFW not installed."; pause ;;
      3)
        need_root || { pause; continue; }
        have ufw || apt_install ufw || { pause; continue; }
        local sshport
        sshport="$(sshd -T 2>/dev/null | awk '$1=="port"{print $2; exit}')"
        sshport="${sshport:-22}"
        warn "Allowing SSH on TCP port ${sshport} before enabling UFW."
        ufw allow "${sshport}/tcp"
        ufw allow OpenSSH 2>/dev/null || true
        if ask_yes_no "Enable UFW now? Keep your current SSH session open to verify."; then
          ufw --force enable
          ufw status verbose
        fi
        pause
        ;;
      4) run_action install_fail2ban; pause ;;
      5) fail2ban-client status 2>/dev/null || warn "Fail2ban is not active."; pause ;;
      6)
        need_root || { pause; continue; }
        mkdir -p "${BACKUP_DIR}/ssh"
        cp -a /etc/ssh/sshd_config "${BACKUP_DIR}/ssh/sshd_config.$(date +%Y%m%d-%H%M%S).bak"
        if sshd -t; then
          success "SSH config syntax is valid. Backup saved in ${BACKUP_DIR}/ssh."
        else
          error "SSH config syntax check failed."
        fi
        pause
        ;;
      0) return 0 ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

# ---------------------------- Pterodactyl Wings -----------------------------

install_wings_binary() {
  need_root || return 1
  local url tmp
  case "$ARCH" in
    amd64) url="https://github.com/pterodactyl/wings/releases/latest/download/wings_linux_amd64" ;;
    arm64) url="https://github.com/pterodactyl/wings/releases/latest/download/wings_linux_arm64" ;;
  esac
  tmp="$(mktemp)"
  info "Downloading latest Pterodactyl Wings binary for ${ARCH}..."
  if ! curl -fL --retry 3 --connect-timeout 20 -o "$tmp" "$url"; then
    rm -f "$tmp"
    error "Failed to download Wings binary."
    return 1
  fi
  install -o root -g root -m 0755 "$tmp" "$WINGS_BIN"
  rm -f "$tmp"
  "$WINGS_BIN" --version 2>/dev/null || "$WINGS_BIN" version 2>/dev/null || true
  success "Wings binary installed at ${WINGS_BIN}."
}

wings_setup_service() {
  need_root || return 1
  if [[ ! -x "$WINGS_BIN" ]]; then
    warn "Install Wings binary first (option 1)."
    return 1
  fi
  mkdir -p /etc/pterodactyl
  if [[ ! -s "$WINGS_CONFIG" ]]; then
    warn "Wings config.yml is missing at ${WINGS_CONFIG}."
    echo "Generate node config from your Pterodactyl Panel and save it to ${WINGS_CONFIG}."
    ask_yes_no "Create systemd service anyway?" || return 0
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
RuntimeDirectory=wings
RuntimeDirectoryMode=0755
PIDFile=/run/wings/daemon.pid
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
  if [[ -s "$WINGS_CONFIG" ]]; then
    systemctl restart wings
    success "Wings systemd service configured and started."
  else
    warn "Service enabled but not started because ${WINGS_CONFIG} is missing."
  fi
}

wings_menu() {
  while true; do
    banner
    echo "${BOLD}PTERODACTYL WINGS MANAGER${RESET}  $(badge_cmd wings) $(badge_service wings.service)"
    echo " 1) Install / update Wings binary"
    echo " 2) Install Docker prerequisite $(badge_cmd docker)"
    echo " 3) Configure / enable Wings systemd service"
    echo " 4) Start Wings"
    echo " 5) Stop Wings"
    echo " 6) Restart Wings"
    echo " 7) Wings status"
    echo " 8) View Wings logs"
    echo " 9) Check Wings config.yml"
    echo "10) Uninstall Wings service and binary"
    echo " 0) Back"
    line
    read -r -p "Select: " c
    case "$c" in
      1) run_action install_wings_binary; pause ;;
      2) run_action install_docker; pause ;;
      3) run_action wings_setup_service; pause ;;
      4) systemctl start wings || true; pause ;;
      5) systemctl stop wings || true; pause ;;
      6) systemctl restart wings || true; pause ;;
      7) systemctl status wings --no-pager || true; pause ;;
      8) journalctl -u wings -n 100 --no-pager || true; pause ;;
      9) if [[ -s "$WINGS_CONFIG" ]]; then success "Config file exists: ${WINGS_CONFIG}"; else warn "Missing or empty: ${WINGS_CONFIG}"; fi; pause ;;
      10)
        warn "This removes the Wings service and binary (not your containers or Panel data)."
        if ask_yes_no "Uninstall Wings service and binary?"; then
          systemctl disable --now wings 2>/dev/null || true
          rm -f "$WINGS_SERVICE" "$WINGS_BIN"
          systemctl daemon-reload
          success "Wings service and binary removed."
        fi
        pause
        ;;
      0) return 0 ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

# ------------------------------ Backup / Restore ----------------------------

backup_collect_paths() {
  local -a candidates=(
    "etc/ssh" "etc/cloudflared" "root/.cloudflared"
    "etc/pterodactyl" "etc/ufw" "etc/fail2ban" "etc/systemd/system"
  )
  local p
  for p in "${candidates[@]}"; do
    [[ -e "/${p}" ]] && printf '%s\n' "$p"
  done
}

backup_create() {
  need_root || return 1
  mkdir -p "$BACKUP_DIR"
  local stamp archive
  stamp="$(date +%Y%m%d-%H%M%S)"
  archive="${BACKUP_DIR}/system-config-${stamp}.tar.gz"

  local -a targets=()
  while IFS= read -r line_path; do
    targets+=("$line_path")
  done < <(backup_collect_paths)

  if ((${#targets[@]} == 0)); then
    warn "No target configuration directories found to back up."
    return 1
  fi

  info "Backing up ${#targets[@]} configuration directories..."
  if ! tar --ignore-failed-read -czpf "$archive" -C / "${targets[@]}" 2>"${LOG_DIR}/backup-${stamp}.warnings"; then
    error "Backup failed. Check ${LOG_DIR}/backup-${stamp}.warnings"
    return 1
  fi
  chmod 600 "$archive"
  success "Backup created: ${archive}"
  warn "Archive may contain keys/tokens. Keep ${BACKUP_DIR} secure."
}

backup_restore() {
  need_root || return 1
  shopt -s nullglob
  local files=("$BACKUP_DIR"/*.tar.gz)
  shopt -u nullglob
  if ((${#files[@]} == 0)); then
    warn "No backups found in ${BACKUP_DIR}."
    return 0
  fi

  echo "Available backups:"
  local i=1 f
  for f in "${files[@]}"; do
    printf ' %d) %s (%s)\n' "$i" "$(basename "$f")" "$(du -h "$f" | awk '{print $1}')"
    i=$((i + 1))
  done

  read -r -p "Choose backup number: " choice
  if [[ ! "$choice" =~ ^[0-9]+$ ]] || ((choice < 1 || choice > ${#files[@]})); then
    error "Invalid selection."
    return 1
  fi

  local archive="${files[$((choice - 1))]}"
  echo "Selected: ${archive}"
  warn "Restore overwrites matching files. A safety snapshot will be created first."
  ask_yes_no "Continue with restore?" || return 0

  local -a targets=()
  while IFS= read -r line_path; do
    targets+=("$line_path")
  done < <(backup_collect_paths)

  if ((${#targets[@]} > 0)); then
    local pre="${BACKUP_DIR}/pre-restore-$(date +%Y%m%d-%H%M%S).tar.gz"
    tar --ignore-failed-read -czpf "$pre" -C / "${targets[@]}" 2>/dev/null || true
  fi

  tar -xzpf "$archive" -C / || { error "Restore failed."; return 1; }
  systemctl daemon-reload
  success "Restore completed."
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
    line
    read -r -p "Select: " c
    case "$c" in
      1) run_action backup_create; pause ;;
      2) ls -lh "$BACKUP_DIR" 2>/dev/null || warn "Backup directory is empty."; pause ;;
      3) run_action backup_restore; pause ;;
      4) du -sh "$BACKUP_DIR" 2>/dev/null || true; pause ;;
      0) return 0 ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

# ---------------------------- Server Diagnostics ----------------------------

vps_diagnostics() {
  banner
  echo "${BOLD}VPS FULL DIAGNOSTICS${RESET}"
  echo "Hostname:     $(hostname)"
  echo "Uptime:       $(get_uptime_summary)"
  echo "Kernel:       $(uname -r)"
  echo "OS:           ${PRETTY_NAME}"
  echo "Architecture: ${ARCH}"
  echo
  echo "${BOLD}CPU:${RESET}"
  lscpu 2>/dev/null | grep -E 'Model name|CPU\(s\)|Architecture' | head -n 5 || true
  echo
  echo "${BOLD}Memory:${RESET}"
  free -h
  echo
  echo "${BOLD}Disks:${RESET}"
  df -hT -x tmpfs -x devtmpfs
  echo
  echo "${BOLD}Top CPU Processes:${RESET}"
  ps -eo pid,comm,%cpu,%mem --sort=-%cpu | head -n 12
}

installed_overview() {
  banner
  echo "${BOLD}INSTALLED TOOLS & SERVICES OVERVIEW${RESET}"
  printf ' %-22s %s\n' "cloudflared:"    "$(badge_cmd cloudflared)"
  printf ' %-22s %s\n' "playit:"         "$(badge_cmd playit) $(badge_service "$PLAYIT_SERVICE")"
  printf ' %-22s %s\n' "tailscale:"      "$(badge_cmd tailscale) $(badge_service tailscaled.service)"
  printf ' %-22s %s\n' "docker:"         "$(badge_cmd docker) $(badge_service docker.service)"
  printf ' %-22s %s\n' "wings:"          "$(badge_cmd wings) $(badge_service wings.service)"
  printf ' %-22s %s\n' "ufw:"            "$(badge_cmd ufw)"
  printf ' %-22s %s\n' "fail2ban:"       "$(badge_cmd fail2ban-client) $(badge_service fail2ban.service)"
  printf ' %-22s %s\n' "python3:"        "$(badge_cmd python3)"
  printf ' %-22s %s\n' "node:"           "$(badge_cmd node)"
  printf ' %-22s %s\n' "java:"           "$(badge_cmd java)"
  printf ' %-22s %s\n' "mariadb:"        "$(badge_cmd mariadb) $(badge_service mariadb.service)"
  printf ' %-22s %s\n' "postgresql:"     "$(badge_cmd psql) $(badge_service postgresql.service)"
  printf ' %-22s %s\n' "redis-server:"   "$(badge_cmd redis-server) $(badge_service redis-server.service)"
  printf ' %-22s %s\n' "fastfetch:"      "$(badge_cmd fastfetch)"
  printf ' %-22s %s\n' "btop / htop:"    "$(badge_cmd btop) / $(badge_cmd htop)"
  printf ' %-22s %s\n' "git / gh:"       "$(badge_cmd git) / $(badge_cmd gh)"
  line
}

monitor_menu() {
  while true; do
    banner
    echo "${BOLD}MONITORING${RESET}"
    echo " 1) CPU / RAM / disk summary"
    echo " 2) Live btop $(badge_cmd btop)"
    echo " 3) Live htop $(badge_cmd htop)"
    echo " 4) Disk usage by top-level directory"
    echo " 0) Back"
    line
    read -r -p "Select: " c
    case "$c" in
      1) free -h; echo; df -hT -x tmpfs -x devtmpfs; echo; uptime; pause ;;
      2) if have btop; then trap ':' INT; btop || true; trap - INT; else warn "Install btop first (Utilities menu)."; pause; fi ;;
      3) if have htop; then trap ':' INT; htop || true; trap - INT; else warn "Install htop first (Utilities menu)."; pause; fi ;;
      4) du -xhd1 / 2>/dev/null | sort -h | tail -n 20; pause ;;
      0) return 0 ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

logs_menu() {
  local ssh_unit="ssh"
  systemctl list-unit-files sshd.service --no-legend 2>/dev/null | grep -q '^sshd\.service' && ssh_unit="sshd"

  while true; do
    banner
    echo "${BOLD}LOG VIEWER${RESET}"
    echo " 1) Toolkit log (${LOG_FILE})"
    echo " 2) System journal (last 100 lines)"
    echo " 3) SSH service log (${ssh_unit})"
    echo " 4) Docker service log"
    echo " 5) Wings service log"
    echo " 6) Playit service log"
    echo " 7) Cloudflared service log"
    echo " 0) Back"
    line
    read -r -p "Select: " c
    case "$c" in
      1) tail -n 150 "$LOG_FILE" 2>/dev/null || warn "No log file yet."; pause ;;
      2) journalctl -n 100 --no-pager || true; pause ;;
      3) journalctl -u "$ssh_unit" -n 100 --no-pager || true; pause ;;
      4) journalctl -u docker -n 100 --no-pager || true; pause ;;
      5) journalctl -u wings -n 100 --no-pager || true; pause ;;
      6) journalctl -u "$PLAYIT_SERVICE" -n 100 --no-pager || true; pause ;;
      7) journalctl -u cloudflared -n 100 --no-pager || true; pause ;;
      0) return 0 ;;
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
    line
    read -r -p "Select: " c
    case "$c" in
      1) systemctl list-units --type=service --state=running --no-pager; pause ;;
      2|3|4|5|6|7)
        read -r -p "Service name (example: docker, playit, cloudflared): " svc
        if [[ ! "$svc" =~ ^[A-Za-z0-9_.@:-]+$ ]]; then
          error "Invalid service name."
          pause
          continue
        fi
        case "$c" in
          2) systemctl status "$svc" --no-pager || true ;;
          3) systemctl start "$svc" && success "Started ${svc}." ;;
          4) ask_yes_no "Stop ${svc}?" && systemctl stop "$svc" && success "Stopped ${svc}." ;;
          5) ask_yes_no "Restart ${svc}?" && systemctl restart "$svc" && success "Restarted ${svc}." ;;
          6) systemctl enable "$svc" && success "Enabled ${svc}." ;;
          7) ask_yes_no "Disable ${svc} at boot?" && systemctl disable "$svc" && success "Disabled ${svc}." ;;
        esac
        pause
        ;;
      0) return 0 ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

# --------------------------- RDP & Cleanup ----------------------------------

rdp_diagnostics() {
  echo "RDP diagnostics (read-only):"
  echo
  if have xrdp; then systemctl status xrdp --no-pager || true; else info "xrdp is not installed."; fi
  echo
  ss -lntp 2>/dev/null | grep -E ':(3389|3390)\b' || info "No listener detected on ports 3389/3390."
}

system_cleanup() {
  need_root || return 1
  warn "Removes cached APT packages and unused dependencies (keeps user files intact)."
  ask_yes_no "Run apt cleanup?" || return 0
  apt-get autoremove -y
  apt-get clean
  success "Package cleanup completed."
}

# --------------------------- Submenus & Bulk --------------------------------

confirm_install() {
  local label="$1" fn="$2"
  echo
  printf '%sInstall: %s?%s\n' "$BOLD" "$label" "$RESET"
  if ask_yes_no "Continue"; then
    run_action "$fn"
  else
    info "Skipped: ${label}"
  fi
}

bulk_install() {
  banner
  echo "${BOLD}BULK INSTALLATION${RESET}"
  echo "You will be asked to confirm each tool individually."
  local -a labels=(
    "Fastfetch" "btop and htop" "Git and GitHub CLI" "Python and pip"
    "Node.js" "Java OpenJDK" "FFmpeg" "Nano and Vim"
    "Docker and Docker Compose" "MariaDB" "PostgreSQL" "Redis"
    "UFW" "Fail2ban" "Cloudflared (.deb)" "Playit.gg Agent" "Tailscale"
  )
  local -a funcs=(
    install_fastfetch install_monitor install_git_tools install_python
    install_node install_java install_ffmpeg install_editors
    install_docker install_mariadb install_postgres install_redis
    install_ufw install_fail2ban cloudflared_package_install
    playit_install_binary install_tailscale
  )
  local i
  for i in "${!labels[@]}"; do
    confirm_install "${labels[$i]}" "${funcs[$i]}"
  done
  success "Bulk installation finished."
}

programming_menu() {
  while true; do
    banner
    echo "${BOLD}PROGRAMMING ENVIRONMENTS${RESET}"
    echo " 1) Python / pip / venv $(badge_cmd python3)"
    echo " 2) Node.js / npm $(badge_cmd node)"
    echo " 3) Java OpenJDK $(badge_cmd java)"
    echo " 4) FFmpeg $(badge_cmd ffmpeg)"
    echo " 0) Back"
    line
    read -r -p "Select: " c
    case "$c" in
      1) run_action install_python; pause ;;
      2) run_action install_node; pause ;;
      3) run_action install_java; pause ;;
      4) run_action install_ffmpeg; pause ;;
      0) return 0 ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

database_menu() {
  while true; do
    banner
    echo "${BOLD}DATABASE INSTALLERS${RESET}"
    echo " 1) MariaDB $(badge_cmd mariadb)"
    echo " 2) PostgreSQL $(badge_cmd psql)"
    echo " 3) Redis $(badge_cmd redis-server)"
    echo " 0) Back"
    line
    read -r -p "Select: " c
    case "$c" in
      1) confirm_install "MariaDB" install_mariadb; pause ;;
      2) confirm_install "PostgreSQL" install_postgres; pause ;;
      3) confirm_install "Redis" install_redis; pause ;;
      0) return 0 ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

utilities_menu() {
  while true; do
    banner
    echo "${BOLD}LINUX UTILITIES${RESET}"
    echo " 1) Fastfetch $(badge_cmd fastfetch)"
    echo " 2) btop / htop $(badge_cmd btop)"
    echo " 3) Git / GitHub CLI $(badge_cmd gh)"
    echo " 4) Nano / Vim $(badge_cmd vim)"
    echo " 0) Back"
    line
    read -r -p "Select: " c
    case "$c" in
      1) run_action install_fastfetch; pause ;;
      2) run_action install_monitor; pause ;;
      3) run_action install_git_tools; pause ;;
      4) run_action install_editors; pause ;;
      0) return 0 ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

main_menu() {
  while true; do
    banner
    echo "${BOLD}MAIN MENU${RESET}"
    echo "  1) Cloudflare Tunnel Manager     $(badge_cmd cloudflared)"
    echo "  2) Playit.gg Tunnel Manager      $(badge_cmd playit)"
    echo "  3) Tailscale Manager             $(badge_cmd tailscale)"
    echo "  4) Network & DNS Diagnostics"
    echo "  5) Programming Environments      (Python / Node / Java / FFmpeg)"
    echo "  6) Linux Utilities               (Fastfetch / btop / Git / gh / Vim)"
    echo "  7) Docker & Compose              $(badge_cmd docker)"
    echo "  8) Database Installers           (MariaDB / PostgreSQL / Redis)"
    echo "  9) Security                      (UFW / Fail2ban / SSH)"
    echo " 10) Pterodactyl Wings Manager     $(badge_cmd wings)"
    echo " 11) VPS Full Diagnostics"
    echo " 12) Installed Tools & Services Overview"
    echo " 13) Backup & Restore"
    echo " 14) Service Manager"
    echo " 15) Log Viewer"
    echo " 16) Monitoring                    (CPU / RAM / Disk / btop)"
    echo " 17) RDP Diagnostics"
    echo " 18) System Cleanup"
    echo " 19) Bulk Install                  (confirm each tool)"
    echo " 20) Refresh Base Dependencies"
    echo "  0) Exit"
    line
    read -r -p "Select an option: " choice
    case "$choice" in
      1)  cloudflare_menu ;;
      2)  playit_menu ;;
      3)  tailscale_menu ;;
      4)  network_menu ;;
      5)  programming_menu ;;
      6)  utilities_menu ;;
      7)  confirm_install "Docker and Docker Compose" install_docker; pause ;;
      8)  database_menu ;;
      9)  security_menu ;;
      10) wings_menu ;;
      11) run_action vps_diagnostics; pause ;;
      12) run_action installed_overview; pause ;;
      13) backup_menu ;;
      14) service_menu ;;
      15) logs_menu ;;
      16) monitor_menu ;;
      17) run_action rdp_diagnostics; pause ;;
      18) run_action system_cleanup; pause ;;
      19) bulk_install; pause ;;
      20) run_action base_dependencies; pause ;;
      0)  echo "Thank you for using ${APP_NAME} (Made by ${AUTHOR})."; exit 0 ;;
      *)  warn "Invalid selection."; pause ;;
    esac
  done
}

# ----------------------------------- CLI ------------------------------------

print_help() {
  cat <<EOF
${APP_NAME} v${APP_VERSION} - Made by ${AUTHOR}

Usage:
  sudo bash $0              Launch interactive toolkit menu
  bash $0 --version         Show version and author
  bash $0 --help            Show this help message
EOF
}

main() {
  case "${1:-}" in
    -h|--help)    print_help; exit 0 ;;
    -v|--version) echo "${APP_NAME} v${APP_VERSION} (Made by ${AUTHOR})"; exit 0 ;;
  esac

  detect_os || exit 1
  if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    if have sudo; then
      warn "Root privileges required. Elevating with sudo..."
      exec sudo bash "$0" "$@"
    fi
    need_root || exit 1
  fi

  init_state || exit 1
  ensure_dependencies_once || exit 1
  main_menu
}

main "$@"
