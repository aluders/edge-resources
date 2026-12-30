#!/bin/bash
# ==============================================================
# kuma-push-er.sh - Uptime Kuma heartbeat for EdgeRouter
# Edge Integrated - Edge Tools
#
# Usage:
#   ./kuma-push-er.sh               Interactive install
#   ./kuma-push-er.sh --status
#
# Options (all optional):
#   --run        Run one push now
#   --status     Task, config, last result
#   --restart    Re-commit the task and run now
#   --uninstall  Remove task, probe, and config
#   --version    Print script version
#   --help       Show help
#
# Notes:
#   Installs one persistent heartbeat under /config/scripts and
#   commits a 1-minute task-scheduler job. Each run pings 1.1.1.1.
#   A successful ping is pushed as status=up with the ICMP RTT. A
#   failed ping is not pushed. Kuma marks the monitor down when
#   the heartbeat window passes, and the next successful push is
#   the up transition. An explicit status=down skips recovery
#   notifications on Push monitors.
#
#   No local log. The record that matters is the Kuma monitor.
#   last.tsv is one overwritten line for --status.
#
#   Kuma Push monitor: Heartbeat Interval 90 seconds, Retries 1. A
#   60-second heartbeat races the EdgeOS interval and shows
#   pending beats. Paste the push URL Kuma displays. The probe
#   strips any existing query and sends status once. A duplicated
#   ?status= is recorded as down.
#
# Changelog:
#   1.6 - House style: standard header, DarkCyan bars with a Cyan
#         title. --run says so when the push fails instead of just
#         stopping. The installed probe is unchanged
#   1.5 - Push only on a successful ping. Do not send status=down.
#         No local log. A missed heartbeat is the down signal so
#         Kuma sends both the down and the recovery.
#   1.4 - Cap /var/log/kuma-push.log at 200 lines. last.tsv stays
#         one line.
#   1.3 - Latency is one ICMP ping to 1.1.1.1, not an HTTPS curl.
#         An http(s) check value already in config is stripped to
#         a host.
#   1.2 - Status reads config.boot. show task-scheduler is
#         configure-mode only, so the op wrapper printed "Invalid
#         command".
#   1.1 - Single heartbeat. No site list. Check 1.1.1.1, push one
#         URL.
#   1.0 - Initial installer with EdgeOS task-scheduler.
# ==============================================================

set -euo pipefail

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="1.6"
PROBE_BIN="/config/scripts/kuma-push.sh"
STATE_DIR="/config/scripts/kuma-push"
CONF_FILE="$STATE_DIR/config"
LAST_FILE="$STATE_DIR/last.tsv"
TASK_NAME="kuma-push"
TASK_INTERVAL="1m"
DEFAULT_CHECK="1.1.1.1"
PING_WAIT=2
PUSH_MAX=15
# EdgeOS interval 1m is not exact. Kuma heartbeat must be longer
# or the beat shows pending. 90 seconds, retries 1.
KUMA_HEARTBEAT_SEC=90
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

# ---- Helpers -------------------------------------------------
need_root() {
    if [[ "$(id -u)" -ne 0 ]]; then
        err "Run as root (sudo -i, then re-run)."
        exit 1
    fi
}

