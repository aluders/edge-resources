#!/usr/bin/env bash
# ==============================================================================
# KALI SCRIPT v2.2
# ==============================================================================
#
# WHAT IT DOES
# ------------
# Idempotent install/repair for a Kali box whose job is GVM (OpenVAS) behind
# a locally-managed cloudflared tunnel:
#
#   openvas     - apt-installs the `gvm` metapackage, enables the runtime
#                 units this box actually needs (postgresql, redis-server@openvas,
#                 mosquitto, notus-scanner, ospd-openvas, gvmd, gsad), and
#                 applies the gsad drop-in that binds 0.0.0.0:443 (the
#                 existing tunnel target). Runs `gvm-setup` ONLY when the
#                 gvmd PostgreSQL database does not exist. Never resets the
#                 admin password. Never calls `gvm-setup -h` — that flag is
#                 not help; it starts a real feed sync.
#   cloudflared - installs/upgrades cloudflared from Cloudflare's official
#                 apt repo (pkg.cloudflare.com/cloudflared any main). Leaves
#                 /etc/cloudflared/config.yml and credential JSON alone.
#                 Enables cloudflared.service if a config.yml already exists.
#   fastfetch   - latest GitHub linux-amd64 .deb (same approach as the Ubuntu
#                 baseline; Kali rolling is usually current but this still
#                 tracks upstream).
#   speedtest   - official Ookla static binary in /usr/local/bin/speedtest.
#                 Removes the Debian `speedtest-cli` impostor (this box had
#                 it providing /usr/bin/speedtest).
#   exim        - Debian exim4 satellite via Amazon SES
#                 (email-smtp.us-west-2.amazonaws.com:587). Hides the local
#                 mailname behind edgeintegrated.net. Does not invent the
#                 SES SMTP password; writes /etc/exim4/passwd.client only
#                 when EXIM_SMTP_USER + EXIM_SMTP_PASSWORD are set.
#
# FLAGS
# -----
#   --status          Print status of all components and exit
#   --update          Version-only update pass (no config repair, no feed sync)
#   --backup          Config-only archive (GVM settings + tunnel; no scan history)
#   --backup-full     Same archive plus full gvmd dump (reports/results)
#   --restore FILE    Restore from a --backup archive
#   --backup-dir DIR  Override where --backup writes the archive
#   --clean           Remove stale pg clusters, old snapshots, apt cruft
#   --only LIST       Only act on LIST
#   --skip LIST       Act on all except LIST
#   -y, --yes         Don't pause before gvm-setup / restore / clean confirm
#   -h, --help        Show usage
#
#   LIST: openvas, exim, cloudflared, fastfetch, speedtest
#
# USAGE
# -----
#   sudo ./kali-script.sh
#   sudo ./kali-script.sh --status
#   sudo ./kali-script.sh --update
#   sudo ./kali-script.sh --update --only speedtest
#   sudo ./kali-script.sh --only cloudflared,fastfetch
#   sudo ./kali-script.sh --backup
#   sudo ./kali-script.sh --restore ~/kali-backup-20260911-193000.tar.gz
#
# NOTES — Kali Script v2.2
# -----
#   - Must run as root (re-execs with sudo).
#   - Built against Kali 2026.3 rolling, amd64, GVM 25.04.x stack as
#     shipped by kali-rolling. Other rolling snapshots should be fine.
#   - Feed sync is NOT part of --update. Packages are upgraded; feeds
#     are left to /etc/cron.d/streams-update (Wednesday 00:00 as _gvm:
#     greenbone-nvt-sync && feed-sync SCAP/CERT/GVMD_DATA). A normal
#     run never pulls feeds either. `gvm-setup` on a missing DB will
#     still sync feeds, and that is slow on purpose.
#   - Cron stdout is mailed as _gvm@kali.edge.local, rewritten by the
#     exim satellite to _gvm@edgeintegrated.net, and handed to SES.
#     No MAILTO= line — that is how the live box already works.
#   - exim --update upgrades the packages and reapplies the satellite
#     template if type/smarthost/readhost drifted. passwd.client is
#     never overwritten once it has a real credential line.
#   - cloudflared on this box was originally a local .deb (2024.12.2) with
#     no Cloudflare apt source. First install/update adds the official
#     repo so later --update can see newer versions.
#   - gsad listen address/port is treated as config we own: 0.0.0.0:443
#     via /etc/systemd/system/gsad.service.d/override.conf. Change
#     GSAD_LISTEN / GSAD_PORT at the top if the tunnel target moves.
#   - --backup writes kali-backup-YYYYMMDD-HHMMSS.tar.gz into the home
#     directory of the user who owns this script (sudo ./kali.sh --backup
#     from /home/you/kali.sh lands in /home/you, not /root). Override
#     with --backup-dir. The archive contains /etc/gvm, /etc/openvas,
#     the gsad systemd drop-in, GVM CA/private certs, a pg_dump of the
#     gvmd database (users, tasks, configs — not the NVT feed tree),
#     and /etc/cloudflared (config.yml + credential JSON). Feeds under
#     /var/lib/openvas/plugins and /var/lib/notus are NOT included —
#     they are large and regenerated with greenbone-feed-sync.
#     Mode 0600. Contains tunnel credentials and the GVM postgres dump
#     — treat it like a secret. --restore FILE unpacks over the live
#     paths, stops gvmd/gsad while it writes, restores the database,
#     then starts the stack again. Type "restore" unless -y. On a bare
#     box it bootstraps the gvm + cloudflared packages first.
#   - Interactive run on a bare box (no GVM runtime) asks Fresh install
#     vs Restore from backup. Skipped with -y or when --restore is set.
#
# VERSION HISTORY
# ----------------
#   v2.2 - Fixed intermittent "Installed speedtest is not Ookla". grep -q
#          quit on the first match, speedtest died of SIGPIPE, and
#          pipefail turned the match into a failure.
#   v2.1 - --clean. Lists, confirms (type "clean" unless -y), then removes:
#          stopped PostgreSQL clusters older than the online one holding
#          gvmd, their now-unused postgresql-VER packages, gvmd
#          pre-migrate/pre-restore dumps and *.pre-restore.* copies older
#          than CLEAN_KEEP_DAYS, apt autoremove --purge, apt autoclean.
#          --update and normal runs only report pending cleanup; they
#          never delete. Fixed --restore's cloudflared pre-restore copy
#          (two different timestamps; always created even on a bare box).
#   v2.0 - gvmd schema migration. After a GVM package upgrade (--update),
#          a normal run, or a restore, the script compares the gvmd DB
#          revision with what the installed gvmd supports. If it is behind,
#          it stops gvmd, snapshots the DB to /var/tmp (0600), runs
#          `gvmd --migrate` as _gvm, and waits for /run/gvmd/gvmd.sock.
#          Refuses to migrate if the gvmd DB is not on the online
#          PostgreSQL cluster (stranded pg major upgrade).
#   v1.9 - Config-only --backup also strips scap2.* (post-upgrade
#          duplicate SCAP schema) and any scap*/cert* schema.
#   v1.8 - Config-only --backup also strips scap.* / cert.* and the
#          remaining public NVT/result catalog tables. nvt_selectors
#          (scan configs) stay. Use --backup-full for scan history.
#   v1.7 - --backup stages on /var/tmp (not tmpfs /tmp) and fails if
#          the dump copy or tar runs out of space instead of claiming
#          success.
#   v1.6 - Fresh-box / repair support for /etc/cron.d/streams-update
#          and the exim4 SES satellite. exim is a real --update target.
#          No backup cron. MAILTO left unset so cron still mails _gvm.
#   v1.5 - --update no longer runs greenbone-feed-sync. Feeds are owned
#          by the weekly schedule; this pass only upgrades packages.
#   v1.4 - --backup is config-only by default: pg_dump excludes data in
#          results/reports/NVT/SCAP tables (the multi-GB history). Use
#          --backup-full to include scan history. Dump still writes via
#          a postgres-owned temp file.
#   v1.3 - --backup pg_dump writes to a postgres-owned temp file first.
#          mktemp's 0700 dir is root-only, so `sudo -u postgres pg_dump
#          --file=$tmp/...` failed with Permission denied.
#   v1.2 - Interactive run on a bare box asks Fresh install vs Restore
#          from backup (skipped with -y or when --restore is already set).
#   v1.1 - --backup / --restore / --backup-dir. Archive lands in the
#          script owner's home. Includes GVM config, certs, gvmd
#          pg_dump, and cloudflared connector files. Not the feeds.
#   v1.0 - Initial release from live recon of the existing Kali GVM VM.
# ==============================================================================
set -uo pipefail
SCRIPT_VERSION="2.2"
GSAD_LISTEN="0.0.0.0"
GSAD_PORT="443"
GSAD_OVERRIDE_DIR="/etc/systemd/system/gsad.service.d"
GSAD_OVERRIDE="${GSAD_OVERRIDE_DIR}/override.conf"
CF_KEYRING="/usr/share/keyrings/cloudflare-main.gpg"
CF_LIST="/etc/apt/sources.list.d/cloudflared.list"
CF_CONFIG="/etc/cloudflared/config.yml"
FEED_CRON_FILE="/etc/cron.d/streams-update"
FEED_CRON_SCHEDULE="0 0 * * 3"
FEED_CRON_USER="_gvm"
FEED_CRON_CMD="greenbone-nvt-sync && greenbone-feed-sync --type SCAP && greenbone-feed-sync --type CERT && greenbone-feed-sync --type GVMD_DATA"
MAIL_LOCAL_NAME="kali.edge.local"
MAIL_PUBLIC_DOMAIN="edgeintegrated.net"
MAIL_SMARTHOST="email-smtp.us-west-2.amazonaws.com:587"
MAIL_ROOT_ALIAS="edgeadmin"
EXIM_CONF="/etc/exim4/update-exim4.conf.conf"
EXIM_PASSWD_CLIENT="/etc/exim4/passwd.client"
EXIM_MAILNAME="/etc/mailname"
EXIM_ALIASES="/etc/aliases"
EXIM_PKGS=(exim4 exim4-base exim4-config exim4-daemon-light)
ALL_COMPONENTS=(openvas exim cloudflared fastfetch speedtest)
UPDATABLE_COMPONENTS=(openvas exim cloudflared fastfetch speedtest)
GVM_PKGS=(gvm gsad gvmd gvmd-common openvas-scanner ospd-openvas notus-scanner greenbone-security-assistant greenbone-feed-sync gvm-tools)
GVM_UNITS=(redis-server@openvas mosquitto notus-scanner ospd-openvas gvmd gsad)
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
log_ok()   { echo -e "${GREEN}[+]${NC} $*"; }
log_info() { echo -e "${BLUE}[*]${NC} $*"; }
log_warn() { echo -e "${YELLOW}[!]${NC} $*"; }
log_err()  { echo -e "${RED}[x]${NC} $*"; }
STATUS_ONLY=0
UPDATE_MODE=0
BACKUP_MODE=0
BACKUP_FULL=0
RESTORE_FILE=""
BACKUP_DIR_ARG=""
CLEAN_MODE=0
CLEAN_KEEP_DAYS=7
ASSUME_YES=0
ONLY_LIST=""
SKIP_LIST=""
usage() {
  cat <<EOF
KALI SCRIPT (v${SCRIPT_VERSION})
Installs/repairs: openvas (gvm stack + units + gsad :${GSAD_PORT}
+ Wednesday feed cron), exim4 SES satellite (${MAIL_PUBLIC_DOMAIN}),
cloudflared (official apt, existing tunnel config left alone),
fastfetch (latest GitHub .deb), Ookla speedtest (static binary).
Idempotent — safe to re-run.
Flags:
  --status          Print status of all components and exit
  --update          Force a version-only update pass (no config repair, no feeds)
  --backup          Config-only archive (no scan history / NVT rows)
  --backup-full     Archive including full gvmd dump (reports + results)
  --restore FILE    Restore from a --backup archive
  --backup-dir DIR  Override --backup destination directory
  --clean           Remove stale pg clusters, old snapshots (>${CLEAN_KEEP_DAYS}d), apt cruft
  --only LIST       Only act on the components in LIST
  --skip LIST       Act on all components except those in LIST
  -y, --yes         Don't pause before gvm-setup / restore / clean confirm
  -h, --help        Show this help
  LIST is a comma-separated list drawn from: $(IFS=,; echo "${ALL_COMPONENTS[*]}" | sed 's/,/, /g')
Usage:
  sudo ./kali-script.sh
  sudo ./kali-script.sh --status
  sudo ./kali-script.sh --update
  sudo ./kali-script.sh --update --only speedtest
  sudo ./kali-script.sh --only cloudflared,fastfetch
  sudo ./kali-script.sh --skip openvas
  sudo ./kali-script.sh --backup
  sudo ./kali-script.sh --clean
  sudo ./kali-script.sh --update --clean
  sudo ./kali-script.sh --restore /home/you/kali-backup-20260911-193000.tar.gz
EOF
}
while [[ $# -gt 0 ]]; do
  case "$1" in
    --status) STATUS_ONLY=1; shift ;;
    --update) UPDATE_MODE=1; shift ;;
    --backup) BACKUP_MODE=1; shift ;;
    --backup-full) BACKUP_MODE=1; BACKUP_FULL=1; shift ;;
    --restore) RESTORE_FILE="$2"; shift 2 ;;
    --backup-dir) BACKUP_DIR_ARG="$2"; shift 2 ;;
    --clean) CLEAN_MODE=1; shift ;;
    --only) ONLY_LIST="$2"; shift 2 ;;
    --skip) SKIP_LIST="$2"; shift 2 ;;
    -y|--yes) ASSUME_YES=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) log_err "Unknown argument: $1"; usage; exit 1 ;;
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
if [[ $EUID -ne 0 ]]; then
  log_info "Re-running with sudo..."
  exec sudo -E bash "$0" "$@"
