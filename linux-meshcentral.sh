#!/usr/bin/env bash
# ==============================================================
# meshcentral.sh - MeshCentral server behind a Cloudflare Tunnel (Ubuntu)
# Edge Integrated - Edge Tools
#
# Usage:
#   sudo ./meshcentral.sh
#   sudo ./meshcentral.sh --status
#   sudo ./meshcentral.sh --update --only meshcentral
#   sudo ./meshcentral.sh --hostname mesh.example.com --token eyJ...
#   sudo ./meshcentral.sh --new-accounts no --plugins no
#   sudo ./meshcentral.sh --backup
#   sudo ./meshcentral.sh --restore ~/meshcentral-backup-20260910-134000.tar.gz
#   sudo ./meshcentral.sh --uninstall --purge -y
#
# Options (all optional):
#   --status               Print status of all components and exit
#   --update               Force an update pass on versioned
#                          components
#   --uninstall            Tear down selected components (see
#                          Notes)
#   --purge                With --uninstall, also delete
#                          MeshCentral data
#   --delete-tunnel        With --uninstall, delete a named
#                          Cloudflare tunnel
#   --backup               Write a config/data archive to the
#                          script owner's home
#   --restore FILE         Restore config/data from a --backup
#                          archive
#   --backup-dir DIR       Override where --backup writes the
#                          archive
#   --only LIST            Only act on the components in LIST
#   --skip LIST            Act on all components except those in
#                          LIST
#   -y, --yes              Don't prompt; use options +
#                          /etc/meshcentral-setup.conf
#   --hostname NAME        Public hostname (mesh.example.com)
#   --port N               Local MeshCentral listen port (default
#                          4430)
#   --title TEXT           UI title, written on first create
#   --token TOKEN          Cloudflare remotely-managed tunnel
#                          token
#   --named-tunnel         Locally-managed named tunnel instead of
#                          a token
#   --tunnel-name NAME     Named-tunnel name (default meshcentral)
#   --new-accounts yes|no  Allow new accounts (updates live
#                          config)
#   --plugins yes|no       Enable plugins (default no; updates
#                          live config)
#   -h, --help             Show usage and exit
#
# Notes:
#   LIST is comma-separated: nodejs, meshcentral, meshconfig,
#   cloudflared, tunnel.
#
#   Installs and maintains a MeshCentral server on Ubuntu,
#   published through a Cloudflare Tunnel so the box does not need
#   ports 80/443 opened. Every component is checked first and left
#   alone if it is already correct. Runs as root (re-runs itself
#   with sudo). Built against Ubuntu 26.04; 22.04+ should work.
#   Same server as linux-debian-setup.sh is fine.
#
#     - nodejs: Node.js 22 LTS from NodeSource. MeshCentral needs
#       >= 18.
#     - meshcentral: dedicated system user, npm install into
#       /opt/meshcentral, systemd unit. Leaves meshcentral-data
#       alone on re-run.
#     - meshconfig: merges meshcentral-data/config.json for a
#       tunnel frontend: TLS offload, aliasPort 443, certUrl =
#       https://<hostname>, trustedProxy on localhost, WebRTC off
#       (UDP can't traverse the tunnel), MPS/AMT ports disabled.
#       Keys you set by hand are preserved. sessionKey is
#       generated once and kept.
#     - cloudflared: official Cloudflare apt repo.
#     - tunnel: cloudflared-meshcentral.service. Token mode uses a
#       token from Zero Trust > Networks > Tunnels (default).
#       Named mode does an interactive login + create + DNS route.
#       The token is kept in a 0600 env file and never on the
#       command line.
#
#   How traffic flows:
#
#     Internet --TLS--> Cloudflare --tunnel--> cloudflared
#       --> http://127.0.0.1:4430 MeshCentral (TLSOffload)
#
#   Agents connect to https://<hostname> and must see Cloudflare's
#   cert, which is why certUrl is set to that URL. In token mode
#   you still add the Public Hostname in the Zero Trust dashboard
#   yourself: type HTTP, URL http://127.0.0.1:<port>. The
#   connector can be healthy while the hostname is still
#   unpublished. A Tunnel CNAME is the supported path; the old
#   orange-cloud A-record advice does not apply.
#
#   The first browser visit creates the admin account. Do that
#   before sharing the URL, then run --new-accounts no --plugins
#   no. Those two options only rewrite their keys when passed, or
#   on first write.
#
#   Settings (hostname, port, token, mode) live in
#   /etc/meshcentral-setup.conf (0600) and are reused. The default
#   database is MeshCentral's built-in NeDB; if you add mongodb to
#   config.json yourself, a re-run will not strip it.
#
#   --uninstall removes the units, user, npm tree, connector files
#   and the NodeSource nodejs / cloudflared packages. Data, files
#   and backups are kept unless you add --purge. The tunnel object
#   in Zero Trust is left alone unless you add --delete-tunnel
#   (named mode only). A cloudflared.service you installed
#   yourself is not touched. Type "uninstall" to confirm unless
#   -y.
#
#   --update does not rewrite config.json or the tunnel unit. Use
#   a normal run (or --only meshconfig,tunnel) to repair those.
#
#   --backup writes meshcentral-backup-YYYYMMDD-HHMMSS.tar.gz
#   (0600) into the home of the script's owner: meshcentral-data
#   (config.json, NeDB, certs), meshcentral-files, setup.conf and
#   the connector files. It contains the tunnel token, so treat it
#   like a secret. With --uninstall it backs up first, then tears
#   down.
#
#   --restore sets the live data aside and unpacks over it. Type
#   "restore" to confirm unless -y. On a bare box it installs the
#   packages first with the tunnel down, so agents never hit an
#   empty server. An interactive run on a bare box asks Fresh
#   install or Restore.
#
# Changelog:
#   1.9 - House style: standard header, DarkCyan bars with a Cyan
#         title. Options are kept when the script re-runs itself
#         with sudo (--status or --uninstall without sudo ran an
#         install). A failed backup is reported and stops --backup
#         --uninstall, which used to go on and delete the data.
#         The tunnel token no longer shows in ps; a normal run
#         rewrites the old unit. --restore moves the current data
#         aside and puts it back if the new data cannot be
#         written. Files written after setup.conf get normal
#         permissions. ~/ works at the restore prompt
#   1.8 - --update hardening: npm runs with --no-fund --no-audit
#         --no-update-notifier; MeshCentral update verifies the
#         service is active afterwards; apt upgrades in --update
#         run noninteractive (DEBIAN_FRONTEND +
#         NEEDRESTART_MODE=a); update pass ends with the component
#         status report.
#   1.7 - Interactive run on a bare box asks Fresh install vs
#         Restore from backup (skipped with -y or when --restore
#         is already set).
#   1.6 - --restore on a bare box bootstraps
#         Node/MeshCentral/cloudflared first (tunnel stays down),
#         unpacks the archive, then starts MeshCentral and the
#         connector so agents never see an empty server on the
#         live hostname.
#   1.5 - --plugins yes|no pins settings.plugins.enabled (default
#         off). Same apply-when-flagged behavior as
#         --new-accounts.
#   1.4 - --new-accounts no actually runs meshconfig even when the
#         rest of the Cloudflare keys already look correct (v1.3
#         wrote the value only if install_meshconfig ran, and
#         status skipped it).
#   1.3 - --new-accounts now updates an existing config.json when
#         the flag is passed (previously only applied on first
#         write, so "create account" stayed on after the admin
#         existed).
#   1.2 - --backup / --restore / --backup-dir. Archive lands in
#         the script owner's home (not /root under sudo). Includes
#         data, setup.conf, and tunnel connector files.
#   1.1 - --uninstall / --purge / --delete-tunnel. Runtime
#         teardown keeps data dirs; --purge removes
#         /opt/meshcentral entirely. Named-tunnel delete is
#         opt-in. Leaves a pre-existing cloudflared.service alone.
#   1.0 - Initial release: NodeSource Node 22, MeshCentral under a
#         dedicated user + systemd, CF-aware config.json merge,
#         cloudflared from pkg.cloudflare.com, token or named
#         tunnel as cloudflared-meshcentral.service.
# ==============================================================

set -uo pipefail

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="1.9"
NODE_MAJOR="22"
NODE_SETUP_URL="https://deb.nodesource.com/setup_${NODE_MAJOR}.x"
MESH_DIR="/opt/meshcentral"
MESH_DATA_DIR="${MESH_DIR}/meshcentral-data"
MESH_USER="meshcentral"
MESH_UNIT="/etc/systemd/system/meshcentral.service"
MESH_CONFIG="${MESH_DATA_DIR}/config.json"
MESH_DEFAULT_PORT="4430"
STATE_FILE="/etc/meshcentral-setup.conf"
CF_REPO_LIST="/etc/apt/sources.list.d/cloudflared.list"
CF_REPO_KEY="/usr/share/keyrings/cloudflare-main.gpg"
CF_UNIT="/etc/systemd/system/cloudflared-meshcentral.service"
CF_ENV_FILE="/etc/cloudflared/meshcentral.env"
CF_NAMED_CONFIG="/etc/cloudflared/meshcentral.yml"
CF_CRED_DIR="/etc/cloudflared"
CF_DEFAULT_TUNNEL_NAME="meshcentral"
ALL_COMPONENTS=(nodejs meshcentral meshconfig cloudflared tunnel)
UPDATABLE_COMPONENTS=(nodejs meshcentral cloudflared)
NPM_QUIET_FLAGS="--no-fund --no-audit --no-update-notifier"
MESH_START_WAIT=15   # seconds to wait for meshcentral.service after an update
# --------------------------------------------------------------

