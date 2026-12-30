#!/usr/bin/env bash
# ==============================================================
# kali-openvas.sh - GVM (OpenVAS) install, repair and backup (Kali)
# Edge Integrated - Edge Tools
#
# Usage:
#   sudo ./kali-openvas.sh
#   sudo ./kali-openvas.sh --status
#   sudo ./kali-openvas.sh --update --only speedtest
#   sudo ./kali-openvas.sh --backup
#   sudo ./kali-openvas.sh --restore ~/kali-backup-20260911-193000.tar.gz
#
# Options (all optional):
#   --status          Print status of all components and exit
#   --update          Version-only update pass (no config repair,
#                     no feed sync)
#   --backup          Config-only archive (GVM settings + tunnel;
#                     no scan history)
#   --backup-full     Same archive plus full gvmd dump
#                     (reports/results)
#   --restore FILE    Restore from a --backup archive
#   --backup-dir DIR  Override where --backup writes the archive
#   --clean           Remove stale pg clusters, old snapshots, apt
#                     cruft
#   --only LIST       Only act on LIST
#   --skip LIST       Act on all except LIST
#   -y, --yes         Don't pause before gvm-setup / restore /
#                     clean confirm
#   -h, --help        Show usage
#
# Notes:
#   LIST is comma-separated: openvas, exim, cloudflared,
#   fastfetch, speedtest.
#
#   Idempotent install/repair for a Kali box whose job is GVM
#   (OpenVAS) behind a locally-managed cloudflared tunnel. Must
#   run as root (re-runs itself with sudo). Built against Kali
#   2026.3 rolling, amd64, GVM 25.04.x stack as shipped by
#   kali-rolling.
#
#   openvas: apt-installs the `gvm` metapackage, enables the units
#   this box needs (postgresql, redis-server@openvas, mosquitto,
#   notus-scanner, ospd-openvas, gvmd, gsad), and applies the gsad
#   drop-in that binds 0.0.0.0:443 (the tunnel target; change
#   GSAD_LISTEN / GSAD_PORT if it moves). Runs `gvm-setup` ONLY
#   when the gvmd database does not exist. Never resets the admin
#   password. Never calls `gvm-setup -h`: that flag is not help,
#   it starts a real feed sync.
#
#   cloudflared: installs/upgrades from Cloudflare's official apt
#   repo. Leaves /etc/cloudflared/config.yml and credential JSON
#   alone. Enables cloudflared.service if a config.yml already
#   exists.
#
#   fastfetch: latest GitHub linux-amd64 .deb.
#
#   speedtest: official Ookla static binary in
#   /usr/local/bin/speedtest. Removes the Debian `speedtest-cli`
#   impostor.
#
#   exim: Debian exim4 satellite via Amazon SES. Hides the local
#   mailname behind edgeintegrated.net. Does not invent the SES
#   SMTP password; writes /etc/exim4/passwd.client only when
#   EXIM_SMTP_USER + EXIM_SMTP_PASSWORD are set, and never
#   overwrites it once it has a real credential line. --update
#   reapplies the satellite template if it drifted.
#
#   Feed sync is NOT part of --update or a normal run. Feeds are
#   left to /etc/cron.d/streams-update (Wednesday 00:00 as _gvm).
#   `gvm-setup` on a missing DB will still sync feeds, and that is
#   slow on purpose. Cron stdout is mailed as
#   _gvm@kali.edge.local, rewritten by exim to
#   _gvm@edgeintegrated.net, and handed to SES. No MAILTO= line on
#   purpose.
#
#   --backup writes kali-backup-YYYYMMDD-HHMMSS.tar.gz (mode 0600)
#   into the home directory of the user who ran sudo or owns this
#   script. It holds /etc/gvm, /etc/openvas, the gsad drop-in, GVM
#   CA/private certs, a pg_dump of the gvmd database (users,
#   tasks, configs), /etc/cloudflared, exim4 and the feed cron.
#   Feeds are NOT included; they are large and regenerated with
#   greenbone-feed-sync. It contains tunnel credentials and the
#   GVM database, so treat it like a secret.
#
#   --restore unpacks over the live paths, stops gvmd/gsad while
#   it writes, restores the database, then starts the stack again.
#   Type "restore" unless -y. On a bare box it installs the
#   packages first. An interactive run on a bare box asks Fresh
#   install or Restore from backup.
#
# Changelog:
#   2.3 - House style: standard header, DarkCyan bars with a Cyan
#         title. --restore keeps the current scan database if it
#         cannot save a copy first, and puts it back if the backup
#         turns out to be damaged. It used to report success and
#         leave the database empty. Options are kept when the
#         script re-runs itself with sudo (--status without sudo
#         ran a full install). ~/ and /root paths work for
#         --restore. A failed Cloudflare key download is retried
#         on the next run
#   2.2 - Fixed intermittent "Installed speedtest is not Ookla".
#         grep -q quit on the first match, speedtest died of
#         SIGPIPE, and pipefail turned the match into a failure.
#   2.1 - --clean. Lists, confirms (type "clean" unless -y), then
#         removes: stopped PostgreSQL clusters older than the
#         online one holding gvmd, their now-unused postgresql-VER
#         packages, gvmd pre-migrate/pre-restore dumps and
#         *.pre-restore.* copies older than CLEAN_KEEP_DAYS, apt
#         autoremove --purge, apt autoclean. --update and normal
#         runs only report pending cleanup; they never delete.
#         Fixed --restore's cloudflared pre-restore copy (two
#         different timestamps; always created even on a bare
#         box).
#   2.0 - gvmd schema migration. After a GVM package upgrade
#         (--update), a normal run, or a restore, the script
#         compares the gvmd DB revision with what the installed
#         gvmd supports. If it is behind, it stops gvmd, snapshots
#         the DB to /var/tmp (0600), runs `gvmd --migrate` as
#         _gvm, and waits for /run/gvmd/gvmd.sock. Refuses to
#         migrate if the gvmd DB is not on the online PostgreSQL
#         cluster (stranded pg major upgrade).
#   1.9 - Config-only --backup also strips scap2.* (post-upgrade
#         duplicate SCAP schema) and any scap*/cert* schema.
#   1.8 - Config-only --backup also strips scap.* / cert.* and the
#         remaining public NVT/result catalog tables.
#         nvt_selectors (scan configs) stay. Use --backup-full for
#         scan history.
#   1.7 - --backup stages on /var/tmp (not tmpfs /tmp) and fails
#         if the dump copy or tar runs out of space instead of
#         claiming success.
#   1.6 - Fresh-box / repair support for
#         /etc/cron.d/streams-update and the exim4 SES satellite.
#         exim is a real --update target. No backup cron. MAILTO
#         left unset so cron still mails _gvm.
#   1.5 - --update no longer runs greenbone-feed-sync. Feeds are
#         owned by the weekly schedule; this pass only upgrades
#         packages.
#   1.4 - --backup is config-only by default: pg_dump excludes
#         data in results/reports/NVT/SCAP tables (the multi-GB
#         history). Use --backup-full to include scan history.
#         Dump still writes via a postgres-owned temp file.
#   1.3 - --backup pg_dump writes to a postgres-owned temp file
#         first. mktemp's 0700 dir is root-only, so `sudo -u
#         postgres pg_dump --file=$tmp/...` failed with Permission
#         denied.
#   1.2 - Interactive run on a bare box asks Fresh install vs
#         Restore from backup (skipped with -y or when --restore
#         is already set).
#   1.1 - --backup / --restore / --backup-dir. Archive lands in
#         the script owner's home. Includes GVM config, certs,
#         gvmd pg_dump, and cloudflared connector files. Not the
#         feeds.
#   1.0 - Initial release from live recon of the existing Kali GVM
#         VM.
# ==============================================================

