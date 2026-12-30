#!/usr/bin/env bash
# =============================================================================
# Gamer_Aditya (v2.0.0)
# Pterodactyl, Web & Tunnel Manager & VPS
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

svc_resolve_sysv_name() {
  local n="$1"
  if [[ "$n" == "mariadb" && ! -e /etc/init.d/mariadb && -e /etc/init.d/mysql ]]; then
    echo "mysql"
  elif [[ "$n" == "mysql" && ! -e /etc/init.d/mysql && -e /etc/init.d/mariadb ]]; then
    echo "mariadb"
  else
    echo "$n"
  fi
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
  local resolved
  resolved="$(svc_resolve_sysv_name "$name")"
  case "$(init_system)" in
    openrc) rc-service "$resolved" status >/dev/null 2>&1 ;;
    sysv)
      service "$resolved" status >/dev/null 2>&1 && return 0
      pgrep -x "$name" >/dev/null 2>&1 || pgrep -x "$resolved" >/dev/null 2>&1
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
  local resolved
  resolved="$(svc_resolve_sysv_name "$name")"
  [[ -e "/etc/init.d/${resolved}" ]]
}

# Start services with systemd, OpenRC, or SysVinit (+ enable auto-start).
svc_start() {
  local n init_sys resolved
  init_sys="$(init_system)"
  for n in "$@"; do
    case "$init_sys" in
      systemd)
        systemctl enable "$n" >>"$LOG_FILE" 2>&1 || true
        systemctl restart "$n" || return 1
        ;;
      openrc)
        resolved="$(svc_resolve_sysv_name "$n")"
        rc-update add "$resolved" default >>"$LOG_FILE" 2>&1 || true
        rc-service "$resolved" restart || return 1
        ;;
      sysv)
        resolved="$(svc_resolve_sysv_name "$n")"
        have update-rc.d && update-rc.d "$resolved" defaults >>"$LOG_FILE" 2>&1 || true
        service "$resolved" restart || service "$resolved" start || return 1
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
  for cmd in curl jq openssl tar; do
    have "$cmd" || { missing=1; break; }
  done
  [[ -f "$DEPS_STAMP" && "$missing" -eq 0 ]] && return 0

  clear 2>/dev/null || true
  printf '\n  %sInstalling essential requirements%s\n\n' "$BOLD$CYAN" "$RESET"
  export DEBIAN_FRONTEND=noninteractive

  local -a to_install=()
  [[ -e /etc/ssl/certs/ca-certificates.crt ]] || to_install+=(ca-certificates)
  for cmd in curl jq openssl tar; do
    have "$cmd" || to_install+=("$cmd")
  done

  if ((${#to_install[@]} > 0)); then
    spin "Updating package lists" apt_update ||
      warn "Package list update had errors. Trying to continue."
    local -a avail=()
    for pkg in "${to_install[@]}"; do
      pkg_available "$pkg" && avail+=("$pkg")
    done
    if ((${#avail[@]} > 0)); then
      spin "Installing ${avail[*]}" apt_install "${avail[@]}" || warn "Some packages failed to install."
    fi
  fi

  for cmd in curl jq openssl tar; do
    have "$cmd" || { error "Required tool '${cmd}' is missing."; failed=1; }
  done

  if ((failed)); then
    printf '\n'; error "Setup failed. Details: ${LOG_FILE}"
    return 1
  fi
  touch "$DEPS_STAMP"
  printf '\n  %sEssential requirements ready.%s\n' "$GREEN" "$RESET"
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

  if [[ -f "$CF_ENV" ]] || svc_is_active cloudflared.service; then
    warn "An existing Cloudflare Tunnel configuration was detected on this server."
    ask_yes_no "Replace the existing tunnel token and restart cloudflared?" || { info "Cancelled."; return 0; }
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

cloudflare_diagnostics() {
  banner
  echo "${BOLD}CLOUDFLARE TUNNEL & ORIGIN DIAGNOSTICS (1033 / 502 / 503)${RESET}"
  line
  printf '  %-24s %s\n' "cloudflared binary:" "$(badge_cmd cloudflared)"
  printf '  %-24s %s\n' "Tunnel service:" "$(badge_service cloudflared.service)"
  printf '  %-24s %s\n' "Token env file:" "$([[ -s "$CF_ENV" ]] && echo "${GREEN}present${RESET}" || echo "${YELLOW}missing${RESET}")"
  printf '  %-24s %s\n' "Nginx status:" "$(badge_service nginx.service)"
  detect_panel_dir >/dev/null 2>&1 || true
  if [[ -f "${PANEL_DIR}/artisan" ]]; then
    panel_detect_php
    printf '  %-24s %s\n' "PHP-FPM (${PHP_VER}):" "$(badge_service "php${PHP_VER}-fpm.service")"
    if [[ -f "${PANEL_DIR}/storage/framework/down" ]]; then
      printf '  %-24s %s\n' "Laravel Maintenance:" "${RED}ACTIVE (causes 503 - run --panel-fix)${RESET}"
    else
      printf '  %-24s %s\n' "Laravel Maintenance:" "${GREEN}off${RESET}"
    fi
  fi
  echo
  echo "${BOLD}Local Origin Ports (80 / 443):${RESET}"
  ss -tuln 2>/dev/null | grep -E ':(80|443)\b' || warn "Nothing listening on port 80 or 443 (causes 502 Bad Gateway)."
  echo
  echo "${BOLD}Cloudflare Edge Connectivity:${RESET}"
  ping -c 1 -W 2 1.1.1.1 >/dev/null 2>&1 && success "IPv4 reachable (1.1.1.1)" || warn "1.1.1.1 unreachable."
  echo
  echo "${BOLD}Recent Tunnel Logs (check for 1033 / QUIC / auth errors):${RESET}"
  if has_systemd; then
    journalctl -u cloudflared -n 20 --no-pager 2>/dev/null || warn "No journal logs."
  elif [[ -f "$CF_LOG" ]]; then
    tail -n 20 "$CF_LOG"
  else
    warn "No cloudflared log file found."
  fi
  line
}

cloudflare_restart() {
  need_root || return 1
  have cloudflared || { error "cloudflared is not installed."; return 1; }

  local i since
  if has_systemd; then
    if svc_exists cloudflared; then
      since="$(date +%s)"
      spin "Restarting cloudflared service" systemctl restart cloudflared || {
        error "Failed to restart cloudflared."
        return 1
      }
      for ((i = 0; i < 15; i++)); do
        if journalctl -u cloudflared --since "@${since}" --no-pager 2>/dev/null |
           grep -q "Registered tunnel connection"; then
          success "Cloudflare Tunnel restarted and connected."
          return 0
        fi
        sleep 1
      done
      if systemctl is-active --quiet cloudflared; then
        warn "cloudflared restarted, still connecting in the background. Check: journalctl -u cloudflared -n 30"
        return 0
      fi
      error "cloudflared failed to stay active. Check: journalctl -u cloudflared -n 30"
      return 1
    elif [[ -s "$CF_ENV" ]]; then
      spin "Starting cloudflared (auto)" cf_try auto && {
        success "Cloudflare Tunnel started and connected."
        return 0
      }
      warn "Could not verify connection immediately; it will keep retrying in the background."
      return 0
    else
      warn "No configured Cloudflare Tunnel service found. Use 'Connect Tunnel' first."
      return 1
    fi
  fi

  if [[ -x "$(daemon_runner_path cloudflared)" ]]; then
    : > "$CF_LOG"
    spin "Restarting cloudflared" daemon_start_bg cloudflared || {
      error "Failed to restart cloudflared."
      return 1
    }
    for ((i = 0; i < 15; i++)); do
      if grep -q "Registered tunnel connection" "$CF_LOG" 2>/dev/null; then
        success "Cloudflare Tunnel restarted and connected."
        return 0
      fi
      sleep 1
    done
    if daemon_is_running cloudflared; then
      warn "cloudflared restarted, still connecting in the background. Check: tail -n 30 ${CF_LOG}"
      return 0
    fi
    error "cloudflared failed to stay running. Check: tail -n 30 ${CF_LOG}"
    return 1
  elif [[ -s "$CF_ENV" ]]; then
    spin "Starting cloudflared (auto)" cf_try_nosystemd auto && {
      success "Cloudflare Tunnel started and connected."
      return 0
    }
    warn "Could not verify connection immediately; it will keep retrying in the background."
    return 0
  else
    warn "No configured Cloudflare Tunnel found. Use 'Connect Tunnel' first."
    return 1
  fi
}

cloudflare_menu() {
  while true; do
    banner
    echo "${BOLD}CLOUDFLARE TUNNEL${RESET}  $(badge_cmd cloudflared) $(badge_service cloudflared.service)"
    item 1 "Install"
    item 2 "Connect Tunnel"
    item 3 "Restart Tunnel"
    item 4 "Diagnostics (1033 / 502 / 503)"
    item 5 "Uninstall"
    item 0 "Back"
    line
    read -r -p "Select: " c || return 0
    case "$c" in
      1) run_action cloudflared_package_install; pause ;;
      2) run_action cloudflare_connect; pause ;;
      3) run_action cloudflare_restart; pause ;;
      4) run_action cloudflare_diagnostics; pause ;;
      5) run_action cloudflare_uninstall; pause ;;
      0) return 0 ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

# ------------------------------- Network Tools ------------------------------

dns_diagnostics() {
  if ! have dig; then
    apt_install dnsutils || { error "dig (dnsutils) is required for DNS diagnostics."; return 1; }
  fi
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

detect_wings_bin() {
  local b
  for b in "${WINGS_BIN:-}" "$(command -v wings 2>/dev/null || true)" /usr/local/bin/wings /usr/bin/wings /bin/wings; do
    [[ -n "$b" && -x "$b" ]] && { WINGS_BIN="$b"; return 0; }
  done
  WINGS_BIN="/usr/local/bin/wings"
  return 1
}

install_wings_binary() {
  need_root || return 1
  local url tmp wtag target_bin
  wtag="$(latest_v1 wings)"
  [[ -n "$wtag" ]] || { error "Could not find a Wings release."; return 1; }
  case "$ARCH" in
    amd64) url="https://github.com/pterodactyl/wings/releases/download/${wtag}/wings_linux_amd64" ;;
    arm64) url="https://github.com/pterodactyl/wings/releases/download/${wtag}/wings_linux_arm64" ;;
  esac
  detect_wings_bin >/dev/null 2>&1 || true
  target_bin="$WINGS_BIN"

  tmp="$(mktemp)"
  info "Downloading Pterodactyl Wings ${wtag} for ${ARCH}..."
  if have curl; then
    curl -fL --retry 3 --connect-timeout 20 -o "$tmp" "$url"
  elif have wget; then
    wget -qO "$tmp" "$url"
  else
    rm -f "$tmp"; error "Neither curl nor wget is available."; return 1
  fi || { rm -f "$tmp"; error "Failed to download Wings binary."; return 1; }

  local was_running=0
  if svc_is_active wings.service; then
    was_running=1
    wings_action stop >/dev/null 2>&1 || true
  fi

  install -o root -g root -m 0755 "$tmp" "$target_bin" ||
    { rm -f "$tmp"; error "Could not install Wings."; return 1; }
  rm -f "$tmp"
  WINGS_BIN="$target_bin"
  "$WINGS_BIN" --version 2>/dev/null || "$WINGS_BIN" version 2>/dev/null || true
  success "Wings binary (${wtag}) installed at ${WINGS_BIN}."

  # Automatically ensure wings.service (or non-systemd runner) is created, enabled, and started
  wings_setup_service 1 || warn "Wings binary installed, but service setup had warnings."
  if ((was_running)) && ! svc_is_active wings.service; then
    wings_action start || true
  fi
}

wings_configure_interactive() {
  need_root || return 1
  detect_wings_bin || { warn "Install Wings binary first (option 1)."; return 1; }
  mkdir -p /etc/pterodactyl

  echo "${BOLD}Configure Wings (${WINGS_CONFIG})${RESET}"
  item 1 "Paste Auto-Deploy command from Panel (wings configure ...)"
  item 2 "Paste raw config.yml contents"
  item 0 "Skip / Cancel"
  read -r -p "Choice [1]: " cfg_mode
  case "${cfg_mode:-1}" in
    1)
      local cmd_line="" panel_url="" token="" node_id="" insecure=0
      flush_input
      echo "In your Panel -> Nodes -> Your Node -> Configuration -> Generate Token, copy the command and paste it below:"
      read -r -p "Paste command: " cmd_line || return 1
      if [[ "$cmd_line" =~ --panel-url[=[:space:]]+([^[:space:]]+) ]]; then
        panel_url="${BASH_REMATCH[1]//[\"\']/}"
      fi
      if [[ "$cmd_line" =~ --token[=[:space:]]+([^[:space:]]+) ]]; then
        token="${BASH_REMATCH[1]//[\"\']/}"
      fi
      if [[ "$cmd_line" =~ --node[=[:space:]]+([0-9]+) ]]; then
        node_id="${BASH_REMATCH[1]}"
      fi
      [[ "$cmd_line" == *"--allow-insecure"* ]] && insecure=1

      if [[ -z "$panel_url" || -z "$token" || -z "$node_id" ]]; then
        error "Could not parse --panel-url, --token, and --node from what you pasted."
        return 1
      fi
      local -a cfg_args=(configure --panel-url "$panel_url" --token "$token" --node "$node_id")
      if ((insecure)) || ask_yes_no "Allow insecure/self-signed SSL when connecting to Panel?"; then
        cfg_args+=(--allow-insecure)
      fi
      "$WINGS_BIN" "${cfg_args[@]}" || { error "wings configure failed."; return 1; }
      chmod 600 "$WINGS_CONFIG" 2>/dev/null || true
      success "Wings config.yml generated at ${WINGS_CONFIG}."
      ;;
    2)
      echo "Paste config.yml below. When finished, type EOF on a new line and press Enter:"
      local tmp_cfg
      tmp_cfg="$(mktemp)"
      local line_in
      while IFS= read -r line_in; do
        [[ "$line_in" == "EOF" ]] && break
        printf '%s\n' "$line_in" >> "$tmp_cfg"
      done
      if [[ ! -s "$tmp_cfg" ]]; then
        rm -f "$tmp_cfg"
        warn "Empty config; nothing saved."
        return 1
      fi
      install -o root -g root -m 0600 "$tmp_cfg" "$WINGS_CONFIG"
      rm -f "$tmp_cfg"
      success "Saved ${WINGS_CONFIG}."
      ;;
    0)
      return 1
      ;;
    *)
      warn "Invalid selection."
      return 1
      ;;
  esac
}