# ---- Output --------------------------------------------------
RESET=$'\033[0m'; BOLD=$'\033[1m'; DIM=$'\033[2m'
CYAN=$'\033[0;96m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'; RED=$'\033[0;31m'
DARKCYAN=$'\033[38;5;32m'   # fixed color; some themes make cyan and bright cyan identical

ok()   { echo "${GREEN}[+]${RESET} $*"; }
info() { echo "${CYAN}[*]${RESET} $*"; }
warn() { echo "${YELLOW}[!]${RESET} $*"; }
err()  { echo "${RED}[x]${RESET} $*" >&2; }
die()  { err "$*"; exit 1; }

rule() { echo "${DARKCYAN}------------------------------------------------------------${RESET}"; }
section() {
  local BAR="============================================================"
  echo
  echo "${DARKCYAN}${BAR}${RESET}"
  echo "${CYAN}$1${RESET}"
  echo "${DARKCYAN}${BAR}${RESET}"
}

# Heading for a step or a block of output
header() { echo; echo "${CYAN}$*${RESET}"; rule; }

# ---- Defaults ------------------------------------------------
STATUS_ONLY=0
UPDATE_MODE=0
UNINSTALL_MODE=0
PURGE_DATA=0
DELETE_TUNNEL=0
BACKUP_MODE=0
RESTORE_FILE=""
BACKUP_DIR_ARG=""
ASSUME_YES=0
ONLY_LIST=""
SKIP_LIST=""
NAMED_TUNNEL=0
ARG_HOSTNAME=""
ARG_PORT=""
ARG_TITLE=""
ARG_TOKEN=""
ARG_TUNNEL_NAME=""
ARG_NEW_ACCOUNTS=""
ARG_PLUGINS=""
# Runtime state (loaded from file + flags + prompts)
MESH_HOSTNAME=""
MESH_PORT=""
MESH_TITLE=""
CF_TUNNEL_TOKEN=""
CF_TUNNEL_NAME=""
CF_TUNNEL_MODE=""   # token | named
MESH_NEW_ACCOUNTS=""
MESH_PLUGINS=""

# ---- Usage ---------------------------------------------------
usage() {
  cat <<EOF
MeshCentral + Cloudflare Tunnel setup (v${SCRIPT_VERSION})
Installs/repairs: Node.js ${NODE_MAJOR} LTS, MeshCentral (native, dedicated
user), Cloudflare-aware config.json, cloudflared, and a tunnel connector.
Idempotent - safe to re-run.
Flags:
  --status              Print status of all components and exit (no changes)
  --update              Force an update pass, even if status already passes
  --uninstall           Tear down selected components (runtime only)
  --purge               With --uninstall, also delete MeshCentral data
  --delete-tunnel       With --uninstall, delete named Cloudflare tunnel
  --backup              Write config/data archive to the script owner's home
  --restore FILE        Restore config/data from a --backup archive
  --backup-dir DIR      Override --backup destination directory
  --only LIST           Only act on the components in LIST
  --skip LIST           Act on all components except those in LIST
  -y, --yes             Don't prompt; use flags + ${STATE_FILE}
  --hostname NAME       Public hostname (mesh.example.com)
  --port N              Local listen port (default ${MESH_DEFAULT_PORT})
  --title TEXT          UI title (first config write only)
  --token TOKEN         Remotely-managed Cloudflare tunnel token
  --named-tunnel        Locally-managed named tunnel (login/create/route)
  --tunnel-name NAME    Named-tunnel name (default ${CF_DEFAULT_TUNNEL_NAME})
  --new-accounts yes|no NewAccounts (pass flag to update live config)
  --plugins yes|no      plugins.enabled (default no; pass flag to update)
  -h, --help            Show this help
  LIST is a comma-separated list drawn from: $(IFS=,; echo "${ALL_COMPONENTS[*]}" | sed 's/,/, /g')
Usage:
  sudo ./meshcentral.sh
  sudo ./meshcentral.sh --status
  sudo ./meshcentral.sh --update
  sudo ./meshcentral.sh --update --only meshcentral
  sudo ./meshcentral.sh --hostname mesh.example.com --token eyJ...
  sudo ./meshcentral.sh --named-tunnel --hostname mesh.example.com
  sudo ./meshcentral.sh --new-accounts no --plugins no
  sudo ./meshcentral.sh --only meshconfig,tunnel
  sudo ./meshcentral.sh --uninstall
  sudo ./meshcentral.sh --uninstall --purge -y
  sudo ./meshcentral.sh --uninstall --only tunnel
  sudo ./meshcentral.sh --backup
  sudo ./meshcentral.sh --restore /home/you/meshcentral-backup-20260910-134000.tar.gz
EOF
}

# ---- Options -------------------------------------------------
# Kept for the sudo re-run below, since the loop uses them up
ORIG_ARGS=("$@")
while [[ $# -gt 0 ]]; do
  case "$1" in
    --status) STATUS_ONLY=1; shift ;;
    --update) UPDATE_MODE=1; shift ;;
    --uninstall) UNINSTALL_MODE=1; shift ;;
    --purge) PURGE_DATA=1; shift ;;
    --delete-tunnel) DELETE_TUNNEL=1; shift ;;
    --backup) BACKUP_MODE=1; shift ;;
    --restore) RESTORE_FILE="$2"; shift 2 ;;
    --backup-dir) BACKUP_DIR_ARG="$2"; shift 2 ;;
    --only) ONLY_LIST="$2"; shift 2 ;;
    --skip) SKIP_LIST="$2"; shift 2 ;;
    -y|--yes) ASSUME_YES=1; shift ;;
    --hostname) ARG_HOSTNAME="$2"; shift 2 ;;
    --port) ARG_PORT="$2"; shift 2 ;;
    --title) ARG_TITLE="$2"; shift 2 ;;
    --token) ARG_TOKEN="$2"; shift 2 ;;
    --named-tunnel) NAMED_TUNNEL=1; shift ;;
    --tunnel-name) ARG_TUNNEL_NAME="$2"; shift 2 ;;
    --new-accounts) ARG_NEW_ACCOUNTS="$2"; shift 2 ;;
    --plugins) ARG_PLUGINS="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) err "Unknown argument: $1"; usage; exit 1 ;;
  esac
done
component_selected() {
  local c="$1"
  if [[ -n "$ONLY_LIST" ]]; then
    [[ ",${ONLY_LIST}," == *",${c},"* ]] && return 0 || return 1
  fi
  if [[ -n "$SKIP_LIST" ]]; then
    [[ ",${SKIP_LIST}," == *",${c},"* ]] && return 1 || return 0
  fi
  return 0
}
component_updatable() {
  local c="$1" u
  for u in "${UPDATABLE_COMPONENTS[@]}"; do
    [[ "$u" == "$c" ]] && return 0
  done
  return 1
}

# ---- Root check ----------------------------------------------
if [[ $EUID -ne 0 ]]; then
  info "Re-running with sudo..."
  exec sudo -E bash "$0" ${ORIG_ARGS[@]+"${ORIG_ARGS[@]}"}
fi

# ---- OS check ------------------------------------------------
check_os() {
  if [[ -r /etc/os-release ]]; then
    . /etc/os-release
    if [[ "${ID:-}" != "ubuntu" ]]; then
      warn "This doesn't look like Ubuntu (ID=${ID:-unknown}). Continuing anyway."
    elif [[ "${VERSION_ID:-}" != "26.04" ]]; then
      warn "Built for Ubuntu 26.04, detected ${VERSION_ID:-unknown}. Continuing anyway."
    fi
  else
    warn "Could not read /etc/os-release; skipping OS version check."
  fi
}
apt_updated=0
ensure_apt_updated() {
  if [[ $apt_updated -eq 0 ]]; then
    info "Running apt update..."
    apt-get update -qq && apt_updated=1
  fi
}
cloudflared_bin() {
  command -v cloudflared 2>/dev/null || true
}
node_bin() {
  command -v node 2>/dev/null || true
}

