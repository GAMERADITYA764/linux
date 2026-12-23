#!/usr/bin/env bash
# =============================================================================
# Gamer_Aditya (v2.0.0)
# All-in-One Pterodactyl, Web & Tunnel Manager & VPS Administration Toolkit
# Made by gamer_aditya764
# Full support: Ubuntu 22.04/24.04, Debian 12/13. Basic tools: other Linux.
# =============================================================================

set -u
IFS=$'\n\t'
umask 022

APP_NAME="Gamer_Aditya"
APP_VERSION="2.0.0"
AUTHOR="gamer_aditya764"

STATE_DIR="/var/lib/aditya-linux-toolkit"
DEPS_STAMP="${STATE_DIR}/.deps_ready"
BACKUP_DIR="/var/backups/aditya-linux-toolkit"
LOG_DIR="/var/log/aditya-linux-toolkit"
LOG_FILE="${LOG_DIR}/toolkit.log"
SYSTEMD_DIR="/etc/systemd/system"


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
line()    { printf ' %s%s%s\n' "$DIM" "────────────────────────────────────────────────────" "$RESET"; }
pause()   { echo; read -r -p "${DIM}Press Enter to continue...${RESET}" _ || true; }

# Throw away extra Enter presses or pasted lines still waiting in the terminal.
flush_input() {
  [[ -t 0 ]] || return 0
  local _junk
  while read -r -t 0.05 _junk; do :; done
}

valid_email() { [[ "$1" =~ ^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$ ]]; }
valid_timezone() { [[ "$1" =~ ^[A-Za-z0-9_+/-]+$ ]]; }
valid_port() { [[ "$1" =~ ^[0-9]{1,5}$ ]] && ((10#$1 >= 1 && 10#$1 <= 65535)); }

# ask_value VARIABLE "Prompt" validator [default]
# Asks again on blank or wrong input. Type q to cancel.
ask_value() {
  local _var="$1" _prompt="$2" _check="$3" _def="${4:-}" _in
  flush_input
  while true; do
    read -r -p "${_prompt}: " _in || return 1
    _in="${_in//$'\e[200~'/}"; _in="${_in//$'\e[201~'/}"
    _in="${_in//[[:space:]]/}"
    [[ "$_check" == valid_domain ]] && { _in="${_in#http://}"; _in="${_in#https://}"; _in="${_in%%/*}"; }
    [[ -z "$_in" ]] && _in="$_def"
    [[ -z "$_in" ]] && continue
    [[ "$_in" == q ]] && return 1
    "$_check" "$_in" && break
    warn "That is not valid. Try again, or type q to cancel."
  done
  printf -v "$_var" '%s' "$_in"
}

ask_yes_no() {
  local prompt="$1" answer
  flush_input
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

# ----------------------- Init System & Service Helpers ----------------------

has_systemd() { [[ -d /run/systemd/system ]] && have systemctl; }

init_system() {
  if has_systemd; then echo "systemd"
  elif have rc-service && have rc-update; then echo "openrc"
  elif have service; then echo "sysv"
  else echo "none"; fi
}

daemon_runner_path() { printf '/usr/local/bin/gamer-%s-run' "$1"; }
daemon_ctl_path()    { printf '/usr/local/bin/gamer-%s-ctl' "$1"; }
daemon_pid_path()    { printf '/run/gamer-%s.pid' "$1"; }
daemon_log_path()    { printf '%s/%s.log' "$LOG_DIR" "$1"; }

daemon_is_running() {
  local name="$1" pidfile pid runner
  pidfile="$(daemon_pid_path "$name")"
  runner="$(daemon_runner_path "$name")"
  pid="$(cat "$pidfile" 2>/dev/null)" || return 1
  [[ "$pid" =~ ^[0-9]+$ ]] || return 1
  kill -0 "$pid" 2>/dev/null || return 1
  grep -q "${runner##*/}" "/proc/${pid}/cmdline" 2>/dev/null
}

daemon_stop() {
  local name="$1" pidfile pid i
  pidfile="$(daemon_pid_path "$name")"
  if daemon_is_running "$name"; then
    pid="$(cat "$pidfile" 2>/dev/null)"
    kill -- "-${pid}" 2>/dev/null || kill "$pid" 2>/dev/null || true
    for ((i = 0; i < 10; i++)); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.2
    done
    kill -9 -- "-${pid}" 2>/dev/null || kill -9 "$pid" 2>/dev/null || true
  fi
  rm -f "$pidfile"
}

daemon_start_bg() {
  local name="$1" runner pidfile logfile
  runner="$(daemon_runner_path "$name")"
  pidfile="$(daemon_pid_path "$name")"
  logfile="$(daemon_log_path "$name")"
  [[ -x "$runner" ]] || return 1
  daemon_stop "$name"
  mkdir -p "$LOG_DIR" /run
  : >> "$logfile"
  setsid bash "$runner" </dev/null >>"$logfile" 2>&1 &
  echo $! > "$pidfile"
  sleep 0.3
  daemon_is_running "$name"
}

# Register non-systemd service control script + boot auto-start (OpenRC or @reboot cron).
daemon_setup_ctl() {
  local name="$1" ctl runner pidfile logfile init_sys
  ctl="$(daemon_ctl_path "$name")"
  runner="$(daemon_runner_path "$name")"
  pidfile="$(daemon_pid_path "$name")"
  logfile="$(daemon_log_path "$name")"
  init_sys="$(init_system)"

  cat > "$ctl" <<EOF
#!/usr/bin/env bash
case "\${1:-}" in
  start)
    if [[ -f "${pidfile}" ]] && kill -0 "\$(cat "${pidfile}" 2>/dev/null)" 2>/dev/null; then
      exit 0
    fi
    mkdir -p "${LOG_DIR}" /run
    setsid bash "${runner}" </dev/null >>"${logfile}" 2>&1 &
    echo \$! > "${pidfile}"
    ;;
  stop)
    if [[ -f "${pidfile}" ]]; then
      pid="\$(cat "${pidfile}" 2>/dev/null)"
      [[ -n "\$pid" ]] && kill -- "-\${pid}" 2>/dev/null || true
      rm -f "${pidfile}"
    fi
    ;;
  restart)
    "\$0" stop
    sleep 1
    "\$0" start
    ;;
  status)
    if [[ -f "${pidfile}" ]] && kill -0 "\$(cat "${pidfile}" 2>/dev/null)" 2>/dev/null; then
      echo "${name} is running (pid \$(cat "${pidfile}"))"
      exit 0
    fi
    echo "${name} is stopped"
    exit 3
    ;;
  *)
    echo "Usage: \$0 {start|stop|restart|status}"
    exit 1
    ;;
esac
EOF
  chmod 755 "$ctl"

  if [[ "$init_sys" == openrc ]]; then
    cat > "/etc/init.d/${name}" <<EOF
#!/sbin/openrc-run
description="Gamer_Aditya managed ${name}"
command="${ctl}"
command_args="start"
pidfile="${pidfile}"
depend() { need net; }
stop() { "${ctl}" stop; }
EOF
    chmod 755 "/etc/init.d/${name}"
    rc-update add "$name" default >>"$LOG_FILE" 2>&1 || true
  elif have crontab; then
    local job="@reboot ${ctl} start"
    if ! crontab -l 2>/dev/null | grep -Fq "$ctl"; then
      { crontab -l 2>/dev/null; echo "$job"; } | crontab - 2>/dev/null || true
    fi
    have service && service cron start >>"$LOG_FILE" 2>&1 || true
  fi
}

daemon_remove_ctl() {
  local name="$1" ctl runner pidfile
  ctl="$(daemon_ctl_path "$name")"
  runner="$(daemon_runner_path "$name")"
  pidfile="$(daemon_pid_path "$name")"
  daemon_stop "$name"
  if [[ "$(init_system)" == openrc && -f "/etc/init.d/${name}" ]]; then
    rc-update del "$name" default >>"$LOG_FILE" 2>&1 || true
    rm -f "/etc/init.d/${name}"
  fi
  if have crontab && crontab -l 2>/dev/null | grep -Fq "$ctl"; then
    crontab -l 2>/dev/null | grep -Fv "$ctl" | crontab - 2>/dev/null || true
  fi
  rm -f "$ctl" "$runner" "$pidfile"
}

svc_is_active() {
  local name="${1%.service}"
  if has_systemd; then
    systemctl is-active --quiet "${name}.service" 2>/dev/null
    return $?
  fi
  case "$name" in
    cloudflared|wings|pteroq)
      daemon_is_running "$name" && return 0
      ;;
  esac
  case "$(init_system)" in
    openrc) rc-service "$name" status >/dev/null 2>&1 ;;
    sysv)
      service "$name" status >/dev/null 2>&1 && return 0
      pgrep -x "$name" >/dev/null 2>&1
      ;;
    *) pgrep -x "$name" >/dev/null 2>&1 ;;
  esac
}

svc_exists() {
  local name="${1%.service}"
  if has_systemd; then
    systemctl list-unit-files "${name}.service" --no-legend 2>/dev/null | grep -q "^${name}\.service"
    return $?
  fi
  case "$name" in
    cloudflared|wings|pteroq)
      [[ -x "$(daemon_runner_path "$name")" ]] && return 0
      ;;
  esac
  [[ -e "/etc/init.d/${name}" ]]
}

# Start services with systemd, OpenRC, or SysVinit (+ enable auto-start).
svc_start() {
  local n init_sys
  init_sys="$(init_system)"
  for n in "$@"; do
    case "$init_sys" in
      systemd)
        systemctl enable "$n" >>"$LOG_FILE" 2>&1 || true
        systemctl restart "$n" || return 1
        ;;
      openrc)
        rc-update add "$n" default >>"$LOG_FILE" 2>&1 || true
        rc-service "$n" restart || return 1
        ;;
      sysv)
        have update-rc.d && update-rc.d "$n" defaults >>"$LOG_FILE" 2>&1 || true
        service "$n" restart || service "$n" start || return 1
        ;;
      *)
        return 1
        ;;
    esac
  done
}