wings_setup_service() {
  local auto_mode="${1:-0}"
  need_root || return 1
  detect_wings_bin || { warn "Install Wings binary first (option 1)."; return 1; }

  if ! have docker; then
    warn "Docker is not installed yet (required by Wings)."
    if ((auto_mode == 0)) && ask_yes_no "Install Docker now?"; then
      install_docker || return 1
    elif ((auto_mode == 1)); then
      install_docker || warn "Docker installation failed; Wings needs Docker to run."
    fi
  fi

  mkdir -p /etc/pterodactyl
  if [[ ! -s "$WINGS_CONFIG" ]]; then
    warn "Wings config.yml is missing at ${WINGS_CONFIG}."
    if [[ -t 0 ]] && ask_yes_no "Configure Wings now (paste Panel Auto-Deploy command or config.yml)?"; then
      wings_configure_interactive || true
    fi
    if [[ ! -s "$WINGS_CONFIG" ]] && ((auto_mode == 0)); then
      ask_yes_no "Create Wings service anyway without config.yml?" || return 0
    fi
  fi

  if has_systemd; then
    local existing_unit=""
    if [[ -f "$WINGS_SERVICE" ]]; then
      existing_unit="$WINGS_SERVICE"
    elif [[ -f "/lib/systemd/system/wings.service" ]]; then
      existing_unit="/lib/systemd/system/wings.service"
    fi

    local write_unit=1
    if [[ -n "$existing_unit" ]]; then
      if grep -qF "ExecStart=${WINGS_BIN}" "$existing_unit" 2>/dev/null; then
        info "Existing Wings service found at ${existing_unit} (already points to ${WINGS_BIN})."
        if ((auto_mode == 0)) && ! ask_yes_no "Overwrite existing ${existing_unit}?"; then
          write_unit=0
        fi
      else
        warn "Existing ${existing_unit} points to a different binary; backing up and updating."
      fi
      if ((write_unit)); then
        mkdir -p "$BACKUP_DIR"
        cp -a "$existing_unit" "${BACKUP_DIR}/wings.service.$(date +%Y%m%d-%H%M%S).bak"
      fi
    fi

    if ((write_unit)); then
      cat > "$WINGS_SERVICE" <<EOF
[Unit]
Description=Pterodactyl Wings Daemon
After=docker.service network-online.target
Wants=docker.service network-online.target

[Service]
User=root
WorkingDirectory=/etc/pterodactyl
LimitNOFILE=4096
RuntimeDirectory=wings
RuntimeDirectoryMode=0755
ExecStart=${WINGS_BIN}
Restart=on-failure
StartLimitInterval=180
StartLimitBurst=30
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF
    fi

    systemctl daemon-reload
    systemctl enable wings >>"$LOG_FILE" 2>&1 || true
    if [[ -s "$WINGS_CONFIG" ]]; then
      if have docker && ! docker info >/dev/null 2>&1; then
        svc_up docker >>"$LOG_FILE" 2>&1 || true
      fi
      systemctl restart wings || { error "Wings did not start. Check option 8 (logs)."; return 1; }
      success "Wings systemd service configured, enabled, and started."
    else
      warn "Wings service created & enabled, but not started because ${WINGS_CONFIG} is missing."
      info "Once ${WINGS_CONFIG} is saved, run: systemctl start wings"
    fi
    return 0
  fi

  local runner
  runner="$(daemon_runner_path wings)"
  if [[ -f "$runner" ]] && grep -qF "\"${WINGS_BIN}\"" "$runner" 2>/dev/null; then
    info "Existing non-systemd Wings runner found at ${runner}."
  else
    [[ -f "$runner" ]] && { mkdir -p "$BACKUP_DIR"; cp -a "$runner" "${BACKUP_DIR}/gamer-wings-run.$(date +%Y%m%d-%H%M%S).bak"; }
    cat > "$runner" <<EOF
#!/usr/bin/env bash
cd /etc/pterodactyl || exit 1
mkdir -p /var/run/wings /run/wings
while true; do
  "${WINGS_BIN}"
  sleep 5
done
EOF
    chmod 755 "$runner"
  fi
  daemon_setup_ctl wings
  if [[ -s "$WINGS_CONFIG" ]]; then
    if have docker && ! docker info >/dev/null 2>&1; then
      svc_up docker >>"$LOG_FILE" 2>&1 || true
    fi
    daemon_start_bg wings || { error "Wings did not start. Check option 8 (logs)."; return 1; }
    success "Wings background service configured and started (auto-start enabled)."
  else
    warn "Service configured for auto-start, but not started because ${WINGS_CONFIG} is missing."
  fi
}

wings_check_docker() {
  if ! have docker; then
    error "Docker is not installed."
    return 1
  fi
  if [[ ! -S /var/run/docker.sock ]]; then
    warn "Docker socket (/var/run/docker.sock) not found; attempting to start Docker..."
    svc_up docker >>"$LOG_FILE" 2>&1 || true
  fi
  if ! docker info >/dev/null 2>&1; then
    error "Docker daemon is not responding (unavailable socket or container restriction)."
    return 1
  fi
  return 0
}

wings_verify_online() {
  local wait_s="${1:-3}" i
  for ((i = 0; i < wait_s; i++)); do
    svc_is_active wings.service && break
    sleep 1
  done
  if ! svc_is_active wings.service; then
    error "Wings process is not running after startup."
    return 1
  fi

  local api_port="8080" panel_remote=""
  if [[ -s "$WINGS_CONFIG" ]]; then
    api_port="$(awk '/^api:/{f=1;next} f&&/^[[:space:]]+port:/{print $2;exit} f&&/^[^[:space:]]/{f=0}' "$WINGS_CONFIG" 2>/dev/null)"
    api_port="${api_port:-8080}"
    panel_remote="$(awk '/^remote:/{print $2;exit}' "$WINGS_CONFIG" 2>/dev/null | tr -d "\"'")"
  fi

  local listening=0
  for ((i = 0; i < 6; i++)); do
    if ss -tuln 2>/dev/null | grep -qE ":${api_port}\b"; then
      listening=1
      break
    fi
    sleep 1
  done

  if ((listening)); then
    success "Wings is running and listening on port ${api_port}."
  else
    warn "Wings process is up, but port ${api_port} is not listening yet. Check Wings logs."
  fi

  if [[ -n "$panel_remote" ]]; then
    local http_code=""
    if have curl; then
      http_code="$(curl -sk -o /dev/null -w '%{http_code}' --connect-timeout 5 "$panel_remote" 2>/dev/null || echo "000")"
    fi
    if [[ "$http_code" =~ ^[234][0-9][0-9]$ ]]; then
      success "Panel reachable at ${panel_remote} (HTTP ${http_code})."
    elif [[ -n "$http_code" ]]; then
      warn "Panel connectivity check to ${panel_remote} returned HTTP ${http_code}."
    fi
  fi
  return 0
}

wings_action() {
  local act="$1"
  detect_wings_bin >/dev/null 2>&1 || true
  if [[ "$act" == start || "$act" == restart ]]; then
    [[ -x "$WINGS_BIN" ]] || { warn "Install Wings binary first (option 1)."; return 1; }
    [[ -s "$WINGS_CONFIG" ]] || { warn "Wings config.yml is missing at ${WINGS_CONFIG}. Configure it first (option 3 or 9)."; return 1; }
    wings_check_docker || return 1
    if has_systemd && ! svc_exists wings.service; then
      info "wings.service not found; creating it automatically..."
      wings_setup_service 1 || return 1
      return 0
    fi
  fi

  if has_systemd; then
    case "$act" in
      start)   systemctl start wings && wings_verify_online 4 || { error "Wings failed to start. Check option 8 (logs)."; return 1; } ;;
      stop)    systemctl stop wings && success "Wings stopped." ;;
      restart) systemctl restart wings && wings_verify_online 4 || { error "Wings failed to restart. Check option 8 (logs)."; return 1; } ;;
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
      daemon_start_bg wings && wings_verify_online 4 || error "Failed to start Wings."
      ;;
    stop)
      daemon_stop wings
      success "Wings stopped."
      ;;
    restart)
      [[ -x "$(daemon_runner_path wings)" ]] || { warn "Configure Wings service first (option 3)."; return 1; }
      daemon_start_bg wings && wings_verify_online 4 || error "Failed to restart Wings."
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
    item 9 "Configure / Check Wings config.yml"
    item 10 "Test Docker & Panel-to-Wings Connectivity"
    item 11 "Uninstall Wings service and binary"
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
      9)
        if [[ -s "$WINGS_CONFIG" ]]; then
          success "Config file exists: ${WINGS_CONFIG}"
          ask_yes_no "Reconfigure Wings config.yml?" && run_action wings_configure_interactive
        else
          warn "Missing or empty: ${WINGS_CONFIG}"
          run_action wings_configure_interactive
        fi
        pause
        ;;
      10) run_action wings_check_docker && run_action wings_verify_online 1; pause ;;
      11)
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
    "etc/nginx" "etc/certs"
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
  detect_panel_dir >/dev/null 2>&1 || true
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

PANEL_DIR="${PANEL_DIR:-${PTERODACTYL_DIRECTORY:-/var/www/pterodactyl}}"
PANEL_INSTALL_PID="${STATE_DIR}/panel-install.pid"
PANEL_INSTALL_STATUS="${STATE_DIR}/panel-install.status"
PANEL_INSTALL_LOG="${LOG_DIR}/panel-install.log"

is_panel_dir() {
  local d="${1:-}"
  [[ -n "$d" && -f "${d}/artisan" ]] || return 1
  grep -qi "pterodactyl" "${d}/config/app.php" "${d}/composer.json" 2>/dev/null
}

# Auto-detect Pterodactyl Panel directory across env, common paths, Nginx, and pteroq.
detect_panel_dir() {
  local cand
  for cand in "${PANEL_DIR:-}" "${PTERODACTYL_DIRECTORY:-}" \
              /var/www/pterodactyl /var/www/panel /app /opt/pterodactyl /srv/pterodactyl; do
    if is_panel_dir "$cand"; then
      PANEL_DIR="${cand%/}"
      export PTERODACTYL_DIRECTORY="$PANEL_DIR"
      return 0
    fi
  done

  local f root_dir parent_dir
  for f in /etc/nginx/sites-enabled/* /etc/nginx/sites-available/* /etc/nginx/conf.d/*.conf; do
    [[ -f "$f" ]] || continue
    while IFS= read -r root_dir; do
      root_dir="${root_dir%/public}"
      root_dir="${root_dir%/}"
      if is_panel_dir "$root_dir"; then
        PANEL_DIR="$root_dir"
        export PTERODACTYL_DIRECTORY="$PANEL_DIR"
        return 0
      fi
    done < <(sed -n 's/^[[:space:]]*root[[:space:]]\+\([^;[:space:]]\+\);.*/\1/p' "$f" 2>/dev/null)
  done

  for f in "${SYSTEMD_DIR}/pteroq.service" "$(daemon_runner_path pteroq)"; do
    [[ -f "$f" ]] || continue
    parent_dir="$(sed -n 's/.* \([^[:space:]]\+\)\/artisan .*/\1/p' "$f" 2>/dev/null | head -n 1)"
    if is_panel_dir "$parent_dir"; then
      PANEL_DIR="$parent_dir"
      export PTERODACTYL_DIRECTORY="$PANEL_DIR"
      return 0
    fi
  done

  return 1
}

require_panel_dir() {
  detect_panel_dir && return 0
  warn "Pterodactyl Panel was not found in default locations."
  if [[ -t 0 ]]; then
    local custom=""
    flush_input
    read -r -p "Enter Panel directory path (or q to cancel): " custom || return 1
    custom="${custom%/}"
    if [[ -n "$custom" && "$custom" != q ]] && is_panel_dir "$custom"; then
      PANEL_DIR="$custom"
      export PTERODACTYL_DIRECTORY="$PANEL_DIR"
      return 0
    fi
  fi
  error "Pterodactyl panel not found. Install the panel first or set PANEL_DIR."
  return 1
}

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

  local mods
  mods="$("php${PHP_VER}" -m 2>/dev/null || true)"
  for e in pdo_mysql mbstring bcmath xml gd curl zip; do
    if ! grep -qi "^${e}$" <<<"$mods"; then
      error "Required PHP ${PHP_VER} extension '${e}' is not loaded."
      return 1
    fi
  done
  if [[ "$panel_major" == "2" ]] && ! grep -qi "^intl$" <<<"$mods"; then
    error "Required PHP ${PHP_VER} extension 'intl' for Panel v2 is not loaded."
    return 1
  fi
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
  local tmp_tar
  tmp_tar="$(mktemp)"
  curl -fL --retry 3 --retry-delay 2 --connect-timeout 20 -o "$tmp_tar" \
    "https://github.com/pterodactyl/panel/releases/download/${tag}/panel.tar.gz" || {
    rm -f "$tmp_tar"; return 1
  }
  tar -tzf "$tmp_tar" >/dev/null 2>&1 || { rm -f "$tmp_tar"; error "Panel archive integrity check failed."; return 1; }
  tar -xzf "$tmp_tar" -C "$PANEL_DIR" && rm -f "$tmp_tar" &&
    [[ -f "${PANEL_DIR}/artisan" ]] &&
    chmod -R 755 "${PANEL_DIR}/storage" "${PANEL_DIR}/bootstrap/cache"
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

_pteroq_systemd_restart() {
  systemctl enable pteroq >/dev/null 2>&1 || true
  systemctl restart pteroq
}