# ---- State file ----------------------------------------------
load_state_file() {
  if [[ -f "$STATE_FILE" ]]; then
    # shellcheck disable=SC1090
    . "$STATE_FILE"
  fi
}
save_state_file() {
  mkdir -p "$(dirname "$STATE_FILE")"
  # In a subshell: a plain umask would also apply to every file written later
  (umask 077; cat > "$STATE_FILE") <<EOF
# Written by meshcentral.sh v${SCRIPT_VERSION}. Mode 0600 - contains the
# tunnel token if you used token mode. Do not commit this file.
MESH_HOSTNAME='${MESH_HOSTNAME//\'/\'\\\'\'}'
MESH_PORT='${MESH_PORT}'
MESH_TITLE='${MESH_TITLE//\'/\'\\\'\'}'
MESH_NEW_ACCOUNTS='${MESH_NEW_ACCOUNTS}'
MESH_PLUGINS='${MESH_PLUGINS}'
CF_TUNNEL_MODE='${CF_TUNNEL_MODE}'
CF_TUNNEL_NAME='${CF_TUNNEL_NAME//\'/\'\\\'\'}'
CF_TUNNEL_TOKEN='${CF_TUNNEL_TOKEN//\'/\'\\\'\'}'
EOF
  chmod 600 "$STATE_FILE"
}
valid_hostname() {
  local h="$1"
  [[ "$h" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$ ]]
}
prompt_if_needed() {
  local var="$1" label="$2" default="${3:-}" secret="${4:-0}"
  local current="${!var:-}"
  if [[ -n "$current" ]]; then
    return 0
  fi
  if [[ $ASSUME_YES -eq 1 ]]; then
    if [[ -n "$default" ]]; then
      printf -v "$var" '%s' "$default"
      return 0
    fi
    return 1
  fi
  local reply
  if [[ "$secret" == "1" ]]; then
    read -r -s -p "${label}: " reply
    echo
  else
    if [[ -n "$default" ]]; then
      read -r -p "${label} [${default}]: " reply
      reply="${reply:-$default}"
    else
      read -r -p "${label}: " reply
    fi
  fi
  printf -v "$var" '%s' "$reply"
}
gather_runtime_config() {
  load_state_file
  [[ -n "$ARG_HOSTNAME" ]] && MESH_HOSTNAME="$ARG_HOSTNAME"
  [[ -n "$ARG_PORT" ]] && MESH_PORT="$ARG_PORT"
  [[ -n "$ARG_TITLE" ]] && MESH_TITLE="$ARG_TITLE"
  [[ -n "$ARG_TOKEN" ]] && CF_TUNNEL_TOKEN="$ARG_TOKEN"
  [[ -n "$ARG_TUNNEL_NAME" ]] && CF_TUNNEL_NAME="$ARG_TUNNEL_NAME"
  [[ -n "$ARG_NEW_ACCOUNTS" ]] && MESH_NEW_ACCOUNTS="$ARG_NEW_ACCOUNTS"
  [[ -n "$ARG_PLUGINS" ]] && MESH_PLUGINS="$ARG_PLUGINS"
  if [[ $NAMED_TUNNEL -eq 1 ]]; then
    CF_TUNNEL_MODE="named"
  fi
  MESH_PORT="${MESH_PORT:-$MESH_DEFAULT_PORT}"
  CF_TUNNEL_NAME="${CF_TUNNEL_NAME:-$CF_DEFAULT_TUNNEL_NAME}"
  MESH_TITLE="${MESH_TITLE:-MeshCentral}"
  MESH_NEW_ACCOUNTS="${MESH_NEW_ACCOUNTS:-yes}"
  MESH_PLUGINS="${MESH_PLUGINS:-no}"
  CF_TUNNEL_MODE="${CF_TUNNEL_MODE:-token}"
  if [[ $STATUS_ONLY -eq 1 || $UPDATE_MODE -eq 1 || $UNINSTALL_MODE -eq 1 || $BACKUP_MODE -eq 1 || -n "$RESTORE_FILE" ]]; then
    return 0
  fi
  local need_hostname=0
  if component_selected meshconfig || component_selected tunnel; then
    need_hostname=1
  fi
  if [[ $need_hostname -eq 0 ]]; then
    return 0
  fi
  header "MeshCentral / Cloudflare Tunnel settings"
  if [[ -z "$MESH_HOSTNAME" ]]; then
    if ! prompt_if_needed MESH_HOSTNAME "Public hostname (mesh.example.com)"; then
      err "Hostname is required (pass --hostname or use ${STATE_FILE})."
      exit 1
    fi
  else
    info "Hostname: ${MESH_HOSTNAME}"
  fi
  if ! valid_hostname "$MESH_HOSTNAME"; then
    err "Hostname '${MESH_HOSTNAME}' does not look like a FQDN."
    exit 1
  fi
  prompt_if_needed MESH_PORT "Local MeshCentral port" "$MESH_PORT" || true
  if ! [[ "$MESH_PORT" =~ ^[0-9]+$ ]] || [[ "$MESH_PORT" -lt 1 || "$MESH_PORT" -gt 65535 ]]; then
    err "Port '${MESH_PORT}' is not a valid TCP port."
    exit 1
  fi
  if [[ "$CF_TUNNEL_MODE" != "named" && "$CF_TUNNEL_MODE" != "token" ]]; then
    CF_TUNNEL_MODE="token"
  fi
  if [[ $ASSUME_YES -ne 1 && -z "$ARG_TOKEN" && $NAMED_TUNNEL -eq 0 && -z "${CF_TUNNEL_TOKEN:-}" ]]; then
    local mode_reply
    echo "Tunnel mode:"
    echo "1) token  - paste a token from Zero Trust > Tunnels (recommended)"
    echo "2) named  - browser login + cloudflared creates the tunnel here"
    read -r -p "Select [1]: " mode_reply
    case "${mode_reply:-1}" in
      2|named|n) CF_TUNNEL_MODE="named" ;;
      *) CF_TUNNEL_MODE="token" ;;
    esac
  fi
  if [[ "$CF_TUNNEL_MODE" == "token" ]]; then
    if [[ -z "$CF_TUNNEL_TOKEN" ]]; then
      if ! prompt_if_needed CF_TUNNEL_TOKEN "Cloudflare tunnel token (leave blank to configure later)" "" 1; then
        CF_TUNNEL_TOKEN=""
      fi
    fi
    if [[ -z "$CF_TUNNEL_TOKEN" ]]; then
      warn "No tunnel token yet - cloudflared package can still install; tunnel component will wait."
    fi
  fi
  save_state_file
}

# ---- Component: nodejs ---------------------------------------
node_major_installed() {
  local v
  v=$(node -v 2>/dev/null || true)
  v="${v#v}"
  echo "${v%%.*}"
}
status_nodejs() {
  command -v node >/dev/null 2>&1 || return 1
  command -v npm >/dev/null 2>&1 || return 1
  local major
  major=$(node_major_installed)
  [[ -n "$major" && "$major" -ge 18 ]] || return 1
  return 0
}
install_nodejs() {
  ensure_apt_updated
  if ! command -v curl >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive apt-get install -y curl ca-certificates gnupg
  fi
  info "Installing build tools for native npm addons..."
  DEBIAN_FRONTEND=noninteractive apt-get install -y build-essential python3
  info "Adding NodeSource Node.js ${NODE_MAJOR}.x repository..."
  if curl -fsSL "$NODE_SETUP_URL" | bash -; then
    DEBIAN_FRONTEND=noninteractive apt-get install -y nodejs
  else
    warn "NodeSource setup script failed - falling back to Ubuntu nodejs/npm."
    DEBIAN_FRONTEND=noninteractive apt-get install -y nodejs npm
  fi
  if status_nodejs; then
    ok "Node.js $(node -v) / npm $(npm -v) installed."
    local major
    major=$(node_major_installed)
    if [[ "$major" -lt "$NODE_MAJOR" ]]; then
      warn "Installed Node major is ${major}, script target is ${NODE_MAJOR}. MeshCentral needs >= 18; this is usable but not the pinned line."
    fi
  else
    err "Node.js install did not verify (need node + npm, major >= 18)."
  fi
}

# ---- Component: meshcentral ----------------------------------
status_meshcentral() {
  id "$MESH_USER" >/dev/null 2>&1 || return 1
  [[ -f "${MESH_DIR}/node_modules/meshcentral/package.json" ]] || return 1
  [[ -f "$MESH_UNIT" ]] || return 1
  grep -q "node_modules/meshcentral" "$MESH_UNIT" || return 1
  systemctl is-enabled --quiet meshcentral.service 2>/dev/null || return 1
  systemctl is-active --quiet meshcentral.service || return 1
  return 0
}
meshcentral_version() {
  node -e "console.log(require('${MESH_DIR}/node_modules/meshcentral/package.json').version)" 2>/dev/null || true
}
write_mesh_unit() {
  local nodepath
  nodepath=$(readlink -f "$(command -v node)")
  if [[ -z "$nodepath" ]]; then
    err "Cannot write meshcentral.service - node binary not found."
    return 1
  fi
  cat > "$MESH_UNIT" <<EOF
[Unit]
Description=MeshCentral Server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${MESH_USER}
Group=${MESH_USER}
WorkingDirectory=${MESH_DIR}
Environment=NODE_ENV=production
Environment=HOME=${MESH_DIR}
ExecStart=${nodepath} ${MESH_DIR}/node_modules/meshcentral
Restart=always
RestartSec=10
LimitNOFILE=1000000

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
}
install_meshcentral() {
  if ! command -v node >/dev/null 2>&1; then
    err "Node.js is not installed - run the nodejs component first."
    return
  fi
  ensure_apt_updated
  if ! id "$MESH_USER" >/dev/null 2>&1; then
    info "Creating system user '${MESH_USER}'..."
    useradd --system --home-dir "$MESH_DIR" --shell /usr/sbin/nologin "$MESH_USER"
  fi
  mkdir -p "$MESH_DIR" "$MESH_DATA_DIR" "${MESH_DIR}/meshcentral-files" "${MESH_DIR}/meshcentral-backups"
  chown -R "${MESH_USER}:${MESH_USER}" "$MESH_DIR"
  if [[ ! -f "${MESH_DIR}/node_modules/meshcentral/package.json" ]]; then
    info "Installing MeshCentral into ${MESH_DIR} (npm, as ${MESH_USER})..."
    if ! sudo -u "$MESH_USER" -H bash -c "cd '$MESH_DIR' && npm install meshcentral ${NPM_QUIET_FLAGS}"; then
      err "npm install meshcentral failed."
      return
    fi
  else
    info "MeshCentral package already present ($(meshcentral_version))."
  fi
  chown -R "${MESH_USER}:${MESH_USER}" "$MESH_DIR"
  info "Writing systemd unit..."
  write_mesh_unit
  systemctl enable meshcentral.service >/dev/null 2>&1
  # Config is a separate component; start only if a config exists so the
  # first-run generate-then-crash loop doesn't happen on a blank data dir.
  if [[ -f "$MESH_CONFIG" ]]; then
    systemctl restart meshcentral.service
    sleep 2
  else
    info "config.json not written yet - leaving meshcentral.service enabled but not started."
    systemctl stop meshcentral.service >/dev/null 2>&1 || true
  fi
  if [[ -f "${MESH_DIR}/node_modules/meshcentral/package.json" && -f "$MESH_UNIT" ]]; then
    ok "MeshCentral ${MESH_DIR} ready (version $(meshcentral_version))."
  else
    err "MeshCentral install did not verify cleanly."
  fi
}