set -uo pipefail

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="2.3"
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
CLEAN_KEEP_DAYS=7          # --clean removes snapshots older than this
GVM_UNITS=(redis-server@openvas mosquitto notus-scanner ospd-openvas gvmd gsad)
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

# ---- Options -------------------------------------------------
STATUS_ONLY=0
UPDATE_MODE=0
BACKUP_MODE=0
BACKUP_FULL=0
RESTORE_FILE=""
BACKUP_DIR_ARG=""
CLEAN_MODE=0
ASSUME_YES=0
ONLY_LIST=""
SKIP_LIST=""

# ---- Usage ---------------------------------------------------
usage() {
  cat <<EOF
Kali OpenVAS (v${SCRIPT_VERSION})
Installs/repairs: openvas (gvm stack + units + gsad :${GSAD_PORT}
+ Wednesday feed cron), exim4 SES satellite (${MAIL_PUBLIC_DOMAIN}),
cloudflared (official apt, existing tunnel config left alone),
fastfetch (latest GitHub .deb), Ookla speedtest (static binary).
Idempotent - safe to re-run.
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
  sudo ./kali-openvas.sh
  sudo ./kali-openvas.sh --status
  sudo ./kali-openvas.sh --update
  sudo ./kali-openvas.sh --update --only speedtest
  sudo ./kali-openvas.sh --only cloudflared,fastfetch
  sudo ./kali-openvas.sh --skip openvas
  sudo ./kali-openvas.sh --backup
  sudo ./kali-openvas.sh --clean
  sudo ./kali-openvas.sh --update --clean
  sudo ./kali-openvas.sh --restore /home/you/kali-backup-20260911-193000.tar.gz
EOF
}
# Kept for the sudo re-run below, since the loop uses them up
ORIG_ARGS=("$@")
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
    *) err "Unknown argument: $1"; usage; exit 1 ;;
  esac
done

# ---- Helpers -------------------------------------------------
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
  info "Re-running with sudo..."
  exec sudo -E bash "$0" ${ORIG_ARGS[@]+"${ORIG_ARGS[@]}"}
fi
check_os() {
  if [[ -r /etc/os-release ]]; then
    . /etc/os-release
    if [[ "${ID:-}" != "kali" ]]; then
      warn "This doesn't look like Kali (ID=${ID:-unknown}). Continuing anyway."
    fi
  else
    warn "Could not read /etc/os-release; skipping OS check."
  fi
}
apt_updated=0
ensure_apt_updated() {
  if [[ $apt_updated -eq 0 ]]; then
    info "Running apt-get update..."
    apt-get update -qq && apt_updated=1
  fi
}
unit_active() { systemctl is-active --quiet "$1"; }
unit_enabled() { systemctl is-enabled --quiet "$1"; }

