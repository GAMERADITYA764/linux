#!/usr/bin/env bash
# ptero.sh - install Blueprint on an existing Pterodactyl panel,
# then install every .blueprint theme/extension in the current folder
#
# Usage:  sudo bash ptero.sh
# Custom: sudo PANEL_DIR=/path EXT_DIR=/path bash ptero.sh
set -euo pipefail

PANEL_DIR="${PANEL_DIR:-/var/www/pterodactyl}"
EXT_DIR="${EXT_DIR:-$PWD}"
WEBUSER="${WEBUSER:-www-data}"

log() { echo -e "\n\033[1;32m==> $*\033[0m"; }
die() { echo -e "\033[1;31mERROR: $*\033[0m" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "Run with sudo or as root."
command -v apt-get >/dev/null || die "Only Debian/Ubuntu is supported."
[ -f "$PANEL_DIR/artisan" ] || die "Pterodactyl panel not found in $PANEL_DIR. Install the panel first."

install_blueprint() {
  log "Backing up panel files"
  BACKUP="/root/pterodactyl-backup-$(date +%F-%H%M%S).tar.gz"
  (umask 077; tar --exclude=node_modules -czf "$BACKUP" -C "$PANEL_DIR" .)
  echo "Saved: $BACKUP"

  log "Installing packages"
  apt-get update
  apt-get install -y ca-certificates curl git gnupg unzip wget zip

  log "Installing Node.js 22"
  mkdir -p /etc/apt/keyrings
  curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key \
    | gpg --dearmor --yes -o /etc/apt/keyrings/nodesource.gpg
  echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_22.x nodistro main" \
    > /etc/apt/sources.list.d/nodesource.list
  apt-get update
  apt-get install -y nodejs

  log "Installing panel node packages"
  cd "$PANEL_DIR"
  npm i -g yarn
  yarn install

  log "Downloading Blueprint (official release)"
  wget "https://github.com/BlueprintFramework/framework/releases/latest/download/release.zip" -O release.zip
  unzip -o release.zip
  rm -f release.zip

  cat > .blueprintrc <<RC
WEBUSER="$WEBUSER";
OWNERSHIP="$WEBUSER:$WEBUSER";
USERSHELL="/bin/bash";
RC

  log "Running Blueprint installer"
  chmod +x blueprint.sh
  bash blueprint.sh
}

echo -e "\033[36m"
echo "=================================="
echo "   PTERO BLUEPRINT INSTALLER"
echo "=================================="
echo -e "\033[0m"

if command -v blueprint >/dev/null && [ -f "$PANEL_DIR/.blueprintrc" ]; then
  log "Blueprint is already installed, skipping"
else
  install_blueprint
fi

log "Installing themes and extensions from $EXT_DIR"
[ -d "$EXT_DIR" ] || die "Folder not found: $EXT_DIR"
EXT_DIR="$(cd "$EXT_DIR" && pwd)"
shopt -s nullglob
files=("$EXT_DIR"/*.blueprint)

if [ ${#files[@]} -eq 0 ]; then
  echo "No .blueprint files found. Put them in $EXT_DIR and run this script again."
  exit 0
fi

echo "Found ${#files[@]} file(s):"
for i in "${!files[@]}"; do
  echo "  $((i + 1)). $(basename "${files[$i]}")"
done
read -rp "Install all of them? (y/n): " confirm
[[ "$confirm" =~ ^[Yy]$ ]] || { echo "Cancelled."; exit 0; }

cd "$PANEL_DIR"
failed=()
for f in "${files[@]}"; do
  name="$(basename "$f" .blueprint)"
  log "Installing $name"
  [ "$f" -ef "$PANEL_DIR/$name.blueprint" ] || cp "$f" "$PANEL_DIR/"
  blueprint -i "$name" || failed+=("$name")
done

if [ ${#failed[@]} -gt 0 ]; then
  die "These failed: ${failed[*]}"
fi
log "Finished. Check the output above, then open your panel's admin area."