# ---- Component: meshconfig -----------------------------------
status_meshconfig() {
  [[ -f "$MESH_CONFIG" ]] || return 1
  local want_accounts="any"
  local want_plugins="any"
  case "${MESH_NEW_ACCOUNTS,,}" in
    no|false|0) want_accounts="false" ;;
  esac
  case "${MESH_PLUGINS,,}" in
    no|false|0) want_plugins="false" ;;
    yes|true|1) want_plugins="true" ;;
  esac
  # An explicit --new-accounts / --plugins always has to be reflected.
  if [[ -n "$ARG_NEW_ACCOUNTS" ]]; then
    case "${ARG_NEW_ACCOUNTS,,}" in
      no|false|0) want_accounts="false" ;;
      yes|true|1) want_accounts="true" ;;
    esac
  fi
  if [[ -n "$ARG_PLUGINS" ]]; then
    case "${ARG_PLUGINS,,}" in
      no|false|0) want_plugins="false" ;;
      yes|true|1) want_plugins="true" ;;
    esac
  fi
  python3 - "$MESH_CONFIG" "${MESH_HOSTNAME:-}" "${MESH_PORT:-$MESH_DEFAULT_PORT}" "$want_accounts" "$want_plugins" <<'PY' >/dev/null 2>&1
import json, sys
path, host, port, want_accounts, want_plugins = sys.argv[1:6]
with open(path) as f:
    cfg = json.load(f)
s = cfg.get("settings") or {}
d = ((cfg.get("domains") or {}).get("") or {})
def get(m, *names):
    if not isinstance(m, dict):
        return None
    for n in names:
        if n in m:
            return m[n]
        for k, v in m.items():
            if k.lower() == n.lower():
                return v
    return None
ok = True
if host and get(s, "cert") != host:
    ok = False
if str(get(s, "port")) != str(port):
    ok = False
if str(get(s, "aliasPort", "aliasport")) not in ("443", "443.0"):
    ok = False
tls = get(s, "TLSOffload", "tlsOffload", "tlsoffload")
if tls not in (True, "true", "True", "127.0.0.1", 1):
    ok = False
curl = get(d, "certUrl", "certurl")
if host and (not curl or host not in str(curl)):
    ok = False
if want_accounts != "any":
    na = get(d, "NewAccounts", "newAccounts")
    is_true = na in (True, "true", "True", 1, "1")
    is_false = na in (False, "false", "False", 0, "0")
    if want_accounts == "false" and not is_false:
        ok = False
    if want_accounts == "true" and not is_true:
        ok = False
if want_plugins != "any":
    pl = get(s, "plugins")
    enabled = get(pl, "enabled") if isinstance(pl, dict) else pl
    is_true = enabled in (True, "true", "True", 1, "1")
    is_false = enabled in (False, "false", "False", 0, "0")
    # Missing plugins key counts as off (MeshCentral default).
    if want_plugins == "false" and enabled is not None and not is_false:
        ok = False
    if want_plugins == "true" and not is_true:
        ok = False
sys.exit(0 if ok else 1)
PY
}
write_or_merge_meshconfig() {
  if [[ -z "$MESH_HOSTNAME" ]]; then
    err "Cannot write config.json without a hostname."
    return 1
  fi
  mkdir -p "$MESH_DATA_DIR"
  if [[ -f "$MESH_CONFIG" ]]; then
    cp "$MESH_CONFIG" "${MESH_CONFIG}.bak.$(date +%s)"
  fi
  local new_accounts="true"
  local apply_new_accounts="0"
  local plugins_on="false"
  local apply_plugins="0"
  case "${MESH_NEW_ACCOUNTS,,}" in
    no|false|0) new_accounts="false" ;;
  esac
  case "${MESH_PLUGINS,,}" in
    yes|true|1) plugins_on="true" ;;
    *) plugins_on="false" ;;
  esac
  # Only force NewAccounts/plugins when the operator passed the flag, or
  # when the key does not exist yet (NewAccounts defaults yes; plugins no).
  if [[ -n "$ARG_NEW_ACCOUNTS" ]]; then
    apply_new_accounts="1"
  fi
  if [[ -n "$ARG_PLUGINS" ]]; then
    apply_plugins="1"
  fi
  python3 - "$MESH_CONFIG" "$MESH_HOSTNAME" "$MESH_PORT" "$MESH_TITLE" "$new_accounts" "$apply_new_accounts" "$plugins_on" "$apply_plugins" <<'PY'
import json, os, secrets, sys
path, host, port, title, new_accounts, apply_new, plugins_on, apply_plugins = sys.argv[1:9]
port = int(port)
new_accounts = new_accounts.lower() == "true"
apply_new = apply_new == "1"
plugins_on = plugins_on.lower() == "true"
apply_plugins = apply_plugins == "1"
cfg = {}
if os.path.isfile(path):
    with open(path) as f:
        raw = f.read().strip()
    if raw:
        try:
            cfg = json.loads(raw)
        except json.JSONDecodeError as e:
            print(f"INVALID_JSON:{e}", file=sys.stderr)
            sys.exit(2)
if not isinstance(cfg, dict):
    cfg = {}
settings = cfg.get("settings")
if not isinstance(settings, dict):
    settings = {}
    cfg["settings"] = settings
domains = cfg.get("domains")
if not isinstance(domains, dict):
    domains = {}
    cfg["domains"] = domains
blank = domains.get("")
if not isinstance(blank, dict):
    blank = {}
    domains[""] = blank

def set_ci(m, canonical, value):
    found = None
    for k in list(m.keys()):
        if k.lower() == canonical.lower():
            found = k
            break
    m[found if found is not None else canonical] = value

if not any(k.lower() == "sessionkey" for k in settings):
    set_ci(settings, "sessionKey", secrets.token_hex(32))

set_ci(settings, "cert", host)
set_ci(settings, "port", port)
set_ci(settings, "aliasPort", 443)
set_ci(settings, "redirPort", 0)
set_ci(settings, "TLSOffload", True)
set_ci(settings, "trustedProxy", "127.0.0.1")
set_ci(settings, "WANonly", True)
set_ci(settings, "WebRTC", False)
set_ci(settings, "SelfUpdate", False)
set_ci(settings, "mpsPort", 0)
set_ci(settings, "ignoreWebsocketOrigin", True)
if "title" not in {k.lower() for k in blank}:
    set_ci(blank, "title", title)
set_ci(blank, "certUrl", f"https://{host}")
if apply_new or "newaccounts" not in {k.lower() for k in blank}:
    set_ci(blank, "NewAccounts", new_accounts)
if apply_plugins or not any(k.lower() == "plugins" for k in settings):
    pl = None
    pl_key = "plugins"
    for k, v in list(settings.items()):
        if k.lower() == "plugins":
            pl_key = k
            pl = v
            break
    if not isinstance(pl, dict):
        pl = {}
    set_ci(pl, "enabled", plugins_on)
    settings[pl_key] = pl
if "$schema" not in cfg:
    cfg["$schema"] = "https://raw.githubusercontent.com/Ylianst/MeshCentral/master/meshcentral-config-schema.json"
tmp = path + ".tmp"
with open(tmp, "w") as f:
    json.dump(cfg, f, indent=2)
    f.write("\n")
os.replace(tmp, path)
PY
  local rc=$?
  if [[ $rc -eq 2 ]]; then
    err "Existing config.json is not valid JSON. A .bak copy was made; fix it by hand."
    return 1
  fi
  if [[ $rc -ne 0 ]]; then
    err "Failed to write ${MESH_CONFIG}."
    return 1
  fi
  chown "${MESH_USER}:${MESH_USER}" "$MESH_CONFIG" 2>/dev/null || true
  chmod 640 "$MESH_CONFIG"
  return 0
}
install_meshconfig() {
  if [[ ! -d "$MESH_DIR" ]]; then
    err "MeshCentral directory missing - run the meshcentral component first."
    return
  fi
  if ! command -v python3 >/dev/null 2>&1; then
    ensure_apt_updated
    DEBIAN_FRONTEND=noninteractive apt-get install -y python3
  fi
  info "Asserting Cloudflare-tunnel keys in ${MESH_CONFIG}..."
  if write_or_merge_meshconfig; then
    if systemctl list-unit-files meshcentral.service >/dev/null 2>&1; then
      systemctl restart meshcentral.service
      sleep 2
    fi
    if status_meshconfig; then
      ok "config.json ready for https://${MESH_HOSTNAME} (origin http://127.0.0.1:${MESH_PORT})."
    else
      err "config.json written but did not verify. Inspect ${MESH_CONFIG}."
    fi
  fi
}

# ---- Component: cloudflared ----------------------------------
status_cloudflared() {
  command -v cloudflared >/dev/null 2>&1 || return 1
  [[ -f "$CF_REPO_LIST" ]] || return 1
  return 0
}
install_cloudflared() {
  ensure_apt_updated
  if ! command -v curl >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive apt-get install -y curl ca-certificates gnupg
  fi
  info "Adding Cloudflare apt repository for cloudflared..."
  mkdir -p --mode=0755 /usr/share/keyrings
  if ! curl -fsSL https://pkg.cloudflare.com/cloudflare-main.gpg -o "${CF_REPO_KEY}.new"; then
    rm -f "${CF_REPO_KEY}.new"
    err "Could not download the Cloudflare signing key."
    return
  fi
  mv -f "${CF_REPO_KEY}.new" "$CF_REPO_KEY"
  chmod 644 "$CF_REPO_KEY"
  echo "deb [signed-by=${CF_REPO_KEY}] https://pkg.cloudflare.com/cloudflared any main" > "$CF_REPO_LIST"
  apt-get update -qq && apt_updated=1
  DEBIAN_FRONTEND=noninteractive apt-get install -y cloudflared
  if status_cloudflared; then
    ok "cloudflared $(cloudflared --version 2>/dev/null | head -n1) installed."
  else
    err "cloudflared install did not verify."
  fi
}