# ---- Component: openvas --------------------------------------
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
  warn "More than one PostgreSQL cluster present:"
  pg_lsclusters | sed 's/^/    /'
  if ! gvm_db_exists; then
    err "No gvmd database on the online cluster - looks like a stranded pg major upgrade."
    err "Move it with pg_upgradecluster (or restore a backup) before re-running. Not migrating."
    return 1
  fi
  warn "gvmd DB is on the online cluster. Old cluster(s) can go: run with --clean."
  return 0
}
gvm_migrate_if_needed() {
  gvm_db_exists || return 0
  gvm_pg_cluster_check || return 1
  local have want dump
  have=$(gvm_db_rev)
  want=$(gvm_supported_rev)
  if [[ -n "$have" && -n "$want" && "$have" == "$want" ]]; then
    ok "gvmd database schema current (rev ${have})."
    return 0
  fi
  warn "gvmd DB rev ${have:-?}, gvmd wants ${want:-?} - migrating."
  systemctl stop gvmd >/dev/null 2>&1 || true
  dump="/var/tmp/gvmd-pre-migrate-rev${have:-unknown}-$(date +%Y%m%d-%H%M%S).dump"
  info "Snapshotting gvmd to ${dump}..."
  if ! sudo -u postgres sh -c "umask 077; pg_dump --format=custom --file='${dump}' gvmd"; then
    rm -f "$dump"
    err "Pre-migrate pg_dump failed (disk full?) - not migrating."
    return 1
  fi
  info "Running gvmd --migrate (can take a while)..."
  if ! runuser -u _gvm -- gvmd --migrate; then
    err "gvmd --migrate failed. Snapshot kept at ${dump}. See /var/log/gvm/gvmd.log"
    return 1
  fi
  ok "gvmd migrated to rev $(gvm_db_rev). Snapshot kept at ${dump} - delete once happy."
  systemctl start gvmd >/dev/null 2>&1 || true
  info "Waiting for /run/gvmd/gvmd.sock..."
  if gvm_wait_socket; then
    systemctl restart gsad >/dev/null 2>&1 || true
    ok "gvmd is accepting connections."
  else
    warn "gvmd socket not up after 3 min - it may still be rebuilding. Watch /var/log/gvm/gvmd.log"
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
    ok "Feed cron already in place (${FEED_CRON_FILE})."
    return 0
  fi
  info "Writing ${FEED_CRON_FILE} (Wed 00:00 as ${FEED_CRON_USER})..."
  cat > "$FEED_CRON_FILE" <<EOF
# Managed by kali-openvas.sh v${SCRIPT_VERSION}
# Weekly Greenbone community feed sync. Cron mails stdout to ${FEED_CRON_USER}.
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
${desired}
EOF
  chmod 644 "$FEED_CRON_FILE"
  ok "Feed cron installed."
}
install_openvas() {
  ensure_apt_updated
  info "Installing GVM metapackage and stack..."
  DEBIAN_FRONTEND=noninteractive apt-get install -y "${GVM_PKGS[@]}" postgresql
  info "Enabling GVM runtime units..."
  systemctl enable --now postgresql >/dev/null 2>&1 || systemctl start postgresql >/dev/null 2>&1 || true
  systemctl enable --now redis-server@openvas >/dev/null 2>&1 || true
  systemctl enable --now mosquitto >/dev/null 2>&1 || true
  systemctl enable --now notus-scanner >/dev/null 2>&1 || true
  systemctl enable --now ospd-openvas gvmd gsad >/dev/null 2>&1 || true
  info "Writing gsad listen override (${GSAD_LISTEN}:${GSAD_PORT})..."
  mkdir -p "$GSAD_OVERRIDE_DIR"
  cat > "$GSAD_OVERRIDE" <<EOF
[Service]
ExecStart=
ExecStart=/usr/sbin/gsad --foreground --listen ${GSAD_LISTEN} --port ${GSAD_PORT}
EOF
  systemctl daemon-reload
  systemctl restart gsad
  if gvm_db_exists; then
    ok "gvmd database already exists - not running gvm-setup (would start a feed sync and can reset nothing useful)."
  else
    warn "gvmd database missing. gvm-setup will create it, generate an admin password, and sync feeds."
    warn "That can take a long time. Save the printed admin password."
    if [[ $ASSUME_YES -ne 1 ]]; then
      read -r -p "Press Enter to run gvm-setup, or Ctrl+C to skip... "
    fi
    gvm-setup
  fi
  ensure_feed_cron
  gvm_migrate_if_needed
  systemctl restart ospd-openvas gvmd gsad >/dev/null 2>&1 || true
  sleep 2
  if status_openvas; then
    ok "OpenVAS/GVM configured (gsad on ${GSAD_LISTEN}:${GSAD_PORT})."
  else
    err "OpenVAS/GVM did not verify cleanly."
    err "Useful: systemctl status gvmd gsad ospd-openvas redis-server@openvas"
    err "        gvm-check-setup   (slow; do not run gvm-setup -h)"
  fi
}
update_openvas() {
  if ! dpkg -s gvm >/dev/null 2>&1; then
    warn "GVM not installed - run without --update first."
    return
  fi
  local before after
  before=$(dpkg-query -W -f='${Package}=${Version}\n' "${GVM_PKGS[@]}" 2>/dev/null | sort | sha256sum | awk '{print $1}')
  info "Checking for newer GVM packages..."
  apt-get update -qq >/dev/null
  DEBIAN_FRONTEND=noninteractive apt-get install --only-upgrade -y "${GVM_PKGS[@]}" >/dev/null
  after=$(dpkg-query -W -f='${Package}=${Version}\n' "${GVM_PKGS[@]}" 2>/dev/null | sort | sha256sum | awk '{print $1}')
  if [[ "$before" != "$after" ]]; then
    info "GVM packages upgraded - checking gvmd schema before restart..."
    systemctl stop gvmd >/dev/null 2>&1 || true
    gvm_migrate_if_needed
    systemctl restart ospd-openvas notus-scanner gvmd gsad >/dev/null 2>&1 || true
    ok "GVM packages updated."
  else
    ok "GVM packages already at latest apt candidate."
    gvm_migrate_if_needed
  fi
  ensure_feed_cron
}