fi
check_os() {
  if [[ -r /etc/os-release ]]; then
    . /etc/os-release
    if [[ "${ID:-}" != "kali" ]]; then
      log_warn "This doesn't look like Kali (ID=${ID:-unknown}). Continuing anyway."
    fi
  else
    log_warn "Could not read /etc/os-release; skipping OS check."
  fi
}
apt_updated=0
ensure_apt_updated() {
  if [[ $apt_updated -eq 0 ]]; then
    log_info "Running apt-get update..."
    apt-get update -qq && apt_updated=1
  fi
}
unit_active() { systemctl is-active --quiet "$1"; }
unit_enabled() { systemctl is-enabled --quiet "$1"; }
# ==============================================================================
# COMPONENT: openvas
# ==============================================================================
gvm_db_exists() {
  sudo -u postgres psql -Atc "SELECT 1 FROM pg_database WHERE datname='gvmd'" 2>/dev/null | grep -q 1
}
gvm_db_rev() {
  sudo -u postgres psql -d gvmd -Atc "SELECT value FROM meta WHERE name='database_version'" 2>/dev/null | head -n1
}
gvm_supported_rev() {
  gvmd --version 2>/dev/null | grep -Eio 'db revision[[:space:]]+[0-9]+' | grep -Eo '[0-9]+$' | head -n1
}
gvm_wait_socket() {
  local i
  for i in $(seq 1 90); do
    [[ -S /run/gvmd/gvmd.sock ]] && return 0
    sleep 2
  done
  return 1
}
gvm_pg_cluster_check() {
  command -v pg_lsclusters >/dev/null 2>&1 || return 0
  local n
  n=$(pg_lsclusters -h 2>/dev/null | wc -l)
  (( n > 1 )) || return 0
  log_warn "More than one PostgreSQL cluster present:"
  pg_lsclusters | sed 's/^/    /'
  if ! gvm_db_exists; then
    log_err "No gvmd database on the online cluster — looks like a stranded pg major upgrade."
    log_err "Move it with pg_upgradecluster (or restore a backup) before re-running. Not migrating."
    return 1
  fi
  log_warn "gvmd DB is on the online cluster. Old cluster(s) can go: run with --clean."
  return 0
}
gvm_migrate_if_needed() {
  gvm_db_exists || return 0
  gvm_pg_cluster_check || return 1
  local have want dump
  have=$(gvm_db_rev)
  want=$(gvm_supported_rev)
  if [[ -n "$have" && -n "$want" && "$have" == "$want" ]]; then
    log_ok "gvmd database schema current (rev ${have})."
    return 0
  fi
  log_warn "gvmd DB rev ${have:-?}, gvmd wants ${want:-?} — migrating."
  systemctl stop gvmd >/dev/null 2>&1 || true
  dump="/var/tmp/gvmd-pre-migrate-rev${have:-unknown}-$(date +%Y%m%d-%H%M%S).dump"
  log_info "Snapshotting gvmd to ${dump}..."
  if ! sudo -u postgres sh -c "umask 077; pg_dump --format=custom --file='${dump}' gvmd"; then
    rm -f "$dump"
    log_err "Pre-migrate pg_dump failed (disk full?) — not migrating."
    return 1
  fi
  log_info "Running gvmd --migrate (can take a while)..."
  if ! runuser -u _gvm -- gvmd --migrate; then
    log_err "gvmd --migrate failed. Snapshot kept at ${dump}. See /var/log/gvm/gvmd.log"
    return 1
  fi
  log_ok "gvmd migrated to rev $(gvm_db_rev). Snapshot kept at ${dump} — delete once happy."
  systemctl start gvmd >/dev/null 2>&1 || true
  log_info "Waiting for /run/gvmd/gvmd.sock..."
  if gvm_wait_socket; then
    systemctl restart gsad >/dev/null 2>&1 || true
    log_ok "gvmd is accepting connections."
  else
    log_warn "gvmd socket not up after 3 min — it may still be rebuilding. Watch /var/log/gvm/gvmd.log"
  fi
}
status_openvas() {
  dpkg -s gvm >/dev/null 2>&1 || return 1
  dpkg -s gsad >/dev/null 2>&1 || return 1
  dpkg -s gvmd >/dev/null 2>&1 || return 1
  dpkg -s ospd-openvas >/dev/null 2>&1 || return 1
  unit_active postgresql || unit_active postgresql@17-main || unit_active postgresql@16-main || return 1
  unit_active redis-server@openvas || return 1
  unit_active ospd-openvas || return 1
  unit_active gvmd || return 1
  unit_active gsad || return 1
  unit_enabled ospd-openvas || return 1
  unit_enabled gvmd || return 1
  unit_enabled gsad || return 1
  unit_enabled redis-server@openvas || return 1
  unit_enabled notus-scanner || return 1
  unit_enabled mosquitto || return 1
  [[ -f "$GSAD_OVERRIDE" ]] || return 1
  grep -q -- "--listen ${GSAD_LISTEN}" "$GSAD_OVERRIDE" || return 1
  grep -q -- "--port ${GSAD_PORT}" "$GSAD_OVERRIDE" || return 1
  gvm_db_exists || return 1
  [[ -S /run/gvmd/gvmd.sock ]] || return 1
  feed_cron_ok || return 1
  return 0
}
feed_cron_line() {
  echo "${FEED_CRON_SCHEDULE} ${FEED_CRON_USER} ${FEED_CRON_CMD}"
}
feed_cron_ok() {
  [[ -f "$FEED_CRON_FILE" ]] || return 1
  grep -qxF "$(feed_cron_line)" "$FEED_CRON_FILE"
}
ensure_feed_cron() {
  local desired
  desired=$(feed_cron_line)
  if feed_cron_ok && grep -qxF "$desired" "$FEED_CRON_FILE"; then
    log_ok "Feed cron already in place (${FEED_CRON_FILE})."
    return 0
  fi
  log_info "Writing ${FEED_CRON_FILE} (Wed 00:00 as ${FEED_CRON_USER})..."
  cat > "$FEED_CRON_FILE" <<EOF
# Managed by kali-script v${SCRIPT_VERSION}
# Weekly Greenbone community feed sync. Cron mails stdout to ${FEED_CRON_USER}.
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
${desired}
EOF
  chmod 644 "$FEED_CRON_FILE"
  log_ok "Feed cron installed."
}
install_openvas() {
  ensure_apt_updated
  log_info "Installing GVM metapackage and stack..."
  DEBIAN_FRONTEND=noninteractive apt-get install -y "${GVM_PKGS[@]}" postgresql
  log_info "Enabling GVM runtime units..."
  systemctl enable --now postgresql >/dev/null 2>&1 || systemctl start postgresql >/dev/null 2>&1 || true
  systemctl enable --now redis-server@openvas >/dev/null 2>&1 || true
  systemctl enable --now mosquitto >/dev/null 2>&1 || true
  systemctl enable --now notus-scanner >/dev/null 2>&1 || true
  systemctl enable --now ospd-openvas gvmd gsad >/dev/null 2>&1 || true
  log_info "Writing gsad listen override (${GSAD_LISTEN}:${GSAD_PORT})..."
  mkdir -p "$GSAD_OVERRIDE_DIR"
  cat > "$GSAD_OVERRIDE" <<EOF
[Service]
ExecStart=
ExecStart=/usr/sbin/gsad --foreground --listen ${GSAD_LISTEN} --port ${GSAD_PORT}
EOF
  systemctl daemon-reload
  systemctl restart gsad
  if gvm_db_exists; then
    log_ok "gvmd database already exists — not running gvm-setup (would start a feed sync and can reset nothing useful)."
  else
    log_warn "gvmd database missing. gvm-setup will create it, generate an admin password, and sync feeds."
    log_warn "That can take a long time. Save the printed admin password."
    if [[ $ASSUME_YES -ne 1 ]]; then
      read -r -p "    Press Enter to run gvm-setup, or Ctrl+C to skip... "
    fi
    gvm-setup
  fi
  ensure_feed_cron
  gvm_migrate_if_needed
  systemctl restart ospd-openvas gvmd gsad >/dev/null 2>&1 || true
  sleep 2
  if status_openvas; then
    log_ok "OpenVAS/GVM configured (gsad on ${GSAD_LISTEN}:${GSAD_PORT})."
  else
    log_err "OpenVAS/GVM did not verify cleanly."
    log_err "Useful: systemctl status gvmd gsad ospd-openvas redis-server@openvas"
    log_err "        gvm-check-setup   (slow; do not run gvm-setup -h)"
  fi
}
update_openvas() {
  if ! dpkg -s gvm >/dev/null 2>&1; then
    log_warn "GVM not installed — run without --update first."
    return
  fi
  local before after
  before=$(dpkg-query -W -f='${Package}=${Version}\n' "${GVM_PKGS[@]}" 2>/dev/null | sort | sha256sum | awk '{print $1}')
  log_info "Checking for newer GVM packages..."
  apt-get update -qq >/dev/null
  DEBIAN_FRONTEND=noninteractive apt-get install --only-upgrade -y "${GVM_PKGS[@]}" >/dev/null
  after=$(dpkg-query -W -f='${Package}=${Version}\n' "${GVM_PKGS[@]}" 2>/dev/null | sort | sha256sum | awk '{print $1}')
  if [[ "$before" != "$after" ]]; then
    log_info "GVM packages upgraded — checking gvmd schema before restart..."
    systemctl stop gvmd >/dev/null 2>&1 || true
    gvm_migrate_if_needed
    systemctl restart ospd-openvas notus-scanner gvmd gsad >/dev/null 2>&1 || true
    log_ok "GVM packages updated."
  else
    log_ok "GVM packages already at latest apt candidate."
    gvm_migrate_if_needed
  fi
  ensure_feed_cron
}
# ==============================================================================
# COMPONENT: exim (SES satellite)
# ==============================================================================
exim_passwd_has_secret() {
  [[ -f "$EXIM_PASSWD_CLIENT" ]] || return 1
  grep -vE '^[[:space:]]*(#|$)' "$EXIM_PASSWD_CLIENT" | grep -q ':'
}
exim_conf_matches() {
  [[ -f "$EXIM_CONF" ]] || return 1
  grep -q "dc_eximconfig_configtype='satellite'" "$EXIM_CONF" || return 1
  grep -q "dc_readhost='${MAIL_PUBLIC_DOMAIN}'" "$EXIM_CONF" || return 1
  grep -q "dc_smarthost='${MAIL_SMARTHOST}'" "$EXIM_CONF" || return 1
  grep -q "dc_hide_mailname='true'" "$EXIM_CONF" || return 1
  grep -q "dc_other_hostnames='${MAIL_LOCAL_NAME}'" "$EXIM_CONF" || return 1
  return 0
}
status_exim() {
  dpkg -s exim4 >/dev/null 2>&1 || return 1
  dpkg -s exim4-daemon-light >/dev/null 2>&1 || return 1
  unit_active exim4 || return 1
  unit_enabled exim4 || return 1
  exim_conf_matches || return 1
  [[ -f "$EXIM_MAILNAME" ]] || return 1
  grep -qxF "$MAIL_LOCAL_NAME" "$EXIM_MAILNAME" || return 1
  grep -qE "^root:[[:space:]]*${MAIL_ROOT_ALIAS}[[:space:]]*$" "$EXIM_ALIASES" || return 1
  exim_passwd_has_secret || return 1
  return 0
}
write_exim_satellite_conf() {
  mkdir -p /etc/exim4
  cat > "$EXIM_CONF" <<EOF
# Managed by kali-script v${SCRIPT_VERSION}
# Edit this file and /etc/mailname by hand and execute update-exim4.conf
dc_eximconfig_configtype='satellite'
dc_other_hostnames='${MAIL_LOCAL_NAME}'
dc_local_interfaces='127.0.0.1 ; ::1'
dc_readhost='${MAIL_PUBLIC_DOMAIN}'
dc_relay_domains=''
dc_minimaldns='false'
dc_relay_nets=''
dc_smarthost='${MAIL_SMARTHOST}'
CFILEMODE='644'
dc_use_split_config='false'
dc_hide_mailname='true'
dc_mailname_in_oh='true'
dc_localdelivery='mail_spool'
EOF
  echo "$MAIL_LOCAL_NAME" > "$EXIM_MAILNAME"
}
ensure_root_alias() {
  if [[ -f "$EXIM_ALIASES" ]] && grep -qE '^root:' "$EXIM_ALIASES"; then
    if grep -qE "^root:[[:space:]]*${MAIL_ROOT_ALIAS}[[:space:]]*$" "$EXIM_ALIASES"; then
      return 0
    fi
    sed -i -E "s/^root:.*/root: ${MAIL_ROOT_ALIAS}/" "$EXIM_ALIASES"
  else
    echo "root: ${MAIL_ROOT_ALIAS}" >> "$EXIM_ALIASES"
  fi
  command -v newaliases >/dev/null 2>&1 && newaliases >/dev/null 2>&1 || true
}
ensure_exim_passwd_client() {
  if exim_passwd_has_secret; then
    return 0
  fi
  mkdir -p /etc/exim4
  if [[ -n "${EXIM_SMTP_USER:-}" && -n "${EXIM_SMTP_PASSWORD:-}" ]]; then
    log_info "Writing ${EXIM_PASSWD_CLIENT} from EXIM_SMTP_USER."
    cat > "$EXIM_PASSWD_CLIENT" <<EOF
# Managed by kali-script v${SCRIPT_VERSION}
# SES SMTP credentials. Mode 640, group Debian-exim.
*:${EXIM_SMTP_USER}:${EXIM_SMTP_PASSWORD}
EOF
  elif [[ ! -f "$EXIM_PASSWD_CLIENT" ]]; then
    log_warn "No ${EXIM_PASSWD_CLIENT}. Writing a stub — fill in SES SMTP user/password."
    cat > "$EXIM_PASSWD_CLIENT" <<EOF
# Managed by kali-script v${SCRIPT_VERSION}
# SES client auth for ${MAIL_SMARTHOST}
# Format: *:SMTP_USERNAME:SMTP_PASSWORD
# Or set EXIM_SMTP_USER / EXIM_SMTP_PASSWORD and re-run.
#*:AKIA...:replace-me
EOF
  else
    log_warn "${EXIM_PASSWD_CLIENT} has no usable credential line."
    log_warn "Add '*:USER:PASS' or re-run with EXIM_SMTP_USER and EXIM_SMTP_PASSWORD."
  fi
  if getent group Debian-exim >/dev/null 2>&1; then
    chown root:Debian-exim "$EXIM_PASSWD_CLIENT" 2>/dev/null || true
  fi
  chmod 640 "$EXIM_PASSWD_CLIENT" 2>/dev/null || chmod 600 "$EXIM_PASSWD_CLIENT"
}
reload_exim() {
  if command -v update-exim4.conf >/dev/null 2>&1; then
    update-exim4.conf
  fi
  systemctl enable exim4 >/dev/null 2>&1 || true
  systemctl restart exim4 >/dev/null 2>&1 || systemctl start exim4 || log_err "exim4 failed to start."
}
install_exim() {
  ensure_apt_updated
  log_info "Installing exim4 satellite stack..."
  DEBIAN_FRONTEND=noninteractive apt-get install -y "${EXIM_PKGS[@]}"
  write_exim_satellite_conf
  ensure_root_alias
  ensure_exim_passwd_client
  reload_exim
  if status_exim; then
    log_ok "exim4 satellite ready (${MAIL_LOCAL_NAME} → ${MAIL_PUBLIC_DOMAIN} via SES)."
  else
    log_warn "exim4 installed but status is incomplete."
    if ! exim_passwd_has_secret; then
      log_warn "SES auth is missing — cron mail will not leave the box until ${EXIM_PASSWD_CLIENT} is filled in."
    else
      log_err "exim4 did not verify cleanly. Check: systemctl status exim4"
    fi
  fi
}
update_exim() {
  if ! dpkg -s exim4 >/dev/null 2>&1; then
    log_warn "exim4 not installed — run without --update first."
    return
  fi
  local before after
  before=$(dpkg-query -W -f='${Package}=${Version}\n' "${EXIM_PKGS[@]}" 2>/dev/null | sort | sha256sum | awk '{print $1}')
  log_info "Checking for newer exim4 packages..."
  apt-get update -qq >/dev/null
  DEBIAN_FRONTEND=noninteractive apt-get install --only-upgrade -y "${EXIM_PKGS[@]}" >/dev/null
  after=$(dpkg-query -W -f='${Package}=${Version}\n' "${EXIM_PKGS[@]}" 2>/dev/null | sort | sha256sum | awk '{print $1}')
  if [[ "$before" != "$after" ]]; then
    log_ok "exim4 packages updated."
  else
    log_ok "exim4 packages already at latest apt candidate."
  fi
  if ! exim_conf_matches; then
    log_info "exim satellite template drifted — rewriting ${EXIM_CONF}."
    write_exim_satellite_conf
    reload_exim
  fi
  ensure_root_alias
  if ! exim_passwd_has_secret; then
    ensure_exim_passwd_client
    log_warn "SES client auth still missing in ${EXIM_PASSWD_CLIENT}."
  fi
  if ! unit_active exim4; then
    log_warn "exim4 is not active — starting..."
    systemctl start exim4 || log_err "exim4.service failed to start."
  fi
}
# ==============================================================================
# COMPONENT: cloudflared
# ==============================================================================
status_cloudflared() {
  command -v cloudflared >/dev/null 2>&1 || return 1
  [[ -f "$CF_LIST" ]] || return 1
  [[ -f "$CF_KEYRING" ]] || return 1
  [[ -f "$CF_CONFIG" ]] || return 1
  unit_active cloudflared || return 1
  unit_enabled cloudflared || return 1
  return 0
}
install_cloudflare_apt_repo() {
  mkdir -p --mode=0755 /usr/share/keyrings
  if [[ ! -f "$CF_KEYRING" ]]; then
    log_info "Installing Cloudflare apt signing key..."
    curl -fsSL https://pkg.cloudflare.com/cloudflare-main.gpg > "$CF_KEYRING"
  fi
  if [[ ! -f "$CF_LIST" ]]; then
    log_info "Adding Cloudflare cloudflared apt repo..."
    echo "deb [signed-by=${CF_KEYRING}] https://pkg.cloudflare.com/cloudflared any main" > "$CF_LIST"
    apt_updated=0
  fi
}
install_cloudflared() {
  install_cloudflare_apt_repo
  ensure_apt_updated
  if ! command -v cloudflared >/dev/null 2>&1; then
    log_info "Installing cloudflared..."
    DEBIAN_FRONTEND=noninteractive apt-get install -y cloudflared
  else
    log_info "cloudflared binary present — ensuring it is apt-tracked..."
    DEBIAN_FRONTEND=noninteractive apt-get install -y cloudflared >/dev/null || true
  fi
  if [[ -f "$CF_CONFIG" ]]; then
    log_info "Existing ${CF_CONFIG} left untouched."
    systemctl enable --now cloudflared >/dev/null 2>&1 || true
    if ! unit_active cloudflared; then
      log_warn "cloudflared config exists but service is not active — starting..."
      systemctl start cloudflared || log_err "cloudflared.service failed to start."
    fi
  else
    log_warn "No ${CF_CONFIG}. Binary is installed; tunnel is NOT created."
    log_warn "This script will not run 'cloudflared tunnel login' or write credentials."
    log_warn "Drop a config.yml + credentials JSON in /etc/cloudflared and re-run."
  fi
  if status_cloudflared; then
    log_ok "cloudflared installed and running ($(cloudflared --version 2>/dev/null | head -n1))."
  else
    if command -v cloudflared >/dev/null && [[ -f "$CF_CONFIG" ]]; then
      log_err "cloudflared present but status check failed — systemctl status cloudflared"
    else
      log_warn "cloudflared package installed; tunnel config still missing (expected on a brand-new box)."
    fi
  fi
}
update_cloudflared() {
  if ! command -v cloudflared >/dev/null 2>&1; then
    log_warn "cloudflared not installed — run without --update first."
    return
  fi
  install_cloudflare_apt_repo
  local before after
  before=$(cloudflared --version 2>/dev/null | head -n1)
  apt-get update -qq >/dev/null
  DEBIAN_FRONTEND=noninteractive apt-get install --only-upgrade -y cloudflared >/dev/null
  after=$(cloudflared --version 2>/dev/null | head -n1)
  if [[ "$before" != "$after" ]]; then
    log_info "cloudflared upgraded — restarting service (config untouched)..."
    systemctl restart cloudflared
    log_ok "cloudflared updated (${after})."
  else
    log_ok "cloudflared already at latest (${after})."
  fi
}
# ==============================================================================
# COMPONENT: fastfetch
# ==============================================================================
status_fastfetch() {
  command -v fastfetch >/dev/null 2>&1
}
fastfetch_install_latest_deb() {
  local tmp deb_url
  tmp=$(mktemp -d)
  chmod 755 "$tmp"
  deb_url=$(curl -fsSL https://api.github.com/repos/fastfetch-cli/fastfetch/releases/latest \
    | grep -Eo '"browser_download_url": *"[^"]*linux-amd64\.deb"' \
    | head -n1 | cut -d'"' -f4)
  if [[ -n "$deb_url" ]]; then
    curl -fsSL "$deb_url" -o "${tmp}/fastfetch.deb"
    chmod 644 "${tmp}/fastfetch.deb"
    apt-get install -y "${tmp}/fastfetch.deb"
  else
    log_err "Could not resolve a fastfetch .deb release URL."
  fi
  rm -rf "$tmp"
}
install_fastfetch() {
  log_info "Installing fastfetch (latest GitHub release)..."
  fastfetch_install_latest_deb
  if status_fastfetch; then
    log_ok "fastfetch installed ($(fastfetch --version 2>/dev/null | head -n1))."
  else
    log_err "fastfetch install failed."
  fi
}
update_fastfetch() {
  if ! command -v fastfetch >/dev/null 2>&1; then
    log_warn "fastfetch not installed — run without --update first."
    return
  fi
  local cur latest_tag
  cur=$(fastfetch --version 2>/dev/null | head -n1)
  latest_tag=$(curl -fsSL https://api.github.com/repos/fastfetch-cli/fastfetch/releases/latest 2>/dev/null \
    | grep -Eo '"tag_name": *"[^"]*"' | head -n1 | cut -d'"' -f4)
  if [[ -n "$latest_tag" && "$cur" != *"${latest_tag#v}"* ]]; then
    log_info "Newer fastfetch release available (${latest_tag}, currently: ${cur}) — installing..."
    fastfetch_install_latest_deb
    log_ok "fastfetch updated ($(fastfetch --version 2>/dev/null | head -n1))."
  else
    log_ok "fastfetch already up to date (${cur})."
  fi
}
# ==============================================================================
# COMPONENT: speedtest (official Ookla CLI)
# ==============================================================================
speedtest_bin() {
  if [[ -x /usr/local/bin/speedtest ]]; then
    echo /usr/local/bin/speedtest
    return 0
  fi
  command -v speedtest 2>/dev/null || return 1
}
speedtest_is_ookla() {
  local bin help
  bin=$(speedtest_bin) || return 1
  # --version is just "1.2.0.84" — the Ookla string lives in --help.
  # Capture first: piping into grep -q can SIGPIPE speedtest under pipefail.
  help=$("$bin" --help 2>&1)
  grep -qi "ookla" <<<"$help"
}
speedtest_version_string() {
  local bin
  bin=$(speedtest_bin) || return 1
  "$bin" --version 2>/dev/null | head -n1
}
status_speedtest() {
  speedtest_is_ookla
}
speedtest_latest_tgz_url() {
  local arch
  case "$(uname -m)" in
    x86_64)  arch="linux-x86_64" ;;
    aarch64) arch="linux-aarch64" ;;
    armv7l)  arch="linux-armhf" ;;
    *) return 1 ;;
  esac
  curl -fsSL https://www.speedtest.net/apps/cli 2>/dev/null \
    | grep -Eo "https://install\.speedtest\.net/app/cli/ookla-speedtest-[0-9.]+-${arch}\.tgz" \
    | head -n1
}
install_speedtest_static() {
  local tgz_url tmp
  tgz_url=$(speedtest_latest_tgz_url)
  if [[ -z "$tgz_url" ]]; then
    log_err "Could not find a static speedtest tarball URL for $(uname -m)."
    return
  fi
  tmp=$(mktemp -d)
  log_info "Downloading ${tgz_url}..."
  if curl -fsSL "$tgz_url" -o "${tmp}/speedtest.tgz" && tar -xzf "${tmp}/speedtest.tgz" -C "$tmp" speedtest; then
    install -m 0755 "${tmp}/speedtest" /usr/local/bin/speedtest
  else
    log_err "Static tarball download/extract failed."
  fi
  rm -rf "$tmp"
}
install_speedtest() {
  if command -v speedtest >/dev/null 2>&1 && ! speedtest_is_ookla; then
    log_warn "Found a non-Ookla 'speedtest' (likely speedtest-cli) — removing it first."
    apt-get remove -y speedtest-cli >/dev/null 2>&1 || true
  fi
  install_speedtest_static
  if status_speedtest; then
    log_ok "Ookla Speedtest CLI installed ($(speedtest_version_string))."
  else
    log_err "Ookla speedtest install failed."
  fi
}
update_speedtest() {
  if ! command -v speedtest >/dev/null 2>&1 && [[ ! -x /usr/local/bin/speedtest ]]; then
    log_warn "speedtest not installed — run without --update first."
    return
  fi
  if ! speedtest_is_ookla; then
    log_warn "Installed speedtest is not Ookla — run without --update to replace it."
    return
  fi
  local cur latest_url latest_ver
  cur=$(speedtest_version_string | grep -Eo '[0-9]+(\.[0-9]+)+' | head -n1)
  latest_url=$(speedtest_latest_tgz_url)
  latest_ver=$(echo "$latest_url" | grep -Eo 'speedtest-[0-9.]+' | grep -Eo '[0-9.]+$')
  if [[ -n "$latest_ver" && "$latest_ver" != "$cur" && "$latest_ver" != "${cur}."* && "$cur" != "${latest_ver}."* ]]; then
    log_info "Newer Ookla speedtest available (${latest_ver}, currently ${cur}) — installing..."
    install_speedtest_static
    log_ok "Ookla Speedtest CLI updated ($(speedtest_version_string))."
  else
    log_ok "Ookla speedtest already up to date (${cur:-unknown})."
  fi
}
# ==============================================================================
# BACKUP / RESTORE
# ==============================================================================
script_path() { readlink -f "$0" 2>/dev/null || echo "$0"; }
script_owner_home() {
  local owner home dest
  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    home=$(getent passwd "$SUDO_USER" | cut -d: -f6)
    [[ -n "$home" ]] && echo "$home" && return
  fi
  owner=$(stat -c '%U' "$(script_path)" 2>/dev/null || true)
  if [[ -n "$owner" && "$owner" != "root" ]]; then
    home=$(getent passwd "$owner" | cut -d: -f6)
    [[ -n "$home" ]] && echo "$home" && return
  fi
  echo "/root"
}
backup_dest_dir() {
  if [[ -n "$BACKUP_DIR_ARG" ]]; then
    echo "$BACKUP_DIR_ARG"
    return
  fi
  script_owner_home
}
backup_chown_user() {
  local dest
  dest=$(backup_dest_dir)
  if [[ "$dest" =~ ^/home/([^/]+) ]]; then
    echo "${BASH_REMATCH[1]}"
    return
  fi
  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    echo "$SUDO_USER"
    return
  fi
  local owner
  owner=$(stat -c '%U' "$(script_path)" 2>/dev/null || true)
  if [[ -n "$owner" && "$owner" != "root" ]]; then
    echo "$owner"
    return
  fi
  echo "root"
}
stop_gvm_stack() {
  systemctl stop gsad.service gvmd.service ospd-openvas.service notus-scanner.service >/dev/null 2>&1 || true
}
start_gvm_stack() {
  systemctl start postgresql >/dev/null 2>&1 || true
  systemctl start redis-server@openvas mosquitto notus-scanner ospd-openvas gvmd gsad >/dev/null 2>&1 || true
}
copy_if_exists() {
  local src="$1" dest="$2"
  if [[ -e "$src" ]]; then
    mkdir -p "$(dirname "$dest")"
    cp -a "$src" "$dest"
    return 0
  fi
  return 1
}
do_backup() {
  local dest stamp archive tmp
  dest=$(backup_dest_dir)
  mkdir -p "$dest"
  stamp=$(date +%Y%m%d-%H%M%S)
  archive="${dest}/kali-backup-${stamp}.tar.gz"
  tmp=$(mktemp -d /var/tmp/kali-backup.XXXXXX)
  mkdir -p "$tmp/backup"
  {
    echo "kali-script backup v${SCRIPT_VERSION}"
    echo "created=$(date -Is)"
    echo "host=$(hostname -f 2>/dev/null || hostname)"
    echo "gsad=${GSAD_LISTEN}:${GSAD_PORT}"
  } > "$tmp/backup/MANIFEST.txt"
  copy_if_exists /etc/gvm "$tmp/backup/etc/gvm" && log_info "Added /etc/gvm"
  copy_if_exists /etc/openvas "$tmp/backup/etc/openvas" && log_info "Added /etc/openvas"
  copy_if_exists "$GSAD_OVERRIDE_DIR" "$tmp/backup/etc/systemd/system/gsad.service.d" && log_info "Added gsad drop-in"
  copy_if_exists /etc/cloudflared "$tmp/backup/etc/cloudflared" && log_info "Added /etc/cloudflared"
  copy_if_exists /etc/exim4 "$tmp/backup/etc/exim4" && log_info "Added /etc/exim4"
  copy_if_exists "$EXIM_ALIASES" "$tmp/backup/etc/aliases" && log_info "Added /etc/aliases"
  copy_if_exists "$EXIM_MAILNAME" "$tmp/backup/etc/mailname" && log_info "Added /etc/mailname"
  copy_if_exists "$FEED_CRON_FILE" "$tmp/backup/etc/cron.d/streams-update" && log_info "Added ${FEED_CRON_FILE}"
  if [[ -d /var/lib/gvm/CA ]]; then
    mkdir -p "$tmp/backup/var/lib/gvm"
    cp -a /var/lib/gvm/CA "$tmp/backup/var/lib/gvm/"
    [[ -d /var/lib/gvm/private ]] && cp -a /var/lib/gvm/private "$tmp/backup/var/lib/gvm/"
    log_info "Added GVM CA/private certs"
  fi
  if gvm_db_exists; then
    local pgdump dump_args=()
    pgdump=$(sudo -u postgres mktemp /var/tmp/gvmd.dump.XXXXXX)
    # postgres cannot write into root's 0700 mktemp tree — dump aside on disk, then copy.
    # /tmp is often a small tmpfs on this VM; keep both files on /var/tmp.
    if [[ $BACKUP_FULL -eq 1 ]]; then
      log_info "Dumping FULL gvmd database (includes scan history — this can take a while)..."
    else
      log_info "Dumping gvmd configuration only (excluding results/reports and SCAP/CERT/NVT catalogs)..."
      local t
      while IFS= read -r t; do
        [[ -z "$t" ]] && continue
        dump_args+=(--exclude-table-data="$t")
      done < <(sudo -u postgres psql -d gvmd -Atc \
        "SELECT schemaname || '.' || tablename
           FROM pg_tables
          WHERE schemaname LIKE 'scap%'
             OR schemaname LIKE 'cert%'
             OR (schemaname = 'public' AND tablename ~
                 '^(results|result_|reports|report_|nvts\$|nvt_cves|nvt_severities|nvt_preferences|vt_refs|vt_|cves|cpes|oval|cert_|scap|epss|cpe_)')")
      echo "config-only" > "$tmp/backup/DUMP_MODE.txt"
      printf '%s\n' "${dump_args[@]}" | sed 's/^--exclude-table-data=/skipped data: /' >> "$tmp/backup/DUMP_MODE.txt"
      log_info "Skipping data in ${#dump_args[@]} history/feed tables."
    fi
    if sudo -u postgres pg_dump --format=custom --file="$pgdump" "${dump_args[@]}" gvmd; then
      if cp -a "$pgdump" "$tmp/backup/gvmd.dump"; then
        rm -f "$pgdump"
        log_ok "gvmd database dumped"
      else
        rm -f "$pgdump"
        log_err "Could not copy gvmd dump into the archive staging dir (disk full?)"
        rm -rf "$tmp"
        return 1
      fi
    else
      rm -f "$pgdump"
      log_err "pg_dump gvmd failed"
      rm -rf "$tmp"
      return 1
    fi
  else
    log_warn "No gvmd database — archive will not include scan users/tasks."
  fi
  if [[ ! -d "$tmp/backup/etc/gvm" && ! -f "$tmp/backup/gvmd.dump" && ! -f "$tmp/backup/gvmd.sql" && ! -d "$tmp/backup/etc/cloudflared" ]]; then
    rm -rf "$tmp"
    log_err "Nothing to back up — GVM and cloudflared do not look installed."
    return 1
  fi
  if ! tar -C "$tmp/backup" -czf "$archive" .; then
    rm -rf "$tmp"
    rm -f "$archive"
    log_err "tar failed writing ${archive} (disk full?)"
    return 1
  fi
  chmod 600 "$archive"
  local owner
  owner=$(backup_chown_user)
  if id "$owner" >/dev/null 2>&1; then
    chown "$owner:$owner" "$archive" 2>/dev/null || true
  fi
  rm -rf "$tmp"
  log_ok "Backup written to ${archive}"
  log_info "Contains GVM config, certs, gvmd database, cloudflared connector files."
  log_info "Does NOT contain NVT/notus feeds — re-sync with greenbone-feed-sync if needed."
  log_warn "This archive includes tunnel credentials and the GVM database. Keep it private."
}
runtime_stack_present() {
  dpkg -s gvm >/dev/null 2>&1 && dpkg -s gvmd >/dev/null 2>&1 && command -v gsad >/dev/null 2>&1
}
prompt_fresh_or_restore() {
  if runtime_stack_present; then
    return 0
  fi
  if [[ -n "$RESTORE_FILE" ]]; then
    return 0
  fi
  if [[ $STATUS_ONLY -eq 1 || $UPDATE_MODE -eq 1 || $BACKUP_MODE -eq 1 || $CLEAN_MODE -eq 1 ]]; then
    return 0
  fi
  if [[ $ASSUME_YES -eq 1 ]]; then
    log_info "No GVM runtime and --yes set — fresh install."
    return 0
  fi
  echo
  log_info "This box does not have a GVM / OpenVAS runtime."
  echo "    1) Fresh install"
  echo "    2) Restore from a kali-script backup archive"
  local choice
  read -r -p "    Choose [1/2, default 1]: " choice
  case "${choice:-1}" in
    2|restore|r|R)
      local path home=""
      if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
        home=$(getent passwd "$SUDO_USER" | cut -d: -f6)
      fi
      echo
      read -r -p "    Path to backup archive: " path
      if [[ "$path" == ~/* && -n "$home" ]]; then
        path="${home}/${path#~/}"
      fi
      if [[ ! -f "$path" ]]; then
        log_err "Backup file not found: ${path}"
        exit 1
      fi
      RESTORE_FILE="$path"
      log_info "Will restore from ${RESTORE_FILE}"
      ;;
    1|fresh|f|F|"")
      log_info "Fresh install."
      ;;
    *)
      log_err "Not a choice. Use 1 or 2."
      exit 1
      ;;
  esac
}
bootstrap_stack_for_restore() {
  echo
  log_info "No GVM runtime on this box — installing packages before restore."
  echo
  log_info "=== openvas ==="
  install_openvas
  stop_gvm_stack
  echo
  log_info "=== exim ==="
  install_exim
  echo
  log_info "=== cloudflared ==="
  if ! command -v cloudflared >/dev/null 2>&1; then
    install_cloudflared
  fi
  systemctl stop cloudflared >/dev/null 2>&1 || true
}
do_restore() {
  local archive="$1"
  if [[ ! -f "$archive" ]]; then
    log_err "Backup file not found: ${archive}"
    exit 1
  fi
  if [[ $ASSUME_YES -ne 1 ]]; then
    echo
    log_warn "Restore will overwrite live GVM config, certs, gvmd database, and cloudflared files."
    echo "    Archive: ${archive}"
    local reply
    read -r -p "    Type 'restore' to continue: " reply
    if [[ "$reply" != "restore" ]]; then
      log_err "Aborted."
      exit 1
    fi
  fi
  local tmp
  tmp=$(mktemp -d)
  if ! tar -tzf "$archive" >/dev/null 2>&1; then
    rm -rf "$tmp"
    log_err "Not a readable tar.gz archive: ${archive}"
    exit 1
  fi
  tar -C "$tmp" -xzf "$archive"
  if [[ ! -f "$tmp/MANIFEST.txt" && ! -d "$tmp/etc/gvm" ]]; then
    rm -rf "$tmp"
    log_err "Archive does not look like a kali-script backup."
    exit 1
  fi
  if [[ -f "$tmp/MANIFEST.txt" ]]; then
    log_info "Archive manifest:"
    sed 's/^/    /' "$tmp/MANIFEST.txt"
  fi
  stop_gvm_stack
  systemctl stop cloudflared >/dev/null 2>&1 || true
  if [[ -d "$tmp/etc/gvm" ]]; then
    [[ -d /etc/gvm ]] && cp -a /etc/gvm "/etc/gvm.pre-restore.$(date +%s)"
    rm -rf /etc/gvm
    cp -a "$tmp/etc/gvm" /etc/gvm
    log_ok "Restored /etc/gvm"
  fi
  if [[ -d "$tmp/etc/openvas" ]]; then
    [[ -d /etc/openvas ]] && cp -a /etc/openvas "/etc/openvas.pre-restore.$(date +%s)"
    rm -rf /etc/openvas
    cp -a "$tmp/etc/openvas" /etc/openvas
    log_ok "Restored /etc/openvas"
  fi
  if [[ -d "$tmp/etc/systemd/system/gsad.service.d" ]]; then
    mkdir -p /etc/systemd/system
    [[ -d "$GSAD_OVERRIDE_DIR" ]] && cp -a "$GSAD_OVERRIDE_DIR" "${GSAD_OVERRIDE_DIR}.pre-restore.$(date +%s)"
    rm -rf "$GSAD_OVERRIDE_DIR"
    cp -a "$tmp/etc/systemd/system/gsad.service.d" "$GSAD_OVERRIDE_DIR"
    systemctl daemon-reload
    log_ok "Restored gsad drop-in"
  fi
  if [[ -d "$tmp/etc/cloudflared" ]]; then
    if [[ -d /etc/cloudflared ]]; then
      local cf_aside
      cf_aside="/etc/cloudflared.pre-restore.$(date +%s)"
      mkdir -p "$cf_aside"
      cp -a /etc/cloudflared/. "${cf_aside}/" 2>/dev/null || true
    fi
    mkdir -p /etc/cloudflared
    cp -a "$tmp/etc/cloudflared/." /etc/cloudflared/
    chmod 600 /etc/cloudflared/*.json 2>/dev/null || true
    log_ok "Restored /etc/cloudflared"
  fi
  if [[ -d "$tmp/etc/exim4" ]]; then
    mkdir -p /etc/exim4
    [[ -d /etc/exim4 ]] && cp -a /etc/exim4 "/etc/exim4.pre-restore.$(date +%s)"
    rm -rf /etc/exim4
    cp -a "$tmp/etc/exim4" /etc/exim4
    if getent group Debian-exim >/dev/null 2>&1 && [[ -f /etc/exim4/passwd.client ]]; then
      chown root:Debian-exim /etc/exim4/passwd.client 2>/dev/null || true
      chmod 640 /etc/exim4/passwd.client
    fi
    log_ok "Restored /etc/exim4"
  fi
  if [[ -f "$tmp/etc/aliases" ]]; then
    [[ -f /etc/aliases ]] && cp -a /etc/aliases "/etc/aliases.pre-restore.$(date +%s)"
    cp -a "$tmp/etc/aliases" /etc/aliases
    command -v newaliases >/dev/null 2>&1 && newaliases >/dev/null 2>&1 || true
    log_ok "Restored /etc/aliases"
  fi
  if [[ -f "$tmp/etc/mailname" ]]; then
    cp -a "$tmp/etc/mailname" /etc/mailname
    log_ok "Restored /etc/mailname"
  fi
  if [[ -f "$tmp/etc/cron.d/streams-update" ]]; then
    mkdir -p /etc/cron.d
    cp -a "$tmp/etc/cron.d/streams-update" "$FEED_CRON_FILE"
    chmod 644 "$FEED_CRON_FILE"
    log_ok "Restored ${FEED_CRON_FILE}"
  fi
  if [[ -d "$tmp/etc/exim4" ]] && command -v update-exim4.conf >/dev/null 2>&1; then
    update-exim4.conf
    systemctl restart exim4 >/dev/null 2>&1 || true
  fi
  if [[ -d "$tmp/var/lib/gvm/CA" ]]; then
    mkdir -p /var/lib/gvm
    [[ -d /var/lib/gvm/CA ]] && cp -a /var/lib/gvm/CA "/var/lib/gvm/CA.pre-restore.$(date +%s)"
    rm -rf /var/lib/gvm/CA
    cp -a "$tmp/var/lib/gvm/CA" /var/lib/gvm/CA
    if [[ -d "$tmp/var/lib/gvm/private" ]]; then
      [[ -d /var/lib/gvm/private ]] && cp -a /var/lib/gvm/private "/var/lib/gvm/private.pre-restore.$(date +%s)"
      rm -rf /var/lib/gvm/private
      cp -a "$tmp/var/lib/gvm/private" /var/lib/gvm/private
    fi
    chown -R _gvm:_gvm /var/lib/gvm/CA /var/lib/gvm/private 2>/dev/null || true
    log_ok "Restored GVM certificates"
  fi
  systemctl start postgresql >/dev/null 2>&1 || true
  sleep 1
  if [[ -f "$tmp/gvmd.dump" || -f "$tmp/gvmd.sql" ]]; then
    log_info "Restoring gvmd database..."
    if gvm_db_exists; then
      sudo -u postgres pg_dump --format=custom --file="/var/tmp/gvmd.pre-restore.$(date +%s).dump" gvmd 2>/dev/null || true
      sudo -u postgres dropdb gvmd
    fi
    sudo -u postgres createdb -O _gvm gvmd 2>/dev/null || sudo -u postgres createdb gvmd
    if [[ -f "$tmp/gvmd.dump" ]]; then
      sudo -u postgres pg_restore --no-owner --role=_gvm -d gvmd "$tmp/gvmd.dump" >/dev/null 2>&1 \
        || sudo -u postgres pg_restore -d gvmd "$tmp/gvmd.dump" || log_warn "pg_restore reported errors (often harmless with custom format)."
    else
      sudo -u postgres psql -d gvmd -f "$tmp/gvmd.sql" >/dev/null || log_err "psql restore failed"
    fi
    log_ok "Restored gvmd database"
  fi
  rm -rf "$tmp"
  gvm_migrate_if_needed
  start_gvm_stack
  if [[ -f /etc/cloudflared/config.yml ]]; then
    systemctl enable --now cloudflared >/dev/null 2>&1 || systemctl start cloudflared || true
  fi
  log_ok "Restore complete. Previous live data was copied aside as *.pre-restore.*"
}
# ==============================================================================
# CLEAN
# ==============================================================================
# Every clean_* lister prints one item per line and deletes nothing.
pg_online_main_ver() {
  command -v pg_lsclusters >/dev/null 2>&1 || return 1
  pg_lsclusters -h 2>/dev/null | awk '$3==5432 && $4 ~ /^online/ {print $1; exit}'
}
clean_list_clusters() {
  # Stopped clusters older than the online 5432 cluster — and only when
  # that online cluster actually holds a current gvmd DB with users in it.
  local ov users
  ov=$(pg_online_main_ver) || return 0
  [[ -n "$ov" ]] || return 0
  gvm_db_exists || return 0
  users=$(sudo -u postgres psql -d gvmd -Atc "SELECT count(*) FROM users" 2>/dev/null)
  [[ "${users:-0}" -gt 0 ]] || return 0
  [[ "$(gvm_db_rev)" == "$(gvm_supported_rev)" ]] || return 0
  pg_lsclusters -h 2>/dev/null | awk -v ov="$ov" '$4 !~ /^online/ && ($1+0) < (ov+0) {print $1" "$2}'
}
clean_list_pg_pkgs() {
  # postgresql-VER* packages, only for versions where every cluster is
  # in the stale list (i.e. nothing of that version survives).
  local stale="$1" v total dropping
  for v in $(awk 'NF{print $1}' <<<"$stale" | sort -u); do
    total=$(pg_lsclusters -h 2>/dev/null | awk -v v="$v" '$1==v' | wc -l)
    dropping=$(awk -v v="$v" '$1==v' <<<"$stale" | wc -l)
    (( total == dropping )) || continue
    dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' "postgresql-${v}" "postgresql-${v}-*" "postgresql-client-${v}" 2>/dev/null \
      | awk '$1 ~ /^i/ {print $2}'
  done
}
clean_age_ok() {
  # $1 = epoch seconds; true if older than CLEAN_KEEP_DAYS
  local ts="$1" now
  [[ "$ts" =~ ^[0-9]+$ ]] || return 1
  now=$(date +%s)
  (( now - ts > CLEAN_KEEP_DAYS * 86400 ))
}
clean_list_files() {
  local f ts
  # Dumps written fresh by pg_dump: mtime is trustworthy.
  find /var/tmp -maxdepth 1 -type f \( -name 'gvmd-pre-migrate-*.dump' -o -name 'gvmd.pre-restore.*.dump' \) \
    -mtime +"$CLEAN_KEEP_DAYS" 2>/dev/null
  # cp -a copies keep the source mtime, so age comes from the epoch in the name.
  for f in /etc/*.pre-restore.* /etc/systemd/system/*.pre-restore.* /var/lib/gvm/*.pre-restore.*; do
    [[ -e "$f" ]] || continue
    ts="${f##*.pre-restore.}"
    clean_age_ok "$ts" && echo "$f"
  done
}
clean_list_autoremove() {
  apt-get -s autoremove --purge 2>/dev/null | awk '/^Purg|^Remv/ {print $2}'
}
clean_pending_count() {
  local stale n=0
  stale=$(clean_list_clusters)
  n=$(( n + $(printf '%s' "$stale" | grep -c . ) ))
  n=$(( n + $(clean_list_files | grep -c . ) ))
  n=$(( n + $(clean_list_autoremove | grep -c . ) ))
  echo "$n"
}
clean_hint() {
  local n
  n=$(clean_pending_count)
  if (( n > 0 )); then
    echo
    log_warn "${n} cleanup item(s) pending (old pg cluster / snapshots / apt cruft). Review with: sudo $0 --clean"
  fi
}
do_clean() {
  local stale pkgs files autorm line
  echo
  log_info "=== clean ==="
  stale=$(clean_list_clusters)
  pkgs=$( [[ -n "$stale" ]] && clean_list_pg_pkgs "$stale" )
  files=$(clean_list_files)
  autorm=$(clean_list_autoremove)
  # autoremove may already cover the pg packages; don't list them twice.
  if [[ -n "$pkgs" && -n "$autorm" ]]; then
    autorm=$(grep -vxF -f <(echo "$pkgs") <<<"$autorm" || true)
  fi
  if [[ -z "$stale$pkgs$files$autorm" ]]; then
    log_ok "Nothing to clean."
    apt-get autoclean -qq >/dev/null 2>&1 || true
    return 0
  fi
  echo "    The following will be PERMANENTLY removed:"
  if [[ -n "$stale" ]]; then
    echo "    PostgreSQL clusters (gvmd lives on $(pg_online_main_ver)/main, verified):"
    while read -r line; do echo "      - ${line}  ($(du -sh "/var/lib/postgresql/${line% *}/${line#* }" 2>/dev/null | cut -f1))"; done <<<"$stale"
  fi
  if [[ -n "$pkgs" ]]; then
    echo "    Packages for dropped PostgreSQL versions:"
    sed 's/^/      - /' <<<"$pkgs"
  fi
  if [[ -n "$files" ]]; then
    echo "    Snapshots / pre-restore copies older than ${CLEAN_KEEP_DAYS} days:"
    while read -r line; do echo "      - ${line}  ($(du -sh "$line" 2>/dev/null | cut -f1))"; done <<<"$files"
  fi
  if [[ -n "$autorm" ]]; then
    echo "    apt autoremove --purge:"
    sed 's/^/      - /' <<<"$autorm"
  fi
  if [[ $ASSUME_YES -ne 1 ]]; then
    local reply
    read -r -p "    Type 'clean' to continue: " reply
    if [[ "$reply" != "clean" ]]; then
      log_warn "Clean skipped."
      return 0
    fi
  fi
  if [[ -n "$stale" ]]; then
    while read -r v name; do
      log_info "Dropping PostgreSQL cluster ${v}/${name}..."
      pg_dropcluster --stop "$v" "$name" && log_ok "Dropped ${v}/${name}." || log_err "pg_dropcluster ${v} ${name} failed."
    done <<<"$stale"
  fi
  if [[ -n "$pkgs" ]]; then
    log_info "Purging old PostgreSQL packages..."
    # shellcheck disable=SC2086
    DEBIAN_FRONTEND=noninteractive apt-get purge -y $pkgs >/dev/null && log_ok "Purged: $(echo $pkgs)" || log_err "Package purge failed."
  fi
  if [[ -n "$files" ]]; then
    while read -r line; do
      rm -rf -- "$line" && log_ok "Removed ${line}"
    done <<<"$files"
  fi
  log_info "apt autoremove --purge / autoclean..."
  DEBIAN_FRONTEND=noninteractive apt-get autoremove --purge -y >/dev/null 2>&1 || log_warn "apt autoremove reported errors."
  apt-get autoclean -qq >/dev/null 2>&1 || true
  log_ok "Clean complete."
}
# ==============================================================================
# STATUS REPORT / MAIN
# ==============================================================================
print_status_report() {
  echo
  log_info "Component status:"
  local c
  for c in "${ALL_COMPONENTS[@]}"; do
    component_selected "$c" || continue
    if "status_${c}" >/dev/null 2>&1; then
      log_ok "$c"
    else
      log_warn "$c — not configured / needs attention"
    fi
  done
  local n
  n=$(clean_pending_count)
  (( n > 0 )) && log_warn "cleanup — ${n} item(s) pending, run --clean"
  echo
}
check_os
prompt_fresh_or_restore
if [[ $STATUS_ONLY -eq 1 ]]; then
  print_status_report
  exit 0
fi
if [[ -n "$RESTORE_FILE" ]]; then
  if [[ $BACKUP_MODE -eq 1 || $UPDATE_MODE -eq 1 || $CLEAN_MODE -eq 1 ]]; then
    log_err "Cannot combine --restore with --backup, --update or --clean."
    exit 1
  fi
  if [[ "$RESTORE_FILE" == ~/* && -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    home=$(getent passwd "$SUDO_USER" | cut -d: -f6)
    RESTORE_FILE="${home}/${RESTORE_FILE#~/}"
  fi
  if ! runtime_stack_present; then
    bootstrap_stack_for_restore
  else
    log_info "GVM runtime already present — restore only."
  fi
  do_restore "$RESTORE_FILE"
  echo
  print_status_report
  log_ok "Done. (Kali Script v${SCRIPT_VERSION})"
  exit 0
fi
if [[ $BACKUP_MODE -eq 1 && $CLEAN_MODE -eq 1 ]]; then
  log_err "Cannot combine --backup with --clean."
  exit 1
fi
if [[ $CLEAN_MODE -eq 1 && $UPDATE_MODE -ne 1 ]]; then
  do_clean
  echo
  log_ok "Done. (Kali Script v${SCRIPT_VERSION})"
  exit 0
fi
if [[ $BACKUP_MODE -eq 1 ]]; then
  do_backup || exit 1
  echo
  log_ok "Done. (Kali Script v${SCRIPT_VERSION})"
  exit 0
fi
for c in "${ALL_COMPONENTS[@]}"; do
  component_selected "$c" || continue
  if [[ $UPDATE_MODE -eq 1 ]]; then
    if ! component_updatable "$c"; then
      if [[ -n "$ONLY_LIST" ]]; then
        echo
        log_info "=== ${c} (update) ==="
        log_warn "${c} has no versioned artifact — nothing to update."
      fi
      continue
    fi
    echo
    log_info "=== ${c} (update) ==="
    "update_${c}"
  else
    echo
    log_info "=== ${c} ==="
    if "status_${c}"; then
      log_ok "${c} already configured correctly — nothing to do."
    else
      "install_${c}"
    fi
  fi
done
if [[ $CLEAN_MODE -eq 1 ]]; then
  do_clean
elif [[ $UPDATE_MODE -eq 1 ]]; then
  clean_hint
fi
if [[ $UPDATE_MODE -eq 1 ]]; then
  echo
  log_ok "Update pass complete. (Kali Script v${SCRIPT_VERSION})"
else
  print_status_report
  log_ok "Done. (Kali Script v${SCRIPT_VERSION})"
fi