# ---- Component: tunnel ---------------------------------------
official_cf_unit_active() {
  systemctl is-active --quiet cloudflared.service 2>/dev/null
}
our_cf_unit_active() {
  systemctl is-active --quiet cloudflared-meshcentral.service 2>/dev/null
}
status_tunnel() {
  command -v cloudflared >/dev/null 2>&1 || return 1
  if our_cf_unit_active; then
    # Units from 1.8 and older show the token in ps, so have them rewritten
    grep -q -- '--token' "$CF_UNIT" 2>/dev/null && return 1
    if [[ -f "$CF_ENV_FILE" ]] || [[ -f "$CF_NAMED_CONFIG" ]]; then
      return 0
    fi
    return 1
  fi
  # Honour a connector the operator already installed with
  # `cloudflared service install <token>` rather than fighting it.
  if official_cf_unit_active; then
    return 0
  fi
  return 1
}
write_token_unit() {
  local bin
  bin=$(cloudflared_bin)
  if [[ -z "$bin" ]]; then
    err "cloudflared binary not found."
    return 1
  fi
  mkdir -p /etc/cloudflared /var/log/cloudflared
  (umask 077; cat > "$CF_ENV_FILE") <<EOF
TUNNEL_TOKEN=${CF_TUNNEL_TOKEN}
EOF
  chmod 600 "$CF_ENV_FILE"
  # cloudflared reads TUNNEL_TOKEN itself. Naming it on ExecStart would put
  # the token on the command line, where any user can see it with ps.
  cat > "$CF_UNIT" <<EOF
[Unit]
Description=Cloudflare Tunnel (MeshCentral)
After=network-online.target
Wants=network-online.target

[Service]
TimeoutStartSec=0
Type=notify
EnvironmentFile=${CF_ENV_FILE}
ExecStart=${bin} tunnel --no-autoupdate --loglevel info --logfile /var/log/cloudflared/meshcentral.log run
Restart=on-failure
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
}
write_named_unit() {
  local bin
  bin=$(cloudflared_bin)
  if [[ -z "$bin" ]]; then
    err "cloudflared binary not found."
    return 1
  fi
  cat > "$CF_UNIT" <<EOF
[Unit]
Description=Cloudflare Tunnel (MeshCentral)
After=network-online.target
Wants=network-online.target

[Service]
TimeoutStartSec=0
Type=notify
ExecStart=${bin} tunnel --no-autoupdate --loglevel info --logfile /var/log/cloudflared/meshcentral.log --config ${CF_NAMED_CONFIG} run
Restart=on-failure
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
}
setup_named_tunnel() {
  local bin
  bin=$(cloudflared_bin)
  mkdir -p "$CF_CRED_DIR" /var/log/cloudflared
  if [[ ! -f /root/.cloudflared/cert.pem && ! -f ${CF_CRED_DIR}/cert.pem ]]; then
    warn "Named tunnels need a one-time Cloudflare login in this terminal."
    info "A URL will be printed. Open it, select the zone for ${MESH_HOSTNAME}."
    if [[ $ASSUME_YES -eq 1 ]]; then
      err "--yes cannot complete cloudflared tunnel login. Re-run without --yes, or switch to --token."
      return 1
    fi
    "$bin" tunnel login || {
      err "cloudflared tunnel login failed."
      return 1
    }
  fi
  if [[ -f /root/.cloudflared/cert.pem && ! -f ${CF_CRED_DIR}/cert.pem ]]; then
    cp /root/.cloudflared/cert.pem "${CF_CRED_DIR}/cert.pem"
    chmod 600 "${CF_CRED_DIR}/cert.pem"
  fi
  local tid=""
  tid=$("$bin" tunnel list 2>/dev/null | awk -v n="$CF_TUNNEL_NAME" '$2==n {print $1; exit}')
  if [[ -z "$tid" ]]; then
    info "Creating named tunnel '${CF_TUNNEL_NAME}'..."
    "$bin" tunnel create "$CF_TUNNEL_NAME" || {
      err "cloudflared tunnel create failed."
      return 1
    }
    tid=$("$bin" tunnel list 2>/dev/null | awk -v n="$CF_TUNNEL_NAME" '$2==n {print $1; exit}')
  else
    ok "Named tunnel '${CF_TUNNEL_NAME}' already exists (${tid})."
  fi
  if [[ -z "$tid" ]]; then
    err "Could not resolve tunnel UUID for '${CF_TUNNEL_NAME}'."
    return 1
  fi
  local cred=""
  for cand in \
      "${CF_CRED_DIR}/${tid}.json" \
      "/root/.cloudflared/${tid}.json"; do
    if [[ -f "$cand" ]]; then
      cred="$cand"
      break
    fi
  done
  if [[ -z "$cred" ]]; then
    err "Tunnel credentials JSON for ${tid} not found."
    return 1
  fi
  if [[ "$cred" != "${CF_CRED_DIR}/${tid}.json" ]]; then
    cp "$cred" "${CF_CRED_DIR}/${tid}.json"
    chmod 600 "${CF_CRED_DIR}/${tid}.json"
    cred="${CF_CRED_DIR}/${tid}.json"
  fi
  info "Writing ${CF_NAMED_CONFIG}..."
  cat > "$CF_NAMED_CONFIG" <<EOF
tunnel: ${tid}
credentials-file: ${cred}
ingress:
  - hostname: ${MESH_HOSTNAME}
    service: http://127.0.0.1:${MESH_PORT}
    originRequest:
      noTLSVerify: true
  - service: http_status:404
EOF
  chmod 600 "$CF_NAMED_CONFIG"
  info "Routing DNS ${MESH_HOSTNAME} -> tunnel ${CF_TUNNEL_NAME}..."
  "$bin" tunnel route dns --overwrite-dns "$CF_TUNNEL_NAME" "$MESH_HOSTNAME" \
    || warn "DNS route command failed - create a CNAME ${MESH_HOSTNAME} -> ${tid}.cfargotunnel.com (proxied) in the dashboard."
  write_named_unit
}
install_tunnel() {
  if ! command -v cloudflared >/dev/null 2>&1; then
    err "cloudflared is not installed - run the cloudflared component first."
    return
  fi
  if official_cf_unit_active && [[ ! -f "$CF_UNIT" ]]; then
    ok "cloudflared.service is already running - leaving it in place instead of adding a second connector."
    info "Point a Public Hostname at http://127.0.0.1:${MESH_PORT:-$MESH_DEFAULT_PORT} if you have not already."
    return
  fi
  if [[ "$CF_TUNNEL_MODE" == "named" ]]; then
    setup_named_tunnel || return
  else
    if [[ -z "$CF_TUNNEL_TOKEN" && -f "$CF_ENV_FILE" ]]; then
      CF_TUNNEL_TOKEN=$(sed -n 's/^TUNNEL_TOKEN=//p' "$CF_ENV_FILE" | head -n1)
    fi
    if [[ -z "$CF_TUNNEL_TOKEN" ]]; then
      warn "No tunnel token stored. Create a tunnel in Zero Trust, then re-run:"
      warn "  sudo $0 --only tunnel --token <TOKEN>"
      return
    fi
    info "Writing token-based cloudflared-meshcentral.service..."
    write_token_unit || return
  fi
  mkdir -p /var/log/cloudflared
  systemctl enable --now cloudflared-meshcentral.service >/dev/null 2>&1
  systemctl restart cloudflared-meshcentral.service
  sleep 2
  if status_tunnel; then
    ok "Cloudflare tunnel connector is running."
    if [[ "$CF_TUNNEL_MODE" == "token" ]]; then
      echo
      info "Token-mode Public Hostname (Zero Trust > Networks > Tunnels):"
      echo "      Subdomain/domain : ${MESH_HOSTNAME}"
      echo "      Type             : HTTP"
      echo "      URL              : http://127.0.0.1:${MESH_PORT}"
      echo "      Extra            : HTTP Host Header = ${MESH_HOSTNAME} (optional)"
    fi
  else
    err "Tunnel connector did not verify. 'systemctl status cloudflared-meshcentral' for detail:"
    systemctl --no-pager status cloudflared-meshcentral 2>&1 | sed 's/^/    /'
  fi
}