# ---- Component: exim (SES satellite) -------------------------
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
# Managed by kali-openvas.sh v${SCRIPT_VERSION}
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
    info "Writing ${EXIM_PASSWD_CLIENT} from EXIM_SMTP_USER."
    cat > "$EXIM_PASSWD_CLIENT" <<EOF
# Managed by kali-openvas.sh v${SCRIPT_VERSION}
# SES SMTP credentials. Mode 640, group Debian-exim.
*:${EXIM_SMTP_USER}:${EXIM_SMTP_PASSWORD}
EOF
  elif [[ ! -f "$EXIM_PASSWD_CLIENT" ]]; then
    warn "No ${EXIM_PASSWD_CLIENT}. Writing a stub - fill in SES SMTP user/password."
    cat > "$EXIM_PASSWD_CLIENT" <<EOF
# Managed by kali-openvas.sh v${SCRIPT_VERSION}
# SES client auth for ${MAIL_SMARTHOST}
# Format: *:SMTP_USERNAME:SMTP_PASSWORD
# Or set EXIM_SMTP_USER / EXIM_SMTP_PASSWORD and re-run.
#*:AKIA...:replace-me
EOF
  else
    warn "${EXIM_PASSWD_CLIENT} has no usable credential line."
    warn "Add '*:USER:PASS' or re-run with EXIM_SMTP_USER and EXIM_SMTP_PASSWORD."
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
  systemctl restart exim4 >/dev/null 2>&1 || systemctl start exim4 || err "exim4 failed to start."
}
install_exim() {
  ensure_apt_updated
  info "Installing exim4 satellite stack..."
  DEBIAN_FRONTEND=noninteractive apt-get install -y "${EXIM_PKGS[@]}"
  write_exim_satellite_conf
  ensure_root_alias
  ensure_exim_passwd_client
  reload_exim
  if status_exim; then
    ok "exim4 satellite ready (${MAIL_LOCAL_NAME} -> ${MAIL_PUBLIC_DOMAIN} via SES)."
  else
    warn "exim4 installed but status is incomplete."
    if ! exim_passwd_has_secret; then
      warn "SES auth is missing - cron mail will not leave the box until ${EXIM_PASSWD_CLIENT} is filled in."
    else
      err "exim4 did not verify cleanly. Check: systemctl status exim4"
    fi
  fi
}
update_exim() {
  if ! dpkg -s exim4 >/dev/null 2>&1; then
    warn "exim4 not installed - run without --update first."
    return
  fi
  local before after
  before=$(dpkg-query -W -f='${Package}=${Version}\n' "${EXIM_PKGS[@]}" 2>/dev/null | sort | sha256sum | awk '{print $1}')
  info "Checking for newer exim4 packages..."
  apt-get update -qq >/dev/null
  DEBIAN_FRONTEND=noninteractive apt-get install --only-upgrade -y "${EXIM_PKGS[@]}" >/dev/null
  after=$(dpkg-query -W -f='${Package}=${Version}\n' "${EXIM_PKGS[@]}" 2>/dev/null | sort | sha256sum | awk '{print $1}')
  if [[ "$before" != "$after" ]]; then
    ok "exim4 packages updated."
  else
    ok "exim4 packages already at latest apt candidate."
  fi
  if ! exim_conf_matches; then
    info "exim satellite template drifted - rewriting ${EXIM_CONF}."
    write_exim_satellite_conf
    reload_exim
  fi
  ensure_root_alias
  if ! exim_passwd_has_secret; then
    ensure_exim_passwd_client
    warn "SES client auth still missing in ${EXIM_PASSWD_CLIENT}."
  fi
  if ! unit_active exim4; then
    warn "exim4 is not active - starting..."
    systemctl start exim4 || err "exim4.service failed to start."
  fi
}