# Status badges (only show when actually installed)
app_version() {
  local v=""
  case "$1" in
    cloudflared) v="$(cloudflared --version 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i~/^[0-9]+\.[0-9]+/){print $i; exit}}')" ;;
    docker)      v="$(docker --version 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i~/^[0-9]+\./){gsub(/,/, "", $i); print $i; exit}}')" ;;
    wings)       v="$("$WINGS_BIN" --version 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i~/^v?[0-9]+\./){print $i; exit}}')" ;;
    nginx)       v="$(nginx -v 2>&1 | sed -n 's/.*nginx\///p' | awk '{print $1}')" ;;
    mariadb)     v="$( (mariadbd --version 2>/dev/null || mysql --version 2>/dev/null) | awk '{for(i=1;i<=NF;i++) if($i~/^[0-9]+\.[0-9]+/){gsub(/[,-].*/, "", $i); print $i; exit}}')" ;;
    redis-server) v="$(redis-server --version 2>/dev/null | sed -n 's/.*v=\([^ ]*\).*/\1/p')" ;;
    php)         v="$(php -r 'echo PHP_VERSION;' 2>/dev/null)" ;;
    certbot)     v="$(certbot --version 2>/dev/null | awk '{print $2}')" ;;
    ufw)         v="$(ufw --version 2>/dev/null | awk 'NR==1{print $2}')" ;;
    fail2ban)    v="$(fail2ban-client --version 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i~/^[0-9]+\./){print $i; exit}}')" ;;
    node)        v="$(node -v 2>/dev/null)" ;;
    python3)     v="$(python3 --version 2>/dev/null | awk '{print $2}')" ;;
    java)        v="$(java -version 2>&1 | awk -F'"' 'NR==1{print $2}')" ;;
    fastfetch)   v="$(fastfetch --version 2>/dev/null | awk '{print $2}')" ;;
    btop)        v="$(btop --version 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i~/^[0-9]+\./){print $i; exit}}')" ;;
    htop)        v="$(htop --version 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i~/^[0-9]+\./){print $i; exit}}')" ;;
    git)         v="$(git --version 2>/dev/null | awk '{print $3}')" ;;
    gh)          v="$(gh --version 2>/dev/null | awk 'NR==1{print $3}')" ;;
    nano)        v="$(nano --version 2>/dev/null | awk 'NR==1{for(i=1;i<=NF;i++) if($i~/^[0-9]+\./){print $i; exit}}')" ;;
    vim)         v="$(vim --version 2>/dev/null | awk 'NR==1{for(i=1;i<=NF;i++) if($i~/^[0-9]+\.[0-9]+/){print $i; exit}}')" ;;
  esac
  printf '%s' "$v"
}

badge_cmd() {
  local cmd="$1" app="${2:-$1}" ver=""
  have "$cmd" || return 0
  ver="$(app_version "$app")"
  if [[ -n "$ver" ]]; then
    printf '%s● %s%s' "$GREEN" "$ver" "$RESET"
  else
    printf '%s● installed%s' "$GREEN" "$RESET"
  fi
}

badge_service() {
  local unit="$1"
  if svc_is_active "$unit"; then
    printf '%s▶ running%s' "$GREEN" "$RESET"
  elif svc_exists "$unit"; then
    printf '%s■ stopped%s' "$YELLOW" "$RESET"
  fi
}

item()    { printf '   %s[%2s]%s  %s\n' "$CYAN$BOLD" "$1" "$RESET" "$2"; }
section() { printf '\n  %s◆ %s%s\n' "$YELLOW$BOLD" "$1" "$RESET"; }

# Run a command silently (output goes to the log) and show only a spinner.
spin() {
  local msg="$1"; shift
  local frames='|/-\' i=0 pid rc=0
  "$@" </dev/null >>"$LOG_FILE" 2>&1 &
  pid=$!
  trap ':' INT
  if [[ -t 1 ]]; then
    while kill -0 "$pid" 2>/dev/null; do
      printf '\r  %s%s%s  %s' "$CYAN" "${frames:i++%4:1}" "$RESET" "$msg"
      sleep 0.1
    done
  fi
  wait "$pid" || rc=$?
  trap - INT
  if ((rc == 0)); then printf '\r\033[K  %s✔%s  %s\n' "$GREEN" "$RESET" "$msg"
  else printf '\r\033[K  %s✘%s  %s\n' "$RED" "$RESET" "$msg"; fi
  if ((rc != 0)); then
    printf '  %sLast log lines:%s\n' "$YELLOW" "$RESET"
    tail -n 12 "$LOG_FILE" 2>/dev/null | sed 's/^/    /'
  fi
  return "$rc"
}

cloudflared_path() {
  command -v cloudflared 2>/dev/null || echo "/usr/bin/cloudflared"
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

  if [[ "$(pm)" == none ]]; then
    error "No supported package manager (apt, dnf, yum, pacman, zypper, apk)."
    return 1
  fi
}

init_state() {
  need_root || return 1
  mkdir -p "$STATE_DIR" "$BACKUP_DIR" "$LOG_DIR"
  chmod 700 "$STATE_DIR" "$BACKUP_DIR" "$LOG_DIR"
  touch "$LOG_FILE"
  chmod 600 "$LOG_FILE"
}

pm() {
  local c
  for c in apt-get dnf yum pacman zypper apk; do
    have "$c" && { echo "$c"; return; }
  done
  echo none
}

# Translate Debian package names for other distributions (one per line).
pkg_names() {
  local m p="$2"
  m="$1"
  case "$p" in
    lsb-release|apt-transport-https) return ;;
    dnsutils) case "$m" in pacman) p=bind ;; apk) p=bind-tools ;; *) p=bind-utils ;; esac ;;
    iproute2) [[ "$m" == dnf || "$m" == yum ]] && p=iproute ;;
    procps) [[ "$m" == dnf || "$m" == yum || "$m" == pacman ]] && p=procps-ng ;;
    iputils-ping) p=iputils ;;
    xz-utils) p=xz ;;
    gnupg) [[ "$m" == dnf || "$m" == yum ]] && p=gnupg2 ;;
    vim) [[ "$m" == dnf || "$m" == yum ]] && p=vim-enhanced ;;
    python3) [[ "$m" == pacman ]] && p=python ;;
    python3-pip) case "$m" in pacman) p=python-pip ;; apk) p=py3-pip ;; esac ;;
    python3-venv) return ;;
    python3-dev) case "$m" in pacman) return ;; apk) ;; *) p=python3-devel ;; esac ;;
    build-essential) case "$m" in pacman) p=base-devel ;; apk) p=build-base ;; *) printf 'gcc\ngcc-c++\nmake\n'; return ;; esac ;;
  esac
  echo "$p"
}

apt_update() {
  need_root || return 1
  export DEBIAN_FRONTEND=noninteractive
  case "$(pm)" in
    apt-get) apt-get -o DPkg::Lock::Timeout=120 update ;;
    dnf|yum) "$(pm)" -y makecache ;;
    pacman) pacman -Syu --noconfirm ;;
    zypper) zypper -n refresh ;;
    apk) apk update ;;
    *) echo "No supported package manager"; return 1 ;;
  esac
}

apt_install() {
  need_root || return 1
  export DEBIAN_FRONTEND=noninteractive
  local m p n
  m="$(pm)"
  if [[ "$m" == apt-get ]]; then
    apt-get -o DPkg::Lock::Timeout=120 install -y --no-install-recommends "$@"
    return
  fi
  local -a list=()
  for p in "$@"; do
    while IFS= read -r n; do
      [[ -n "$n" ]] && list+=("$n")
    done < <(pkg_names "$m" "$p")
  done
  ((${#list[@]})) || return 0
  case "$m" in
    dnf|yum) "$m" install -y "${list[@]}" ;;
    pacman) pacman -S --needed --noconfirm "${list[@]}" ;;
    zypper) zypper -n install "${list[@]}" ;;
    apk) apk add "${list[@]}" ;;
    *) return 1 ;;
  esac
}

need_apt() {
  [[ "$(pm)" == apt-get ]] && return 0
  warn "This feature supports Ubuntu and Debian only."
  return 1
}

pkg_available() {
  [[ "$(pm)" != apt-get ]] || apt-cache show "$1" >/dev/null 2>&1
}

ensure_dependencies_once() {
  local missing=0 cmd pkg failed=0
  for cmd in curl wget jq openssl dig ip ss; do
    have "$cmd" || { missing=1; break; }
  done
  [[ -f "$DEPS_STAMP" && "$missing" -eq 0 ]] && return 0

  clear 2>/dev/null || true
  printf '\n  %sInstalling requirements%s\n\n' "$BOLD$CYAN" "$RESET"
  export DEBIAN_FRONTEND=noninteractive

  spin "Updating package lists" apt_update ||
    warn "Package list update had errors. Trying to continue."
  for pkg in ca-certificates curl wget gnupg lsb-release apt-transport-https \
             tar gzip xz-utils unzip jq openssl procps iproute2 iputils-ping dnsutils net-tools lsof; do
    pkg_available "$pkg" || continue
    spin "$pkg" apt_install "$pkg" || warn "Skipped ${pkg}."
  done
  for cmd in curl jq openssl; do
    have "$cmd" || { error "Required tool '${cmd}' is missing."; failed=1; }
  done

  if ((failed)); then
    printf '\n'; error "Setup failed. Details: ${LOG_FILE}"
    return 1
  fi
  touch "$DEPS_STAMP"
  printf '\n  %sAll requirements ready.%s\n' "$GREEN" "$RESET"
  sleep 1
}

# --------------------------- System Info & Banner ---------------------------

get_mem_summary() {
  free -h 2>/dev/null | awk '/^Mem:/ {printf "%s / %s", $3, $2}' || echo "N/A"
}

get_disk_summary() {
  df -h / 2>/dev/null | awk 'NR==2 {printf "%s / %s (%s)", $3, $2, $5}' || echo "N/A"
}

get_ip_summary() {
  local ip
  ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
  echo "${ip:-N/A}"
}

get_uptime_summary() {
  uptime -p 2>/dev/null | sed 's/^up //' || uptime 2>/dev/null || echo "N/A"
}

rule() { printf ' %s%s%s\n' "$CYAN" "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" "$RESET"; }