valid_url() {
    [[ "$1" =~ ^https?:// ]]
}

valid_target() {
    local host="${1#*://}"
    host="${host%%/*}"
    [[ -n "$host" && "$host" != *" "* ]]
}

load_conf() {
    CHECK_URL="$DEFAULT_CHECK"
    PUSH_URL=""
    if [[ -f "$CONF_FILE" ]]; then
        # shellcheck disable=SC1090
        source "$CONF_FILE"
    fi
}

# show system task-scheduler is configure mode only. The op wrapper
# rejects it with "Invalid command". The committed stanza is in config.boot.
show_task() {
    local boot="/config/config.boot"
    if [[ ! -r "$boot" ]]; then
        warn "Cannot read $boot"
        return
    fi
    awk -v name="$TASK_NAME" '
        $1 == "task" && $2 == name && $3 == "{" { found=1; depth=1; print; next }
        found {
            print
            depth += gsub(/\{/, "{")
            depth -= gsub(/\}/, "}")
            if (depth <= 0) exit
        }
    ' "$boot"
}

# ---- EdgeOS config session -----------------------------------
# task-scheduler changes must run in the vyattacfg group or the
# commit leaves the config locked.
vyatta_apply() {
    local mode="$1"
    local helper
    helper=$(mktemp /tmp/kuma-vyatta.XXXXXX)
    cat > "$helper" <<EOF
#!/bin/vbash
if [ "\$(id -g -n)" != 'vyattacfg' ]; then
    exec sg vyattacfg -c "/bin/vbash \$0"
fi
source /opt/vyatta/etc/functions/script-template
configure
if [ "$mode" = "delete" ]; then
    delete system task-scheduler task $TASK_NAME
else
    set system task-scheduler task $TASK_NAME interval $TASK_INTERVAL
    set system task-scheduler task $TASK_NAME executable path $PROBE_BIN
fi
commit
save
exit
EOF
    chmod 755 "$helper"
    if ! /bin/vbash "$helper"; then
        rm -f "$helper"
        err "EdgeOS commit failed. Check 'show system task-scheduler' and commit state."
        return 1
    fi
    rm -f "$helper"
}

write_probe_bin() {
    mkdir -p "$(dirname "$PROBE_BIN")" "$STATE_DIR"
    cat > "$PROBE_BIN" <<'EOF'
#!/bin/bash
# Installed by kuma-push-er.sh.
# One ICMP echo. Push only when it succeeds. A missed push is the down.
set -u
CONF_FILE="/config/scripts/kuma-push/config"
LAST_FILE="/config/scripts/kuma-push/last.tsv"
CHECK_URL="1.1.1.1"
PUSH_URL=""
PING_WAIT=2
PUSH_MAX=15

if [[ -f "$CONF_FILE" ]]; then
    # shellcheck disable=SC1090
    source "$CONF_FILE"
fi

if [[ -z "${PUSH_URL:-}" ]]; then
    echo "missing PUSH_URL in $CONF_FILE" >&2
    exit 1
fi

target="${CHECK_URL#*://}"
target="${target%%/*}"
base="${PUSH_URL%%\?*}"
now=$(date -u +%Y-%m-%dT%H:%M:%SZ)

raw=$(ping -n -c 1 -W "$PING_WAIT" "$target" 2>/dev/null | sed -n 's/.*time=\([0-9.][0-9.]*\).*/\1/p' | head -n 1)
if [[ -z "$raw" ]]; then
    printf '%s\t%s\t%s\t%s\n' "$now" ping-failed FAIL 0 > "$LAST_FILE"
    exit 0
fi

ms=$(awk -v t="$raw" 'BEGIN { printf "%d", t + 0.5 }')
if curl -fsS -o /dev/null --max-time "$PUSH_MAX" -G "$base" \
    --data-urlencode "status=up" \
    --data-urlencode "msg=OK" \
    --data-urlencode "ping=${ms}"; then
    printf '%s\t%s\t%s\t%s\n' "$now" up OK "$ms" > "$LAST_FILE"
else
    printf '%s\t%s\t%s\t%s\n' "$now" push-failed OK "$ms" > "$LAST_FILE"
    exit 1
fi
EOF
    chmod 755 "$PROBE_BIN"
    rm -f /var/log/kuma-push.log /var/log/kuma-push.log.tmp
}

write_conf() {
    mkdir -p "$STATE_DIR"
    cat > "$CONF_FILE" <<EOF
# Written by kuma-push-er.sh. Do not put spaces around =.
CHECK_URL='$1'
PUSH_URL='$2'
EOF
    chmod 600 "$CONF_FILE"
}

# ---- Version / help ------------------------------------------
if [[ "${1:-}" == "--version" ]]; then
    echo "kuma-push-er.sh v$SCRIPT_VERSION"
    exit 0
fi

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    cat <<EOF
EdgeRouter Uptime Kuma Push (v$SCRIPT_VERSION)

Pings ${DEFAULT_CHECK} once. A successful ping is pushed as up. A failed
ping is not pushed, so Kuma marks the monitor down when the heartbeat
window passes and sends the recovery on the next push.

Installed under /config so it survives firmware upgrades after commit; save.
No local log is written.

Set the Push monitor Heartbeat Interval to ${KUMA_HEARTBEAT_SEC} seconds
and Retries to 1. A 60-second heartbeat races the 1-minute task and
shows pending beats.

Usage: $0 [MODE]

Modes:
  (none)       Interactive install
  --run        Run one push now
  --status     Show config, task, and last result
  --restart    Rewrite the probe, re-commit the task, and run now
  --uninstall  Remove task, probe, and config
  --version    Print script version
  --help       Show this help text
EOF
    exit 0
fi

# ---- Status --------------------------------------------------
if [[ "${1:-}" == "--status" ]]; then
    section "KUMA PUSH STATUS (EDGEROUTER) V${SCRIPT_VERSION}"
    load_conf
    header "Probe"
    if [[ -x "$PROBE_BIN" ]]; then
        ok "$PROBE_BIN"
    else
        err "Missing: $PROBE_BIN"
    fi
    header "Config"
    if [[ -n "${PUSH_URL:-}" ]]; then
        ok "check  $CHECK_URL"
        ok "push   ${PUSH_URL%%\?*}"
    else
        err "Missing push URL ($CONF_FILE)"
    fi
    header "Task-scheduler"
    stanza=$(show_task || true)
    if [[ -n "$stanza" ]]; then
        echo "$stanza"
    else
        err "Task $TASK_NAME is not in /config/config.boot"
        warn "From configure mode: show system task-scheduler task $TASK_NAME"
    fi
    header "Last result"
    if [[ -f "$LAST_FILE" ]]; then
        IFS=$'\t' read -r when state msg ms < "$LAST_FILE" || true
        case "${state:-}" in
            up) ok "$when  $state  $msg  ${ms}ms" ;;
            *)  err   "$when  ${state:-unknown}  ${msg:-}  ${ms:-}ms" ;;
        esac
    else
        warn "No push has completed yet."
    fi
    echo
    exit 0