# ---- Component: cloudflared ----------------------------------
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
  if [[ ! -s "$CF_KEYRING" ]]; then
    info "Installing Cloudflare apt signing key..."
    if curl -fsSL https://pkg.cloudflare.com/cloudflare-main.gpg -o "${CF_KEYRING}.new"; then
      mv -f "${CF_KEYRING}.new" "$CF_KEYRING"
      chmod 644 "$CF_KEYRING"
    else
      rm -f "${CF_KEYRING}.new"
      err "Could not download the Cloudflare signing key."
    fi
  fi
  if [[ ! -f "$CF_LIST" ]]; then
    info "Adding Cloudflare cloudflared apt repo..."
    echo "deb [signed-by=${CF_KEYRING}] https://pkg.cloudflare.com/cloudflared any main" > "$CF_LIST"
    apt_updated=0
  fi
}
install_cloudflared() {
  install_cloudflare_apt_repo
  ensure_apt_updated
  if ! command -v cloudflared >/dev/null 2>&1; then
    info "Installing cloudflared..."
    DEBIAN_FRONTEND=noninteractive apt-get install -y cloudflared
  else
    info "cloudflared binary present - ensuring it is apt-tracked..."
    DEBIAN_FRONTEND=noninteractive apt-get install -y cloudflared >/dev/null || true
  fi
  if [[ -f "$CF_CONFIG" ]]; then
    info "Existing ${CF_CONFIG} left untouched."
    systemctl enable --now cloudflared >/dev/null 2>&1 || true
    if ! unit_active cloudflared; then
      warn "cloudflared config exists but service is not active - starting..."
      systemctl start cloudflared || err "cloudflared.service failed to start."
    fi
  else
    warn "No ${CF_CONFIG}. Binary is installed; tunnel is NOT created."
    warn "This script will not run 'cloudflared tunnel login' or write credentials."
    warn "Drop a config.yml + credentials JSON in /etc/cloudflared and re-run."
  fi
  if status_cloudflared; then
    ok "cloudflared installed and running ($(cloudflared --version 2>/dev/null | head -n1))."
  else
    if command -v cloudflared >/dev/null && [[ -f "$CF_CONFIG" ]]; then
      err "cloudflared present but status check failed - systemctl status cloudflared"
    else
      warn "cloudflared package installed; tunnel config still missing (expected on a brand-new box)."
    fi
  fi
}
update_cloudflared() {
  if ! command -v cloudflared >/dev/null 2>&1; then
    warn "cloudflared not installed - run without --update first."
    return
  fi
  install_cloudflare_apt_repo
  local before after
  before=$(cloudflared --version 2>/dev/null | head -n1)
  apt-get update -qq >/dev/null
  DEBIAN_FRONTEND=noninteractive apt-get install --only-upgrade -y cloudflared >/dev/null
  after=$(cloudflared --version 2>/dev/null | head -n1)
  if [[ "$before" != "$after" ]]; then
    info "cloudflared upgraded - restarting service (config untouched)..."
    systemctl restart cloudflared
    ok "cloudflared updated (${after})."
  else
    ok "cloudflared already at latest (${after})."
  fi
}

# ---- Component: fastfetch ------------------------------------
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
    err "Could not resolve a fastfetch .deb release URL."
  fi
  rm -rf "$tmp"
}
install_fastfetch() {
  info "Installing fastfetch (latest GitHub release)..."
  fastfetch_install_latest_deb
  if status_fastfetch; then
    ok "fastfetch installed ($(fastfetch --version 2>/dev/null | head -n1))."
  else
    err "fastfetch install failed."
  fi
}
update_fastfetch() {
  if ! command -v fastfetch >/dev/null 2>&1; then
    warn "fastfetch not installed - run without --update first."
    return
  fi
  local cur latest_tag
  cur=$(fastfetch --version 2>/dev/null | head -n1)
  latest_tag=$(curl -fsSL https://api.github.com/repos/fastfetch-cli/fastfetch/releases/latest 2>/dev/null \
    | grep -Eo '"tag_name": *"[^"]*"' | head -n1 | cut -d'"' -f4)
  if [[ -n "$latest_tag" && "$cur" != *"${latest_tag#v}"* ]]; then
    info "Newer fastfetch release available (${latest_tag}, currently: ${cur}) - installing..."
    fastfetch_install_latest_deb
    ok "fastfetch updated ($(fastfetch --version 2>/dev/null | head -n1))."
  else
    ok "fastfetch already up to date (${cur})."
  fi
}

# ---- Component: speedtest (official Ookla CLI) ---------------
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
  # --version is just "1.2.0.84" - the Ookla string lives in --help.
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
    err "Could not find a static speedtest tarball URL for $(uname -m)."
    return 1
  fi
  tmp=$(mktemp -d)
  info "Downloading ${tgz_url}..."
  if curl -fsSL "$tgz_url" -o "${tmp}/speedtest.tgz" && tar -xzf "${tmp}/speedtest.tgz" -C "$tmp" speedtest; then
    install -m 0755 "${tmp}/speedtest" /usr/local/bin/speedtest
  else
    err "Static tarball download/extract failed."
    rm -rf "$tmp"
    return 1
  fi
  rm -rf "$tmp"
}
install_speedtest() {
  if command -v speedtest >/dev/null 2>&1 && ! speedtest_is_ookla; then
    warn "Found a non-Ookla 'speedtest' (likely speedtest-cli) - removing it first."
    apt-get remove -y speedtest-cli >/dev/null 2>&1 || true
  fi
  install_speedtest_static
  if status_speedtest; then
    ok "Ookla Speedtest CLI installed ($(speedtest_version_string))."
  else
    err "Ookla speedtest install failed."
  fi
}
update_speedtest() {
  if ! command -v speedtest >/dev/null 2>&1 && [[ ! -x /usr/local/bin/speedtest ]]; then
    warn "speedtest not installed - run without --update first."
    return
  fi
  if ! speedtest_is_ookla; then
    warn "Installed speedtest is not Ookla - run without --update to replace it."
    return
  fi
  local cur latest_url latest_ver
  cur=$(speedtest_version_string | grep -Eo '[0-9]+(\.[0-9]+)+' | head -n1)
  latest_url=$(speedtest_latest_tgz_url)
  latest_ver=$(echo "$latest_url" | grep -Eo 'speedtest-[0-9.]+' | grep -Eo '[0-9.]+$')
  if [[ -n "$latest_ver" && "$latest_ver" != "$cur" && "$latest_ver" != "${cur}."* && "$cur" != "${latest_ver}."* ]]; then
    info "Newer Ookla speedtest available (${latest_ver}, currently ${cur}) - installing..."
    if install_speedtest_static; then
      ok "Ookla Speedtest CLI updated ($(speedtest_version_string))."
    fi
  else
    ok "Ookla speedtest already up to date (${cur:-unknown})."
  fi
}