banner() {
  clear 2>/dev/null || true
  echo
  rule
  printf '          %s⚡  G A M E R _ A D I T Y A  ⚡%s\n' "$BOLD$MAGENTA" "$RESET"
  printf '             %sServer Control Panel · v%s%s\n' "$DIM" "$APP_VERSION" "$RESET"
  rule
  printf '  %sOS  %s %s (%s)\n' "$CYAN" "$RESET" "$PRETTY_NAME" "$ARCH"
  printf '  %sIP  %s %s\n' "$CYAN" "$RESET" "$(get_ip_summary)"
  printf '  %sRAM %s %s\n' "$CYAN" "$RESET" "$(get_mem_summary)"
  printf '  %sDISK%s %s\n' "$CYAN" "$RESET" "$(get_disk_summary)"
  rule
}

# ----------------------------- Common Installers ----------------------------

install_fastfetch() {
  need_root || return 1
  if pkg_available fastfetch; then
    apt_install fastfetch && { success "Fastfetch installed via APT."; return 0; }
  fi

  need_apt || return 1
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
  need_apt || return 1
  apt_install git || { error "Failed to install git."; return 1; }

  if ! pkg_available gh; then
    info "Adding official GitHub CLI (gh) APT repository..."
    install -d -m 0755 /etc/apt/keyrings
    curl -fsSL -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
      https://cli.github.com/packages/githubcli-archive-keyring.gpg ||
      { error "Could not download the GitHub CLI key."; return 1; }
    chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg
    echo "deb [arch=${ARCH} signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
      > /etc/apt/sources.list.d/github-cli.list
    apt_update || { error "Failed to refresh APT after adding GitHub CLI repo."; return 1; }
  fi

  apt_install gh || { error "Failed to install GitHub CLI (gh)."; return 1; }
  success "Git and GitHub CLI installed."
  info "Authenticate GitHub when needed with: gh auth login"
}

install_editors() {
  need_root || return 1
  apt_install nano vim || { error "Failed to install Nano/Vim."; return 1; }
  success "Nano and Vim installed."
}

# ---------------------------------- Docker ----------------------------------

install_docker() {
  need_root || return 1
  need_apt || return 1
  if [[ "$OS_ID" != ubuntu && "$OS_ID" != debian ]]; then
    error "Docker repo auto-setup supports Ubuntu and Debian only (detected: ${OS_ID})."
    return 1
  fi
  info "Installing Docker Engine from Docker's official APT repository..."
  apt_install ca-certificates curl gnupg || return 1
  install -m 0755 -d /etc/apt/keyrings
  local tmp_gpg
  tmp_gpg="$(mktemp)"
  if ! curl -fsSL --retry 3 --connect-timeout 20 "https://download.docker.com/linux/${OS_ID}/gpg" -o "$tmp_gpg"; then
    rm -f "$tmp_gpg"
    error "Failed to fetch Docker GPG key."
    return 1
  fi
  gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg < "$tmp_gpg" || { rm -f "$tmp_gpg"; error "Failed to import Docker GPG key."; return 1; }
  rm -f "$tmp_gpg"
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
  svc_up docker || warn "Docker installed but did not start. Containers often cannot run Docker."
  docker --version 2>/dev/null || true
  docker compose version 2>/dev/null || true
  success "Docker and Docker Compose plugin installed."
}

# -------------------------------- Cloudflare --------------------------------

cloudflared_package_install() {
  need_root || return 1
  if [[ "$(pm)" != apt-get ]]; then
    local bin
    bin="$(mktemp)"
    curl -fL --retry 3 -o "$bin" "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${ARCH}" &&
      install -m 0755 "$bin" /usr/local/bin/cloudflared
    local rc=$?
    rm -f "$bin"
    ((rc == 0)) && success "cloudflared installed."
    return "$rc"
  fi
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

CF_SERVICE="${SYSTEMD_DIR}/cloudflared.service"
CF_ENV="/etc/cloudflared/token.env"
CF_LOG="$(daemon_log_path cloudflared)"

cf_running() { daemon_is_running cloudflared; }
cf_stop() { daemon_stop cloudflared; }

# No systemd (containers / LXC): supervised background loop + boot auto-start.
cf_try_nosystemd() {
  local i runner
  runner="$(daemon_runner_path cloudflared)"
  cf_stop
  cat > "$runner" <<EOF
#!/usr/bin/env bash
set -a; . "${CF_ENV}"; set +a
while true; do
  "$(cloudflared_path)" tunnel --no-autoupdate --protocol $1 run
  sleep 5
done
EOF
  chmod 700 "$runner"
  : > "$CF_LOG"
  daemon_setup_ctl cloudflared
  daemon_start_bg cloudflared || return 1
  for ((i = 0; i < 30; i++)); do
    grep -q "Registered tunnel connection" "$CF_LOG" 2>/dev/null && return 0
    sleep 1
  done
  return 1
}

cf_write_service() {
  local protocol="$1"
  cat > "$CF_SERVICE" <<EOF
[Unit]
Description=Cloudflare Tunnel
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=0

[Service]
Type=simple
EnvironmentFile=${CF_ENV}
ExecStart=$(cloudflared_path) tunnel --no-autoupdate --protocol ${protocol} run
Restart=always
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF
}

# Restart with the given protocol and wait up to 30s for a real connection.
cf_try() {
  local since i
  has_systemd || { cf_try_nosystemd "$1"; return; }
  cf_write_service "$1"
  systemctl daemon-reload
  systemctl enable cloudflared >>"$LOG_FILE" 2>&1
  since="$(date +%s)"
  systemctl restart cloudflared || return 1
  for ((i = 0; i < 30; i++)); do
    journalctl -u cloudflared --since "@${since}" --no-pager 2>/dev/null |
      grep "Registered tunnel connection" >/dev/null && return 0
    sleep 1
  done
  return 1
}

cloudflare_connect() {
  need_root || return 1
  if ! have cloudflared; then
    spin "Installing cloudflared" cloudflared_package_install || return 1
  fi

  local token mode
  info "Paste the token or the full command from Cloudflare (input is hidden)."
  token="$(read_secret 'Paste: ')"
  # Pick the token (starts with eyJ) out of any command around it.
  if [[ ! "$token" =~ eyJ[A-Za-z0-9_=-]{20,} ]]; then
    error "No tunnel token found in what you pasted."
    return 1
  fi
  token="${BASH_REMATCH[0]}"
  success "Token detected."

  echo "Connection type:"
  item 1 "Auto (normal, falls back to HTTP/2)"
  item 2 "HTTP/2 (if UDP is blocked)"
  item 3 "QUIC"
  read -r -p "Choice [1]: " mode

  local -a protocols
  case "${mode:-1}" in
    1) protocols=(auto http2) ;;
    2) protocols=(http2) ;;
    3) protocols=(quic) ;;
    *) warn "Invalid selection."; return 1 ;;
  esac

  mkdir -p /etc/cloudflared
  (umask 077; printf 'TUNNEL_TOKEN=%s\n' "$token" > "$CF_ENV") || return 1
  chmod 600 "$CF_ENV"

  local p
  for p in "${protocols[@]}"; do
    if spin "Connecting (${p})" cf_try "$p"; then
      success "Tunnel connected. It restarts and reconnects automatically."
      return 0
    fi
  done
  error "Not connected yet. It will keep retrying in the background."
  if has_systemd; then info "Check the token, or see: journalctl -u cloudflared -n 50"
  else info "Check the token, or see: tail -n 50 ${CF_LOG}"; fi
  return 1
}

cloudflare_uninstall() {
  need_root || return 1
  ask_yes_no "Stop all tunnels on this server and remove cloudflared?" || return 0
  local f
  for f in "$CF_SERVICE" "${SYSTEMD_DIR}/${CLOUDFLARED_SERVICE_PREFIX}"*.service; do
    [[ -e "$f" ]] || continue
    has_systemd && systemctl disable --now "${f##*/}" >>"$LOG_FILE" 2>&1
    rm -f "$f"
  done
  daemon_remove_ctl cloudflared
  rm -f "$CF_ENV"
  has_systemd && systemctl daemon-reload
  [[ "$(pm)" == apt-get ]] || rm -f /usr/local/bin/cloudflared
  if have dpkg && dpkg -s cloudflared >/dev/null 2>&1; then
    spin "Removing cloudflared" apt-get purge -y cloudflared || return 1
  fi
  success "cloudflared removed. Delete the tunnel itself in the Cloudflare dashboard if unused."
}

cloudflare_menu() {
  while true; do
    banner
    echo "${BOLD}CLOUDFLARE TUNNEL${RESET}  $(badge_cmd cloudflared) $(badge_service cloudflared.service)"
    item 1 "Install"
    item 2 "Connect Tunnel"
    item 3 "Uninstall"
    item 0 "Back"
    line
    read -r -p "Select: " c || return 0
    case "$c" in
      1) run_action cloudflared_package_install; pause ;;
      2) run_action cloudflare_connect; pause ;;
      3) run_action cloudflare_uninstall; pause ;;
      0) return 0 ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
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
  local resolver
  resolver="$(resolvectl status 2>/dev/null)"
  if [[ -n "$resolver" ]]; then head -n 20 <<<"$resolver"; else cat /etc/resolv.conf; fi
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
  echo | timeout 15 openssl s_client -servername "$domain" -connect "${domain}:443" 2>/dev/null |
    openssl x509 -noout -subject -issuer -dates -ext subjectAltName 2>/dev/null ||
    warn "Could not retrieve a TLS certificate from ${domain}:443."
}

network_menu() {
  while true; do
    banner
    echo "${BOLD}NETWORK & DNS TOOLS${RESET}"
    item 1 "DNS diagnostics"
    item 2 "Network interfaces, routes & listening ports"
    item 3 "SSL/TLS certificate diagnostics"
    item 0 "Back"
    line
    read -r -p "Select: " c || return 0
    case "$c" in
      1) run_action dns_diagnostics; pause ;;
      2) run_action network_diagnostics; pause ;;
      3) run_action ssl_diagnostics; pause ;;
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

fail2ban_prepare() {
  [[ -f /var/log/auth.log ]] && return 0
  if has_systemd; then
    apt_install python3-systemd || return 1
    mkdir -p /etc/fail2ban/jail.d
    printf '[sshd]\nbackend = systemd\n' > /etc/fail2ban/jail.d/gamer-sshd.local
  else
    install -m 0640 /dev/null /var/log/auth.log
  fi
}