fi

# ---- Run / restart -------------------------------------------
if [[ "${1:-}" == "--run" || "${1:-}" == "--restart" ]]; then
    need_root
    if [[ ! -x "$PROBE_BIN" ]]; then
        err "Probe is not installed. Run $0 first."
        exit 1
    fi
    if [[ "${1:-}" == "--restart" ]]; then
        info "Reinstalling probe and re-committing task..."
        write_probe_bin
        vyatta_apply set
        ok "Task $TASK_NAME interval $TASK_INTERVAL."
    fi
    info "Running one push..."
    if "$PROBE_BIN"; then ok "Pass finished."; else warn "The push failed. Result below, details with --status."; fi
    echo
    if [[ -f "$LAST_FILE" ]]; then
        IFS=$'\t' read -r when state msg ms < "$LAST_FILE" || true
        case "${state:-}" in
            up) ok "$state  $msg  ${ms}ms" ;;
            *)  err   "${state:-unknown}  ${msg:-}  ${ms:-}ms" ;;
        esac
    fi
    exit 0
fi

# ---- Uninstall -----------------------------------------------
if [[ "${1:-}" == "--uninstall" ]]; then
    section "KUMA PUSH UNINSTALL V${SCRIPT_VERSION}"
    need_root
    info "[1/3] Removing task-scheduler job..."
    vyatta_apply delete || warn "Task delete failed. Remove it by hand if it is still present."
    info "[2/3] Removing probe..."
    rm -f "$PROBE_BIN"
    info "[3/3] Config and state"
    read -r -p "Delete config and last result ($STATE_DIR)? [y/N]: " ans
    if [[ "$ans" == "y" || "$ans" == "Y" ]]; then
        rm -rf "$STATE_DIR"
        ok "Removed config and state."
    else
        warn "Kept $STATE_DIR."
    fi
    rm -f /var/log/kuma-push.log
    echo
    ok "Uninstall complete"
    exit 0
fi

if [[ -n "${1:-}" ]]; then
    err "Unknown mode: $1"
    echo "Try $0 --help"
    exit 1
fi

# ---- Install (default) ---------------------------------------
section "KUMA PUSH INSTALLER (EDGEROUTER) V${SCRIPT_VERSION}"
need_root

if [[ ! -d /opt/vyatta/etc/functions ]]; then
    err "This does not look like EdgeOS (/opt/vyatta missing)."
    exit 1
fi

info "[1/5] Checking curl and ping..."
if ! command -v curl >/dev/null 2>&1; then
    err "curl is not installed. EdgeOS normally ships it."
    exit 1
fi
if ! command -v ping >/dev/null 2>&1; then
    err "ping is not installed."
    exit 1
fi
ok "curl and ping present."

info "[2/5] Push monitor"
echo "    Create one Push monitor in Kuma first."
echo "    Heartbeat Interval: ${KUMA_HEARTBEAT_SEC} seconds. Retries: 1."
echo "    60 seconds races the task and shows pending beats."
echo "    The probe pings ${DEFAULT_CHECK} and pushes that RTT."
echo
load_conf
if [[ -n "${PUSH_URL:-}" && -f "$CONF_FILE" ]]; then
    warn "Config already exists -- keeping it."
    warn "Check: $CHECK_URL"
    warn "An http(s) check is stripped to the host before ping."
    warn "Delete $CONF_FILE and re-run to change the push URL."
else
    read -r -p "Host to ping [${DEFAULT_CHECK}]: " check
    check="${check:-$DEFAULT_CHECK}"
    if ! valid_target "$check"; then
        err "Need a host or IP, not a blank value."
        exit 1
    fi
    read -r -p "Kuma push URL (paste exactly as shown): " push
    if ! valid_url "$push"; then
        err "Push URL must start with http:// or https://"
        exit 1
    fi
    write_conf "$check" "$push"
    ok "Saved $CONF_FILE"
fi

info "[3/5] Installing probe..."
write_probe_bin
ok "Installed $PROBE_BIN"

info "[4/5] Committing task-scheduler job ($TASK_INTERVAL)..."
vyatta_apply set
ok "Task $TASK_NAME committed and saved."

info "[5/5] First push..."
"$PROBE_BIN" || warn "First push failed. See --status."
echo
ok "Installation complete"
echo "Probe:    $PROBE_BIN"
echo "Config:   $CONF_FILE"
echo "Task:     system task-scheduler task $TASK_NAME interval $TASK_INTERVAL"
echo "Kuma:     heartbeat ${KUMA_HEARTBEAT_SEC}s, retries 1"
echo "Status:   $0 --status"
if [[ -f "$LAST_FILE" ]]; then
    IFS=$'\t' read -r when state msg ms < "$LAST_FILE" || true
    case "${state:-}" in
        up) ok "$state  $msg  ${ms}ms" ;;
        *)  err   "${state:-unknown}  ${msg:-}  ${ms:-}ms" ;;
    esac
fi