# ---- Backup / restore ----------------------------------------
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
    echo "kali-openvas backup v${SCRIPT_VERSION}"
    echo "created=$(date -Is)"
    echo "host=$(hostname -f 2>/dev/null || hostname)"
    echo "gsad=${GSAD_LISTEN}:${GSAD_PORT}"
  } > "$tmp/backup/MANIFEST.txt"
  copy_if_exists /etc/gvm "$tmp/backup/etc/gvm" && info "Added /etc/gvm"
  copy_if_exists /etc/openvas "$tmp/backup/etc/openvas" && info "Added /etc/openvas"
  copy_if_exists "$GSAD_OVERRIDE_DIR" "$tmp/backup/etc/systemd/system/gsad.service.d" && info "Added gsad drop-in"
  copy_if_exists /etc/cloudflared "$tmp/backup/etc/cloudflared" && info "Added /etc/cloudflared"
  copy_if_exists /etc/exim4 "$tmp/backup/etc/exim4" && info "Added /etc/exim4"
  copy_if_exists "$EXIM_ALIASES" "$tmp/backup/etc/aliases" && info "Added /etc/aliases"
  copy_if_exists "$EXIM_MAILNAME" "$tmp/backup/etc/mailname" && info "Added /etc/mailname"
  copy_if_exists "$FEED_CRON_FILE" "$tmp/backup/etc/cron.d/streams-update" && info "Added ${FEED_CRON_FILE}"
  if [[ -d /var/lib/gvm/CA ]]; then
    mkdir -p "$tmp/backup/var/lib/gvm"
    cp -a /var/lib/gvm/CA "$tmp/backup/var/lib/gvm/"
    [[ -d /var/lib/gvm/private ]] && cp -a /var/lib/gvm/private "$tmp/backup/var/lib/gvm/"
    info "Added GVM CA/private certs"
  fi
  if gvm_db_exists; then
    local pgdump dump_args=()
    pgdump=$(sudo -u postgres mktemp /var/tmp/gvmd.dump.XXXXXX)
    # postgres cannot write into root's 0700 mktemp tree - dump aside on disk, then copy.
    # /tmp is often a small tmpfs on this VM; keep both files on /var/tmp.
    if [[ $BACKUP_FULL -eq 1 ]]; then
      info "Dumping FULL gvmd database (includes scan history - this can take a while)..."
    else
      info "Dumping gvmd configuration only (excluding results/reports and SCAP/CERT/NVT catalogs)..."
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
      info "Skipping data in ${#dump_args[@]} history/feed tables."
    fi
    if sudo -u postgres pg_dump --format=custom --file="$pgdump" "${dump_args[@]}" gvmd; then
      if cp -a "$pgdump" "$tmp/backup/gvmd.dump"; then
        rm -f "$pgdump"
        ok "gvmd database dumped"
      else
        rm -f "$pgdump"
        err "Could not copy gvmd dump into the archive staging dir (disk full?)"
        rm -rf "$tmp"
        return 1
      fi
    else
      rm -f "$pgdump"
      err "pg_dump gvmd failed"
      rm -rf "$tmp"
      return 1
    fi
  else
    warn "No gvmd database - archive will not include scan users/tasks."
  fi
  if [[ ! -d "$tmp/backup/etc/gvm" && ! -f "$tmp/backup/gvmd.dump" && ! -f "$tmp/backup/gvmd.sql" && ! -d "$tmp/backup/etc/cloudflared" ]]; then
    rm -rf "$tmp"
    err "Nothing to back up - GVM and cloudflared do not look installed."
    return 1
  fi
  if ! (umask 077; tar -C "$tmp/backup" -czf "$archive" .); then
    rm -rf "$tmp"
    rm -f "$archive"
    err "tar failed writing ${archive} (disk full?)"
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
  info "Contains GVM config, certs, gvmd database, cloudflared connector files."
  info "Does NOT contain NVT/notus feeds - re-sync with greenbone-feed-sync if needed."
  warn "This archive includes tunnel credentials and the GVM database. Keep it private."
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
    info "No GVM runtime and --yes set - fresh install."
    return 0
  fi
  echo
  info "This box does not have a GVM / OpenVAS runtime."
  echo "1) Fresh install"
  echo "2) Restore from a backup archive"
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
bootstrap_stack_for_restore() {
  echo
  info "No GVM runtime on this box - installing packages before restore."
  header "openvas"
  install_openvas
  stop_gvm_stack
  header "exim"
  install_exim
  header "cloudflared"
  if ! command -v cloudflared >/dev/null 2>&1; then
    install_cloudflared
  fi
  systemctl stop cloudflared >/dev/null 2>&1 || true
}
gvm_user_count() {
  sudo -u postgres psql -d gvmd -Atc "SELECT count(*) FROM users" 2>/dev/null
}
gvm_create_db() {
  sudo -u postgres createdb -O _gvm gvmd 2>/dev/null || sudo -u postgres createdb gvmd
}
# load_gvmd_dump FILE   Root opens the file and pg_restore reads it from stdin,
# so it works whatever the permissions on root's temp folder are. Restoring as
# the admin keeps the _gvm owners and lets extensions be created
load_gvmd_dump() {
  sudo -u postgres pg_restore -d gvmd < "$1" \
    || warn "pg_restore reported errors (often harmless with custom format)."
}
# restore_gvmd_db DIR   Replaces the live database only once a copy of it is
# safe, and puts that copy back if the restored one has no users in it
restore_gvmd_db() {
  local dir="$1" keep=""
  info "Restoring gvmd database..."
  if gvm_db_exists; then
    keep="/var/tmp/gvmd.pre-restore.$(date +%s).dump"
    if ! sudo -u postgres sh -c "umask 077; pg_dump --format=custom --file='${keep}' gvmd"; then
      rm -f "$keep"
      err "Could not save a copy of the current database (disk full?). It was left as it is."
      return 1
    fi
    info "Current database saved to ${keep}"
    if ! sudo -u postgres dropdb gvmd; then
      err "Could not replace the database (still in use?). It was left as it is."
      return 1
    fi
  fi
  gvm_create_db
  if [[ -f "$dir/gvmd.dump" ]]; then
    load_gvmd_dump "$dir/gvmd.dump"
  else
    sudo -u postgres psql -d gvmd < "$dir/gvmd.sql" >/dev/null || err "psql restore failed"
  fi
  if [[ "$(gvm_user_count)" -gt 0 ]]; then
    ok "Restored gvmd database"
    return 0
  fi
  err "The restored database has no users in it, so the restore did not work."
  if [[ -n "$keep" ]]; then
    warn "Putting the previous database back..."
    sudo -u postgres dropdb gvmd
    gvm_create_db
    load_gvmd_dump "$keep"
    [[ "$(gvm_user_count)" -gt 0 ]] && ok "Previous database is back." || err "Restore it by hand from ${keep}"
  fi
  return 1
}
do_restore() {
  local archive="$1"
  if [[ ! -f "$archive" ]]; then
    err "Backup file not found: ${archive}"
    exit 1
  fi
  if [[ $ASSUME_YES -ne 1 ]]; then
    echo
    warn "Restore will overwrite live GVM config, certs, gvmd database, and cloudflared files."
    echo "    Archive: ${archive}"
    local reply
    read -r -p "Type 'restore' to continue: " reply
    if [[ "$reply" != "restore" ]]; then
      err "Aborted."
      exit 1
    fi
  fi
  local tmp db_failed=0
  # /var/tmp, like --backup: /tmp is often a small tmpfs on this VM
  tmp=$(mktemp -d /var/tmp/kali-restore.XXXXXX)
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
  if [[ ! -f "$tmp/MANIFEST.txt" && ! -d "$tmp/etc/gvm" ]]; then
    rm -rf "$tmp"
    err "Archive does not look like a kali-openvas backup."
    exit 1
  fi
  if [[ -f "$tmp/MANIFEST.txt" ]]; then
    info "Archive manifest:"
    sed 's/^/    /' "$tmp/MANIFEST.txt"
  fi
  stop_gvm_stack
  systemctl stop cloudflared >/dev/null 2>&1 || true
  if [[ -d "$tmp/etc/gvm" ]]; then
    [[ -d /etc/gvm ]] && cp -a /etc/gvm "/etc/gvm.pre-restore.$(date +%s)"
    rm -rf /etc/gvm
    cp -a "$tmp/etc/gvm" /etc/gvm
    ok "Restored /etc/gvm"
  fi
  if [[ -d "$tmp/etc/openvas" ]]; then
    [[ -d /etc/openvas ]] && cp -a /etc/openvas "/etc/openvas.pre-restore.$(date +%s)"
    rm -rf /etc/openvas
    cp -a "$tmp/etc/openvas" /etc/openvas
    ok "Restored /etc/openvas"
  fi
  if [[ -d "$tmp/etc/systemd/system/gsad.service.d" ]]; then
    mkdir -p /etc/systemd/system
    [[ -d "$GSAD_OVERRIDE_DIR" ]] && cp -a "$GSAD_OVERRIDE_DIR" "${GSAD_OVERRIDE_DIR}.pre-restore.$(date +%s)"
    rm -rf "$GSAD_OVERRIDE_DIR"
    cp -a "$tmp/etc/systemd/system/gsad.service.d" "$GSAD_OVERRIDE_DIR"
    systemctl daemon-reload
    ok "Restored gsad drop-in"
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
    ok "Restored /etc/cloudflared"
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
    ok "Restored /etc/exim4"
  fi
  if [[ -f "$tmp/etc/aliases" ]]; then
    [[ -f /etc/aliases ]] && cp -a /etc/aliases "/etc/aliases.pre-restore.$(date +%s)"
    cp -a "$tmp/etc/aliases" /etc/aliases
    command -v newaliases >/dev/null 2>&1 && newaliases >/dev/null 2>&1 || true
    ok "Restored /etc/aliases"
  fi
  if [[ -f "$tmp/etc/mailname" ]]; then
    cp -a "$tmp/etc/mailname" /etc/mailname
    ok "Restored /etc/mailname"
  fi
  if [[ -f "$tmp/etc/cron.d/streams-update" ]]; then
    mkdir -p /etc/cron.d
    cp -a "$tmp/etc/cron.d/streams-update" "$FEED_CRON_FILE"
    chmod 644 "$FEED_CRON_FILE"
    ok "Restored ${FEED_CRON_FILE}"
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
    ok "Restored GVM certificates"
  fi
  systemctl start postgresql >/dev/null 2>&1 || true
  sleep 1
  if [[ -f "$tmp/gvmd.dump" || -f "$tmp/gvmd.sql" ]]; then
    restore_gvmd_db "$tmp" || db_failed=1
  fi
  rm -rf "$tmp"
  gvm_migrate_if_needed
  start_gvm_stack
  if [[ -f /etc/cloudflared/config.yml ]]; then
    systemctl enable --now cloudflared >/dev/null 2>&1 || systemctl start cloudflared || true
  fi
  if [[ $db_failed -eq 1 ]]; then
    err "Restore finished, but the scan database was NOT restored (see above)."
    return 1
  fi
  ok "Restore complete. Previous live data was copied aside as *.pre-restore.*"
}