install_fail2ban() {
  need_root || return 1
  apt_install fail2ban || return 1
  fail2ban_prepare || return 1
  svc_up fail2ban || { error "Fail2ban did not start."; return 1; }
  local i
  for ((i = 0; i < 5; i++)); do
    fail2ban-client ping >/dev/null 2>&1 && { success "Fail2ban installed and started."; return 0; }
    sleep 1
  done
  error "Fail2ban is installed but not running. See /var/log/fail2ban.log"
  return 1
}

security_menu() {
  while true; do
    banner
    echo "${BOLD}SECURITY TOOLS${RESET}  UFW: $(badge_cmd ufw)  Fail2ban: $(badge_service fail2ban.service)"
    item 1 "Install UFW"
    item 2 "UFW status"
    item 3 "Enable UFW (with automatic SSH port safety rule)"
    item 4 "Install & start Fail2ban"
    item 5 "Fail2ban status"
    item 6 "Backup & validate SSH config (/etc/ssh/sshd_config)"
    item 0 "Back"
    line
    read -r -p "Select: " c || return 0
    case "$c" in
      1) run_action install_ufw; pause ;;
      2) if have ufw; then ufw status verbose || warn "UFW cannot read the firewall (common in containers)."
         else warn "UFW not installed."; fi; pause ;;
      3)
        need_root || { pause; continue; }
        have ufw || apt_install ufw || { pause; continue; }
        local sshport
        sshport="$(sshd -T 2>/dev/null | awk '$1=="port"{print $2; exit}')"
        sshport="${sshport:-22}"
        warn "Allowing SSH on TCP port ${sshport} before enabling UFW."
        ufw allow "${sshport}/tcp" ||
          { error "Could not add the SSH rule, so UFW was not enabled."; pause; continue; }
        ufw allow OpenSSH 2>/dev/null || true
        if ask_yes_no "Enable UFW now? Keep your current SSH session open to verify."; then
          if ufw --force enable; then ufw status verbose
          else error "UFW could not be enabled. This server may block firewall changes."; fi
        fi
        pause
        ;;
      4) run_action install_fail2ban; pause ;;
      5) fail2ban-client status 2>/dev/null || warn "Fail2ban is not active."; pause ;;
      6)
        need_root || { pause; continue; }
        [[ -f /etc/ssh/sshd_config ]] || { warn "SSH server is not installed."; pause; continue; }
        mkdir -p "${BACKUP_DIR}/ssh" /run/sshd
        cp -a /etc/ssh/sshd_config "${BACKUP_DIR}/ssh/sshd_config.$(date +%Y%m%d-%H%M%S).bak"
        if { have sshd || { warn "SSH server is not installed."; false; }; } && sshd -t; then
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
  local url tmp wtag
  wtag="$(latest_v1 wings)"
  [[ -n "$wtag" ]] || { error "Could not find a Wings release."; return 1; }
  case "$ARCH" in
    amd64) url="https://github.com/pterodactyl/wings/releases/download/${wtag}/wings_linux_amd64" ;;
    arm64) url="https://github.com/pterodactyl/wings/releases/download/${wtag}/wings_linux_arm64" ;;
  esac
  tmp="$(mktemp)"
  info "Downloading latest Pterodactyl Wings binary for ${ARCH}..."
  if ! curl -fL --retry 3 --connect-timeout 20 -o "$tmp" "$url"; then
    rm -f "$tmp"
    error "Failed to download Wings binary."
    return 1
  fi
  install -o root -g root -m 0755 "$tmp" "$WINGS_BIN" ||
    { rm -f "$tmp"; error "Could not install Wings."; return 1; }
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
    ask_yes_no "Create Wings service anyway?" || return 0
  fi

  if has_systemd; then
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
    systemctl enable wings >>"$LOG_FILE" 2>&1
    if [[ -s "$WINGS_CONFIG" ]]; then
      systemctl restart wings || { error "Wings did not start. Check option 8 (logs)."; return 1; }
      success "Wings systemd service configured and started."
    else
      warn "Service enabled but not started because ${WINGS_CONFIG} is missing."
    fi
    return 0
  fi

  local runner
  runner="$(daemon_runner_path wings)"
  cat > "$runner" <<EOF
#!/usr/bin/env bash
cd /etc/pterodactyl || exit 1
mkdir -p /run/wings
while true; do
  "${WINGS_BIN}"
  sleep 5
done
EOF
  chmod 755 "$runner"
  daemon_setup_ctl wings
  if [[ -s "$WINGS_CONFIG" ]]; then
    daemon_start_bg wings || { error "Wings did not start. Check option 8 (logs)."; return 1; }
    success "Wings background service configured and started (auto-start enabled)."
  else
    warn "Service configured for auto-start, but not started because ${WINGS_CONFIG} is missing."
  fi
}

wings_action() {
  local act="$1"
  if has_systemd; then
    case "$act" in
      start)   systemctl start wings && success "Wings started." ;;
      stop)    systemctl stop wings && success "Wings stopped." ;;
      restart) systemctl restart wings && success "Wings restarted." ;;
      status)  systemctl status wings --no-pager || true ;;
      logs)    journalctl -u wings -n 100 --no-pager || true ;;
    esac
    return 0
  fi

  local logf
  logf="$(daemon_log_path wings)"
  case "$act" in
    start)
      [[ -x "$(daemon_runner_path wings)" ]] || { warn "Configure Wings service first (option 3)."; return 1; }
      daemon_start_bg wings && success "Wings started." || error "Failed to start Wings."
      ;;
    stop)
      daemon_stop wings
      success "Wings stopped."
      ;;
    restart)
      [[ -x "$(daemon_runner_path wings)" ]] || { warn "Configure Wings service first (option 3)."; return 1; }
      daemon_start_bg wings && success "Wings restarted." || error "Failed to restart Wings."
      ;;
    status)
      if daemon_is_running wings; then
        success "Wings is running (PID $(cat "$(daemon_pid_path wings)" 2>/dev/null))."
      else
        warn "Wings is stopped."
      fi
      ;;
    logs)
      if [[ -f "$logf" ]]; then
        tail -n 100 "$logf"
      else
        warn "No Wings logs found at ${logf}."
      fi
      ;;
  esac
}

wings_menu() {
  while true; do
    banner
    echo "${BOLD}PTERODACTYL WINGS MANAGER${RESET}  $(badge_cmd wings) $(badge_service wings.service)"
    item 1 "Install / update Wings binary"
    item 2 "Install Docker prerequisite $(badge_cmd docker)"
    item 3 "Configure / enable Wings service"
    item 4 "Start Wings"
    item 5 "Stop Wings"
    item 6 "Restart Wings"
    item 7 "Wings status"
    item 8 "View Wings logs"
    item 9 "Check Wings config.yml"
    item 10 "Uninstall Wings service and binary"
    item 0 "Back"
    line
    read -r -p "Select: " c || return 0
    case "$c" in
      1) run_action install_wings_binary; pause ;;
      2) run_action install_docker; pause ;;
      3) run_action wings_setup_service; pause ;;
      4) run_action wings_action start; pause ;;
      5) run_action wings_action stop; pause ;;
      6) run_action wings_action restart; pause ;;
      7) run_action wings_action status; pause ;;
      8) run_action wings_action logs; pause ;;
      9) if [[ -s "$WINGS_CONFIG" ]]; then success "Config file exists: ${WINGS_CONFIG}"; else warn "Missing or empty: ${WINGS_CONFIG}"; fi; pause ;;
      10)
        warn "This removes the Wings service and binary (not your containers or Panel data)."
        if ask_yes_no "Uninstall Wings service and binary?"; then
          has_systemd && systemctl disable --now wings 2>/dev/null || true
          daemon_remove_ctl wings
          rm -f "$WINGS_SERVICE" "$WINGS_BIN"
          has_systemd && systemctl daemon-reload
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
  if [[ ! "$choice" =~ ^[0-9]+$ ]] || ((10#$choice < 1 || 10#$choice > ${#files[@]})); then
    error "Invalid selection."
    return 1
  fi

  local archive="${files[$((10#$choice - 1))]}"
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
  if has_systemd; then systemctl daemon-reload; fi
  success "Restore completed."
}

backup_menu() {
  while true; do
    banner
    echo "${BOLD}LOCAL BACKUP & RESTORE${RESET}"
    item 1 "Create configuration backup"
    item 2 "List backups"
    item 3 "Restore backup"
    item 4 "Show backup directory size"
    item 0 "Back"
    line
    read -r -p "Select: " c || return 0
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
  df -hT -x tmpfs -x devtmpfs 2>/dev/null || df -h
  echo
  echo "${BOLD}Top CPU Processes:${RESET}"
  { ps -eo pid,comm,%cpu,%mem --sort=-%cpu 2>/dev/null || ps; } | head -n 12
}

panel_installed_version() {
  [[ -f "${PANEL_DIR}/artisan" ]] || return 1
  local v=""
  if [[ -f "${PANEL_DIR}/config/app.php" ]]; then
    v="$(sed -n "s/.*'version'[[:space:]]*=>[[:space:]]*'\([^']*\)'.*/\1/p" "${PANEL_DIR}/config/app.php" | head -n 1)"
  fi
  if [[ -z "$v" && -f "${PANEL_DIR}/composer.json" ]] && have jq; then
    v="$(jq -r '.version // empty' "${PANEL_DIR}/composer.json" 2>/dev/null)"
  fi
  echo "${v:-installed}"
}

overview_row() {
  local name="$1" ver="$2" status="${3:-}"
  printf '  %-20s %-18s %s\n' "$name" "$ver" "$status"
}