_panel_fix_perms() {
  chown -R www-data:www-data "$PANEL_DIR" &&
  { [[ ! -f "${PANEL_DIR}/.env" ]] || chmod 640 "${PANEL_DIR}/.env"; } &&
  { [[ ! -f "${PANEL_DIR}/artisan" ]] || chmod 755 "${PANEL_DIR}/artisan"; } &&
  { [[ ! -f "${PANEL_DIR}/blueprint.sh" ]] || chmod 755 "${PANEL_DIR}/blueprint.sh"; } &&
  find "${PANEL_DIR}/storage" "${PANEL_DIR}/bootstrap/cache" -type d -exec chmod 775 {} + &&
  find "${PANEL_DIR}/storage" "${PANEL_DIR}/bootstrap/cache" -type f -exec chmod 664 {} +
}

_panel_clear_caches() {
  cd "$PANEL_DIR" || return 1
  rm -f "${PANEL_DIR}/storage/framework/down" "${PANEL_DIR}/storage/framework/maintenance.php" 2>/dev/null || true
  "php${PHP_VER}" artisan up >/dev/null 2>&1 || true
  "php${PHP_VER}" artisan view:clear &&
  "php${PHP_VER}" artisan config:clear &&
  "php${PHP_VER}" artisan cache:clear &&
  "php${PHP_VER}" artisan route:clear &&
  "php${PHP_VER}" artisan optimize:clear
}

panel_repair() {
  require_panel_dir || return 1
  panel_detect_php
  info "Panel found at ${PANEL_DIR} ($(panel_installed_version)). Repairing it (your data and key are kept)."
  rm -f "${PANEL_DIR}/storage/framework/down" "${PANEL_DIR}/storage/framework/maintenance.php" 2>/dev/null || true
  if grep -RqsE "ExtensionfsConfigProvider|BlueprintBaseLibrary" "${PANEL_DIR}/app" "${PANEL_DIR}/config" "${PANEL_DIR}/bootstrap" 2>/dev/null ||
     [[ -d "${PANEL_DIR}/.blueprint" ]]; then
    blueprint_fix_nesting
    blueprint_patch_paths
    blueprint_ensure_files
    blueprint_verify_symlinks
  fi
  spin "Starting cron" svc_up cron || warn "Cron did not start."
  spin "Starting services" svc_up mariadb redis-server nginx "php${PHP_VER}-fpm" &&
  spin "Checking Composer" install_composer &&
  spin "Repairing panel files" panel_composer &&
  spin "Fixing permissions" _panel_fix_perms &&
  spin "Clearing cache" _panel_clear_caches &&
  spin "Updating database" panel_art migrate --seed --force &&
  spin "Restarting services" panel_services &&
  spin "Restarting web server" svc_up "php${PHP_VER}-fpm" nginx ||
    { error "Repair failed. See ${LOG_FILE}"; return 1; }
  success "Panel repaired."
}

panel_nginx() {
  rm -f /etc/nginx/sites-enabled/default
  cat > /etc/nginx/sites-available/pterodactyl.conf <<CONF
server {
    listen 80;
    server_name $1;
    root ${PANEL_DIR}/public;
    index index.php;
    charset utf-8;
    client_max_body_size 100m;
    sendfile off;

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
  nginx -t && svc_up "php${PHP_VER}-fpm" nginx
}

ssl_self_signed_cert() {
  local cn="${1:-Generic SSL Certificate}"
  mkdir -p /etc/certs
  openssl req -new -newkey rsa:4096 -days 3650 -nodes -x509 \
    -subj "/C=NA/ST=NA/L=NA/O=NA/CN=${cn}" \
    -keyout /etc/certs/privkey.pem \
    -out /etc/certs/fullchain.pem || return 1
  chmod 600 /etc/certs/privkey.pem
  chmod 644 /etc/certs/fullchain.pem
}

panel_nginx_ssl() {
  local domain="$1"
  rm -f /etc/nginx/sites-enabled/default
  cat > /etc/nginx/sites-available/pterodactyl.conf <<CONF
server {
    listen 80;
    server_name ${domain};
    return 301 https://\$server_name\$request_uri;
}

server {
    listen 443 ssl http2;
    server_name ${domain};
    root ${PANEL_DIR}/public;
    index index.php;
    charset utf-8;
    client_max_body_size 100m;
    sendfile off;

    ssl_certificate /etc/certs/fullchain.pem;
    ssl_certificate_key /etc/certs/privkey.pem;
    ssl_session_cache shared:SSL:10m;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers HIGH:!aNULL:!MD5;
    ssl_prefer_server_ciphers on;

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
  nginx -t && svc_up "php${PHP_VER}-fpm" nginx
}

panel_detect_php() {
  PHP_VER="$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;' 2>/dev/null)"
  if [[ ! "$PHP_VER" =~ ^8\.[2345]$ ]] || [[ ! -d "/etc/php/${PHP_VER}/fpm" ]]; then
    local v
    for v in 8.4 8.3 8.2; do
      if [[ -d "/etc/php/${v}/fpm" ]]; then
        PHP_VER="$v"
        break
      fi
    done
  fi
  [[ "$PHP_VER" =~ ^8\.[2345]$ ]] || PHP_VER="8.3"
}

panel_restart() {
  need_root || return 1
  require_panel_dir || return 1
  panel_detect_php
  mkdir -p /run/php
  chown www-data:www-data /run/php 2>/dev/null || true
  if [[ -f /etc/nginx/sites-available/pterodactyl.conf ]]; then
    sed -i -E "s|unix:/run/php/php[0-9.]+-fpm\.sock;|unix:/run/php/php${PHP_VER}-fpm.sock;|g" \
      /etc/nginx/sites-available/pterodactyl.conf 2>/dev/null || true
  fi
  spin "Restarting database and Redis" svc_up mariadb redis-server || return 1
  spin "Restarting PHP-FPM and Nginx" svc_up "php${PHP_VER}-fpm" nginx || return 1
  svc_up cron >>"$LOG_FILE" 2>&1 || true
  if has_systemd; then
    spin "Restarting queue worker (pteroq)" _pteroq_systemd_restart || return 1
  else
    spin "Restarting queue worker (pteroq)" daemon_start_bg pteroq || {
      panel_services || return 1
    }
  fi
  success "Pterodactyl Panel restarted."
}

panel_update() {
  need_root || return 1
  need_apt || return 1
  require_panel_dir || return 1
  panel_detect_php

  local cur_ver target_major="1" target_tag=""
  cur_ver="$(panel_installed_version)"
  info "Detected Panel at ${PANEL_DIR} (version: ${cur_ver})."
  if [[ "$cur_ver" == 2.* || "$cur_ver" == v2.* ]]; then
    target_major="2"
  fi

  echo "Select target version for update:"
  item 1 "Latest Panel v1.x"
  item 2 "Latest Panel v2.x"
  item 0 "Cancel"
  read -r -p "Choice [${target_major}]: " uchoice
  case "${uchoice:-$target_major}" in
    1) target_major="1" ;;
    2) target_major="2" ;;
    0) return 0 ;;
    *) warn "Invalid selection."; return 1 ;;
  esac

  info "Checking latest Panel v${target_major} release..."
  target_tag="$(latest_release panel "$target_major")"
  [[ -n "$target_tag" ]] || { error "Could not find a Panel v${target_major} release."; return 1; }
  info "Target release: ${target_tag}"

  if [[ "$target_major" == "2" ]] && [[ "${PHP_VER}" == "8.2" ]]; then
    warn "Panel v2 requires PHP 8.3+ (current: ${PHP_VER}). Installing PHP 8.3..."
    panel_packages 2 || { error "Failed to upgrade PHP for Panel v2."; return 1; }
    panel_detect_php
  fi

  local free_kb
  free_kb="$(df -Pk "$PANEL_DIR" 2>/dev/null | awk 'NR==2 {print $4}')"
  if [[ "$free_kb" =~ ^[0-9]+$ ]] && ((free_kb < 1048576)); then
    warn "Less than 1 GB free disk space at ${PANEL_DIR}."
    ask_yes_no "Continue anyway?" || return 0
  fi

  ask_yes_no "Back up and update Panel (${cur_ver} -> ${target_tag})?" || return 0

  local stamp bak_file db_bak db=""
  stamp="$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$BACKUP_DIR"
  bak_file="${BACKUP_DIR}/panel-update-${stamp}.tar.gz"
  db_bak="${BACKUP_DIR}/panel-db-${stamp}.sql"

  spin "Backing up panel files" tar --exclude=node_modules -czf "$bak_file" -C "$(dirname "$PANEL_DIR")" "$(basename "$PANEL_DIR")" || {
    error "Backup failed. Update aborted."
    return 1
  }
  chmod 600 "$bak_file"

  if [[ -f "${PANEL_DIR}/.env" ]] && have mysqldump; then
    db="$(env_value DB_DATABASE "${PANEL_DIR}/.env")"
    if valid_name "$db"; then
      svc_up mariadb >>"$LOG_FILE" 2>&1 || true
      spin "Backing up database (${db})" bash -c "mysqldump --single-transaction '${db}' > '${db_bak}'" || {
        warn "Database backup failed; continuing with file backup only."
        rm -f "$db_bak"
      }
      [[ -f "$db_bak" ]] && chmod 600 "$db_bak"
    fi
  fi

  local tmp_tar
  tmp_tar="$(mktemp)"
  if ! spin "Downloading Panel ${target_tag}" curl -fL --retry 3 --retry-delay 2 --connect-timeout 20 -o "$tmp_tar" \
       "https://github.com/pterodactyl/panel/releases/download/${target_tag}/panel.tar.gz"; then
    rm -f "$tmp_tar"
    error "Download failed. Nothing changed."
    return 1
  fi
  if ! tar -tzf "$tmp_tar" >/dev/null 2>&1; then
    rm -f "$tmp_tar"
    error "Downloaded archive is corrupted. Nothing changed."
    return 1
  fi

  _panel_update_rollback() {
    error "Update failed! Rolling back to backup..."
    tar -xzpf "$bak_file" -C "$(dirname "$PANEL_DIR")" >>"$LOG_FILE" 2>&1 || true
    if [[ -n "$db" && -s "$db_bak" ]] && have mysql; then
      mysql "$db" < "$db_bak" >>"$LOG_FILE" 2>&1 || true
    fi
    _panel_fix_perms >>"$LOG_FILE" 2>&1 || true
    _panel_clear_caches >>"$LOG_FILE" 2>&1 || true
    panel_restart >>"$LOG_FILE" 2>&1 || true
    warn "Rollback completed. Backup preserved at: ${bak_file}"
  }

  local had_bp=0
  blueprint_is_installed && had_bp=1

  panel_art down >>"$LOG_FILE" 2>&1 || true

  if ! spin "Extracting Panel ${target_tag}" tar -xzf "$tmp_tar" -C "$PANEL_DIR"; then
    rm -f "$tmp_tar"
    _panel_update_rollback
    return 1
  fi
  rm -f "$tmp_tar"

  if ! spin "Checking Composer" install_composer ||
     ! spin "Updating Panel dependencies" panel_composer ||
     ! spin "Running database migrations" panel_art migrate --seed --force; then
    _panel_update_rollback
    return 1
  fi

  if ((had_bp)); then
    if [[ "$target_major" == "1" ]]; then
      info "Refreshing Blueprint after Panel update..."
      blueprint_ensure_files
      if have blueprint; then
        (cd "$PANEL_DIR" && PTERODACTYL_DIRECTORY="$PANEL_DIR" blueprint -upgrade) >>"$LOG_FILE" 2>&1 || true
      fi
    else
      warn "Panel v2 detected: Blueprint may not be compatible with v2."
    fi
  fi

  spin "Fixing permissions" _panel_fix_perms &&
  spin "Clearing caches & bringing panel online" _panel_clear_caches &&
  spin "Updating services" panel_services &&
  panel_restart || {
    _panel_update_rollback
    return 1
  }

  success "Panel updated to $(panel_installed_version) (${target_tag}). Backup: ${bak_file}"
}

panel_admin_add() {
  need_root || return 1
  require_panel_dir || return 1
  panel_detect_php

  local email="" username="" first="Admin" last="User" pass=""
  ask_value email "Admin email" valid_email || return 0
  ask_value username "Admin username [admin]" valid_name "admin" || return 0
  ask_value first "First name [Admin]" valid_name "Admin" || return 0
  ask_value last "Last name [User]" valid_name "User" || return 0
  while true; do
    pass="$(read_secret 'Admin password (min 8 chars): ')"
    [[ "${#pass}" -ge 8 ]] && break
    warn "Password must be at least 8 characters."
  done

  if (cd "$PANEL_DIR" && panel_art p:user:make \
       --email="$email" --username="$username" \
       --name-first="$first" --name-last="$last" \
       --password="$pass" --admin=1 --no-interaction); then
    unset pass
    success "Admin user '${username}' (${email}) created."
  else
    unset pass
    error "Failed to create admin user."
    return 1
  fi
}