# ---- Clean ---------------------------------------------------
# Every clean_* lister prints one item per line and deletes nothing.
pg_online_main_ver() {
  command -v pg_lsclusters >/dev/null 2>&1 || return 1
  pg_lsclusters -h 2>/dev/null | awk '$3==5432 && $4 ~ /^online/ {print $1; exit}'
}
clean_list_clusters() {
  # Stopped clusters older than the online 5432 cluster - and only when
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
    warn "${n} cleanup item(s) pending (old pg cluster / snapshots / apt cruft). Review with: sudo $0 --clean"
  fi
}
do_clean() {
  local stale pkgs files autorm line
  header "clean"
  stale=$(clean_list_clusters)
  pkgs=$( [[ -n "$stale" ]] && clean_list_pg_pkgs "$stale" )
  files=$(clean_list_files)
  autorm=$(clean_list_autoremove)
  # autoremove may already cover the pg packages; don't list them twice.
  if [[ -n "$pkgs" && -n "$autorm" ]]; then
    autorm=$(grep -vxF -f <(echo "$pkgs") <<<"$autorm" || true)
  fi
  if [[ -z "$stale$pkgs$files$autorm" ]]; then
    ok "Nothing to clean."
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
    read -r -p "Type 'clean' to continue: " reply
    if [[ "$reply" != "clean" ]]; then
      warn "Clean skipped."
      return 0
    fi
  fi
  if [[ -n "$stale" ]]; then
    while read -r v name; do
      info "Dropping PostgreSQL cluster ${v}/${name}..."
      pg_dropcluster --stop "$v" "$name" && ok "Dropped ${v}/${name}." || err "pg_dropcluster ${v} ${name} failed."
    done <<<"$stale"
  fi
  if [[ -n "$pkgs" ]]; then
    info "Purging old PostgreSQL packages..."
    # shellcheck disable=SC2086
    DEBIAN_FRONTEND=noninteractive apt-get purge -y $pkgs >/dev/null && ok "Purged: $(echo $pkgs)" || err "Package purge failed."
  fi
  if [[ -n "$files" ]]; then
    while read -r line; do
      rm -rf -- "$line" && ok "Removed ${line}"
    done <<<"$files"
  fi
  info "apt autoremove --purge / autoclean..."
  DEBIAN_FRONTEND=noninteractive apt-get autoremove --purge -y >/dev/null 2>&1 || warn "apt autoremove reported errors."
  apt-get autoclean -qq >/dev/null 2>&1 || true
  ok "Clean complete."
}