# ---- Update --------------------------------------------------
update_nodejs() {
  if ! command -v node >/dev/null 2>&1; then
    warn "Node.js not installed - run without --update first."
    return
  fi
  local before after
  before=$(node -v 2>/dev/null)
  info "Checking for a newer Node.js ${NODE_MAJOR}.x package..."
  apt-get update -qq >/dev/null
  DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a \
    apt-get install --only-upgrade -y nodejs >/dev/null
  after=$(node -v 2>/dev/null)
  if [[ "$before" != "$after" ]]; then
    ok "Node.js updated ${before} -> ${after}."
    if [[ -f "$MESH_UNIT" ]]; then
      write_mesh_unit
      systemctl restart meshcentral.service >/dev/null 2>&1 || true
    fi
  else
    ok "Node.js already at latest packaged ${NODE_MAJOR}.x (${after})."
  fi
}
wait_mesh_active() {
  # MeshCentral may reinstall on-demand modules npm just pruned, so give it
  # a moment, then make sure it is still up (not crash-looping).
  local i
  for ((i = 0; i < MESH_START_WAIT; i++)); do
    sleep 1
    systemctl is-active --quiet meshcentral.service || continue
    sleep 3
    systemctl is-active --quiet meshcentral.service && return 0
  done
  return 1
}
update_meshcentral() {
  if [[ ! -f "${MESH_DIR}/node_modules/meshcentral/package.json" ]]; then
    warn "MeshCentral not installed - run without --update first."
    return
  fi
  local cur latest
  cur=$(meshcentral_version)
  latest=$(npm view meshcentral version 2>/dev/null || true)
  if [[ -z "$latest" ]]; then
    err "Could not query npm for the latest meshcentral version."
    return
  fi
  if [[ "$cur" == "$latest" ]]; then
    ok "MeshCentral already up to date (${cur})."
    return
  fi
  info "Newer MeshCentral available (${latest}, currently ${cur}) - installing..."
  systemctl stop meshcentral.service >/dev/null 2>&1 || true
  if sudo -u "$MESH_USER" -H bash -c "cd '$MESH_DIR' && npm install meshcentral ${NPM_QUIET_FLAGS}"; then
    chown -R "${MESH_USER}:${MESH_USER}" "$MESH_DIR"
    systemctl start meshcentral.service
    if wait_mesh_active; then
      ok "MeshCentral updated to $(meshcentral_version)."
    else
      err "MeshCentral $(meshcentral_version) installed but meshcentral.service is not active."
      err "Check: journalctl -u meshcentral -n 50 --no-pager"
    fi
  else
    err "npm install meshcentral failed during update. Attempting to start the previous version..."
    systemctl start meshcentral.service >/dev/null 2>&1 || true
  fi
}
update_cloudflared() {
  if ! command -v cloudflared >/dev/null 2>&1; then
    warn "cloudflared not installed - run without --update first."
    return
  fi
  local before after
  before=$(cloudflared --version 2>/dev/null | head -n1)
  info "Checking for a newer cloudflared package..."
  apt-get update -qq >/dev/null
  DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a \
    apt-get install --only-upgrade -y cloudflared >/dev/null
  after=$(cloudflared --version 2>/dev/null | head -n1)
  if [[ "$before" != "$after" ]]; then
    info "cloudflared upgraded, restarting connector..."
    systemctl restart cloudflared-meshcentral.service >/dev/null 2>&1 \
      || systemctl restart cloudflared.service >/dev/null 2>&1 || true
    ok "cloudflared updated (${after})."
  else
    ok "cloudflared already at latest (${after})."
  fi
}

# ---- Status report -------------------------------------------
print_status_report() {
  header "Component status"
  local c
  for c in "${ALL_COMPONENTS[@]}"; do
    component_selected "$c" || continue
    if "status_${c}" >/dev/null 2>&1; then
      ok "$c"
    else
      warn "$c - not configured / needs attention"
    fi
  done
  echo
  if [[ -n "${MESH_HOSTNAME:-}" ]]; then
    info "Public URL : https://${MESH_HOSTNAME}"
    info "Origin     : http://127.0.0.1:${MESH_PORT:-$MESH_DEFAULT_PORT}"
  elif [[ -f "$STATE_FILE" ]]; then
    info "State file : ${STATE_FILE}"
  fi
  if [[ -f "$MESH_CONFIG" ]]; then
    info "Config     : ${MESH_CONFIG}"
  fi
  if command -v meshcentral >/dev/null 2>&1 || [[ -f "${MESH_DIR}/node_modules/meshcentral/package.json" ]]; then
    info "MeshCentral: $(meshcentral_version)"
  fi
  echo
}
print_next_steps() {
  header "Next steps"
  echo "    1. If you used token mode, add a Public Hostname in Zero Trust"
  echo "       pointing at http://127.0.0.1:${MESH_PORT:-$MESH_DEFAULT_PORT}"
  echo "    2. Open https://${MESH_HOSTNAME:-<hostname>} and create the first"
  echo "       (admin) account before sharing the URL."
  echo "    3. After the admin exists: sudo $0 --new-accounts no --plugins no"
  echo "    4. Re-run this script any time; it is idempotent."
  echo "    5. To update later: sudo $0 --update"
  echo "    6. To tear down:    sudo $0 --uninstall"
  echo "    7. To snapshot:     sudo $0 --backup"
  echo
}