panel_admin_remove() {
  need_root || return 1
  require_panel_dir || return 1
  panel_detect_php

  local db=""
  [[ -f "${PANEL_DIR}/.env" ]] && db="$(env_value DB_DATABASE "${PANEL_DIR}/.env")"
  if valid_name "$db" && have mysql; then
    echo "${BOLD}Existing Panel Users:${RESET}"
    mysql -t -e "SELECT id, username, email, IF(root_admin=1,'admin','user') AS role FROM \`${db}\`.users ORDER BY id;" 2>/dev/null || true
    echo
  fi

  local target=""
  flush_input
  read -r -p "Enter email, username, or ID to remove (q to cancel): " target || return 0
  [[ -z "$target" || "$target" == q ]] && { info "Cancelled."; return 0; }
  ask_yes_no "Proceed to delete user '${target}'?" || return 0

  if (cd "$PANEL_DIR" && panel_art p:user:delete --user="$target"); then
    success "User removal completed."
  else
    error "Could not remove user '${target}'. Users with active servers cannot be deleted."
    return 1
  fi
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
      printf '\nTRUSTED_PROXIES=*\n' >> "${PANEL_DIR}/.env"
    fi
    if [[ "${P_SCHEME:-http}" == "https" ]]; then
      sed -i '/^SESSION_SECURE_COOKIE=/d' "${PANEL_DIR}/.env"
      printf 'SESSION_SECURE_COOKIE=true\n' >> "${PANEL_DIR}/.env"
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
    panel_art storage:link >>"$LOG_FILE" 2>&1 || true

    if ! (cd "$PANEL_DIR" && "php${PHP_VER}" artisan --version >/dev/null 2>&1); then
      fail_msg="laravel boot verification"
      return 1
    fi

    if ((P_SSL == 1)); then
      "$step_fn" "Getting SSL certificate" certbot --nginx -d "$P_DOMAIN" -m "$P_EMAIL" \
        --agree-tos --redirect --non-interactive ||
        warn "SSL failed. Fix DNS, then use 'Nginx + Free SSL' in the menu."
    elif ((P_SSL == 2)); then
      "$step_fn" "Generating self-signed SSL" ssl_self_signed_cert "$P_DOMAIN" &&
      "$step_fn" "Enabling HTTPS in Nginx" panel_nginx_ssl "$P_DOMAIN" ||
        warn "Self-signed SSL setup failed; panel remains on HTTP."
    fi
    return 0
  }

  local fail_msg="" rc=0
  _panel_install_steps || rc=$?
  unset ADMIN_PASS
  rm -f "$PANEL_INSTALL_PID"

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
  else
    echo "SSL mode:"
    item 1 "Free Let's Encrypt SSL (domain must point to this server)"
    item 2 "Self-Signed SSL (10-year /etc/certs - works with IP/LXC/Cloudflare Full)"
    item 3 "HTTP only (no SSL)"
    read -r -p "Choice [3]: " ssl_mode
    case "${ssl_mode:-3}" in
      1) ssl=1; scheme="https" ;;
      2) ssl=2; scheme="https" ;;
      *) ssl=0; scheme="http" ;;
    esac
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
  require_panel_dir || return 1
  local dir="$PANEL_DIR" bak db="" user="" answer u
  [[ -f "${dir}/artisan" ]] || { warn "No Pterodactyl panel found in ${dir}."; return 0; }

  warn "This removes the panel files (${dir}), queue worker, cron job and Nginx site."
  read -r -p "Type DELETE to continue: " answer
  [[ "$answer" == "DELETE" ]] || { info "Cancelled."; return 0; }

  bak="${BACKUP_DIR}/panel-removed-$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$bak"
  if [[ -f "${dir}/.env" ]]; then
    db="$(env_value DB_DATABASE "${dir}/.env")"
    user="$(env_value DB_USERNAME "${dir}/.env")"
  fi
  spin "Backing up panel files" tar -czf "${bak}/panel.tar.gz" -C "$(dirname "$dir")" "$(basename "$dir")" ||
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

# ------------------------- Blueprint / Themes / 500 Fix --------------------

blueprint_patch_paths() {
  local bp_sh="${PANEL_DIR}/blueprint.sh"

  # Repair scripts/ ONLY if an older global /app replacement corrupted Blueprint script paths
  if [[ -d "${PANEL_DIR}/scripts" && "$PANEL_DIR" != "/app" ]]; then
    if grep -rFq "${PANEL_DIR}lication" "${PANEL_DIR}/scripts" 2>/dev/null ||
       grep -rFq "identifier${PANEL_DIR}" "${PANEL_DIR}/scripts" 2>/dev/null ||
       grep -rFq "\$FOLDER${PANEL_DIR}/BlueprintFramework" "${PANEL_DIR}/scripts" 2>/dev/null; then
      warn "Repairing corrupted script paths inside ${PANEL_DIR}/scripts..."
      grep -rFl "$PANEL_DIR" "${PANEL_DIR}/scripts" 2>/dev/null | xargs -r sed -i "s|${PANEL_DIR}|/app|g" 2>/dev/null || true
    fi
  fi

  [[ -f "$bp_sh" ]] || return 0
  # Repair corrupted strings in blueprint.sh itself if previously damaged by global /app replacement
  if [[ "$PANEL_DIR" != "/app" ]] && grep -Fq "${PANEL_DIR}/BlueprintFramework" "$bp_sh" 2>/dev/null; then
    sed -i "s|\$FOLDER${PANEL_DIR}/|\$FOLDER/app/|g" "$bp_sh" 2>/dev/null || true
  fi

  # Inside containers (/.dockerenv), official blueprint.sh sets DOCKER="y" and FOLDER="/app".
  # Only patch exact assignments so migrations, webpack builds, and assets work cleanly in containers.
  sed -i -E \
    -e "s|^([[:space:]]*)FOLDER=[\"']/app[\"']|\1FOLDER=\"${PANEL_DIR}\"|g" \
    -e "s|^([[:space:]]*)DOCKER=[\"']y[\"']|\1DOCKER=\"n\"|g" \
    -e "s|(\\[\\[[[:space:]]+-f[[:space:]]+\"\\\$FOLDER/\\.blueprintrc\"[[:space:]]+\\]\\][[:space:]]*\\|\\|[[:space:]]*)FOLDER=[\"']/app[\"']|\1FOLDER=\"${PANEL_DIR}\"|g" \
    "$bp_sh" 2>/dev/null || true
}

blueprint_fix_nesting() {
  local bp_dir="${PANEL_DIR}/.blueprint"
  # Repair .blueprint/blueprint or .blueprint/.blueprint nesting caused by prior partial runs
  if [[ -d "${bp_dir}/blueprint" ]]; then
    warn "Repairing nested .blueprint/blueprint directory..."
    cp -a "${bp_dir}/blueprint/." "${bp_dir}/" 2>/dev/null || true
    rm -rf "${bp_dir}/blueprint"
  fi
  if [[ -d "${bp_dir}/.blueprint" ]]; then
    warn "Repairing nested .blueprint/.blueprint directory..."
    cp -a "${bp_dir}/.blueprint/." "${bp_dir}/" 2>/dev/null || true
    rm -rf "${bp_dir}/.blueprint"
  fi
  if [[ -d "${PANEL_DIR}/blueprint" && ! -d "$bp_dir" ]]; then
    mv "${PANEL_DIR}/blueprint" "$bp_dir"
  fi
}

_blueprint_ensure_yarn() {
  local y="" cand
  export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH}"
  for cand in "$(command -v yarn 2>/dev/null || true)" \
              /usr/local/bin/yarn /usr/bin/yarn \
              /usr/lib/node_modules/corepack/shims/yarn \
              /root/.nvm/versions/node/*/bin/yarn; do
    if [[ -n "$cand" && -x "$cand" ]]; then
      y="$cand"
      break
    fi
  done

  if [[ -z "$y" ]] && have npm; then
    npm install -g yarn@1 >>"$LOG_FILE" 2>&1 || true
    local npm_bin=""
    npm_bin="$(npm prefix -g 2>/dev/null)/bin"
    [[ -x "${npm_bin}/yarn" ]] && y="${npm_bin}/yarn"
  fi

  if [[ -z "$y" ]] && have corepack; then
    corepack enable >>"$LOG_FILE" 2>&1 || true
    y="$(command -v yarn 2>/dev/null || true)"
  fi

  [[ -n "$y" && -x "$y" ]] || {
    error "Yarn was not found and could not be installed."
    return 1
  }

  if [[ ! -x /usr/local/bin/yarn && ! -x /usr/bin/yarn ]]; then
    ln -sf "$y" /usr/local/bin/yarn
  fi
  if [[ ! -x /usr/local/bin/yarnpkg && -x "$(dirname "$y")/yarnpkg" ]]; then
    ln -sf "$(dirname "$y")/yarnpkg" /usr/local/bin/yarnpkg
  fi
  yarn --version >/dev/null 2>&1
}

blueprint_verify_symlinks() {
  local bp_dir="${PANEL_DIR}/.blueprint"
  mkdir -p "${PANEL_DIR}/public/extensions" \
           "${PANEL_DIR}/public/assets/extensions" \
           "${PANEL_DIR}/storage/extensions" \
           "${PANEL_DIR}/app/BlueprintFramework/Extensions" \
           "${PANEL_DIR}/routes/blueprint/web" \
           "${PANEL_DIR}/routes/blueprint/application" \
           "${PANEL_DIR}/routes/blueprint/client" \
           "${PANEL_DIR}/resources/views/blueprint/admin/wrappers" \
           "${PANEL_DIR}/resources/views/blueprint/dashboard/wrappers"

  # Prune dangling Blueprint symlinks so Laravel/Blade/glob checks do not crash
  find "${PANEL_DIR}/public/extensions" \
       "${PANEL_DIR}/public/assets/extensions" \
       "${PANEL_DIR}/storage/extensions" \
       "${PANEL_DIR}/app/BlueprintFramework/Extensions" \
       "${PANEL_DIR}/routes/blueprint" \
       "${PANEL_DIR}/resources/views/blueprint" \
       -type l ! -exec test -e {} \; -delete 2>/dev/null || true

  if [[ -d "${bp_dir}/extensions/blueprint/public" ]]; then
    ln -sfn "../../.blueprint/extensions/blueprint/public" "${PANEL_DIR}/public/extensions/blueprint"
  fi
  if [[ -d "${bp_dir}/extensions/blueprint/assets" ]]; then
    ln -sfn "../../../.blueprint/extensions/blueprint/assets" "${PANEL_DIR}/public/assets/extensions/blueprint"
  fi
  if [[ -d "${PANEL_DIR}/scripts/libraries" && -d "$bp_dir" ]]; then
    ln -sfn "../scripts/libraries" "${bp_dir}/lib"
  fi

  # Verify per-extension symlinks (including 5-level view wrapper symlinks)
  if [[ -d "${bp_dir}/extensions" ]]; then
    local ext_dir ext_id
    for ext_dir in "${bp_dir}/extensions"/*/; do
      [[ -d "$ext_dir" ]] || continue
      ext_id="$(basename "$ext_dir")"
      [[ "$ext_id" == "blueprint" ]] && continue
      [[ -d "${ext_dir}public" ]] && ln -sfn "../../.blueprint/extensions/${ext_id}/public" "${PANEL_DIR}/public/extensions/${ext_id}"
      [[ -d "${ext_dir}assets" ]] && ln -sfn "../../../.blueprint/extensions/${ext_id}/assets" "${PANEL_DIR}/public/assets/extensions/${ext_id}"
      [[ -d "${ext_dir}fs" ]]     && ln -sfn "../../.blueprint/extensions/${ext_id}/fs" "${PANEL_DIR}/storage/extensions/${ext_id}"
      [[ -d "${ext_dir}app" ]]    && ln -sfn "../../../.blueprint/extensions/${ext_id}/app" "${PANEL_DIR}/app/BlueprintFramework/Extensions/${ext_id}"
      [[ -f "${ext_dir}routers/web.php" ]]         && ln -sfn "../../../.blueprint/extensions/${ext_id}/routers/web.php" "${PANEL_DIR}/routes/blueprint/web/${ext_id}.php"
      [[ -f "${ext_dir}routers/application.php" ]] && ln -sfn "../../../.blueprint/extensions/${ext_id}/routers/application.php" "${PANEL_DIR}/routes/blueprint/application/${ext_id}.php"
      [[ -f "${ext_dir}routers/client.php" ]]      && ln -sfn "../../../.blueprint/extensions/${ext_id}/routers/client.php" "${PANEL_DIR}/routes/blueprint/client/${ext_id}.php"
      [[ -f "${ext_dir}wrappers/admin.blade.php" ]] && \
        ln -sfn "../../../../../.blueprint/extensions/${ext_id}/wrappers/admin.blade.php" \
                "${PANEL_DIR}/resources/views/blueprint/admin/wrappers/${ext_id}.blade.php"
      [[ -f "${ext_dir}wrappers/dashboard.blade.php" ]] && \
        ln -sfn "../../../../../.blueprint/extensions/${ext_id}/wrappers/dashboard.blade.php" \
                "${PANEL_DIR}/resources/views/blueprint/dashboard/wrappers/${ext_id}.blade.php"
    done
  fi

  if [[ ! -L "${PANEL_DIR}/public/storage" ]]; then
    (cd "$PANEL_DIR" && "php${PHP_VER}" artisan storage:link) >>"$LOG_FILE" 2>&1 || true
  fi

  # Ensure /usr/local/bin/blueprint launcher points to PANEL_DIR and sets NODE_OPTIONS + PATH
  if [[ -f "${PANEL_DIR}/scripts/helpers/blueprint" ]]; then
    if [[ ! -x /usr/local/bin/blueprint ]] || grep -qE 'BLUEPRINT_FOLDER_HERE|BLUEPRINT__FOLDER="/app"' /usr/local/bin/blueprint 2>/dev/null; then
      cp "${PANEL_DIR}/scripts/helpers/blueprint" /usr/local/bin/blueprint
      sed -i -E \
        -e "s~BLUEPRINT_FOLDER_HERE~${PANEL_DIR}~g" \
        -e "s~^export BLUEPRINT__FOLDER=[\"']/app[\"']~export BLUEPRINT__FOLDER=\"${PANEL_DIR}\"~g" \
        /usr/local/bin/blueprint
    fi
    if ! grep -q 'NODE_OPTIONS=' /usr/local/bin/blueprint 2>/dev/null; then
      sed -i "/^export BLUEPRINT__FOLDER=/a export NODE_OPTIONS=\"--openssl-legacy-provider\"\nexport PATH=\"/usr/local/bin:\$PATH\"" /usr/local/bin/blueprint 2>/dev/null || true
    fi
    chmod 755 /usr/local/bin/blueprint
  elif [[ -x "${PANEL_DIR}/blueprint.sh" && ! -x /usr/local/bin/blueprint ]]; then
    ln -sfn "${PANEL_DIR}/blueprint.sh" /usr/local/bin/blueprint
  fi
  [[ -f "${PANEL_DIR}/blueprint.sh" ]] && chmod 755 "${PANEL_DIR}/blueprint.sh"
}