# ---- Main ----------------------------------------------------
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
  local n
  n=$(clean_pending_count)
  (( n > 0 )) && warn "cleanup - ${n} item(s) pending, run --clean"
  echo
}
section "KALI OPENVAS V${SCRIPT_VERSION}"
check_os
prompt_fresh_or_restore
if [[ $STATUS_ONLY -eq 1 ]]; then
  print_status_report
  exit 0
fi
if [[ -n "$RESTORE_FILE" ]]; then
  if [[ $BACKUP_MODE -eq 1 || $UPDATE_MODE -eq 1 || $CLEAN_MODE -eq 1 ]]; then
    err "Cannot combine --restore with --backup, --update or --clean."
    exit 1
  fi
  if [[ "$RESTORE_FILE" == "~/"* && -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    home=$(getent passwd "$SUDO_USER" | cut -d: -f6)
    RESTORE_FILE="${home}/${RESTORE_FILE#"~/"}"
  fi
  if ! runtime_stack_present; then
    bootstrap_stack_for_restore
  else
    info "GVM runtime already present - restore only."
  fi
  do_restore "$RESTORE_FILE"
  restore_rc=$?
  print_status_report
  [[ $restore_rc -eq 0 ]] || exit 1
  ok "Done. (Kali OpenVAS v${SCRIPT_VERSION})"
  exit 0
fi
if [[ $BACKUP_MODE -eq 1 && $CLEAN_MODE -eq 1 ]]; then
  err "Cannot combine --backup with --clean."
  exit 1
fi
if [[ $CLEAN_MODE -eq 1 && $UPDATE_MODE -ne 1 ]]; then
  do_clean
  echo
  ok "Done. (Kali OpenVAS v${SCRIPT_VERSION})"
  exit 0
fi
if [[ $BACKUP_MODE -eq 1 ]]; then
  do_backup || exit 1
  echo
  ok "Done. (Kali OpenVAS v${SCRIPT_VERSION})"
  exit 0
fi
for c in "${ALL_COMPONENTS[@]}"; do
  component_selected "$c" || continue
  if [[ $UPDATE_MODE -eq 1 ]]; then
    if ! component_updatable "$c"; then
      if [[ -n "$ONLY_LIST" ]]; then
        header "${c} (update)"
        warn "${c} has no versioned artifact - nothing to update."
      fi
      continue
    fi
    header "${c} (update)"
    "update_${c}"
  else
    header "${c}"
    if "status_${c}"; then
      ok "${c} already configured correctly - nothing to do."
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
  ok "Update pass complete. (Kali OpenVAS v${SCRIPT_VERSION})"
else
  print_status_report
  ok "Done. (Kali OpenVAS v${SCRIPT_VERSION})"
fi