installed_overview() {
  banner
  echo "${BOLD}INSTALLED SOFTWARE & SERVICES${RESET}"
  echo "  Init system: $(init_system)"
  line
  local count=0 ver st

  if [[ -f "${PANEL_DIR}/artisan" ]]; then
    ver="$(panel_installed_version)"
    st="$(badge_service pteroq.service)"
    [[ -n "$st" ]] || st="${GREEN}● installed${RESET}"
    overview_row "Pterodactyl Panel" "$ver" "$st"
    count=$((count + 1))
  fi
  if [[ -x "$WINGS_BIN" ]]; then
    ver="$(app_version wings)"
    st="$(badge_service wings.service)"
    [[ -n "$st" ]] || st="${GREEN}● installed${RESET}"
    overview_row "Pterodactyl Wings" "${ver:-installed}" "$st"
    count=$((count + 1))
  fi
  if have cloudflared; then
    ver="$(app_version cloudflared)"
    st="$(badge_service cloudflared.service)"
    [[ -n "$st" ]] || st="${GREEN}● installed${RESET}"
    overview_row "cloudflared" "${ver:-installed}" "$st"
    count=$((count + 1))
  fi
  if have docker; then
    ver="$(app_version docker)"
    st="$(badge_service docker.service)"
    [[ -n "$st" ]] || st="${GREEN}● installed${RESET}"
    overview_row "Docker" "${ver:-installed}" "$st"
    count=$((count + 1))
  fi
  if have nginx; then
    ver="$(app_version nginx)"
    st="$(badge_service nginx.service)"
    [[ -n "$st" ]] || st="${GREEN}● installed${RESET}"
    overview_row "Nginx" "${ver:-installed}" "$st"
    count=$((count + 1))
  fi
  if have mariadbd || have mysqld || have mysql; then
    ver="$(app_version mariadb)"
    st="$(badge_service mariadb.service)"
    [[ -n "$st" ]] || st="$(badge_service mysql.service)"
    [[ -n "$st" ]] || st="${GREEN}● installed${RESET}"
    overview_row "MariaDB / MySQL" "${ver:-installed}" "$st"
    count=$((count + 1))
  fi
  if have redis-server; then
    ver="$(app_version redis-server)"
    st="$(badge_service redis-server.service)"
    [[ -n "$st" ]] || st="${GREEN}● installed${RESET}"
    overview_row "Redis" "${ver:-installed}" "$st"
    count=$((count + 1))
  fi
  if have php; then
    ver="$(app_version php)"
    local pver="${ver%.*}"
    st="$(badge_service "php${pver}-fpm.service")"
    [[ -n "$st" ]] || st="${GREEN}● installed${RESET}"
    overview_row "PHP" "${ver:-installed}" "$st"
    count=$((count + 1))
  fi
  if have certbot; then
    overview_row "Certbot" "$(app_version certbot)" "${GREEN}● installed${RESET}"
    count=$((count + 1))
  fi
  if have ufw; then
    if ufw status 2>/dev/null | grep -q "Status: active"; then
      st="${GREEN}▶ active${RESET}"
    else
      st="${YELLOW}■ inactive${RESET}"
    fi
    overview_row "UFW" "$(app_version ufw)" "$st"
    count=$((count + 1))
  fi
  if have fail2ban-client; then
    ver="$(app_version fail2ban)"
    st="$(badge_service fail2ban.service)"
    [[ -n "$st" ]] || st="${GREEN}● installed${RESET}"
    overview_row "Fail2ban" "${ver:-installed}" "$st"
    count=$((count + 1))
  fi
  if have node; then
    overview_row "Node.js" "$(app_version node)" "${GREEN}● installed${RESET}"
    count=$((count + 1))
  fi
  if have python3; then
    overview_row "Python" "$(app_version python3)" "${GREEN}● installed${RESET}"
    count=$((count + 1))
  fi
  if have java; then
    overview_row "Java" "$(app_version java)" "${GREEN}● installed${RESET}"
    count=$((count + 1))
  fi
  if have fastfetch; then
    overview_row "Fastfetch" "$(app_version fastfetch)" "${GREEN}● installed${RESET}"
    count=$((count + 1))
  fi
  if have btop; then
    overview_row "btop" "$(app_version btop)" "${GREEN}● installed${RESET}"
    count=$((count + 1))
  fi
  if have htop; then
    overview_row "htop" "$(app_version htop)" "${GREEN}● installed${RESET}"
    count=$((count + 1))
  fi
  if have git; then
    overview_row "Git" "$(app_version git)" "${GREEN}● installed${RESET}"
    count=$((count + 1))
  fi
  if have gh; then
    overview_row "GitHub CLI" "$(app_version gh)" "${GREEN}● installed${RESET}"
    count=$((count + 1))
  fi
  if have nano; then
    overview_row "Nano" "$(app_version nano)" "${GREEN}● installed${RESET}"
    count=$((count + 1))
  fi
  if have vim; then
    overview_row "Vim" "$(app_version vim)" "${GREEN}● installed${RESET}"
    count=$((count + 1))
  fi

  if ((count == 0)); then
    info "No managed software is installed yet."
  fi
  line
}

need_systemd() {
  has_systemd && return 0
  warn "This needs systemd, which this server does not have."
  return 1
}

service_menu_basic() {
  local svc a ctl
  echo "${BOLD}SERVICE MANAGER (Non-systemd: $(init_system))${RESET}"
  echo
  if have rc-status; then
    rc-status
  elif have service; then
    service --status-all 2>/dev/null || true
  fi
  local d
  for d in wings cloudflared pteroq; do
    if [[ -x "$(daemon_runner_path "$d")" ]]; then
      printf '  [managed] %-15s %s\n' "$d" "$(badge_service "${d}.service")"
    fi
  done
  echo
  read -r -p "Service name (Enter to go back): " svc || return 0
  [[ -n "$svc" ]] || return 0
  valid_name "$svc" || { error "Invalid name."; return 1; }
  read -r -p "Action (status/start/stop/restart): " a || return 0
  case "$a" in
    status|start|stop|restart)
      ctl="$(daemon_ctl_path "$svc")"
      if [[ -x "$ctl" ]]; then
        "$ctl" "$a"
      elif have rc-service; then
        rc-service "$svc" "$a"
      elif have service; then
        service "$svc" "$a"
      else
        error "No service manager available for ${svc}."
      fi
      ;;
    *) warn "Invalid selection." ;;
  esac
}

service_menu() {
  has_systemd || { run_action service_menu_basic; pause; return 0; }
  while true; do
    banner
    echo "${BOLD}SERVICE MANAGER${RESET}"
    item 1 "List running services"
    item 2 "Check service status"
    item 3 "Start service"
    item 4 "Stop service"
    item 5 "Restart service"
    item 6 "Enable service at boot"
    item 7 "Disable service at boot"
    item 0 "Back"
    line
    read -r -p "Select: " c || return 0
    case "$c" in
      1) systemctl list-units --type=service --state=running --no-pager; pause ;;
      2|3|4|5|6|7)
        read -r -p "Service name (example: docker, nginx, cloudflared): " svc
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

# ------------------------------- Cleanup ----------------------------------

system_cleanup() {
  need_root || return 1
  warn "Removes cached APT packages and unused dependencies (keeps user files intact)."
  ask_yes_no "Run apt cleanup?" || return 0
  case "$(pm)" in
    apt-get) apt-get autoremove -y && apt-get clean ;;
    dnf|yum) "$(pm)" autoremove -y && "$(pm)" clean all ;;
    pacman) pacman -Sc --noconfirm ;;
    zypper) zypper clean ;;
    apk) apk cache clean 2>/dev/null || true ;;
  esac || { error "Cleanup failed."; return 1; }
  success "Package cleanup completed."
}

# --------------------------------- Submenus ---------------------------------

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