# ---- Backup / restore ----------------------------------------
script_path() {
  readlink -f "$0" 2>/dev/null || realpath "$0" 2>/dev/null || echo "$0"
}
script_owner_home() {
  local src dir owner home
  src=$(script_path)
  dir=$(dirname "$src")
  if [[ "$src" =~ ^/home/([^/]+)/ ]]; then
    echo "/home/${BASH_REMATCH[1]}"
    return
  fi
  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    home=$(getent passwd "$SUDO_USER" | cut -d: -f6)
    if [[ -n "$home" && -d "$home" ]]; then
      echo "$home"
      return
    fi
  fi
  owner=$(stat -c '%U' "$src" 2>/dev/null || true)
  if [[ -n "$owner" && "$owner" != "root" ]]; then
    home=$(getent passwd "$owner" | cut -d: -f6)
    if [[ -n "$home" && -d "$home" ]]; then
      echo "$home"
      return
    fi
  fi
  echo "$dir"
}
backup_dest_dir() {
  if [[ -n "$BACKUP_DIR_ARG" ]]; then
    echo "$BACKUP_DIR_ARG"
    return
  fi
  script_owner_home
}
backup_chown_user() {
  local dest owner home
  dest=$(backup_dest_dir)
  if [[ "$dest" =~ ^/home/([^/]+) ]]; then
    echo "${BASH_REMATCH[1]}"
    return
  fi
  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    echo "$SUDO_USER"
    return
  fi
  owner=$(stat -c '%U' "$(script_path)" 2>/dev/null || true)
  if [[ -n "$owner" && "$owner" != "root" ]]; then
    echo "$owner"
    return
  fi
  echo "root"
}
do_backup() {
  local dest stamp archive tmp failed=0
  dest=$(backup_dest_dir)
  mkdir -p "$dest"
  stamp=$(date +%Y%m%d-%H%M%S)
  archive="${dest}/meshcentral-backup-${stamp}.tar.gz"
  tmp=$(mktemp -d /var/tmp/mesh-backup.XXXXXX) || return 1   # /tmp can be a small tmpfs
  mkdir -p "$tmp/backup"
  {
    echo "meshcentral.sh backup v${SCRIPT_VERSION}"
    echo "created=$(date -Is)"
    echo "hostname=${MESH_HOSTNAME:-}"
    echo "port=${MESH_PORT:-}"
    echo "host=$(hostname -f 2>/dev/null || hostname)"
  } > "$tmp/backup/MANIFEST.txt"
  if [[ -d "$MESH_DATA_DIR" ]]; then
    mkdir -p "$tmp/backup/opt/meshcentral"
    # MeshCentral is running and may rename a database file mid-copy
    if ! cp -a "$MESH_DATA_DIR" "$tmp/backup/opt/meshcentral/"; then
      sleep 3
      rm -rf "$tmp/backup/opt/meshcentral/$(basename "$MESH_DATA_DIR")"
      cp -a "$MESH_DATA_DIR" "$tmp/backup/opt/meshcentral/" || failed=1
    fi
  else
    warn "No ${MESH_DATA_DIR} - config/data not in this archive."
  fi
  if [[ -d "${MESH_DIR}/meshcentral-files" ]]; then
    mkdir -p "$tmp/backup/opt/meshcentral"
    cp -a "${MESH_DIR}/meshcentral-files" "$tmp/backup/opt/meshcentral/" || failed=1
  fi
  if [[ -f "$STATE_FILE" ]]; then
    mkdir -p "$tmp/backup/etc"
    cp -a "$STATE_FILE" "$tmp/backup/etc/meshcentral-setup.conf" || failed=1
  fi
  mkdir -p "$tmp/backup/etc/cloudflared"
  [[ -f "$CF_ENV_FILE" ]] && { cp -a "$CF_ENV_FILE" "$tmp/backup/etc/cloudflared/" || failed=1; }
  [[ -f "$CF_NAMED_CONFIG" ]] && { cp -a "$CF_NAMED_CONFIG" "$tmp/backup/etc/cloudflared/" || failed=1; }
  if [[ ! -d "$tmp/backup/opt/meshcentral/meshcentral-data" && ! -f "$tmp/backup/etc/meshcentral-setup.conf" ]]; then
    rm -rf "$tmp"
    err "Nothing to back up - MeshCentral does not look installed and ${STATE_FILE} is missing."
    return 1
  fi
  # A bad backup must stop here: --backup --uninstall deletes things next
  if [[ $failed -eq 1 ]] || ! (umask 077; tar -C "$tmp/backup" -czf "$archive" .) || ! tar -tzf "$archive" >/dev/null 2>&1; then
    rm -rf "$tmp"
    rm -f "$archive"
    err "Backup failed (disk full?). No archive was kept."
    return 1
  fi
  chmod 600 "$archive"
  local owner
  owner=$(backup_chown_user)
  if id "$owner" >/dev/null 2>&1; then
    chown "$owner:$owner" "$archive" 2>/dev/null || true
  fi
  rm -rf "$tmp"
  ok "Backup written to ${archive}"
  info "Contains config.json, NeDB/certs, optional files dir, setup.conf, tunnel connector files."
  warn "This archive includes secrets (sessionKey, tunnel token). Keep it private."
}
do_restore() {
  local archive="$1"
  if [[ ! -f "$archive" ]]; then
    err "Backup file not found: ${archive}"
    exit 1
  fi
  if [[ $ASSUME_YES -ne 1 ]]; then
    echo
    warn "Restore will overwrite live MeshCentral data with ${archive}"
    echo "    Destinations:"
    echo "      ${MESH_DATA_DIR}"
    echo "      ${MESH_DIR}/meshcentral-files"
    echo "      ${STATE_FILE}"
    echo "      ${CF_ENV_FILE} / ${CF_NAMED_CONFIG} (if present in archive)"
    local reply
    read -r -p "Type 'restore' to continue: " reply
    if [[ "$reply" != "restore" ]]; then
      err "Aborted."
      exit 1
    fi
  fi
  local tmp data_aside=""
  tmp=$(mktemp -d /var/tmp/mesh-restore.XXXXXX) || exit 1
  if ! tar -tzf "$archive" >/dev/null 2>&1; then
    rm -rf "$tmp"
    err "Not a readable tar.gz archive: ${archive}"
    exit 1
  fi
  if ! tar -C "$tmp" -xzf "$archive"; then
    rm -rf "$tmp"
    err "Could not unpack the archive (disk full?). Nothing was changed."
    exit 1
  fi
  if [[ ! -f "$tmp/MANIFEST.txt" && ! -d "$tmp/opt/meshcentral/meshcentral-data" ]]; then
    rm -rf "$tmp"
    err "Archive does not look like a meshcentral.sh backup."
    exit 1
  fi
  if [[ -f "$tmp/MANIFEST.txt" ]]; then
    info "Archive manifest:"
    sed 's/^/    /' "$tmp/MANIFEST.txt"
  fi
  systemctl stop meshcentral.service >/dev/null 2>&1 || true
  if [[ -d "$tmp/opt/meshcentral/meshcentral-data" ]]; then
    mkdir -p "$MESH_DIR"
    if [[ -d "$MESH_DATA_DIR" ]]; then
      # Moved, not copied, so it can't fail halfway on a full disk
      data_aside="${MESH_DATA_DIR}.pre-restore.$(date +%s)"
      if ! mv "$MESH_DATA_DIR" "$data_aside"; then
        err "Could not set the current data aside. Nothing was changed."
        exit 1
      fi
    fi
    if ! cp -a "$tmp/opt/meshcentral/meshcentral-data" "$MESH_DATA_DIR"; then
      err "Could not write the restored data (disk full?). Putting the current data back."
      rm -rf "$MESH_DATA_DIR"
      [[ -n "$data_aside" ]] && mv "$data_aside" "$MESH_DATA_DIR"
      systemctl start meshcentral.service >/dev/null 2>&1 || true
      exit 1
    fi
    ok "Restored meshcentral-data"
  fi
  if [[ -d "$tmp/opt/meshcentral/meshcentral-files" ]]; then
    if [[ -d "${MESH_DIR}/meshcentral-files" ]]; then
      mv "${MESH_DIR}/meshcentral-files" "${MESH_DIR}/meshcentral-files.pre-restore.$(date +%s)"
    fi
    cp -a "$tmp/opt/meshcentral/meshcentral-files" "${MESH_DIR}/meshcentral-files" || err "Some files could not be restored (disk full?)."
    ok "Restored meshcentral-files"
  fi
  if [[ -f "$tmp/etc/meshcentral-setup.conf" ]]; then
    mkdir -p "$(dirname "$STATE_FILE")"
    cp -a "$tmp/etc/meshcentral-setup.conf" "$STATE_FILE"
    chmod 600 "$STATE_FILE"
    ok "Restored ${STATE_FILE}"
  fi
  if [[ -f "$tmp/etc/cloudflared/meshcentral.env" || -f "$tmp/etc/cloudflared/meshcentral.yml" ]]; then
    mkdir -p /etc/cloudflared
    [[ -f "$tmp/etc/cloudflared/meshcentral.env" ]] && cp -a "$tmp/etc/cloudflared/meshcentral.env" "$CF_ENV_FILE" && chmod 600 "$CF_ENV_FILE"
    [[ -f "$tmp/etc/cloudflared/meshcentral.yml" ]] && cp -a "$tmp/etc/cloudflared/meshcentral.yml" "$CF_NAMED_CONFIG" && chmod 600 "$CF_NAMED_CONFIG"
    ok "Restored tunnel connector files"
  fi
  if id "$MESH_USER" >/dev/null 2>&1 && [[ -d "$MESH_DIR" ]]; then
    chown -R "${MESH_USER}:${MESH_USER}" "$MESH_DIR"
  fi
  rm -rf "$tmp"
  if [[ -f "$MESH_UNIT" ]]; then
    systemctl start meshcentral.service >/dev/null 2>&1 || true
    systemctl restart cloudflared-meshcentral.service >/dev/null 2>&1 || true
  fi
  ok "Restore complete. Previous live data was copied aside as *.pre-restore.*"
}
runtime_stack_present() {
  # True once the MeshCentral package + unit exist. Data dirs alone do
  # not count - that is exactly the "nuked box, leftover disk" case.
  [[ -f "${MESH_DIR}/node_modules/meshcentral/package.json" && -f "$MESH_UNIT" ]]
}
bootstrap_stack_for_restore() {
  echo
  info "No MeshCentral runtime on this box - installing packages before restore."
  info "Tunnel stays down until the archive is in place."
  header "nodejs"
  if status_nodejs; then
    ok "nodejs already configured correctly - nothing to do."
  else
    install_nodejs
  fi
  header "meshcentral"
  # install_meshcentral will not start the unit if config.json is missing,
  # which is what we want on a bare box.
  if [[ -f "${MESH_DIR}/node_modules/meshcentral/package.json" && -f "$MESH_UNIT" ]]; then
    ok "meshcentral package and unit already present."
    systemctl stop meshcentral.service >/dev/null 2>&1 || true
  else
    install_meshcentral
    systemctl stop meshcentral.service >/dev/null 2>&1 || true
  fi
  header "cloudflared"
  if status_cloudflared; then
    ok "cloudflared already configured correctly - nothing to do."
  else
    install_cloudflared
  fi
  systemctl stop cloudflared-meshcentral.service >/dev/null 2>&1 || true
}
prompt_fresh_or_restore() {
  if runtime_stack_present; then
    return 0
  fi
  if [[ -n "$RESTORE_FILE" ]]; then
    return 0
  fi
  if [[ $STATUS_ONLY -eq 1 || $UPDATE_MODE -eq 1 || $UNINSTALL_MODE -eq 1 || $BACKUP_MODE -eq 1 ]]; then
    return 0
  fi
  if [[ $ASSUME_YES -eq 1 ]]; then
    info "No MeshCentral runtime and --yes set - fresh install."
    return 0
  fi
  echo
  info "This box does not have a MeshCentral runtime."
  echo "1) Fresh install"
  echo "2) Restore from a meshcentral.sh backup archive"
  rule
  local choice
  read -r -p "Select [1]: " choice
  case "${choice:-1}" in
    2|restore|r|R)
      local path home=""
      if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
        home=$(getent passwd "$SUDO_USER" | cut -d: -f6)
      fi
      echo
      read -r -p "Path to backup archive: " path
      if [[ "$path" == "~/"* && -n "$home" ]]; then
        path="${home}/${path#"~/"}"
      fi
      if [[ ! -f "$path" ]]; then
        err "Backup file not found: ${path}"
        exit 1
      fi
      RESTORE_FILE="$path"
      info "Will restore from ${RESTORE_FILE}"
      ;;
    1|fresh|f|F|"")
      info "Fresh install."
      ;;
    *)
      err "Not a choice. Use 1 or 2."
      exit 1
      ;;
  esac
}
start_after_restore() {
  load_state_file
  [[ -n "$ARG_TOKEN" ]] && CF_TUNNEL_TOKEN="$ARG_TOKEN"
  [[ -n "$ARG_HOSTNAME" ]] && MESH_HOSTNAME="$ARG_HOSTNAME"
  MESH_PORT="${MESH_PORT:-$MESH_DEFAULT_PORT}"
  CF_TUNNEL_MODE="${CF_TUNNEL_MODE:-token}"
  if [[ -f "$MESH_UNIT" ]]; then
    info "Starting meshcentral.service..."
    systemctl enable meshcentral.service >/dev/null 2>&1 || true
    systemctl start meshcentral.service >/dev/null 2>&1 || true
    sleep 2
  fi
  header "tunnel"
  if [[ -n "$CF_TUNNEL_TOKEN" || "$CF_TUNNEL_MODE" == "named" || -f "$CF_ENV_FILE" || -f "$CF_NAMED_CONFIG" ]]; then
    install_tunnel
  else
    warn "No tunnel token in the archive or flags - MeshCentral is restored but unpublished."
    warn "Re-run: sudo $0 --only tunnel --token <TOKEN>"
  fi
}