blueprint_ensure_files() {
  local bp_priv="${PANEL_DIR}/.blueprint/extensions/blueprint/private"
  mkdir -p "${bp_priv}/db" "${bp_priv}/debug"
  [[ -f "${bp_priv}/extensionfs.php" ]] || printf '<?php\n\nreturn [];\n' > "${bp_priv}/extensionfs.php"
  [[ -f "${bp_priv}/db/installed_extensions" ]] || : > "${bp_priv}/db/installed_extensions"
  [[ -f "${bp_priv}/db/version" ]] || : > "${bp_priv}/db/version"
  [[ -f "${bp_priv}/debug/logs.txt" ]] || : > "${bp_priv}/debug/logs.txt"
}

blueprint_bin() {
  local b
  for b in "$(command -v blueprint 2>/dev/null || true)" /usr/local/bin/blueprint /usr/bin/blueprint; do
    [[ -n "$b" && -x "$b" ]] && { echo "$b"; return 0; }
  done
  return 1
}

blueprint_is_installed() {
  [[ -f "${PANEL_DIR}/.blueprint/extensions/blueprint/private/db/is_installed" ]] ||
  { [[ -n "$(blueprint_bin)" ]] && [[ -f "${PANEL_DIR}/.blueprintrc" && -d "${PANEL_DIR}/.blueprint" ]]; }
}

blueprint_verify_boot() {
  local ok=1
  [[ -f "${PANEL_DIR}/.blueprint/extensions/blueprint/private/extensionfs.php" ]] || { error "Missing extensionfs.php."; ok=0; }
  blueprint_bin >/dev/null || { error "Blueprint launcher (/usr/local/bin/blueprint) not found."; ok=0; }
  [[ -d "${PANEL_DIR}/public/extensions/blueprint" ]] || { error "Missing symlink: public/extensions/blueprint."; ok=0; }
  [[ -d "${PANEL_DIR}/public/assets/extensions/blueprint" ]] || { error "Missing symlink: public/assets/extensions/blueprint."; ok=0; }
  if ! (cd "$PANEL_DIR" && "php${PHP_VER}" artisan --version >/dev/null 2>&1); then
    error "Laravel Artisan failed to boot! Check ${PANEL_DIR}/storage/logs/."
    ok=0
  fi
  ((ok == 1))
}

_blueprint_yarn() {
  cd "$PANEL_DIR" || return 1
  local free_kb
  free_kb="$(df -Pk "$PANEL_DIR" 2>/dev/null | awk 'NR==2 {print $4}')"
  if [[ "$free_kb" =~ ^[0-9]+$ ]] && ((free_kb < 262144)); then
    error "Insufficient free disk space at ${PANEL_DIR} ($((free_kb / 1024)) MB free). Need at least 256 MB."
    return 1
  fi
  _blueprint_ensure_yarn || return 1
  export NODE_OPTIONS="--openssl-legacy-provider"
  yarn install --ignore-engines --network-timeout 100000
}

_blueprint_download() {
  cd "$PANEL_DIR" || return 1
  local tmp_zip
  tmp_zip="$(mktemp)"
  curl -fL --retry 3 --retry-delay 2 --connect-timeout 20 -o "$tmp_zip" \
    'https://github.com/BlueprintFramework/framework/releases/latest/download/release.zip' || {
    rm -f "$tmp_zip"; return 1
  }
  unzip -t "$tmp_zip" >/dev/null 2>&1 || { rm -f "$tmp_zip"; error "Blueprint release.zip is corrupted."; return 1; }
  unzip -o "$tmp_zip" -d "$PANEL_DIR" && rm -f "$tmp_zip"
}

blueprint_fix_500() {
  need_root || return 1
  require_panel_dir || return 1
  panel_detect_php

  # Clear Laravel maintenance mode (503 Service Unavailable)
  rm -f "${PANEL_DIR}/storage/framework/down" "${PANEL_DIR}/storage/framework/maintenance.php" 2>/dev/null || true

  blueprint_fix_nesting
  blueprint_patch_paths
  if grep -RqsE "ExtensionfsConfigProvider|BlueprintBaseLibrary" "${PANEL_DIR}/app" "${PANEL_DIR}/config" "${PANEL_DIR}/bootstrap" 2>/dev/null ||
     [[ -d "${PANEL_DIR}/.blueprint" ]]; then
    blueprint_ensure_files
    blueprint_verify_symlinks
  fi

  svc_up mariadb redis-server >>"$LOG_FILE" 2>&1 || true

  spin "Fixing panel ownership & permissions" _panel_fix_perms || { error "Failed to fix permissions."; return 1; }
  _blueprint_ensure_yarn >>"$LOG_FILE" 2>&1 || true

  spin "Clearing Laravel caches & exiting maintenance mode" _panel_clear_caches ||
    warn "Some cache clear commands returned warnings."

  spin "Applying pending database migrations" panel_art migrate --force ||
    warn "Database migration returned a warning (check ${LOG_FILE})."

  panel_restart || { error "Failed to restart panel services."; return 1; }

  if ! (cd "$PANEL_DIR" && "php${PHP_VER}" artisan --version >/dev/null 2>&1); then
    error "Laravel still fails to boot. Check ${PANEL_DIR}/storage/logs/."
    return 1
  fi
  success "Panel 500/503 fix applied and Laravel verified healthy."
}

blueprint_install_framework() {
  need_root || return 1
  need_apt || return 1
  require_panel_dir || return 1
  panel_detect_php

  local pver
  pver="$(panel_installed_version)"
  if [[ "$pver" == 2.* || "$pver" == v2.* ]]; then
    warn "Detected Pterodactyl Panel ${pver}. Blueprint officially targets Panel v1.x."
    ask_yes_no "Continue anyway?" || return 0
  fi

  local free_kb
  free_kb="$(df -Pk "$PANEL_DIR" 2>/dev/null | awk 'NR==2 {print $4}')"
  if [[ "$free_kb" =~ ^[0-9]+$ ]] && ((free_kb < 1572864)); then
    warn "Only $((free_kb / 1024)) MB free disk space at ${PANEL_DIR} (Blueprint + Webpack builds recommend at least 1.5 GB free)."
    ask_yes_no "Continue anyway?" || return 0
  fi

  if blueprint_is_installed; then
    local bp_ver=""
    bp_ver="$(cat "${PANEL_DIR}/.blueprint/extensions/blueprint/private/db/version" 2>/dev/null || true)"
    info "Blueprint is already installed at ${PANEL_DIR}${bp_ver:+ (version: ${bp_ver})}."
    echo "Choose action:"
    item 1 "Upgrade Blueprint (preserves extensions & config)"
    item 2 "Repair Blueprint (fix symlinks, launcher, migrations, permissions & caches)"
    item 3 "Reinstall Blueprint (backs up & preserves .env, .blueprintrc & extensions)"
    item 0 "Cancel"
    read -r -p "Choice [1]: " bp_mode
    case "${bp_mode:-1}" in
      1)
        local bp_cmd
        bp_cmd="$(blueprint_bin || true)"
        if [[ -z "$bp_cmd" ]]; then
          blueprint_verify_symlinks
          bp_cmd="$(blueprint_bin || true)"
        fi
        [[ -n "$bp_cmd" ]] || { error "Blueprint CLI launcher not found. Choose Repair or Reinstall."; return 1; }
        _blueprint_ensure_yarn >>"$LOG_FILE" 2>&1 || true
        blueprint_patch_paths
        export PTERODACTYL_DIRECTORY="$PANEL_DIR"
        export NODE_OPTIONS="--openssl-legacy-provider"
        local up_rc=0
        (cd "$PANEL_DIR" && "$bp_cmd" -upgrade) || up_rc=$?
        blueprint_patch_paths
        blueprint_verify_symlinks
        blueprint_fix_500 || true
        if ((up_rc == 0)) && blueprint_verify_boot; then
          success "Blueprint upgraded and verified."
          return 0
        fi
        error "Blueprint upgrade failed (exit ${up_rc})."
        return 1
        ;;
      2)
        blueprint_fix_500 && blueprint_verify_boot
        return $?
        ;;
      3)
        warn "Reinstalling Blueprint while preserving .env, .blueprintrc, and installed extensions."
        ask_yes_no "Continue?" || return 0
        rm -f "${PANEL_DIR}/.blueprint/extensions/blueprint/private/db/is_installed"
        ;;
      0) return 0 ;;
      *) warn "Invalid selection."; return 1 ;;
    esac
  fi

  local bak="${BACKUP_DIR}/panel-pre-blueprint-$(date +%Y%m%d-%H%M%S).tar.gz"
  mkdir -p "$BACKUP_DIR"
  spin "Backing up panel files" tar --exclude=node_modules -czf "$bak" -C "$(dirname "$PANEL_DIR")" "$(basename "$PANEL_DIR")" ||
    { error "Backup failed."; return 1; }
  chmod 600 "$bak"
  info "Backup saved: ${bak}"

  spin "Installing Blueprint prerequisites" apt_install ca-certificates curl git gnupg unzip wget zip || return 1

  local node_major=""
  have node && node_major="$(node -v 2>/dev/null | sed -E 's/^v([0-9]+).*/\1/')"
  if [[ -z "$node_major" ]] || ((node_major < 20)); then
    info "Installing Node.js 22..."
    install -d -m 0755 /etc/apt/keyrings
    local tmp_gpg
    tmp_gpg="$(mktemp)"
    if ! curl -fsSL --retry 3 --connect-timeout 20 https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key -o "$tmp_gpg"; then
      rm -f "$tmp_gpg"
      error "Failed to fetch NodeSource GPG key."
      return 1
    fi
    gpg --dearmor --yes -o /etc/apt/keyrings/nodesource.gpg < "$tmp_gpg" || { rm -f "$tmp_gpg"; return 1; }
    rm -f "$tmp_gpg"
    echo "deb [arch=${ARCH} signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_22.x nodistro main" \
      > /etc/apt/sources.list.d/nodesource.list
    spin "Updating APT" apt_update && spin "Installing Node.js 22" apt_install nodejs || return 1
  fi

  # Remove incomplete pre-existing .blueprint/.blueprint.sh artifacts ONLY when not installed,
  # so official blueprint.sh can cleanly rename blueprint/ -> .blueprint without nesting!
  if [[ ! -f "${PANEL_DIR}/.blueprint/extensions/blueprint/private/db/is_installed" ]]; then
    if [[ -d "${PANEL_DIR}/.blueprint" && ! -d "${PANEL_DIR}/.blueprint/extensions" ]]; then
      rm -rf "${PANEL_DIR}/.blueprint"
    fi
    rm -rf "${PANEL_DIR}/blueprint"
  fi
  rm -f /usr/local/bin/blueprint

  cd "$PANEL_DIR" || return 1
  spin "Installing Yarn & panel Node dependencies" _blueprint_yarn || { error "Yarn dependency installation failed."; return 1; }
  spin "Downloading & verifying Blueprint release" _blueprint_download || { error "Failed to download Blueprint release."; return 1; }

  export PTERODACTYL_DIRECTORY="$PANEL_DIR"
  export NODE_OPTIONS="--openssl-legacy-provider"

  # Preserve existing .blueprintrc if present; ensure FOLDER points to PANEL_DIR
  if [[ -f "${PANEL_DIR}/.blueprintrc" ]]; then
    if ! grep -q '^FOLDER=' "${PANEL_DIR}/.blueprintrc" 2>/dev/null; then
      printf '\nFOLDER="%s";\n' "$PANEL_DIR" >> "${PANEL_DIR}/.blueprintrc"
    fi
  else
    cat > "${PANEL_DIR}/.blueprintrc" <<RC
WEBUSER="www-data";
OWNERSHIP="www-data:www-data";
USERSHELL="/bin/bash";
FOLDER="${PANEL_DIR}";
RC
  fi

  blueprint_patch_paths
  chmod 755 "${PANEL_DIR}/blueprint.sh"
  info "Running official Blueprint installer (Panel: ${PANEL_DIR})..."
  local bp_rc=0
  (cd "$PANEL_DIR" && PTERODACTYL_DIRECTORY="$PANEL_DIR" NODE_OPTIONS="--openssl-legacy-provider" bash blueprint.sh) || bp_rc=$?

  blueprint_fix_nesting
  blueprint_verify_symlinks
  blueprint_fix_500 || true

  if ((bp_rc == 0)) && blueprint_is_installed && blueprint_verify_boot; then
    success "Blueprint Framework installed and verified."
    return 0
  else
    error "Blueprint installation failed or incomplete (exit ${bp_rc}). Pre-install backup: ${bak}"
    return 1
  fi
}