utilities_menu() {
  while true; do
    banner
    echo "${BOLD}LINUX UTILITIES${RESET}"
    item 1 "Fastfetch $(badge_cmd fastfetch)"
    item 2 "btop / htop $(badge_cmd btop)"
    item 3 "Git / GitHub CLI $(badge_cmd gh)"
    item 4 "Nano / Vim $(badge_cmd vim)"
    item 0 "Back"
    line
    read -r -p "Select: " c || return 0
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

PANEL_DIR="/var/www/pterodactyl"
PANEL_INSTALL_PID="${STATE_DIR}/panel-install.pid"
PANEL_INSTALL_STATUS="${STATE_DIR}/panel-install.status"
PANEL_INSTALL_LOG="${LOG_DIR}/panel-install.log"

# Newest stable release for a given major version (e.g. 1 or 2).
latest_release() {
  local repo="$1" major="${2:-1}"
  curl -fsSL --retry 3 --connect-timeout 15 "https://api.github.com/repos/pterodactyl/${repo}/releases?per_page=100" |
    jq -r --arg pfx "v${major}." '[.[] | select((.prerelease|not) and (.tag_name|startswith($pfx))) | .tag_name][0] // empty'
}

latest_release_any() {
  local repo="$1" major="${2:-2}"
  curl -fsSL --retry 3 --connect-timeout 15 "https://api.github.com/repos/pterodactyl/${repo}/releases?per_page=100" |
    jq -r --arg pfx "v${major}." '[.[] | select(.tag_name|startswith($pfx)) | .tag_name][0] // empty'
}

latest_v1() { latest_release "$1" 1; }

NGINX_DIR="/etc/nginx"

# Some containers have no IPv6, so Nginx cannot bind to [::] and fails to start.
nginx_drop_ipv6() {
  local f
  for f in "$NGINX_DIR"/sites-available/* "$NGINX_DIR"/conf.d/*.conf; do
    [[ -f "$f" ]] && sed -i -E 's/^([[:space:]]*)(listen[[:space:]]+\[::\])/\1# \2/' "$f"
  done
}

# Start services; retry Nginx once without IPv6 if it fails.
svc_up() {
  local n
  for n in "$@"; do
    svc_start "$n" && continue
    [[ "$n" == nginx ]] || return 1
    echo "Nginx did not start, retrying without IPv6 listeners."
    nginx_drop_ipv6
    if ! { nginx -t && svc_start nginx; }; then
      tail -n 5 /var/log/nginx/error.log 2>/dev/null
      return 1
    fi
  done
}

pteroq_stop() { daemon_stop pteroq; }

add_sury_php_repo() {
  local tmp_gpg
  tmp_gpg="$(mktemp)"
  if ! curl -fsSL --retry 3 --connect-timeout 20 https://packages.sury.org/php/apt.gpg -o "$tmp_gpg"; then
    rm -f "$tmp_gpg"
    return 1
  fi
  install -m 0644 "$tmp_gpg" /etc/apt/trusted.gpg.d/sury-php.gpg
  rm -f "$tmp_gpg"
  echo "deb https://packages.sury.org/php/ ${OS_CODENAME} main" > /etc/apt/sources.list.d/sury-php.list
  apt_update
}

panel_php_version() {
  local panel_major="${1:-1}"
  if [[ "$panel_major" == "2" ]]; then
    echo "8.3"
  elif [[ "${OS_ID}:${OS_VERSION}" == "debian:12" ]]; then
    echo "8.2"
  else
    echo "8.3"
  fi
}

panel_packages() {
  local panel_major="${1:-1}"
  export DEBIAN_FRONTEND=noninteractive
  dpkg --configure -a >>"$LOG_FILE" 2>&1 || true
  PHP_VER="$(panel_php_version "$panel_major")"
  apt_update || return 1
  case "${OS_ID}:${OS_VERSION}" in
    ubuntu:24.04) ;;
    debian:12)
      if [[ "$panel_major" == "2" ]]; then
        add_sury_php_repo || return 1
      fi
      ;;
    ubuntu:22.04)
      apt_install software-properties-common || return 1
      LC_ALL=C.UTF-8 add-apt-repository -y ppa:ondrej/php && apt_update || return 1 ;;
    debian:13)
      add_sury_php_repo || return 1 ;;
    *)
      if [[ "$OS_ID" == ubuntu ]]; then
        if ! pkg_available "php${PHP_VER}-fpm"; then
          apt_install software-properties-common || return 1
          LC_ALL=C.UTF-8 add-apt-repository -y ppa:ondrej/php && apt_update || return 1
        fi
      elif [[ "$OS_ID" == debian ]]; then
        if ! pkg_available "php${PHP_VER}-fpm"; then
          add_sury_php_repo || return 1
        fi
      else
        echo "Unsupported OS for the panel: ${PRETTY_NAME}"
        return 1
      fi
      ;;
  esac
  local -a pkgs=(mariadb-server nginx redis-server tar unzip git cron certbot python3-certbot-nginx)
  local -a exts=(common cli gd mysql mbstring bcmath xml fpm curl zip)
  [[ "$panel_major" == "2" ]] && exts+=(intl)
  local e
  for e in "${exts[@]}"; do pkgs+=("php${PHP_VER}-${e}"); done
  apt_install "${pkgs[@]}" || return 1
}

install_composer() {
  have composer && return 0
  local tmp rc=1
  tmp="$(mktemp)"
  if curl -fsSL --retry 3 --connect-timeout 20 https://getcomposer.org/installer -o "$tmp" &&
     [[ "$(curl -fsSL --retry 3 --connect-timeout 20 https://composer.github.io/installer.sig)" == "$(sha384sum "$tmp" | cut -d' ' -f1)" ]]; then
    "php${PHP_VER}" "$tmp" --install-dir=/usr/local/bin --filename=composer && rc=0
  fi
  rm -f "$tmp"
  return "$rc"
}

panel_download() {
  local tag="${1:-}"
  [[ -n "$tag" ]] || tag="$(latest_release panel "${PANEL_MAJOR:-1}")"
  [[ -n "$tag" ]] || return 1
  mkdir -p "$PANEL_DIR" && cd "$PANEL_DIR" || return 1
  curl -fL --retry 3 --retry-delay 2 --connect-timeout 20 -o panel.tar.gz \
    "https://github.com/pterodactyl/panel/releases/download/${tag}/panel.tar.gz" &&
    tar -xzf panel.tar.gz && rm -f panel.tar.gz &&
    [[ -f "${PANEL_DIR}/artisan" ]] &&
    chmod -R 755 storage/* bootstrap/cache/
}

panel_composer() {
  cd "$PANEL_DIR" && COMPOSER_ALLOW_SUPERUSER=1 "php${PHP_VER}" "$(command -v composer)" \
    install --no-dev --optimize-autoloader --no-interaction
}

panel_art() { "php${PHP_VER}" "${PANEL_DIR}/artisan" "$@"; }

panel_services() {
  chown -R www-data:www-data "$PANEL_DIR"
  if [[ -d "$SYSTEMD_DIR" ]]; then
    cat > "${SYSTEMD_DIR}/pteroq.service" <<UNIT
[Unit]
Description=Pterodactyl Queue Worker
After=redis-server.service

[Service]
User=www-data
Group=www-data
Restart=always
ExecStart=/usr/bin/php${PHP_VER} ${PANEL_DIR}/artisan queue:work --queue=high,standard,low --sleep=3 --tries=3
StartLimitInterval=180
StartLimitBurst=30
RestartSec=5s

[Install]
WantedBy=multi-user.target
UNIT
  fi
  local job="* * * * * php${PHP_VER} ${PANEL_DIR}/artisan schedule:run >> /dev/null 2>&1"
  if have crontab && ! crontab -u www-data -l 2>/dev/null | grep -Fq "${PANEL_DIR}/artisan"; then
    { crontab -u www-data -l 2>/dev/null; echo "$job"; } | crontab -u www-data -
  fi
  if has_systemd; then
    systemctl daemon-reload
    systemctl enable pteroq >>"$LOG_FILE" 2>&1
    systemctl restart pteroq
    return
  fi
  local runner
  runner="$(daemon_runner_path pteroq)"
  daemon_stop pteroq
  cat > "$runner" <<RUN
#!/usr/bin/env bash
while true; do
  runuser -u www-data -- /usr/bin/php${PHP_VER} ${PANEL_DIR}/artisan queue:work --queue=high,standard,low --sleep=3 --tries=3
  sleep 5
done
RUN
  chmod 755 "$runner"
  daemon_setup_ctl pteroq
  daemon_start_bg pteroq
}

panel_repair() {
  PHP_VER="$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;' 2>/dev/null)"
  [[ "$PHP_VER" =~ ^8\.[2345]$ ]] || PHP_VER="8.3"
  info "Panel found ($(panel_installed_version)). Repairing it (your data and key are kept)."
  spin "Starting cron" svc_up cron || warn "Cron did not start."
  spin "Starting services" svc_up mariadb redis-server nginx "php${PHP_VER}-fpm" &&
  spin "Checking Composer" install_composer &&
  spin "Repairing panel files" panel_composer &&
  spin "Clearing cache" panel_art optimize:clear &&
  spin "Updating database" panel_art migrate --seed --force &&
  spin "Restarting services" panel_services &&
  spin "Restarting web server" svc_up "php${PHP_VER}-fpm" nginx ||
    { error "Repair failed. See ${LOG_FILE}"; return 1; }
  success "Panel repaired."
}

panel_nginx() {
  cat > /etc/nginx/sites-available/pterodactyl.conf <<CONF
server {
    listen 80;
    server_name $1;
    root ${PANEL_DIR}/public;
    index index.php;
    client_max_body_size 100m;

    location / {
        try_files \$uri \$uri/ /index.php?\$query_string;
    }

    location ~ \.php\$ {
        fastcgi_split_path_info ^(.+\.php)(/.+)\$;
        fastcgi_pass unix:/run/php/php${PHP_VER}-fpm.sock;
        fastcgi_index index.php;
        include fastcgi_params;
        fastcgi_param PHP_VALUE "upload_max_filesize = 100M \n post_max_size=100M";
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        fastcgi_param HTTP_PROXY "";
    }

    location ~ /\.ht {
        deny all;
    }
}
CONF
  ln -sf /etc/nginx/sites-available/pterodactyl.conf /etc/nginx/sites-enabled/pterodactyl.conf
  nginx -t && svc_up nginx
}

panel_install_is_running() {
  local pid
  pid="$(cat "$PANEL_INSTALL_PID" 2>/dev/null)" || return 1
  [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null
}

panel_install_status_badge() {
  if panel_install_is_running; then
    printf '%s⏳ installing in background%s' "$YELLOW" "$RESET"
  elif [[ -f "$PANEL_INSTALL_STATUS" ]]; then
    local st
    st="$(cat "$PANEL_INSTALL_STATUS" 2>/dev/null)"
    case "$st" in
      completed) printf '%s✔ last install completed%s' "$GREEN" "$RESET" ;;
      failed*)   printf '%s✘ last install failed%s' "$RED" "$RESET" ;;
    esac
  fi
}

panel_follow_install() {
  if [[ ! -f "$PANEL_INSTALL_LOG" ]]; then
    warn "No installation log found."
    return 0
  fi
  echo "${BOLD}Pterodactyl Installation Log${RESET} (${DIM}Press Ctrl+C to detach without stopping the install${RESET})"
  line
  if panel_install_is_running; then
    trap 'echo; info "Detached from log viewer. Installation continues in background."; trap - INT; return 0' INT
    tail -n 30 -f "$PANEL_INSTALL_LOG" &
    local tpid=$!
    while panel_install_is_running; do
      sleep 1
    done
    sleep 1
    kill "$tpid" 2>/dev/null || true
    wait "$tpid" 2>/dev/null || true
    trap - INT
    echo
    if [[ "$(cat "$PANEL_INSTALL_STATUS" 2>/dev/null)" == completed ]]; then
      success "Background installation finished successfully!"
    else
      error "Background installation failed. Review ${PANEL_INSTALL_LOG}."
    fi
  else
    tail -n 50 "$PANEL_INSTALL_LOG"
  fi
}

panel_run_install_job() {
  local bg_mode="${1:-0}"
  local marker="${STATE_DIR}/panel.installing"
  local step_fn="spin"
  if ((bg_mode)); then
    LOG_FILE="$PANEL_INSTALL_LOG"
    step_fn="bg_step"
  fi

  bg_step() {
    local msg="$1"; shift
    printf '[%s] ==> %s\n' "$(date '+%F %T')" "$msg" >> "$PANEL_INSTALL_LOG"
    if "$@" </dev/null >>"$PANEL_INSTALL_LOG" 2>&1; then
      printf '[%s] [OK] %s\n' "$(date '+%F %T')" "$msg" >> "$PANEL_INSTALL_LOG"
      return 0
    else
      local rc=$?
      printf '[%s] [FAIL] %s (exit %d)\n' "$(date '+%F %T')" "$msg" "$rc" >> "$PANEL_INSTALL_LOG"
      return "$rc"
    fi
  }

  _panel_install_steps() {
    "$step_fn" "Installing requirements (Panel v${PANEL_MAJOR})" panel_packages "$PANEL_MAJOR" || { fail_msg="requirements"; return 1; }
    PHP_VER="$(panel_php_version "$PANEL_MAJOR")"

    local svc
    for svc in mariadb redis-server nginx "php${PHP_VER}-fpm"; do
      "$step_fn" "Starting ${svc}" svc_up "$svc" || { fail_msg="${svc}"; return 1; }
    done
    "$step_fn" "Starting cron" svc_up cron || warn "Cron did not start: scheduled panel tasks will not run."

    if [[ ! -f "$marker" ]] && [[ -n "$(mysql -N -e 'SHOW TABLES FROM panel' 2>/dev/null)" ]]; then
      fail_msg="database 'panel' already has data"
      return 1
    fi
    touch "$marker"

    "$step_fn" "Installing Composer" install_composer &&
    "$step_fn" "Downloading Panel (${PANEL_TAG})" panel_download "$PANEL_TAG" &&
    "$step_fn" "Installing Panel packages" panel_composer || { fail_msg="panel download/composer"; return 1; }

    local pass
    pass="$(openssl rand -hex 24)"
    mysql <<SQL || { fail_msg="database setup"; return 1; }
CREATE DATABASE IF NOT EXISTS panel;
CREATE USER IF NOT EXISTS 'pterodactyl'@'127.0.0.1' IDENTIFIED BY '${pass}';
ALTER USER 'pterodactyl'@'127.0.0.1' IDENTIFIED BY '${pass}';
GRANT ALL PRIVILEGES ON panel.* TO 'pterodactyl'@'127.0.0.1' WITH GRANT OPTION;
SQL

    [[ -f "${PANEL_DIR}/.env" ]] || cp "${PANEL_DIR}/.env.example" "${PANEL_DIR}/.env"
    chmod 640 "${PANEL_DIR}/.env"
    grep -q '^APP_KEY=base64:' "${PANEL_DIR}/.env" || panel_art key:generate --force >>"$LOG_FILE" 2>&1 || { fail_msg="APP_KEY"; return 1; }

    "$step_fn" "Saving settings" panel_art p:environment:setup -n --author="$P_EMAIL" --url="${P_SCHEME}://${P_DOMAIN}" \
      --timezone="$P_TZ" --cache=redis --session=redis --queue=redis --settings-ui=true \
      --redis-host=127.0.0.1 --redis-pass=null --redis-port=6379 &&
    "$step_fn" "Linking database" panel_art p:environment:database -n --host=127.0.0.1 --port=3306 \
      --database=panel --username=pterodactyl --password="$pass" &&
    "$step_fn" "Creating tables" panel_art migrate --seed --force || { fail_msg="artisan setup/migrate"; return 1; }

    if ((P_TUNNEL)); then
      sed -i '/^TRUSTED_PROXIES=/d' "${PANEL_DIR}/.env"
      printf '\nTRUSTED_PROXIES=127.0.0.1\n' >> "${PANEL_DIR}/.env"
    fi

    if [[ -n "${ADMIN_USER:-}" && -n "${ADMIN_PASS:-}" ]]; then
      "$step_fn" "Creating admin user (${ADMIN_USER})" panel_art p:user:make \
        --email="$P_EMAIL" --username="$ADMIN_USER" \
        --name-first="${ADMIN_FIRST:-Admin}" --name-last="${ADMIN_LAST:-User}" \
        --password="$ADMIN_PASS" --admin=1 --no-interaction ||
        warn "Admin creation failed. Later run: php${PHP_VER} ${PANEL_DIR}/artisan p:user:make"
    fi

    "$step_fn" "Starting services" panel_services &&
    "$step_fn" "Configuring web server" panel_nginx "$P_DOMAIN" || { fail_msg="services/nginx"; return 1; }

    if ((P_SSL)); then
      "$step_fn" "Getting SSL certificate" certbot --nginx -d "$P_DOMAIN" -m "$P_EMAIL" \
        --agree-tos --redirect --non-interactive ||
        warn "SSL failed. Fix DNS, then use 'Nginx + Free SSL' in the menu."
    fi
    return 0
  }

  local fail_msg="" rc=0
  _panel_install_steps || rc=$?
  unset ADMIN_PASS

  if ((rc == 0)); then
    rm -f "$marker"
    echo "completed" > "$PANEL_INSTALL_STATUS"
    if ((bg_mode)); then
      printf '[%s] [DONE] Panel ready: %s://%s\n' "$(date '+%F %T')" "$P_SCHEME" "$P_DOMAIN" >> "$PANEL_INSTALL_LOG"
    else
      success "Panel v${PANEL_MAJOR} (${PANEL_TAG}) ready: ${P_SCHEME}://${P_DOMAIN}"
      ((P_TUNNEL)) && info "In Cloudflare, point ${P_DOMAIN} to http://localhost:80"
      warn "Save APP_KEY from ${PANEL_DIR}/.env somewhere safe."
    fi
    return 0
  else
    echo "failed: ${fail_msg:-error}" > "$PANEL_INSTALL_STATUS"
    if ((bg_mode)); then
      printf '[%s] [ERROR] Installation failed at: %s\n' "$(date '+%F %T')" "${fail_msg:-unknown}" >> "$PANEL_INSTALL_LOG"
    else
      error "Installation failed (${fail_msg:-see log}). See ${LOG_FILE}"
    fi
    return 1
  fi
}

pterodactyl_install() {
  need_root || return 1
  need_apt || return 1
  if panel_install_is_running; then
    warn "A Pterodactyl installation is already running in the background."
    ask_yes_no "View live installation progress?" && panel_follow_install
    return 0
  fi

  local marker="${STATE_DIR}/panel.installing"
  if [[ -f "${PANEL_DIR}/.env" && ! -f "$marker" ]]; then
    if have php && [[ -f "${PANEL_DIR}/artisan" ]]; then
      panel_repair
      return
    fi
    warn "Old panel files found, but the panel is incomplete."
    ask_yes_no "Run a full install? Your .env is backed up and its key kept." || return 0
    cp -a "${PANEL_DIR}/.env" "${BACKUP_DIR}/panel-env-$(date +%Y%m%d-%H%M%S).bak" || return 1
  fi

  echo "Choose Pterodactyl Panel version:"
  item 1 "Panel v1 (Stable 1.x)"
  item 2 "Panel v2 (Latest 2.x)"
  item 0 "Cancel"
  read -r -p "Choice [1]: " vchoice
  local panel_major="1" panel_tag=""
  case "${vchoice:-1}" in
    1) panel_major="1" ;;
    2) panel_major="2" ;;
    0) warn "Cancelled."; return 0 ;;
    *) warn "Invalid selection."; return 1 ;;
  esac

  info "Checking latest Pterodactyl Panel v${panel_major} release..."
  panel_tag="$(latest_release panel "$panel_major")"
  if [[ -z "$panel_tag" && "$panel_major" == "2" ]]; then
    panel_tag="$(latest_release_any panel 2)"
    if [[ -n "$panel_tag" ]]; then
      warn "Only pre-release v2 tag found: ${panel_tag}"
      ask_yes_no "Install ${panel_tag}?" || return 0
    fi
  fi
  if [[ -z "$panel_tag" ]]; then
    error "Could not find a Pterodactyl Panel v${panel_major} release on GitHub."
    return 1
  fi
  success "Selected Pterodactyl Panel ${panel_tag}."

  local domain email tz ssl=0 scheme="http" tunnel=0
  ask_value domain "Panel domain (example: panel.example.com)" valid_domain || return 0
  ask_value email "Your email" valid_email || return 0
  ask_value tz "Timezone [Asia/Kolkata]" valid_timezone "Asia/Kolkata" || return 0
  if ask_yes_no "Will this domain go through Cloudflare Tunnel?"; then
    tunnel=1; scheme="https"
  elif ask_yes_no "Add free SSL (domain must point here; accepts Let's Encrypt terms)?"; then
    ssl=1; scheme="https"
  fi

  local free_kb
  free_kb="$(df -Pk /var 2>/dev/null | awk 'NR==2 {print $4}')"
  if [[ "$free_kb" =~ ^[0-9]+$ ]] && ((free_kb < 2097152)); then
    warn "Less than 2 GB of disk space is free."
    ask_yes_no "Continue anyway?" || return 0
  fi

  local admin_user="" admin_first="Admin" admin_last="User" admin_pass=""
  echo; info "Admin account details:"
  ask_value admin_user "Admin username [admin]" valid_name "admin" || return 0
  ask_value admin_first "First name [Admin]" valid_name "Admin" || return 0
  ask_value admin_last "Last name [User]" valid_name "User" || return 0
  while true; do
    admin_pass="$(read_secret 'Admin password (min 8 chars): ')"
    if [[ "${#admin_pass}" -ge 8 ]]; then
      break
    fi
    warn "Password must be at least 8 characters."
  done

  PANEL_MAJOR="$panel_major"
  PANEL_TAG="$panel_tag"
  P_DOMAIN="$domain"
  P_EMAIL="$email"
  P_TZ="$tz"
  P_SSL="$ssl"
  P_SCHEME="$scheme"
  P_TUNNEL="$tunnel"
  ADMIN_USER="$admin_user"
  ADMIN_FIRST="$admin_first"
  ADMIN_LAST="$admin_last"
  ADMIN_PASS="$admin_pass"

  if ask_yes_no "Run installation in the background? (Continues safely if SSH disconnects)"; then
    : > "$PANEL_INSTALL_LOG"
    echo "running" > "$PANEL_INSTALL_STATUS"
    (
      trap '' HUP
      panel_run_install_job 1
    ) </dev/null >>"$PANEL_INSTALL_LOG" 2>&1 &
    local bg_pid=$!
    echo "$bg_pid" > "$PANEL_INSTALL_PID"
    disown "$bg_pid" 2>/dev/null || true
    success "Installation started in background (PID ${bg_pid})."
    info "Log file: ${PANEL_INSTALL_LOG}"
    if ask_yes_no "Watch live installation progress now?"; then
      panel_follow_install
    fi
    return 0
  fi

  panel_run_install_job 0
}


env_value() {
  sed -n "s/^$1=//p" "$2" | head -n 1 | tr -d "\"'\r"
}

pterodactyl_uninstall() {
  need_root || return 1
  local dir="$PANEL_DIR" bak db="" user="" answer u f
  [[ -f "${dir}/artisan" ]] || { warn "No Pterodactyl panel found in ${dir}."; return 0; }

  warn "This removes the panel files, queue worker, cron job and Nginx site."
  read -r -p "Type DELETE to continue: " answer
  [[ "$answer" == "DELETE" ]] || { info "Cancelled."; return 0; }

  bak="${BACKUP_DIR}/panel-removed-$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$bak"
  if [[ -f "${dir}/.env" ]]; then
    db="$(env_value DB_DATABASE "${dir}/.env")"
    user="$(env_value DB_USERNAME "${dir}/.env")"
  fi
  spin "Backing up panel files" tar -czf "${bak}/panel.tar.gz" -C /var/www pterodactyl ||
    { error "Backup failed. Nothing was removed."; return 1; }

  have mysqldump && svc_up mariadb >>"$LOG_FILE" 2>&1
  if valid_name "$db" && have mysqldump &&
     ask_yes_no "Also delete the database '${db}' (servers, users, nodes)?"; then
    if mysqldump --single-transaction "$db" > "${bak}/database.sql" 2>>"$LOG_FILE"; then
      mysql -e "DROP DATABASE \`${db}\`;" && success "Database deleted."
      if valid_name "$user" && [[ "$user" != "root" ]]; then
        mysql -e "DROP USER IF EXISTS '${user}'@'127.0.0.1'; DROP USER IF EXISTS '${user}'@'localhost';" || true
      fi
    else
      error "Database backup failed, so the database was kept."
    fi
  fi

  if has_systemd; then systemctl disable --now pteroq 2>/dev/null || true; fi
  daemon_remove_ctl pteroq
  rm -f "${SYSTEMD_DIR}/pteroq.service" \
        /etc/nginx/sites-enabled/pterodactyl.conf /etc/nginx/sites-available/pterodactyl.conf
  for u in root www-data; do
    if crontab -u "$u" -l 2>/dev/null | grep -q "${dir}/artisan"; then
      crontab -u "$u" -l | grep -v "${dir}/artisan" | crontab -u "$u" -
    fi
  done
  rm -rf "$dir"
  if has_systemd; then systemctl daemon-reload; fi
  svc_up nginx >>"$LOG_FILE" 2>&1 || true
  success "Panel removed. Backup saved in ${bak}"
  info "Nginx, PHP, MariaDB and Wings are still installed."
}

# ------------------------------- Nginx + SSL --------------------------------

nginx_ssl_setup() {
  need_root || return 1
  need_apt || return 1
  local domain email port conf
  ask_value domain "Domain (example: panel.example.com)" valid_domain || return 0
  ask_value email "Email for SSL notices" valid_email || return 0
  info "Point the domain's DNS to this server first."
  ask_yes_no "Agree to the Let's Encrypt terms and continue?" || return 0

  spin "Updating package lists" apt_update || return 1
  spin "Installing Nginx and Certbot" apt_install nginx certbot python3-certbot-nginx || return 1

  if ! grep -RqsE "server_name[[:space:]]+([^;]*[[:space:]])?${domain//./\\.}([[:space:]]|;)" \
       /etc/nginx/sites-enabled /etc/nginx/conf.d; then
    ask_value port "Local app port to serve on this domain (example: 3000)" valid_port || return 0
    conf="/etc/nginx/sites-available/${domain}.conf"
    [[ -e "$conf" ]] && { error "${conf} already exists. Check it first."; return 1; }
    cat > "$conf" <<EOF
server {
    listen 80;
    $([[ -f /proc/net/if_inet6 ]] && echo "listen [::]:80;")
    server_name ${domain};

    location / {
        proxy_pass http://127.0.0.1:${port};
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
    }
}
EOF
    ln -s "$conf" "/etc/nginx/sites-enabled/${domain}.conf"
    if ! nginx -t >>"$LOG_FILE" 2>&1; then
      rm -f "/etc/nginx/sites-enabled/${domain}.conf" "$conf"
      error "Nginx config test failed. See ${LOG_FILE}"
      return 1
    fi
  fi

  if have ufw && ufw status | grep -q "Status: active"; then
    ufw allow 80/tcp >/dev/null
    ufw allow 443/tcp >/dev/null
  fi
  svc_up nginx || { error "Nginx failed to start."; return 1; }
  spin "Getting free SSL certificate" certbot --nginx -d "$domain" -m "$email" \
    --agree-tos --redirect --non-interactive ||
    { error "SSL failed. Check DNS and ports 80/443. Log: ${LOG_FILE}"; return 1; }
  success "https://${domain} is ready."
}

install_node() {
  need_root || return 1
  echo "Choose Node.js version:"
  item 1 "20 LTS"
  item 2 "22 LTS"
  item 3 "24 Current/LTS"
  item 4 "Distribution default package"
  item 0 "Cancel"
  read -r -p "Choice [0-4]: " choice
  local major=""
  case "$choice" in
    [123]) need_apt || return 1 ;;&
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
  local tmp_gpg
  tmp_gpg="$(mktemp)"
  if ! curl -fsSL --retry 3 --connect-timeout 20 "https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key" -o "$tmp_gpg"; then
    rm -f "$tmp_gpg"
    error "Failed to fetch NodeSource GPG key."
    return 1
  fi
  gpg --dearmor --yes -o /etc/apt/keyrings/nodesource.gpg < "$tmp_gpg" || { rm -f "$tmp_gpg"; error "Failed to import NodeSource GPG key."; return 1; }
  rm -f "$tmp_gpg"
  chmod 0644 /etc/apt/keyrings/nodesource.gpg
  echo "deb [arch=${ARCH} signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_${major}.x nodistro main" \
    > /etc/apt/sources.list.d/nodesource.list
  apt_update || return 1
  apt_install nodejs || return 1
  node --version
  npm --version
  success "Node.js ${major}.x installed."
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

install_java() {
  need_root || return 1
  need_apt || return 1
  echo "Choose Java OpenJDK version:"
  item 1 "Java 17 $(pkg_available openjdk-17-jdk && printf '%s[Available]%s' "$GREEN" "$RESET" || printf '%s[Unavailable]%s' "$DIM" "$RESET")"
  item 2 "Java 21 $(pkg_available openjdk-21-jdk && printf '%s[Available]%s' "$GREEN" "$RESET" || printf '%s[Unavailable]%s' "$DIM" "$RESET")"
  item 3 "Java 25 $(pkg_available openjdk-25-jdk && printf '%s[Available]%s' "$GREEN" "$RESET" || printf '%s[Unavailable]%s' "$DIM" "$RESET")"
  item 4 "List all available OpenJDK packages in APT"
  item 0 "Cancel"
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

applications_menu() {
  while true; do
    banner
    echo "${BOLD}APPLICATIONS${RESET}"
    item 1 "Node.js   $(badge_cmd node)"
    item 2 "Python    $(badge_cmd python3)"
    item 3 "Java      $(badge_cmd java)"
    item 0 "Back"
    line
    read -r -p "Select: " c || return 0
    case "$c" in
      1) run_action install_node; pause ;;
      2) run_action install_python; pause ;;
      3) run_action install_java; pause ;;
      0) return 0 ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

pterodactyl_menu() {
  while true; do
    banner
    local pver="" pstatus=""
    if [[ -f "${PANEL_DIR}/artisan" ]]; then
      pver="${GREEN}● $(panel_installed_version)${RESET}"
      pstatus="$(badge_service pteroq.service)"
    fi
    echo "${BOLD}PTERODACTYL${RESET}  ${pver} ${pstatus}"
    local ist
    ist="$(panel_install_status_badge)"
    [[ -n "$ist" ]] && printf '  %s\n' "$ist"
    section "PANEL"
    item 1 "Install / Fix"
    item 2 "Uninstall"
    if [[ -f "$PANEL_INSTALL_LOG" ]]; then
      item 5 "View Install Progress / Log"
    fi
    section "WINGS"
    item 3 "Wings Manager        $(badge_cmd wings) $(badge_service wings.service)"
    section "SSL"
    item 4 "Nginx + Free SSL     $(badge_cmd nginx)"
    echo
    item 0 "Back"
    line
    read -r -p "Select: " c || return 0
    case "$c" in
      1) run_action pterodactyl_install; pause ;;
      2) run_action pterodactyl_uninstall; pause ;;
      3) wings_menu ;;
      4) run_action nginx_ssl_setup; pause ;;
      5) [[ -f "$PANEL_INSTALL_LOG" ]] && { run_action panel_follow_install; pause; } || { warn "Invalid selection."; pause; } ;;
      0) return 0 ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

main_menu() {
  while true; do
    banner
    section "MAIN MENU"
    item 1 "Pterodactyl          Panel, Wings, SSL"
    item 2 "Cloudflare Tunnel    $(badge_cmd cloudflared)"
    item 3 "Applications         Node.js, Python, Java"
    item 4 "Docker & Compose     $(badge_cmd docker)"
    item 5 "Network & DNS"
    item 6 "Utilities            Fastfetch, btop, Git, Vim"
    item 7 "Security             UFW, Fail2ban, SSH"
    section "SERVER"
    item 8 "VPS Diagnostics"
    item 9 "Installed Overview"
    item 10 "Backup & Restore"
    item 11 "Service Manager"
    item 12 "System Cleanup"
    item 13 "Refresh Requirements"
    echo
    item 0 "Exit"
    line
    read -r -p " ${BOLD}Select ›${RESET} " choice || exit 0
    case "$choice" in
      1)  pterodactyl_menu ;;
      2)  cloudflare_menu ;;
      3)  applications_menu ;;
      4)  confirm_install "Docker and Docker Compose" install_docker; pause ;;
      5)  network_menu ;;
      6)  utilities_menu ;;
      7)  security_menu ;;
      8)  run_action vps_diagnostics; pause ;;
      9)  run_action installed_overview; pause ;;
      10) backup_menu ;;
      11) service_menu ;;
      12) run_action system_cleanup; pause ;;
      13) rm -f "$DEPS_STAMP"; run_action ensure_dependencies_once; pause ;;
      0)  echo "Thank you for using ${APP_NAME}."; exit 0 ;;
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
      [[ -f "$0" ]] && exec sudo bash "$0" "$@"
      # Started as bash <(curl ...): sudo cannot reopen that stream, so fetch again.
      exec sudo bash -c 'bash <(curl -fsSL https://raw.githubusercontent.com/GAMERADITYA764/linux/main/install.sh)'
    fi
    need_root || exit 1
  fi

  init_state || exit 1
  ensure_dependencies_once || exit 1
  main_menu
}

main "$@"