# ---- Uninstall -----------------------------------------------
# Reverse of ALL_COMPONENTS so the connector dies before the origin, and
# the origin dies before Node.js.
UNINSTALL_ORDER=(tunnel cloudflared meshconfig meshcentral nodejs)
confirm_uninstall() {
  echo
  warn "Uninstall will remove the selected MeshCentral/tunnel runtime."
  echo "    Components : $(for c in "${UNINSTALL_ORDER[@]}"; do component_selected "$c" && printf '%s ' "$c"; done)"
  if [[ $PURGE_DATA -eq 1 ]]; then
    warn "--purge is set: ${MESH_DIR} (including databases) will be deleted."
  else
    info "Data dirs kept: ${MESH_DATA_DIR}, ${MESH_DIR}/meshcentral-files, ${MESH_DIR}/meshcentral-backups"
    info "Add --purge to delete those too."
  fi
  if [[ $DELETE_TUNNEL -eq 1 ]]; then
    warn "--delete-tunnel is set: will try to delete named tunnel '${CF_TUNNEL_NAME:-$CF_DEFAULT_TUNNEL_NAME}' from Cloudflare."
  else
    info "Cloudflare tunnel object in Zero Trust is left in place (add --delete-tunnel for named mode)."
  fi
  if [[ $ASSUME_YES -eq 1 ]]; then
    return 0
  fi
  local reply
  read -r -p "Type 'uninstall' to continue: " reply
  if [[ "$reply" != "uninstall" ]]; then
    err "Aborted."
    exit 1
  fi
}
remove_unit() {
  local unit="$1"
  local name
  name=$(basename "$unit")
  if [[ -f "$unit" ]] || systemctl list-unit-files "$name" >/dev/null 2>&1; then
    systemctl stop "$name" >/dev/null 2>&1 || true
    systemctl disable "$name" >/dev/null 2>&1 || true
    rm -f "$unit"
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl reset-failed "$name" >/dev/null 2>&1 || true
    ok "Removed $name"
  else
    info "$name not present - nothing to do."
  fi
}
uninstall_tunnel() {
  if [[ $DELETE_TUNNEL -eq 1 && "$CF_TUNNEL_MODE" == "named" ]]; then
    local bin name
    bin=$(cloudflared_bin)
    name="${CF_TUNNEL_NAME:-$CF_DEFAULT_TUNNEL_NAME}"
    if [[ -n "$bin" ]]; then
      info "Deleting named Cloudflare tunnel '${name}'..."
      "$bin" tunnel delete -f "$name" 2>/dev/null \
        || warn "Could not delete tunnel '${name}' (already gone, or login cert missing). Delete it in Zero Trust if it is still listed."
    else
      warn "cloudflared not installed - cannot delete named tunnel '${name}' from here."
    fi
  elif [[ $DELETE_TUNNEL -eq 1 && "$CF_TUNNEL_MODE" != "named" ]]; then
    warn "--delete-tunnel only applies to named tunnels. Delete a token-mode tunnel in Zero Trust > Networks > Tunnels."
  fi
  remove_unit "$CF_UNIT"
  rm -f "$CF_ENV_FILE" "$CF_NAMED_CONFIG"
  if official_cf_unit_active; then
    info "Left cloudflared.service running (not owned by this script)."
  fi
  ok "Tunnel connector removed."
}
uninstall_cloudflared() {
  if official_cf_unit_active || [[ -f /etc/systemd/system/cloudflared.service ]]; then
    warn "cloudflared.service exists on this box - leaving the cloudflared package and apt repo installed."
    return
  fi
  if dpkg -s cloudflared >/dev/null 2>&1; then
    info "Removing cloudflared package..."
    DEBIAN_FRONTEND=noninteractive apt-get remove -y cloudflared >/dev/null
  fi
  rm -f "$CF_REPO_LIST"
  # Keep the Cloudflare signing key; other CF packages may use it.
  if command -v cloudflared >/dev/null 2>&1; then
    warn "cloudflared binary still present after package removal."
  else
    ok "cloudflared package removed."
  fi
}
uninstall_meshconfig() {
  if [[ $PURGE_DATA -eq 1 && -f "$MESH_CONFIG" ]]; then
    cp "$MESH_CONFIG" "${MESH_CONFIG}.removed.$(date +%s)" 2>/dev/null || true
    rm -f "$MESH_CONFIG"
    ok "Removed ${MESH_CONFIG} (backup kept next to it as .removed.*)."
  else
    info "Leaving ${MESH_CONFIG:-config.json} in place (pass --purge to delete it)."
  fi
}
uninstall_meshcentral() {
  remove_unit "$MESH_UNIT"
  if id "$MESH_USER" >/dev/null 2>&1; then
    info "Removing system user '${MESH_USER}'..."
    userdel "$MESH_USER" >/dev/null 2>&1 || warn "userdel ${MESH_USER} failed - remove by hand if the account is still there."
  fi
  if [[ $PURGE_DATA -eq 1 ]]; then
    if [[ -d "$MESH_DIR" ]]; then
      info "Purging ${MESH_DIR}..."
      rm -rf "$MESH_DIR"
    fi
    ok "MeshCentral install and data removed."
    return
  fi
  if [[ -d "$MESH_DIR" ]]; then
    info "Removing MeshCentral runtime, keeping data directories..."
    find "$MESH_DIR" -mindepth 1 -maxdepth 1 \
      ! -name 'meshcentral-data' \
      ! -name 'meshcentral-files' \
      ! -name 'meshcentral-backups' \
      -exec rm -rf {} +
    ok "Runtime removed. Data left under ${MESH_DIR}."
  else
    info "${MESH_DIR} not present - nothing to do."
  fi
}
uninstall_nodejs() {
  if [[ -f "${MESH_DIR}/node_modules/meshcentral/package.json" ]] || [[ -f "$MESH_UNIT" ]]; then
    warn "MeshCentral still looks installed - not removing Node.js. Uninstall meshcentral first (or omit --only nodejs on a partial run)."
    return
  fi
  if ! command -v node >/dev/null 2>&1 && ! dpkg -s nodejs >/dev/null 2>&1; then
    info "Node.js not installed - nothing to do."
    return
  fi
  info "Removing nodejs package..."
  DEBIAN_FRONTEND=noninteractive apt-get remove -y nodejs >/dev/null 2>&1 || true
  rm -f /etc/apt/sources.list.d/nodesource.list \
        /etc/apt/sources.list.d/nodesource.sources
  # NodeSource also drops a keyring; removing the list is enough to stop updates.
  if command -v node >/dev/null 2>&1; then
    warn "node still on PATH ($(command -v node) $(node -v 2>/dev/null)). Another package may own it."
  else
    ok "Node.js package removed."
  fi
}

# ---- Main ----------------------------------------------------
section "MESHCENTRAL SETUP V${SCRIPT_VERSION}"
check_os
prompt_fresh_or_restore
gather_runtime_config
if [[ $STATUS_ONLY -eq 1 ]]; then
  print_status_report
  exit 0
fi
if [[ -n "$RESTORE_FILE" ]]; then
  if [[ $BACKUP_MODE -eq 1 || $UNINSTALL_MODE -eq 1 || $UPDATE_MODE -eq 1 ]]; then
    err "Cannot combine --restore with --backup, --uninstall, or --update."
    exit 1
  fi
  if ! runtime_stack_present; then
    bootstrap_stack_for_restore
  else
    info "MeshCentral runtime already present - restore only."
    systemctl stop cloudflared-meshcentral.service >/dev/null 2>&1 || true
  fi
  do_restore "$RESTORE_FILE"
  start_after_restore
  echo
  print_status_report
  ok "Done. (meshcentral v${SCRIPT_VERSION})"
  exit 0
fi
if [[ $BACKUP_MODE -eq 1 ]]; then
  do_backup || exit 1
  if [[ $UNINSTALL_MODE -ne 1 ]]; then
    echo
    ok "Done. (meshcentral v${SCRIPT_VERSION})"
    exit 0
  fi
  info "Backup finished - continuing with --uninstall."
fi
if [[ $UNINSTALL_MODE -eq 1 ]]; then
  if [[ $UPDATE_MODE -eq 1 ]]; then
    err "Cannot combine --uninstall and --update."
    exit 1
  fi
  confirm_uninstall
  for c in "${UNINSTALL_ORDER[@]}"; do
    component_selected "$c" || continue
    header "${c} (uninstall)"
    "uninstall_${c}"
  done
  if [[ $PURGE_DATA -eq 1 && -z "$ONLY_LIST" ]]; then
    rm -f "$STATE_FILE"
    info "Removed ${STATE_FILE}"
  fi
  echo
  ok "Uninstall complete. (meshcentral v${SCRIPT_VERSION})"
  if [[ $PURGE_DATA -ne 1 && -d "$MESH_DATA_DIR" ]]; then
    info "Data still at ${MESH_DATA_DIR} - re-run without --uninstall to rebuild around it, or add --purge next time."
  fi
  exit 0
fi
if [[ $PURGE_DATA -eq 1 || $DELETE_TUNNEL -eq 1 ]]; then
  err "--purge / --delete-tunnel only make sense with --uninstall."
  exit 1
fi
for c in "${ALL_COMPONENTS[@]}"; do
  component_selected "$c" || continue
  if [[ $UPDATE_MODE -eq 1 ]]; then
    if ! component_updatable "$c"; then
      if [[ -n "$ONLY_LIST" ]]; then
        header "${c} (update)"
        warn "${c} has no versioned artifact - nothing to update. (Use a normal run to check/repair its config.)"
      fi
      continue
    fi
    header "${c} (update)"
    "update_${c}"
  else
    header "${c}"
    if [[ "$c" == "meshconfig" && ( -n "$ARG_NEW_ACCOUNTS" || -n "$ARG_PLUGINS" ) ]]; then
      [[ -n "$ARG_NEW_ACCOUNTS" ]] && info "Applying --new-accounts ${ARG_NEW_ACCOUNTS}..."
      [[ -n "$ARG_PLUGINS" ]] && info "Applying --plugins ${ARG_PLUGINS}..."
      "install_${c}"
    elif "status_${c}"; then
      ok "${c} already configured correctly - nothing to do."
    else
      "install_${c}"
    fi
  fi
done
if [[ $UPDATE_MODE -eq 1 ]]; then
  print_status_report
  ok "Update pass complete. (meshcentral v${SCRIPT_VERSION})"
else
  print_status_report
  print_next_steps
  ok "Done. (meshcentral v${SCRIPT_VERSION})"
fi