blueprint_uninstall_framework() {
  need_root || return 1
  require_panel_dir || return 1
  if ! blueprint_is_installed; then
    warn "Blueprint does not appear to be installed in ${PANEL_DIR}."
    return 0
  fi

  warn "This removes Blueprint Framework and all Blueprint extensions/themes from ${PANEL_DIR}."
  ask_yes_no "Uninstall Blueprint Framework?" || { info "Cancelled."; return 0; }

  local bp_cmd
  bp_cmd="$(blueprint_bin || true)"
  if [[ -n "$bp_cmd" && -d "${PANEL_DIR}/.blueprint/extensions" ]]; then
    shopt -s nullglob
    local dirs=("${PANEL_DIR}/.blueprint/extensions"/*/)
    shopt -u nullglob
    local d n
    for d in "${dirs[@]}"; do
      n="$(basename "$d")"
      [[ "$n" == "blueprint" ]] && continue
      (cd "$PANEL_DIR" && PTERODACTYL_DIRECTORY="$PANEL_DIR" "$bp_cmd" -remove "$n") >>"$LOG_FILE" 2>&1 || true
    done
  fi

  # Remove Blueprint provider registrations so Laravel boots cleanly
  if [[ -f "${PANEL_DIR}/bootstrap/providers.php" ]]; then
    sed -i '/ExtensionfsConfigProvider/d; /BlueprintServiceProvider/d; /BlueprintFramework/d' "${PANEL_DIR}/bootstrap/providers.php" 2>/dev/null || true
  fi
  if [[ -f "${PANEL_DIR}/config/app.php" ]]; then
    sed -i '/ExtensionfsConfigProvider/d; /BlueprintServiceProvider/d; /BlueprintFramework/d' "${PANEL_DIR}/config/app.php" 2>/dev/null || true
  fi

  rm -rf "${PANEL_DIR}/app/Providers/Blueprint" \
         "${PANEL_DIR}/app/Providers/ExtensionfsConfigProvider.php" \
         "${PANEL_DIR}/app/BlueprintFramework" \
         "${PANEL_DIR}/routes/blueprint" \
         "${PANEL_DIR}/resources/views/blueprint" \
         "${PANEL_DIR}/public/extensions" \
         "${PANEL_DIR}/public/assets/extensions" \
         "${PANEL_DIR}/storage/extensions" \
         "${PANEL_DIR}/.blueprint" \
         "${PANEL_DIR}/.blueprintrc" \
         "${PANEL_DIR}/blueprint.sh" \
         /usr/local/bin/blueprint
  [[ -n "$bp_cmd" ]] && rm -f "$bp_cmd"

  blueprint_fix_500 || return 1
  success "Blueprint Framework uninstalled."
}

blueprint_menu() {
  while true; do
    banner
    echo "${BOLD}BLUEPRINT${RESET}  $(badge_cmd blueprint)"
    item 1 "Install Blueprint"
    item 2 "Uninstall Blueprint"
    item 3 "Fix Panel 500 / 503 Error"
    item 0 "Back"
    line
    read -r -p "Select: " c || return 0
    case "$c" in
      1) run_action blueprint_install_framework; pause ;;
      2) run_action blueprint_uninstall_framework; pause ;;
      3) run_action blueprint_fix_500; pause ;;
      0) return 0 ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

# ------------------------------- Nginx + SSL --------------------------------

nginx_ssl_setup() {
  need_root || return 1
  need_apt || return 1
  detect_panel_dir >/dev/null 2>&1 || true

  echo "Choose SSL type:"
  item 1 "Free Let's Encrypt SSL (Certbot - requires public domain pointing here)"
  item 2 "Self-Signed SSL (10-year /etc/certs - works with IP, localhost, LXC, Cloudflare Full)"
  item 0 "Cancel"
  read -r -p "Choice [1]: " ssl_choice
  case "${ssl_choice:-1}" in
    1|2) ;;
    0) return 0 ;;
    *) warn "Invalid selection."; return 1 ;;
  esac

  local target=""
  flush_input
  if [[ "${ssl_choice:-1}" == "2" ]]; then
    read -r -p "Domain or IP [$(get_ip_summary)]: " target || return 0
    target="${target:-$(get_ip_summary)}"
    [[ -n "$target" ]] || { error "Domain or IP cannot be empty."; return 1; }

    spin "Updating package lists" apt_update || return 1
    spin "Installing Nginx & OpenSSL" apt_install nginx openssl || return 1
    spin "Generating 10-year SSL certificate (/etc/certs)" ssl_self_signed_cert "$target" ||
      { error "Failed to generate SSL certificate."; return 1; }

    if [[ -f "${PANEL_DIR}/artisan" ]] && ask_yes_no "Apply this SSL certificate to Pterodactyl Panel?"; then
      panel_detect_php
      panel_nginx_ssl "$target" || { error "Nginx SSL config failed."; return 1; }
    else
      local port conf
      ask_value port "Local app port to proxy over HTTPS (example: 3000)" valid_port || return 0
      rm -f /etc/nginx/sites-enabled/default
      conf="/etc/nginx/sites-available/${target}.conf"
      cat > "$conf" <<EOF
server {
    listen 80;
    server_name ${target};
    return 301 https://\$host\$request_uri;
}

server {
    listen 443 ssl http2;
    server_name ${target};

    ssl_certificate /etc/certs/fullchain.pem;
    ssl_certificate_key /etc/certs/privkey.pem;
    ssl_session_cache shared:SSL:10m;
    ssl_protocols TLSv1.2 TLSv1.3;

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
      ln -sf "$conf" "/etc/nginx/sites-enabled/${target}.conf"
      nginx -t >>"$LOG_FILE" 2>&1 || { error "Nginx config test failed. See ${LOG_FILE}"; return 1; }
      svc_up nginx || { error "Nginx failed to start."; return 1; }
    fi

    if have ufw && ufw status 2>/dev/null | grep -q "Status: active"; then
      ufw allow 80/tcp >/dev/null || true
      ufw allow 443/tcp >/dev/null || true
    fi
    success "https://${target} is ready (self-signed cert in /etc/certs)."
    return 0
  fi

  local domain email port conf
  ask_value domain "Domain (example: panel.example.com)" valid_domain || return 0
  ask_value email "Email for SSL notices" valid_email || return 0
  info "Point the domain's DNS to this server first."
  ask_yes_no "Agree to the Let's Encrypt terms and continue?" || return 0

  spin "Updating package lists" apt_update || return 1
  spin "Installing Nginx and Certbot" apt_install nginx certbot python3-certbot-nginx || return 1
  rm -f /etc/nginx/sites-enabled/default

  if ! grep -RqsE "server_name[[:space:]]+([^;]*[[:space:]])?${domain//./\\.}([[:space:]]|;)" \
       /etc/nginx/sites-enabled /etc/nginx/conf.d 2>/dev/null; then
    if [[ -f "${PANEL_DIR}/artisan" ]] && ask_yes_no "Configure this domain for Pterodactyl Panel?"; then
      panel_detect_php
      panel_nginx "$domain" || { error "Nginx config failed."; return 1; }
    else
      ask_value port "Local app port to serve on this domain (example: 3000)" valid_port || return 0
      conf="/etc/nginx/sites-available/${domain}.conf"
      [[ -e "$conf" ]] && { error "${conf} already exists. Check it first."; return 1; }
      cat > "$conf" <<EOF
server {
    listen 80;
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
      ln -sf "$conf" "/etc/nginx/sites-enabled/${domain}.conf"
      if ! nginx -t >>"$LOG_FILE" 2>&1; then
        rm -f "/etc/nginx/sites-enabled/${domain}.conf" "$conf"
        error "Nginx config test failed. See ${LOG_FILE}"
        return 1
      fi
    fi
  fi

  if have ufw && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw allow 80/tcp >/dev/null || true
    ufw allow 443/tcp >/dev/null || true
  fi
  svc_up nginx || { error "Nginx failed to start."; return 1; }
  if spin "Getting free SSL certificate" certbot --nginx -d "$domain" -m "$email" \
       --agree-tos --redirect --non-interactive; then
    success "https://${domain} is ready."
    return 0
  fi

  warn "Let's Encrypt SSL failed (check DNS & ports 80/443). Log: ${LOG_FILE}"
  if ask_yes_no "Use Self-Signed SSL (/etc/certs) instead so HTTPS works immediately?"; then
    ssl_self_signed_cert "$domain" || return 1
    if [[ -f "${PANEL_DIR}/artisan" ]] && grep -Rqs "pterodactyl" /etc/nginx/sites-enabled/pterodactyl.conf 2>/dev/null; then
      panel_detect_php
      panel_nginx_ssl "$domain" || return 1
    fi
    success "https://${domain} is ready with self-signed SSL."
    return 0
  fi
  return 1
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
  have gpg || apt_install gnupg || return 1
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
    detect_panel_dir >/dev/null 2>&1 || true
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
    item 1 "Install / Repair"
    item 2 "Update / Upgrade Panel"
    item 3 "Restart Panel"
    item 4 "Add Admin User"
    item 5 "Remove Admin User"
    item 6 "Blueprint            $(badge_cmd blueprint)"
    item 7 "Uninstall"
    if [[ -f "$PANEL_INSTALL_LOG" ]]; then
      item 10 "View Install Progress / Log"
    fi
    section "WINGS"
    item 8 "Wings Manager        $(badge_cmd wings) $(badge_service wings.service)"
    section "SSL"
    item 9 "Nginx + SSL          $(badge_cmd nginx)"
    echo
    item 0 "Back"
    line
    read -r -p "Select: " c || return 0
    case "$c" in
      1) run_action pterodactyl_install; pause ;;
      2) run_action panel_update; pause ;;
      3) run_action panel_restart; pause ;;
      4) run_action panel_admin_add; pause ;;
      5) run_action panel_admin_remove; pause ;;
      6) blueprint_menu ;;
      7) run_action pterodactyl_uninstall; pause ;;
      8) wings_menu ;;
      9) run_action nginx_ssl_setup; pause ;;
      10) [[ -f "$PANEL_INSTALL_LOG" ]] && { run_action panel_follow_install; pause; } || { warn "Invalid selection."; pause; } ;;
      0) return 0 ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

# --------------------------- KVM / Virtual Machines -------------------------

KVM_DIR="${STATE_DIR}/kvm"
KVM_IMG_DIR="${KVM_DIR}/images"
KVM_VM_DIR="${KVM_DIR}/vms"

kvm_qemu_bin() {
  case "$ARCH" in
    amd64) echo "qemu-system-x86_64" ;;
    arm64) echo "qemu-system-aarch64" ;;
  esac
}

kvm_has_hw() {
  [[ -r /dev/kvm && -w /dev/kvm ]]
}

kvm_check_host() {
  echo "${BOLD}KVM VIRTUALIZATION CHECK${RESET}"
  line
  local cpu_virt="no"
  if grep -qE 'vmx|svm' /proc/cpuinfo 2>/dev/null; then
    cpu_virt="yes"
  elif [[ "$ARCH" == arm64 ]]; then
    cpu_virt="arm64"
  fi
  printf '  %-24s %s\n' "Architecture:" "$ARCH"
  printf '  %-24s %s\n' "CPU Virt (vmx/svm):" "$cpu_virt"
  if kvm_has_hw; then
    printf '  %-24s %s\n' "/dev/kvm:" "${GREEN}available (hardware KVM enabled)${RESET}"
  else
    printf '  %-24s %s\n' "/dev/kvm:" "${YELLOW}not found (will use QEMU TCG software mode)${RESET}"
    info "For full speed, enable Nested Virtualization on your host or pass /dev/kvm to LXC."
  fi
  printf '  %-24s %s\n' "QEMU Binary:" "$(badge_cmd "$(kvm_qemu_bin)")"
  printf '  %-24s %s\n' "cloud-localds:" "$(badge_cmd cloud-localds)"
  line
}

kvm_install_deps() {
  need_root || return 1
  need_apt || return 1
  local -a pkgs=(qemu-utils cloud-image-utils openssh-client)
  if [[ "$ARCH" == amd64 ]]; then
    pkgs+=(qemu-system-x86)
  else
    pkgs+=(qemu-system-arm qemu-efi-aarch64)
  fi
  spin "Updating package lists" apt_update || return 1
  spin "Installing KVM / QEMU packages" apt_install "${pkgs[@]}" || return 1
  have "$(kvm_qemu_bin)" && have qemu-img && have cloud-localds || {
    error "Required KVM tools missing after installation."
    return 1
  }
  success "KVM/QEMU tools installed."
}

kvm_port_in_use() {
  ss -tuln 2>/dev/null | awk '{print $5}' | grep -qE "(^|:)$1$"
}

kvm_next_ssh_port() {
  local p=2222
  while kvm_port_in_use "$p"; do
    p=$((p + 1))
  done
  echo "$p"
}

kvm_vm_is_running() {
  local name="$1" pidfile="${KVM_VM_DIR}/${name}/qemu.pid" pid
  if has_systemd && systemctl is-active --quiet "aditya-vm-${name}.service" 2>/dev/null; then
    return 0
  fi
  pid="$(cat "$pidfile" 2>/dev/null)" || return 1
  [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null
}

kvm_vm_status_badge() {
  if kvm_vm_is_running "$1"; then
    printf '%s▶ running%s' "$GREEN" "$RESET"
  else
    printf '%s■ stopped%s' "$YELLOW" "$RESET"
  fi
}

kvm_vm_start() {
  local name="$1" vm_dir="${KVM_VM_DIR}/${name}"
  [[ -f "${vm_dir}/run.sh" ]] || { error "VM '${name}' not found."; return 1; }
  if kvm_vm_is_running "$name"; then
    info "VM '${name}' is already running."
    return 0
  fi
  if has_systemd; then
    systemctl enable "aditya-vm-${name}.service" >>"$LOG_FILE" 2>&1 || true
    systemctl start "aditya-vm-${name}.service" || { error "Failed to start VM '${name}'."; return 1; }
  else
    daemon_start_bg "vm-${name}" || { error "Failed to start VM '${name}'."; return 1; }
  fi
  success "VM '${name}' started."
}

kvm_vm_stop() {
  local name="$1" vm_dir="${KVM_VM_DIR}/${name}" pid i
  if has_systemd; then
    systemctl stop "aditya-vm-${name}.service" 2>/dev/null || true
  else
    if [[ -S "${vm_dir}/monitor.sock" ]] && have socat; then
      echo "system_powerdown" | socat - "UNIX-CONNECT:${vm_dir}/monitor.sock" >/dev/null 2>&1 || true
    fi
    pid="$(cat "${vm_dir}/qemu.pid" 2>/dev/null)"
    if [[ "$pid" =~ ^[0-9]+$ ]]; then
      kill "$pid" 2>/dev/null || true
      for ((i = 0; i < 15; i++)); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 1
      done
      kill -9 "$pid" 2>/dev/null || true
    fi
    daemon_stop "vm-${name}"
    rm -f "${vm_dir}/qemu.pid"
  fi
  success "VM '${name}' stopped."
}

kvm_create_vm() {
  need_root || return 1
  need_apt || return 1

  if ! have "$(kvm_qemu_bin)" || ! have qemu-img || ! have cloud-localds; then
    kvm_install_deps || return 1
  fi

  local accel_mode="kvm"
  if ! kvm_has_hw; then
    warn "/dev/kvm is not available on this host."
    ask_yes_no "Continue using QEMU TCG software virtualization (slower)?" || return 0
    accel_mode="tcg"
  fi

  local name os_choice os_name img_url img_file
  ask_value name "VM name (example: appvm1)" valid_name || return 0
  if [[ -d "${KVM_VM_DIR}/${name}" ]]; then
    error "VM '${name}' already exists."
    return 1
  fi

  echo "Choose OS image:"
  item 1 "Ubuntu 24.04 LTS (Noble)"
  item 2 "Ubuntu 22.04 LTS (Jammy)"
  item 3 "Debian 12 (Bookworm)"
  read -r -p "Choice [1]: " os_choice
  case "${os_choice:-1}" in
    1)
      os_name="ubuntu-24.04"
      img_url="https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-${ARCH}.img"
      img_file="${KVM_IMG_DIR}/ubuntu-24.04-${ARCH}.qcow2"
      ;;
    2)
      os_name="ubuntu-22.04"
      img_url="https://cloud-images.ubuntu.com/jammy/current/jammy-server-cloudimg-${ARCH}.img"
      img_file="${KVM_IMG_DIR}/ubuntu-22.04-${ARCH}.qcow2"
      ;;
    3)
      os_name="debian-12"
      img_url="https://cloud.debian.org/images/cloud/bookworm/latest/debian-12-genericcloud-${ARCH}.qcow2"
      img_file="${KVM_IMG_DIR}/debian-12-${ARCH}.qcow2"
      ;;
    *) warn "Invalid selection."; return 1 ;;
  esac

  local cpus ram disk ssh_port extra_ports root_pass ssh_key=""
  flush_input
  read -r -p "vCPUs [2]: " cpus; cpus="${cpus:-2}"
  [[ "$cpus" =~ ^[0-9]+$ ]] && ((cpus >= 1 && cpus <= 64)) || { error "Invalid vCPU count."; return 1; }

  read -r -p "RAM in MB [2048]: " ram; ram="${ram:-2048}"
  [[ "$ram" =~ ^[0-9]+$ ]] && ((ram >= 512 && ram <= 131072)) || { error "Invalid RAM size."; return 1; }

  read -r -p "Disk size in GB [20]: " disk; disk="${disk:-20}"
  [[ "$disk" =~ ^[0-9]+$ ]] && ((disk >= 8 && disk <= 2000)) || { error "Invalid disk size."; return 1; }

  local def_ssh
  def_ssh="$(kvm_next_ssh_port)"
  ask_value ssh_port "Host SSH port [${def_ssh}]" valid_port "$def_ssh" || return 0
  if kvm_port_in_use "$ssh_port"; then
    error "Port ${ssh_port} is already in use on this host."
    return 1
  fi

  flush_input
  read -r -p "Extra TCP ports to forward (e.g. 8080:80,8443:443 or Enter for none): " extra_ports || true

  while true; do
    root_pass="$(read_secret 'VM root password (min 8 chars): ')"
    [[ "${#root_pass}" -ge 8 ]] && break
    warn "Password must be at least 8 characters."
  done
  flush_input
  read -r -p "Optional SSH public key (Enter to skip): " ssh_key || true

  mkdir -p "$KVM_IMG_DIR" "$KVM_VM_DIR"
  if [[ ! -s "$img_file" ]]; then
    spin "Downloading ${os_name} cloud image (${ARCH})" curl -fL --retry 3 --connect-timeout 20 -o "$img_file" "$img_url" || {
      rm -f "$img_file"
      error "Failed to download cloud image."
      return 1
    }
  fi

  local vm_dir="${KVM_VM_DIR}/${name}"
  mkdir -p "$vm_dir"
  spin "Creating VM disk (${disk}G qcow2)" qemu-img create -f qcow2 -b "$img_file" -F qcow2 "${vm_dir}/disk.qcow2" "${disk}G" || {
    rm -rf "$vm_dir"
    return 1
  }

  # Build port forwarding rules and guest firewall ports
  local hostfwd="hostfwd=tcp::${ssh_port}-:22"
  local -a ufw_guest_ports=("22/tcp")
  local -a host_ufw_ports=("${ssh_port}/tcp")
  if [[ -n "$extra_ports" ]]; then
    local pair hp gp
    IFS=',' read -ra _pairs <<< "${extra_ports//[[:space:]]/}"
    for pair in "${_pairs[@]}"; do
      [[ -z "$pair" ]] && continue
      if [[ "$pair" == *:* ]]; then
        hp="${pair%%:*}"; gp="${pair##*:}"
      else
        hp="$pair"; gp="$pair"
      fi
      if valid_port "$hp" && valid_port "$gp"; then
        hostfwd+=",hostfwd=tcp::${hp}-:${gp}"
        ufw_guest_ports+=("${gp}/tcp")
        host_ufw_ports+=("${hp}/tcp")
      else
        warn "Skipping invalid port mapping: ${pair}"
      fi
    done
  fi

  # Cloud-init configuration: full root access + Docker + UFW + Fail2ban
  cat > "${vm_dir}/meta-data" <<EOF
instance-id: ${name}
local-hostname: ${name}
EOF

  local pass_hash=""
  pass_hash="$(openssl passwd -6 "$root_pass")"
  unset root_pass

  {
    cat <<EOF
#cloud-config
hostname: ${name}
manage_etc_hosts: true
disable_root: false
ssh_pwauth: true
chpasswd:
  expire: false
  users:
    - name: root
      password: '${pass_hash}'
      type: hash
EOF
    if [[ -n "$ssh_key" ]]; then
      cat <<EOF
ssh_authorized_keys:
  - ${ssh_key}
EOF
    fi
    cat <<'EOF'
write_files:
  - path: /etc/ssh/sshd_config.d/99-root.conf
    permissions: '0644'
    content: |
      PermitRootLogin yes
      PasswordAuthentication yes
package_update: true
packages:
  - ca-certificates
  - curl
  - gnupg
  - ufw
  - fail2ban
runcmd:
  - systemctl restart ssh || systemctl restart sshd || true
  - curl -fsSL https://get.docker.com | sh || apt-get install -y docker.io docker-compose-v2
  - systemctl enable --now docker || true
  - systemctl enable --now fail2ban || true
EOF
    for pair in "${ufw_guest_ports[@]}"; do
      echo "  - ufw allow ${pair}"
    done
    cat <<'EOF'
  - ufw --force enable || true
EOF
  } > "${vm_dir}/user-data"

  spin "Generating cloud-init seed ISO" cloud-localds "${vm_dir}/seed.iso" "${vm_dir}/user-data" "${vm_dir}/meta-data" || {
    rm -rf "$vm_dir"
    return 1
  }
  chmod 600 "${vm_dir}/user-data"

  local qemu_bin kvm_args="" machine_args=""
  qemu_bin="$(kvm_qemu_bin)"
  if [[ "$ARCH" == amd64 ]]; then
    if [[ "$accel_mode" == kvm ]]; then
      kvm_args="-enable-kvm -cpu host"
    else
      kvm_args="-accel tcg -cpu qemu64"
    fi
  else
    machine_args="-machine virt -bios /usr/share/qemu-efi-aarch64/QEMU_EFI.fd"
    if [[ "$accel_mode" == kvm ]]; then
      kvm_args="-enable-kvm -cpu host"
    else
      kvm_args="-accel tcg -cpu cortex-a57"
    fi
  fi

  cat > "${vm_dir}/vm.conf" <<EOF
VM_NAME=${name}
VM_OS=${os_name}
VM_CPUS=${cpus}
VM_RAM=${ram}
VM_DISK=${disk}
VM_SSH_PORT=${ssh_port}
VM_ACCEL=${accel_mode}
EOF

  cat > "${vm_dir}/run.sh" <<EOF
#!/usr/bin/env bash
exec ${qemu_bin} ${machine_args} ${kvm_args} \\
  -name "${name}" \\
  -m "${ram}" \\
  -smp "${cpus}" \\
  -drive file="${vm_dir}/disk.qcow2",if=virtio,format=qcow2 \\
  -drive file="${vm_dir}/seed.iso",media=cdrom,readonly=on \\
  -netdev user,id=net0,${hostfwd} \\
  -device virtio-net-pci,netdev=net0 \\
  -nographic \\
  -serial file:"${vm_dir}/console.log" \\
  -monitor unix:"${vm_dir}/monitor.sock",server,nowait \\
  -pidfile "${vm_dir}/qemu.pid"
EOF
  chmod 700 "${vm_dir}/run.sh"

  if has_systemd; then
    cat > "${SYSTEMD_DIR}/aditya-vm-${name}.service" <<EOF
[Unit]
Description=Gamer_Aditya KVM VM (${name})
After=network-online.target

[Service]
Type=simple
ExecStart=${vm_dir}/run.sh
ExecStop=/bin/kill -TERM \$MAINPID
Restart=on-failure
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable "aditya-vm-${name}.service" >>"$LOG_FILE" 2>&1
    systemctl start "aditya-vm-${name}.service" || {
      error "VM failed to start. Check ${vm_dir}/console.log"
      return 1
    }
  else
    local runner
    runner="$(daemon_runner_path "vm-${name}")"
    cat > "$runner" <<EOF
#!/usr/bin/env bash
exec "${vm_dir}/run.sh"
EOF
    chmod 700 "$runner"
    daemon_setup_ctl "vm-${name}"
    daemon_start_bg "vm-${name}" || {
      error "VM failed to start. Check $(daemon_log_path "vm-${name}")"
      return 1
    }
  fi

  if have ufw && ufw status 2>/dev/null | grep -q "Status: active"; then
    local hp_rule
    for hp_rule in "${host_ufw_ports[@]}"; do
      ufw allow "$hp_rule" >/dev/null || true
    done
  fi

  success "KVM VM '${name}' created and booting!"
  info "First boot installs Docker, UFW & Fail2ban (~1-2 min)."
  info "Connect via SSH: ssh root@$(get_ip_summary) -p ${ssh_port}"
}

kvm_list_vms() {
  shopt -s nullglob
  local vms=("${KVM_VM_DIR}"/*/vm.conf)
  shopt -u nullglob
  if ((${#vms[@]} == 0)); then
    warn "No KVM VMs created yet."
    return 0
  fi
  printf '  %-14s %-12s %-12s %-8s %-10s %s\n' "NAME" "OS" "STATUS" "vCPU" "RAM/DISK" "SSH"
  line
  local f VM_NAME VM_OS VM_CPUS VM_RAM VM_DISK VM_SSH_PORT
  for f in "${vms[@]}"; do
    VM_NAME=""; VM_OS=""; VM_CPUS=""; VM_RAM=""; VM_DISK=""; VM_SSH_PORT=""
    # shellcheck disable=SC1090
    . "$f"
    printf '  %-14s %-12s %-21s %-8s %-10s ssh root@%s -p %s\n' \
      "$VM_NAME" "$VM_OS" "$(kvm_vm_status_badge "$VM_NAME")" "$VM_CPUS" "${VM_RAM}M/${VM_DISK}G" "$(get_ip_summary)" "$VM_SSH_PORT"
  done
}

kvm_pick_vm() {
  local _var="$1"
  shopt -s nullglob
  local vms=("${KVM_VM_DIR}"/*/vm.conf)
  shopt -u nullglob
  if ((${#vms[@]} == 0)); then
    warn "No KVM VMs found."
    return 1
  fi
  local i=1 f names=()
  for f in "${vms[@]}"; do
    local n
    n="$(basename "$(dirname "$f")")"
    names+=("$n")
    printf '  %d) %s (%s)\n' "$i" "$n" "$(kvm_vm_status_badge "$n")"
    i=$((i + 1))
  done
  local ch
  read -r -p "Select VM number (0 to cancel): " ch || return 1
  [[ "$ch" =~ ^[0-9]+$ ]] && ((ch >= 1 && ch <= ${#names[@]})) || return 1
  printf -v "$_var" '%s' "${names[$((ch - 1))]}"
}

kvm_delete_vm() {
  local name=""
  kvm_pick_vm name || return 0
  warn "This permanently deletes VM '${name}' and its virtual disk."
  ask_yes_no "Delete VM '${name}'?" || return 0
  kvm_vm_stop "$name"
  if has_systemd; then
    systemctl disable "aditya-vm-${name}.service" >>"$LOG_FILE" 2>&1 || true
    rm -f "${SYSTEMD_DIR}/aditya-vm-${name}.service"
    systemctl daemon-reload
  else
    daemon_remove_ctl "vm-${name}"
  fi
  rm -rf "${KVM_VM_DIR}/${name}"
  success "VM '${name}' deleted."
}

kvm_menu() {
  while true; do
    banner
    echo "${BOLD}KVM / VIRTUAL MACHINES${RESET}  $(badge_cmd "$(kvm_qemu_bin)")"
    item 1 "Create KVM VM (Root + Docker + UFW/Fail2ban)"
    item 2 "List VMs & SSH Info"
    item 3 "Start VM"
    item 4 "Stop VM"
    item 5 "Restart VM"
    item 6 "View VM Boot / Console Log"
    item 7 "Host KVM Readiness Check"
    item 8 "Delete VM"
    item 0 "Back"
    line
    read -r -p "Select: " c || return 0
    local vm=""
    case "$c" in
      1) run_action kvm_create_vm; pause ;;
      2) kvm_list_vms; pause ;;
      3) kvm_pick_vm vm && run_action kvm_vm_start "$vm"; pause ;;
      4) kvm_pick_vm vm && run_action kvm_vm_stop "$vm"; pause ;;
      5) kvm_pick_vm vm && { run_action kvm_vm_stop "$vm"; run_action kvm_vm_start "$vm"; }; pause ;;
      6) kvm_pick_vm vm && tail -n 50 "${KVM_VM_DIR}/${vm}/console.log" 2>/dev/null || warn "No console log yet."; pause ;;
      7) kvm_check_host; pause ;;
      8) run_action kvm_delete_vm; pause ;;
      0) return 0 ;;
      *) warn "Invalid selection."; pause ;;
    esac
  done
}

# ----------------------------- Proxmox VE (Debian) --------------------------

proxmox_fix_repos() {
  need_root || return 1
  need_apt || return 1
  mkdir -p /root/apt-backup
  cp -a /etc/apt/sources.list.d /root/apt-backup/ 2>/dev/null || true

  if [[ -f /etc/apt/sources.list.d/pve-enterprise.list ]]; then
    sed -i 's/^deb/#deb/' /etc/apt/sources.list.d/pve-enterprise.list 2>/dev/null || true
  fi
  if [[ -f /etc/apt/sources.list.d/pve-enterprise.sources ]]; then
    sed -i 's/^Types:/#Types:/; s/^URIs:/#URIs:/; s/^Suites:/#Suites:/; s/^Components:/#Components:/; s/^Signed-By:/#Signed-By:/' \
      /etc/apt/sources.list.d/pve-enterprise.sources 2>/dev/null || true
  fi

  grep -rlE 'enterprise\.proxmox\.com|download\.proxmox\.com/debian/pve' /etc/apt/sources.list.d/ 2>/dev/null |
    xargs -r rm -f
  sed -i '/enterprise\.proxmox\.com/d;/download\.proxmox\.com\/debian\/pve/d' /etc/apt/sources.list 2>/dev/null || true

  if [[ -f /etc/apt/sources.list.d/cloudflared.list ]]; then
    sed -i 's|^deb \[signed-by=|deb [arch=amd64 signed-by=|' /etc/apt/sources.list.d/cloudflared.list
  fi

  local tmp_gpg
  tmp_gpg="$(mktemp)"
  if curl -fsSL --retry 3 --connect-timeout 20 https://enterprise.proxmox.com/debian/proxmox-release-bookworm.gpg -o "$tmp_gpg"; then
    install -m 0644 "$tmp_gpg" /etc/apt/trusted.gpg.d/proxmox-release-bookworm.gpg
  else
    warn "Could not download Proxmox GPG key; apt update may warn."
  fi
  rm -f "$tmp_gpg"

  echo 'deb [arch=amd64] http://download.proxmox.com/debian/pve bookworm pve-no-subscription' \
    > /etc/apt/sources.list.d/pve-no-subscription.list

  dpkg --remove-architecture i386 2>/dev/null || true
  spin "Updating APT repositories" apt_update || return 1
  success "Proxmox pve-no-subscription repository configured."
}

_proxmox_systemd_start() {
  systemctl enable --now pvestatd pvedaemon pveproxy &&
  systemctl restart pvestatd pvedaemon pveproxy
}

proxmox_start_services() {
  need_root || return 1
  if has_systemd; then
    spin "Enabling & starting Proxmox services" _proxmox_systemd_start || { error "Proxmox services failed to start."; return 1; }
  else
    svc_up pvestatd pvedaemon pveproxy || { error "Proxmox services failed to start."; return 1; }
  fi
  sleep 5
  if have pvesm; then
    pvesm status || true
  fi
  success "Proxmox Web UI: https://$(get_ip_summary):8006 (or https://localhost:8006)"
  info "If connecting via Cloudflare Tunnel or API, enable 'Disable TLS certificate verification'."
}

proxmox_install() {
  need_root || return 1
  need_apt || return 1
  if [[ "$OS_ID" != debian || "$ARCH" != amd64 ]]; then
    error "Proxmox VE requires Debian (Bookworm) on amd64 (detected: ${PRETTY_NAME}, ${ARCH})."
    return 1
  fi
  if [[ "$OS_VERSION" != "12" ]]; then
    warn "Detected Debian ${OS_VERSION}. Bookworm (Debian 12) is recommended for Proxmox VE 8."
    ask_yes_no "Continue anyway?" || return 0
  fi

  proxmox_fix_repos || return 1

  # Ensure /etc/hosts resolves hostname to a non-loopback IP (required by pve-cluster)
  local host_ip host_name
  host_ip="$(get_ip_summary)"
  host_name="$(hostname -s 2>/dev/null || hostname)"
  if [[ -n "$host_ip" && "$host_ip" != "N/A" && -n "$host_name" ]]; then
    if ! grep -qE "^${host_ip}[[:space:]]+.*\\b${host_name}\\b" /etc/hosts 2>/dev/null; then
      sed -i "/[[:space:]]${host_name}$/d" /etc/hosts 2>/dev/null || true
      printf '%s %s\n' "$host_ip" "$host_name" >> /etc/hosts
    fi
  fi

  export DEBIAN_FRONTEND=noninteractive
  if have debconf-set-selections; then
    echo "postfix postfix/main_mailer_type select Local only" | debconf-set-selections
    echo "postfix postfix/mailname string ${host_name}" | debconf-set-selections
  fi

  spin "Installing Proxmox VE & PVE Kernel (this may take a while)" \
    apt_install proxmox-ve postfix open-iscsi chrony || {
    error "Proxmox VE installation failed. Check ${LOG_FILE}"
    return 1
  }

  if have update-grub; then
    spin "Updating GRUB bootloader" update-grub || warn "update-grub returned warnings."
  fi

  proxmox_start_services || warn "Reboot into the new Proxmox kernel, then run option 3 to start services."
  warn "Reboot recommended so the system boots into the Proxmox VE kernel."
}

proxmox_setup_vmbr1() {
  need_root || return 1
  if [[ -f /etc/network/interfaces ]]; then
    mkdir -p "$BACKUP_DIR"
    cp -a /etc/network/interfaces "${BACKUP_DIR}/interfaces.$(date +%Y%m%d-%H%M%S).bak"
  fi

  local wan_iface
  wan_iface="$(ip route show default 2>/dev/null | awk '{print $5; exit}')"
  wan_iface="${wan_iface:-eth0}"

  if grep -qE '^iface[[:space:]]+vmbr1[[:space:]]' /etc/network/interfaces 2>/dev/null; then
    warn "vmbr1 is already configured in /etc/network/interfaces."
  else
    cat >> /etc/network/interfaces <<EOF

auto vmbr1
iface vmbr1 inet static
    address 11.0.0.1/24
    bridge-ports none
    bridge-stp off
    bridge-fd 0
    post-up   echo 1 > /proc/sys/net/ipv4/ip_forward
    post-up   iptables -t nat -A POSTROUTING -s '11.0.0.0/24' -o ${wan_iface} -j MASQUERADE
    post-down iptables -t nat -D POSTROUTING -s '11.0.0.0/24' -o ${wan_iface} -j MASQUERADE
EOF
    success "Added vmbr1 (11.0.0.1/24, NAT via ${wan_iface}) to /etc/network/interfaces."
  fi

  mkdir -p /etc/sysctl.d
  echo "net.ipv4.ip_forward=1" > /etc/sysctl.d/99-proxmox-nat.conf
  sysctl -p /etc/sysctl.d/99-proxmox-nat.conf >>"$LOG_FILE" 2>&1 || true

  if have ifup; then
    ifup vmbr1 >>"$LOG_FILE" 2>&1 || warn "Could not bring up vmbr1 live (may need ifupdown2 or reboot)."
  fi
}

proxmox_dhcp_fix() {
  need_root || return 1
  if [[ -f /etc/systemd/resolved.conf ]]; then
    cp -a /etc/systemd/resolved.conf /etc/systemd/resolved.conf.backup
    sed -i '/^#\?DNSStubListener=/d' /etc/systemd/resolved.conf
    echo 'DNSStubListener=no' >> /etc/systemd/resolved.conf
    if has_systemd; then
      systemctl restart systemd-resolved 2>/dev/null || true
    fi
    success "Disabled DNSStubListener in /etc/systemd/resolved.conf."
  else
    warn "/etc/systemd/resolved.conf not found; skipping resolved tweak."
  fi

  have dnsmasq || spin "Installing dnsmasq" apt_install dnsmasq || return 1

  if has_systemd; then
    systemctl enable dnsmasq >>"$LOG_FILE" 2>&1 || true
    systemctl restart dnsmasq || { error "dnsmasq failed to restart."; return 1; }
    systemctl status dnsmasq --no-pager || true
  else
    svc_up dnsmasq || { error "dnsmasq failed to restart."; return 1; }
  fi
  success "DHCP / dnsmasq fix applied."
}

proxmox_templates_info() {
  banner
  echo "${BOLD}PROXMOX VM TEMPLATES${RESET}"
  line
  info "Convoy Panel / Proxmox VM Templates Guide:"
  echo "  https://convoypanel.com/docs/misc/download-vm-templates"
  echo
  if have pveam; then
    if ask_yes_no "Update Proxmox appliance template list (pveam update)?"; then
      spin "Updating pveam template list" pveam update && pveam available --section system | head -n 25
    fi
  else
    info "Install Proxmox VE first to use 'pveam' template commands."
  fi
}

proxmox_menu() {
  while true; do
    banner
    echo "${BOLD}PROXMOX VE MANAGER${RESET}  $(badge_cmd pveversion) $(badge_service pveproxy.service)"
    item 1 "Install Real Proxmox VE (Debian Bookworm + PVE Kernel)"
    item 2 "Fix Proxmox APT Repos (pve-no-subscription + cloudflared)"
    item 3 "Start / Verify Proxmox Services (pvestatd, pvedaemon, pveproxy)"
    item 4 "Setup vmbr1 NAT Bridge (11.0.0.1/24)"
    item 5 "Fix DHCP (DNSStubListener=no + dnsmasq)"
    item 6 "VM Templates Guide & pveam List"
    item 0 "Back"
    line
    read -r -p "Select: " c || return 0
    case "$c" in
      1) run_action proxmox_install; pause ;;
      2) run_action proxmox_fix_repos; pause ;;
      3) run_action proxmox_start_services; pause ;;
      4) run_action proxmox_setup_vmbr1; pause ;;
      5) run_action proxmox_dhcp_fix; pause ;;
      6) run_action proxmox_templates_info; pause ;;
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
    item 6 "Proxmox VE           Debian PVE, vmbr1, DHCP $(badge_cmd pveversion)"
    item 7 "Security             UFW, Fail2ban, SSH"
    section "VPS & SERVER"
    item 8 "VPS Diagnostics"
    item 9 "KVM Virtual Machines $(badge_cmd "$(kvm_qemu_bin)")"
    item 10 "Installed Overview"
    item 11 "Backup & Restore"
    item 12 "Service Manager"
    item 13 "System Cleanup"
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
      6)  proxmox_menu ;;
      7)  security_menu ;;
      8)  run_action vps_diagnostics; pause ;;
      9)  kvm_menu ;;
      10) run_action installed_overview; pause ;;
      11) backup_menu ;;
      12) service_menu ;;
      13) run_action system_cleanup; pause ;;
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
  sudo bash $0                      Launch interactive toolkit menu
  sudo bash $0 --panel              Install / Fix Pterodactyl Panel (v1 or v2)
  sudo bash $0 --panel-update       Update / Upgrade Pterodactyl Panel (with backup & rollback)
  sudo bash $0 --panel-restart      Restart Pterodactyl Panel services
  sudo bash $0 --panel-fix          Fix Blueprint / Panel 500 error (permissions & cache)
  sudo bash $0 --blueprint          Install Blueprint Framework
  sudo bash $0 --wings              Install Wings & configure/start service
  sudo bash $0 --ssl                Setup Nginx + SSL (Let's Encrypt or Self-Signed)
  sudo bash $0 --tunnel             Connect Cloudflare Tunnel
  sudo bash $0 --docker             Install Docker & Docker Compose
  sudo bash $0 --kvm                Create a protected KVM VM (root + Docker)
  sudo bash $0 --proxmox            Install Real Proxmox VE (Debian Bookworm)
  sudo bash $0 --proxmox-repos      Fix Proxmox APT repos (pve-no-subscription)
  sudo bash $0 --proxmox-vmbr1      Setup vmbr1 NAT bridge (11.0.0.1/24)
  sudo bash $0 --proxmox-dhcp       Fix Proxmox DHCP (DNSStubListener=no + dnsmasq)
  bash $0 --version                 Show version and author
  bash $0 --help                    Show this help message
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
      # Started via process substitution or pipe: re-fetch with wget (or curl) under sudo.
      local url="https://raw.githubusercontent.com/GAMERADITYA764/linux/main/install.sh"
      if have wget; then
        exec sudo bash -c 'bash <(wget -qO- "$1") "${@:2}"' _ "$url" "$@"
      elif have curl; then
        exec sudo bash -c 'bash <(curl -fsSL "$1") "${@:2}"' _ "$url" "$@"
      fi
    fi
    need_root || exit 1
  fi

  init_state || exit 1

  # If piped into bash (e.g. wget -qO- ... | sudo bash), attach stdin to /dev/tty for menus.
  if [[ ! -t 0 && -r /dev/tty ]]; then
    exec </dev/tty
  fi

  case "${1:-}" in
    --blueprint)     blueprint_install_framework; exit $? ;;
    --wings)         ensure_dependencies_once && install_wings_binary; exit $? ;;
    --proxmox)       proxmox_install; exit $? ;;
    --proxmox-repos) proxmox_fix_repos; exit $? ;;
    --proxmox-vmbr1) proxmox_setup_vmbr1; exit $? ;;
    --proxmox-dhcp)  proxmox_dhcp_fix; exit $? ;;
    --panel)         ensure_dependencies_once && pterodactyl_install; exit $? ;;
    --panel-update)  ensure_dependencies_once && panel_update; exit $? ;;
    --panel-restart) panel_restart; exit $? ;;
    --panel-fix)     blueprint_fix_500; exit $? ;;
    --kvm)           ensure_dependencies_once && kvm_create_vm; exit $? ;;
    --ssl)           ensure_dependencies_once && nginx_ssl_setup; exit $? ;;
    --docker)        ensure_dependencies_once && install_docker; exit $? ;;
    --tunnel)        ensure_dependencies_once && cloudflare_connect; exit $? ;;
  esac

  ensure_dependencies_once || exit 1
  main_menu
}

main "$@"
