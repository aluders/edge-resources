#!/bin/bash
# ==============================================================
# pi-atem-agent.sh - ATEM recording, download and email automation
# Edge Integrated - Edge Tools
#
# Usage:
#   ./pi-atem-agent.sh                 Install or update
#   ~/atem-agent.sh --status
#   ~/atem-agent.sh --on-demand
#   ~/atem-agent.sh --renotify 2026-1019
#
# Options (all optional):
#   --install             Same as no option: dependencies, JS
#                         files, config, service. Keeps your
#                         atem.config
#   --update              Update apt packages, cloudflared and npm
#                         packages
#   --status              Service status, recent logs and config
#                         summary
#   --run                 Normal pipeline, with day and time
#                         guards. Called by monitor.js when
#                         recording stops
#   --on-demand           Pipeline now, without the guards
#   --renotify [DATE]     Skip the download: new tunnel and email
#                         for files already in ~/atem (today, or
#                         YYYY-MMDD)
#   --test-email          Send a test email
#   --test-record         Tell the ATEM to start recording
#   --test-stream         Tell the ATEM to start streaming
#   --alert SUBJECT BODY  Internal: monitor.js uses it to email
#                         alerts
#   -h, --help            Full guide, with every setting in
#                         atem.config
#
# Notes:
#   Runs an ATEM video switcher from a Raspberry Pi. A systemd
#   service (atem-monitor) keeps monitor.js running, which starts
#   recording and streaming on schedule and runs this script when
#   recording stops:
#
#     - Download the latest MP4s from the ATEM by FTP, only on
#       DOWNLOAD_DAY and after DOWNLOAD_AFTER_HOUR, so test
#       recordings are ignored.
#     - Extract the audio as M4A (stream copy, no re-encoding).
#     - Start a Cloudflare quick tunnel to the folder and email
#       the links.
#     - Remove the oldest recordings when the disk is over 90%
#       full.
#
#   If the ATEM is offline at a start time, an alert is emailed
#   and the start is retried for 15 minutes.
#
#   Run it as your normal user, with or without sudo, not as root.
#   Safe to re-run: settings missing from atem.config are added
#   with their defaults. DOWNLOAD_DAY and DOWNLOAD_AFTER_HOUR are
#   required.
#
#   FILES:
#
#     - ~/atem.config: all settings, including the SMTP password
#     - ~/atem-agent.sh: the installed copy of this script
#     - ~/atem-monitor-js/: monitor.js, trigger.js and the tunnel
#       and file server logs
#     - ~/atem/: downloaded recordings
#     - /etc/sudoers.d/atem-cloudflared: lets the service update
#       cloudflared
#     - /etc/systemd/journald.conf.d/50-persistent.conf: keeps
#       logs across reboots (reboot once after the first install)
#
#   Aliases: atemstatus, atemlog, atemrestart and drivestatus.
#
#   TROUBLESHOOTING:
#
#     - "Auto-Record FAILED" email: the ATEM was offline or
#       refused. Check power and network. After 15 minutes use
#       --test-record or --test-stream.
#     - No link in the email: Cloudflare did not answer after 5
#       tries. Use --renotify later.
#     - cloudflared update "no permission to install": re-run
#       --install.
#     - Download skipped: check DOWNLOAD_DAY and
#       DOWNLOAD_AFTER_HOUR, or use --on-demand.
#     - No files found: check ATEM_SOURCE_DIR with lftp
#       ftp://anonymous:@ATEM_IP
#     - No email: run --test-email. Gmail needs an app password.
#
#   Versions before 7.3 were whole numbers (v72 is 7.2 here).
#
# Changelog:
#   7.3 - House style: standard header, DarkCyan bars with a Cyan
#         title. Emails keep their icons; the journal gets plain
#         tags. A download that drops partway is no longer taken
#         for a finished one. Installing with sudo no longer
#         leaves ~/atem owned by root, which stopped downloads. A
#         failed email is reported. Several people can download at
#         once, and the old file server is really stopped. A
#         missing fastfetch or speedtest package no longer stops
#         the install. --update skips packages that aren't
#         installed
#   7.2 - cloudflared update audit: Fixed false "updated" message.
#         The service had no permission for the final "sudo mv",
#         and the failure was ignored. The sudoers rule now
#         matches the exact commands used, and --install replaces
#         an outdated rule instead of skipping it. "updated" is
#         only reported after re-reading the installed version.
#         Failures now give the reason, and the leftover download
#         is deleted. wget: 3 tries, 60s stall limit (was wget's
#         default 20 tries / 15 min). No limit on total download
#         time. Tunnel/HTTP logs moved from /tmp to
#         ~/atem-monitor-js. A manual "sudo --renotify" left
#         root-owned logs in /tmp that the service could not
#         delete, which ended the next run before the tunnel and
#         email. --update: npm runs as the normal user (no
#         root-owned files), and the service restarts if packages
#         changed, unless download links are active.
#   7.1 - monitor.js: scheduled record/stream now checks the ATEM
#         connection first. If the ATEM is offline or rejects the
#         command, logs one line instead of a stack trace, emails
#         an alert, and retries every 10s for 15 minutes
#         (RETRY_MINUTES in monitor.js). A second email goes out
#         if a retry works. A late retry never stops a recording
#         that is already running, even with
#         FORCE_NEW_RECORDING="true". Added --alert (internal,
#         used by monitor.js to send those emails). Service:
#         SuccessExitStatus=143 so a normal stop/reboot (SIGTERM)
#         is no longer logged as "Failed with result 'exit-code'".
#   7.0 - --help: replaced box-drawing title with the plain =====
#         banner used by --status and install output (box broke
#         alignment as version grew).
#   6.9 - drivestatus: blank line moved to after the health % line
#         (smartctl already leaves a blank line before it).
#   6.8 - Removed --redeploy. Full install (no flag) is fast
#         enough when packages are already up to date, and
#         --redeploy was skipping alias setup anyway.
#   6.7 - drivestatus: strip leading zero from health % using $4+0
#         arithmetic coercion in awk (e.g. 099 -> 99). Added blank
#         line before output.
#   6.6 - drivestatus: back to alias, written via heredoc with
#         '\'' quoting so the awk single-quoted regex survives
#         correctly into .bashrc.
#   6.5 - drivestatus: combine into single smartctl -i -H -A call
#         so attributes are present for awk to parse. Two separate
#         calls caused the -A attributes to be suppressed. Health
#         % now appended after the info/health block.
#   6.4 - drivestatus function removal now uses BEGIN/END marker
#         comments so re-deploy reliably removes the previous
#         version regardless of whitespace or formatting
#         differences. Python used for multi-line block removal.
#   6.3 - drivestatus rewritten as a shell function in .bashrc
#         instead of an alias to avoid quoting conflicts between
#         the alias single-quotes and awk's single-quoted regex.
#         Health % output unchanged.
#   6.2 - drivestatus alias now includes SSD health %
#         (Wear_Leveling_Count / Media_Wearout_Indicator /
#         Percent_Lifetime_Remain / SSD_Life_Left). Added
#         _cleanup_old_recordings(): after each successful copy,
#         checks disk usage on the atem partition; if >90%,
#         removes oldest date-grouped recording sets (all files
#         matching YYYY-MMDD-*) one batch at a time until usage is
#         <=90% or only the current run's files remain. Logs each
#         deletion and warns if disk is still full after
#         exhausting old recordings.
#   6.1 - _tunnel_and_notify: rm -f log files at start of function
#         to prevent "Permission denied" errors when a prior run
#         was killed mid-way (e.g. SSH broken pipe) leaving
#         root-owned /tmp log files behind. Also use $HTTPD_LOG
#         variable consistently instead of hardcoded path.
#   6.0 - _cf_download_binary: show wget progress bar when running
#         interactively (stdout is a terminal), silent when
#         running from service. Tunnel retry message now says "no
#         URL returned within 30s" to distinguish a timeout from a
#         cloudflared crash.
#   5.9 - Fixed tunnel URL parsing: clear CF log before each
#         attempt (prevents stale URL bleed-through on retry),
#         broaden subdomain regex to allow dots (Cloudflare now
#         uses multi-part subdomains), explicitly exclude
#         api.trycloudflare.com which is the API endpoint not a
#         tunnel URL.
#   5.8 - Removed version number from systemd service description
#         to avoid stale version showing in systemctl status after
#         updates.
#   5.7 - Simplified _cf_download_binary() to use wget only
#         (dropped curl fallback). wget is installed by default on
#         all Debian systems; curl is not guaranteed.
#   5.6 - Added _cf_download_binary() helper for safe atomic
#         cloudflared replacement. Downloads to temp file,
#         verifies with --version, then sudo mv into place.
#         Existing binary is never touched until new one passes
#         verification. Wired into all three download sites:
#         cmd_install, cmd_update, and _cf_download() inside
#         _tunnel_and_notify().
#   5.5 - Renamed --update to --redeploy (re- prefix matches
#         --renotify convention). Added --update: checks and
#         updates apt packages (nodejs, npm, lftp, swaks, ffmpeg,
#         fastfetch, smartmontools, speedtest), cloudflared
#         binary, and npm packages in atem-monitor-js.
#   5.4 - Unified installer and control script into a single
#         atem-agent.sh. cmd_* function pattern with case
#         dispatcher (emailprint.sh style). Added --update flag:
#         re-deploys JS + service without apt installs. Added
#         --status flag: shows service status, recent logs, config
#         summary. --install (or no flag) runs full install. --run
#         is the normal pipeline (replaces running the script with
#         no flag from the old control script). monitor.js now
#         calls atem-agent.sh --run on recording stop.
#   5.3 - Removed warning icon from "Links are active" line.
#         Reverted 5.2 To: header change - Gmail BCC warning is
#         expected.
#   5.2 - Added explicit To: header to swaks call (reverted in
#         5.3).
#   5.1 - Ookla packagecloud repo removed on re-run (returns 402).
#         Speedtest now installed via Ookla's direct install
#         script.
#   5.0 - add_config_if_missing() - missing config keys are
#         appended with defaults on re-run. No manual editing
#         needed for new keys.
#   4.9 - FORCE_NEW_RECORDING: stops active recording at
#         RECORD_START_TIME and starts fresh. Keeps sunday school
#         and sermon separate.
#   4.8 - Email says "Audio extracted" instead of "Audio saved".
#         Renamed drivecheck alias to drivestatus.
#   4.7 - INSTALLER_VERSION constant drives all version strings.
#   4.6 - Renamed atemcheck alias to atemstatus.
#   4.5 - Version number in systemd service description.
#   4.4 - Trailing periods removed from all email log lines.
#   4.3 - Tunnel URL removed from "Tunnel active" line
#         (redundant).
#   4.2 - Removed ff (fastfetch) alias.
#   4.1 - Renamed checkdrive to drivecheck (reverted: now
#         drivestatus).
#   4.0 - Added fastfetch, smartmontools, Ookla speedtest. Added
#         drivecheck and ff aliases.
#   3.9 - Renamed aliases to verb-noun: atemcheck, atemlog,
#         atemrestart. Old names cleaned up on re-run.
#   3.8 - Managed aliases added to ~/.bashrc.
#   3.7 - Split log() (journal only) and email_log() (journal +
#         buffer).
#   3.6 - Tunnel retries up to 5 times at 30s intervals.
#         Cloudflared version logging consolidated to one clean
#         line.
#   3.5 - /etc/sudoers.d/atem-cloudflared for passwordless binary
#         updates.
#   3.4 - Cloudflared binary integrity check. Corrupt binaries
#         auto-replaced.
#   3.3 - --renotify flag: skip download, use existing files,
#         resend email.
#   3.2 - EMAIL_LINK_AUDIO and EMAIL_LINK_VIDEO config keys.
#   3.1 - Python HTTP server forces Content-Disposition:
#         attachment.
#   3.0 - cloudflared auto-update at tunnel startup.
#   2.9 - cloudflared installed from GitHub releases (not apt).
#         Auto-detects arm64/armhf/amd64.
#   2.8 - DOWNLOAD_DAY accepts comma-separated values.
#   2.7 - DOWNLOAD_DAY config key. DOWNLOAD_AFTER_HOUR fallback
#         removed.
#   2.6 - DOWNLOAD_AFTER_HOUR config key (replaces hardcoded 11
#         AM).
#   2.5 - Cloudflare tunnel. Direct M4A and folder links in email.
#   2.4 - M4A stream copy replaces MP3 re-encoding. Persistent
#         journal setup.
#   2.3 - --help flag. ENABLE_AUDIO_EXTRACT config key. ffmpeg
#         dependency.
#   2.2 - Initial clean config release. Central atem.config
#         introduced.
# ==============================================================

set -e

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="7.3"

# Default ATEM connection values (used only when creating a fresh config)
DEFAULT_ATEM_IP="10.1.0.40"
DEFAULT_ATEM_SOURCE_DIR="CPC"
# --------------------------------------------------------------

# ---- Output --------------------------------------------------
RESET=$'\033[0m'; BOLD=$'\033[1m'; DIM=$'\033[2m'
CYAN=$'\033[0;96m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'; RED=$'\033[0;31m'
DARKCYAN=$'\033[38;5;32m'   # fixed color; some themes make cyan and bright cyan identical
# No colors in the journal; journalctl cannot show them
[[ -t 1 ]] || { RESET=''; BOLD=''; DIM=''; CYAN=''; GREEN=''; YELLOW=''; RED=''; DARKCYAN=''; }

ok()   { echo "${GREEN}[+]${RESET} $*"; }
info() { echo "${CYAN}[*]${RESET} $*"; }
warn() { echo "${YELLOW}[!]${RESET} $*"; }
# Not to stderr: monitor.js only passes stdout on to the journal
err()  { echo "${RED}[x]${RESET} $*"; }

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

# ---- Paths ---------------------------------------------------
# Capture the script's real path immediately (before any cd changes the working dir)
SCRIPT_REAL_PATH="$(readlink -f "$0")"

# Detect the real user (handles running via sudo)
if [ -n "${SUDO_USER:-}" ]; then
    CURRENT_USER="$SUDO_USER"
else
    CURRENT_USER=$(whoami)
fi

HOME_DIR="/home/$CURRENT_USER"
PROJECT_DIR="$HOME_DIR/atem-monitor-js"
AGENT_SCRIPT="$HOME_DIR/atem-agent.sh"
TRIGGER_SCRIPT="$HOME_DIR/atem-monitor-js/trigger.js"
CONFIG_FILE="$HOME_DIR/atem.config"
SERVICE_FILE="/etc/systemd/system/atem-monitor.service"
LOCAL_DEST_DIR="$HOME_DIR/atem"

# ---- Shared helpers ------------------------------------------
# Load config into current environment
load_config() {
    if [ -f "$CONFIG_FILE" ]; then
        # shellcheck disable=SC1090
        source "$CONFIG_FILE"
    else
        err "Config not found at $CONFIG_FILE"
        exit 1
    fi
}

# Log buffer for email body construction
LOG_BUFFER=""

# email_log KIND ICON TEXT - to the journal and to the email. The icon only
# goes in the email; the journal gets the usual tag. KIND: ok info warn err.
email_log() {
    "$1" "$3"
    LOG_BUFFER+="$2$3\n"
}

send_notification() {
    if [ "${ENABLE_EMAIL:-}" != "true" ]; then info "Email Disabled."; return; fi
    local STATUS="$1"
    local BODY="${2:-$LOG_BUFFER}"

    if [[ "${SMTP_USER:-}" == *"your_email"* ]]; then warn "Email not configured."; return; fi

    if [[ -n "${EMAIL_FROM_NAME:-}" ]]; then
        FROM_HEADER="From: $EMAIL_FROM_NAME <$EMAIL_FROM>"
    else
        FROM_HEADER="From: ${EMAIL_FROM:-}"
    fi

    info "Sending Email ($STATUS)..."
    # Tested directly: under set -e a failed send used to end the script here,
    # before it could say so
    if swaks --to "$EMAIL_TO" \
          --from "${EMAIL_FROM:-}" \
          --header "$FROM_HEADER" \
          --server "${SMTP_SERVER:-}" --port "${SMTP_PORT:-587}" \
          --auth LOGIN --auth-user "${SMTP_USER:-}" --auth-password "${SMTP_PASS:-}" --tls \
          --header "Subject: ${EMAIL_SUBJECT_PREFIX:-[ATEM-Pi]} $STATUS" \
          --body "$BODY" \
          --hide-all; then
        ok "Email sent."
    else
        err "Email failed."
        return 1
    fi
}

# Stops the run and emails what happened so far
die() { email_log err "❌ " "FATAL: $1"; send_notification "FAILED" "$LOG_BUFFER" || true; exit 1; }

# add_config_if_missing KEY DEFAULT COMMENT
# Appends a key=value line (with optional comment) only if the key is absent.
add_config_if_missing() {
    local KEY="$1"
    local DEFAULT="$2"
    local COMMENT="$3"
    if ! grep -q "^${KEY}=" "$CONFIG_FILE"; then
        echo "" >> "$CONFIG_FILE"
        [[ -n "$COMMENT" ]] && echo "# ${COMMENT}" >> "$CONFIG_FILE"
        echo "${KEY}=\"${DEFAULT}\"" >> "$CONFIG_FILE"
        info "Added missing config key: ${KEY}=\"${DEFAULT}\""
    fi
}

# cloudflared architecture helper (used by both install and tunnel startup)
_cf_arch() {
    local ARCH
    ARCH=$(dpkg --print-architecture 2>/dev/null || echo "arm64")
    case "$ARCH" in
        arm64) echo "arm64" ;;
        armhf) echo "arm"   ;;
        amd64) echo "amd64" ;;
        *)     echo "arm64" ;;
    esac
}

# cloudflared install paths. The sudoers rule in cmd_install must match the
# install/mv commands in _cf_download_binary, or the service cannot install updates.
CF_BIN="/usr/local/bin/cloudflared"
CF_STAGED="$HOME_DIR/.cloudflared.download"
CF_ERROR=""   # reason for the last _cf_download_binary failure

# Installed (or given) cloudflared version, empty if it will not run
_cf_version() {
    "${1:-$CF_BIN}" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true
}

# _cf_download_binary URL
# Downloads cloudflared to a temp file, verifies it, then swaps it into place.
# The existing binary is never touched until the new one passes verification -
# a failed or corrupt download leaves the old one intact. Returns 0 only if the
# downloaded version is really the one installed. Sets CF_ERROR on failure.
_cf_download_binary() {
    local URL="$1" NEW_VER WGET_OPTS=(-q --tries=3 --timeout=60)
    CF_ERROR=""
    rm -f "$CF_STAGED"

    info "Downloading cloudflared binary..."

    # --timeout only limits stalls; a slow but moving download can take hours
    if [ -t 1 ]; then WGET_OPTS+=(--show-progress); fi
    if ! wget "${WGET_OPTS[@]}" -O "$CF_STAGED" "$URL"; then
        CF_ERROR="download failed"
        rm -f "$CF_STAGED"
        return 1
    fi

    # Verify before replacing
    chmod +x "$CF_STAGED"
    NEW_VER=$(_cf_version "$CF_STAGED")
    if [[ -z "$NEW_VER" ]]; then
        CF_ERROR="downloaded file is corrupt"
        rm -f "$CF_STAGED"
        return 1
    fi

    # Copy next to the live binary, then rename over it. The rename is atomic
    # because both are on the same filesystem.
    if ! sudo /usr/bin/install -m 755 -o root -g root "$CF_STAGED" "$CF_BIN.new" ||
       ! sudo /usr/bin/mv -f "$CF_BIN.new" "$CF_BIN"; then
        CF_ERROR="no permission to install"
        rm -f "$CF_STAGED"
        return 1
    fi
    rm -f "$CF_STAGED"

    if [[ "$(_cf_version)" != "$NEW_VER" ]]; then
        CF_ERROR="installed version did not change"
        return 1
    fi
    return 0
}

# ---- cmd_install ---------------------------------------------
# Full install / re-install
cmd_install() {
    if [ "$CURRENT_USER" == "root" ]; then
        err "Run as normal user (e.g. edgeadmin), not root."
        exit 1
    fi

    section "ATEM AGENT SETUP V${SCRIPT_VERSION}"
    info "Installing for user $CURRENT_USER"

    # apt packages
    sudo apt update
    sudo apt install -y nodejs npm lftp swaks ffmpeg

    # fastfetch
    if command -v fastfetch >/dev/null 2>&1; then
        info "fastfetch already installed."
    else
        info "Installing fastfetch..."
        sudo apt install -y fastfetch || warn "fastfetch is not available here. Continuing without it."
    fi

    # smartmontools
    if command -v smartctl >/dev/null 2>&1; then
        info "smartmontools already installed."
    else
        info "Installing smartmontools..."
        sudo apt install -y smartmontools || warn "smartmontools could not be installed. Continuing without it."
    fi

    # Ookla Speedtest
    # Remove the old packagecloud repo if present (returns 402 Payment Required)
    for REPO_FILE in "/etc/apt/sources.list.d/ookla_speedtest-cli.list" \
                     "/etc/apt/sources.list.d/speedtest.list"; do
        if [ -f "$REPO_FILE" ]; then
            info "Removing broken Ookla packagecloud repo: $REPO_FILE"
            sudo rm -f "$REPO_FILE"
            sudo apt-get update -qq
        fi
    done

    if command -v speedtest >/dev/null 2>&1; then
        info "Ookla speedtest already installed."
    else
        info "Installing Ookla speedtest (direct install script)..."
        curl -s https://install.speedtest.net/app/cli/install.deb.sh | sudo bash || true
        sudo apt-get install -y speedtest || warn "speedtest could not be installed. Continuing without it."
    fi

    # cloudflared
    if command -v cloudflared >/dev/null 2>&1; then
        info "cloudflared already installed: $(cloudflared --version 2>&1 | head -1)"
    else
        local CF_ARCH CF_URL
        CF_ARCH=$(_cf_arch)
        CF_URL="https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${CF_ARCH}"
        info "Installing cloudflared for ${CF_ARCH}..."
        if _cf_download_binary "$CF_URL"; then
            info "cloudflared installed: $(cloudflared --version 2>&1 | head -1)"
        else
            err "cloudflared install failed (${CF_ERROR}) - continuing without it"
        fi
    fi

    # sudoers rule for passwordless cloudflared update
    local SUDOERS_FILE="/etc/sudoers.d/atem-cloudflared"
    local SUDOERS_RULE="${CURRENT_USER} ALL=(root) NOPASSWD: /usr/bin/install -m 755 -o root -g root ${CF_STAGED} ${CF_BIN}.new, /usr/bin/mv -f ${CF_BIN}.new ${CF_BIN}"
    if [ "$(sudo cat "$SUDOERS_FILE" 2>/dev/null || true)" = "$SUDOERS_RULE" ]; then
        info "Sudoers rule for cloudflared is current. Skipping."
    else
        info "Writing sudoers rule for passwordless cloudflared update..."
        # Validate a copy first so a bad rule never reaches /etc/sudoers.d
        local SUDOERS_TMP
        SUDOERS_TMP=$(mktemp)
        echo "$SUDOERS_RULE" > "$SUDOERS_TMP"
        if sudo visudo -cf "$SUDOERS_TMP" >/dev/null 2>&1; then
            sudo install -m 440 -o root -g root "$SUDOERS_TMP" "$SUDOERS_FILE"
            info "Sudoers rule written: $SUDOERS_FILE"
        else
            err "Sudoers rule failed validation - not installed. cloudflared will not self-update."
        fi
        rm -f "$SUDOERS_TMP"
    fi

    # Persistent journal
    local JOURNAL_CONF_DIR="/etc/systemd/journald.conf.d"
    local JOURNAL_CONF_FILE="$JOURNAL_CONF_DIR/50-persistent.conf"
    local JOURNAL_NEEDS_REBOOT=false

    info "Checking systemd journal persistence..."
    if grep -qs "Storage=persistent" "$JOURNAL_CONF_FILE" 2>/dev/null; then
        info "Persistent journal already configured. Skipping."
    else
        info "Configuring persistent journal logging..."
        sudo mkdir -p "$JOURNAL_CONF_DIR"
        sudo bash -c "cat > $JOURNAL_CONF_FILE" <<EOF
[Journal]
Storage=persistent
SystemMaxUse=200M
EOF
        info "Persistent journal configured."
        JOURNAL_NEEDS_REBOOT=true
    fi

    # Directories
    mkdir -p "$PROJECT_DIR"
    mkdir -p "$LOCAL_DEST_DIR"
    # Under sudo this folder was left owned by root, so the service could not
    # save recordings into it
    sudo chown "$CURRENT_USER:$CURRENT_USER" "$LOCAL_DEST_DIR"

    # Node project
    cd "$PROJECT_DIR"
    if [ ! -f "package.json" ]; then npm init -y; fi
    npm install atem-connection dotenv

    _deploy_js_files
    _setup_config
    _setup_aliases
    _deploy_service

    echo
    ok "Installed. (pi-atem-agent v${SCRIPT_VERSION})"
    info "Run 'source ~/.bashrc' to activate the aliases."
    info "Use 'atem-agent.sh --help' to see all commands."

    if [ "$JOURNAL_NEEDS_REBOOT" = true ]; then
        echo
        warn "Reboot required: logs are not kept across reboots until then."
        read -r -p "Reboot now? [y/N] " REBOOT_CONFIRM
        if [[ "$REBOOT_CONFIRM" =~ ^[Yy]$ ]]; then
            info "Rebooting..."
            sudo reboot
        else
            info "Skipping reboot. Remember to reboot before expecting persistent logs."
        fi
    fi
}

# ---- cmd_update ----------------------------------------------
# Check and update components
cmd_update() {
    if [ "$CURRENT_USER" == "root" ]; then
        err "Run as normal user (e.g. edgeadmin), not root."
        exit 1
    fi

    section "ATEM AGENT UPDATE V${SCRIPT_VERSION}"

    # apt packages
    header "Checking apt packages"
    sudo apt update -qq
    local APT_PKGS=(nodejs npm lftp swaks ffmpeg fastfetch smartmontools)
    for PKG in "${APT_PKGS[@]}"; do
        local INSTALLED CANDIDATE
        INSTALLED=$(apt-cache policy "$PKG" 2>/dev/null | awk '/Installed:/{print $2}')
        # apt lists packages that are not installed as "(none)"
        if [[ -n "$INSTALLED" && "$INSTALLED" != "(none)" ]]; then
            CANDIDATE=$(apt-cache policy "$PKG" | grep "Candidate:" | awk '{print $2}')
            if [ "$INSTALLED" = "$CANDIDATE" ]; then
                ok "$PKG up to date ($INSTALLED)"
            else
                info "$PKG $INSTALLED -> $CANDIDATE - upgrading..."
                sudo apt install -y "$PKG" || err "$PKG upgrade failed"
            fi
        else
            warn "$PKG not installed (skipping)"
        fi
    done

    # Ookla speedtest (no apt candidate - check binary exists)
    if command -v speedtest >/dev/null 2>&1; then
        ok "speedtest present ($(speedtest --version 2>&1 | head -1))"
    else
        warn "speedtest not installed (run --install to add it)"
    fi

    # cloudflared binary
    header "Checking cloudflared"
    if ! command -v cloudflared >/dev/null 2>&1; then
        warn "cloudflared not installed (run --install to add it)"
    else
        local CF_BIN_ARCH CF_URL CF_INSTALLED CF_LATEST
        CF_BIN_ARCH=$(_cf_arch)
        CF_URL="https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${CF_BIN_ARCH}"
        CF_INSTALLED=$(cloudflared --version 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)
        CF_LATEST=$(curl -fsSL "https://api.github.com/repos/cloudflare/cloudflared/releases/latest" \
                    | grep '"tag_name"' | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)

        if [[ -z "$CF_LATEST" ]]; then
            warn "cloudflared v${CF_INSTALLED} (GitHub unreachable - skipping update check)"
        elif [[ "$CF_INSTALLED" == "$CF_LATEST" ]]; then
            ok "cloudflared up to date v${CF_INSTALLED}"
        else
            info "cloudflared v${CF_INSTALLED} -> v${CF_LATEST} - updating..."
            if _cf_download_binary "$CF_URL"; then
                ok "cloudflared updated to v$(_cf_version)"
            else
                err "cloudflared update failed (${CF_ERROR}) - still on v${CF_INSTALLED:-unknown}"
            fi
        fi
    fi

    # npm packages
    header "Checking npm packages in $PROJECT_DIR"
    if [ -f "$PROJECT_DIR/package.json" ]; then
        cd "$PROJECT_DIR"
        # Run as the normal user, even under sudo, so no root-owned files are left
        local -a AS_USER=()
        if [ "$EUID" -eq 0 ]; then
            chown -R "$CURRENT_USER:$CURRENT_USER" "$PROJECT_DIR"
            AS_USER=(sudo -H -u "$CURRENT_USER")
        fi
        local NPM_BEFORE NPM_AFTER
        NPM_BEFORE=$(cksum package-lock.json 2>/dev/null || true)
        if ! "${AS_USER[@]}" npm update; then
            err "npm update failed"
        else
            NPM_AFTER=$(cksum package-lock.json 2>/dev/null || true)
            if [ "$NPM_BEFORE" = "$NPM_AFTER" ]; then
                ok "npm packages up to date"
            elif pgrep -f "cloudflared tunnel" >/dev/null 2>&1; then
                # Restarting the service would also stop the tunnel it started
                ok "npm packages updated"
                warn "Not restarting the service: download links are active and would stop."
                info "New packages load at the next reboot or atemrestart."
            else
                ok "npm packages updated - restarting service..."
                sudo systemctl restart atem-monitor
            fi
        fi
    else
        warn "$PROJECT_DIR/package.json not found (run --install first)"
    fi

    echo
    ok "Update check complete."
}

# ---- cmd_status ----------------------------------------------
# Show service status + config
cmd_status() {
    section "ATEM AGENT STATUS V${SCRIPT_VERSION}"

    header "Service"
    sudo systemctl status atem-monitor --no-pager -l 2>/dev/null || true
    header "Recent Logs (last 20 lines)"
    journalctl -u atem-monitor --no-pager -n 20 2>/dev/null || true
    header "Config ($CONFIG_FILE)"
    if [ -f "$CONFIG_FILE" ]; then
        # Show config without SMTP password
        grep -v "^SMTP_PASS=" "$CONFIG_FILE" | grep -v "^#" | grep -v "^$" || true
        echo "  SMTP_PASS=(hidden)"
    else
        err "Config not found at $CONFIG_FILE"
    fi
}

# ---- cmd_run -------------------------------------------------
# Normal pipeline (called by monitor.js)
cmd_run() {
    load_config
    _pipeline_run false
}

# ---- cmd_on_demand -------------------------------------------
# Bypass day/time guards
cmd_on_demand() {
    load_config
    info "ON-DEMAND MODE ACTIVE: Bypassing time checks."
    _pipeline_run true
}

# ---- cmd_renotify --------------------------------------------
# Resend email with existing files
cmd_renotify() {
    load_config

    local RENOTIFY_DATE="${1:-}"
    info "RENOTIFY MODE: Skipping download, using existing files."

    local DEST_DIR="$HOME_DIR/atem"
    local -a AUDIO_FILES=()
    local -a DOWNLOADED_FILES=()
    local MATCH_PREFIX

    if [[ -n "$RENOTIFY_DATE" ]]; then
        MATCH_PREFIX="$RENOTIFY_DATE"
    else
        MATCH_PREFIX=$(date +"%Y-%m%d")
    fi

    info "Renotify: looking for files matching ${MATCH_PREFIX}* in $DEST_DIR"

    while IFS= read -r f; do
        case "$f" in
            *.mp4) DOWNLOADED_FILES+=("$f") ;;
            *.m4a) AUDIO_FILES+=("$f") ;;
        esac
    done < <(find "$DEST_DIR" -maxdepth 1 -name "${MATCH_PREFIX}*" \( -name "*.mp4" -o -name "*.m4a" \) | sort)

    if [ "${#DOWNLOADED_FILES[@]}" -eq 0 ] && [ "${#AUDIO_FILES[@]}" -eq 0 ]; then
        err "No files found matching ${MATCH_PREFIX}* in $DEST_DIR"
        exit 1
    fi

    email_log info "📋 " "Found ${#DOWNLOADED_FILES[@]} video file(s) and ${#AUDIO_FILES[@]} audio file(s)"

    _tunnel_and_notify "$DEST_DIR" DOWNLOADED_FILES AUDIO_FILES
}

# ---- cmd_test_email ------------------------------------------
# SMTP smoke test
cmd_test_email() {
    load_config
    info "RUNNING EMAIL TEST..."
    ENABLE_EMAIL="true"
    send_notification "TEST SUCCESS" "This is a test email.\nSMTP settings are correct!"
}

# ---- cmd_alert -----------------------------------------------
# SUBJECT BODY: alert email (called by monitor.js)
cmd_alert() {
    load_config
    send_notification "${1:-ALERT}" "${2:-No details provided.}"
}

# ---- cmd_test_record -----------------------------------------
# Trigger ATEM recording
cmd_test_record() {
    info "TRIGGERING ATEM RECORDING..."
    /usr/bin/node "$HOME_DIR/atem-monitor-js/trigger.js" record
}

# ---- cmd_test_stream -----------------------------------------
# Trigger ATEM streaming
cmd_test_stream() {
    info "TRIGGERING ATEM STREAM..."
    /usr/bin/node "$HOME_DIR/atem-monitor-js/trigger.js" stream
}

# ---- cmd_help ------------------------------------------------
# Usage guide
cmd_help() {
    section "ATEM AGENT HELP V${SCRIPT_VERSION}"
    cat <<HELP

USAGE:
  atem-agent.sh [FLAG] [ARG]

FLAGS:
  (no flag) or --install
                 Full install: apt dependencies, Node.js packages,
                 JS files, config, sudoers rule, service.
                 Safe to re-run - preserves existing atem.config.

  --update       Check and update installed components: apt packages
                 (nodejs, npm, lftp, swaks, ffmpeg, fastfetch,
                 smartmontools, speedtest), cloudflared binary, and
                 npm packages in atem-monitor-js.

  --status       Show systemd service status, last 20 journal lines,
                 and a summary of current config values.

  --run          Normal pipeline: download latest MP4s from ATEM FTP,
                 extract audio if enabled, start tunnel if enabled,
                 send notification email.
                 Day/time guards apply (DOWNLOAD_DAY, DOWNLOAD_AFTER_HOUR).
                 This is what monitor.js calls on recording stop.

  --on-demand    Same as --run but bypasses day/time guards. Runs the
                 full pipeline immediately regardless of day or hour.

  --renotify [DATE]
                 Skip download and extraction. Find existing files in
                 ~/atem/ matching today's date (or optional DATE in
                 YYYY-MMDD format), start a fresh tunnel, resend email.
                 Use if the tunnel died after files were downloaded.
                 Example: atem-agent.sh --renotify 2026-1019

  --test-email   Send a test email using current SMTP settings.
                 Does not download, extract, or start a tunnel.

  --test-record  Connect to ATEM and trigger START RECORDING.

  --test-stream  Connect to ATEM and trigger START STREAMING.

  --alert SUBJECT BODY
                 Internal: used by monitor.js to email an alert when a
                 scheduled record/stream fails or starts late.

  --help, -h     Show this help text.

CONFIG FILE:  ~/atem.config
  All settings are in this file. Re-run --install to add new keys.

  CONNECTION:
    ATEM_IP                   IP address of the ATEM switcher
    ATEM_SOURCE_DIR           FTP directory on the ATEM to download from

  SCHEDULE:
    ENABLE_AUTO_RECORD="true|false"
    RECORD_START_TIME="HH:MM"     Time to start recording (24h)
    FORCE_NEW_RECORDING="true|false"
        If recording is active at RECORD_START_TIME, stop it, wait 10s,
        start fresh. Prevents sunday school merging with the sermon.
    ENABLE_AUTO_STREAM="true|false"
    STREAM_START_TIME="HH:MM"     Time to start streaming (24h)
    If the ATEM is offline at a start time, an alert is emailed and
    the start is retried for 15 minutes.

  DOWNLOAD:
    ENABLE_DOWNLOAD="true|false"
    DOWNLOAD_DAY="N"
        Day(s) to allow downloads. 1=Mon 2=Tue 3=Wed 4=Thu 5=Fri
        6=Sat 7=Sun. Comma-separated for multiple days: "3,7"
        Required - no default.
    DOWNLOAD_AFTER_HOUR="H"
        Only proceed if recording stops at or after this hour (24h).
        Required - no default.

  AUDIO:
    ENABLE_AUDIO_EXTRACT="true|false"
        Extract AAC audio from MP4s as M4A (stream copy, no re-encoding).

  TUNNEL:
    ENABLE_TUNNEL="true|false"
        Start a Cloudflare quick tunnel serving the atem/ folder.
        Self-updates cloudflared. Retries up to 5 times on failure.
    EMAIL_LINK_AUDIO="true|false"
        Include M4A direct download links in the email.
        Requires ENABLE_TUNNEL and ENABLE_AUDIO_EXTRACT.
    EMAIL_LINK_VIDEO="true|false"
        Include MP4 direct download links in the email.
        Requires ENABLE_TUNNEL.

  EMAIL:
    ENABLE_EMAIL="true|false"
    SMTP_SERVER / SMTP_PORT          Email server connection
    SMTP_USER / SMTP_PASS            Email auth (use app password for Gmail)
    EMAIL_FROM / EMAIL_FROM_NAME     Sender identity
    EMAIL_TO                         Recipient(s), comma-separated
    EMAIL_SUBJECT_PREFIX             Prefix added to all email subjects

EXAMPLES:
  Initial setup:
    sudo ./atem-agent.sh

  Run pipeline immediately (bypass guards):
    ~/atem-agent.sh --on-demand

  Check system status:
    ~/atem-agent.sh --status

  Resend email with today's already-downloaded files:
    ~/atem-agent.sh --renotify

  Test email is working:
    ~/atem-agent.sh --test-email

  Trigger ATEM recording manually:
    ~/atem-agent.sh --test-record

HELP
}

# ---- Private helpers -----------------------------------------
# _deploy_js_files - write monitor.js and trigger.js
_deploy_js_files() {
    info "Deploying JS files to $PROJECT_DIR..."

    # trigger.js
    cat > "$TRIGGER_SCRIPT" <<JSEOF
const { Atem } = require('atem-connection');
const fs = require('fs');

// Load Config
const configPath = '${CONFIG_FILE}';
const config = {};
try {
    const fileContent = fs.readFileSync(configPath, 'utf8');
    fileContent.split('\n').forEach(line => {
        const match = line.match(/^\s*([A-Z_]+)=["']?(.*?)["']?\s*$/);
        if (match) config[match[1]] = match[2];
    });
} catch (e) { console.error('Config Error:', e); process.exit(1); }

const ATEM_IP = config.ATEM_IP || '${DEFAULT_ATEM_IP}';
const command = process.argv[2];

console.log(\`[*] Connecting to ATEM at \${ATEM_IP}...\`);
const myAtem = new Atem();

myAtem.on('connected', async () => {
    console.log('[+] Connected.');
    try {
        if (command === 'record') {
            console.log('[*] Sending START RECORDING command...');
            await myAtem.startRecording();
            console.log('[+] Command Sent.');
        } else if (command === 'stream') {
            console.log('[*] Sending START STREAMING command...');
            await myAtem.startStreaming();
            console.log('[+] Command Sent.');
        } else {
            console.log('[x] Unknown command.');
        }
    } catch (e) {
        console.error('[x] Error sending command:', e);
    }
    setTimeout(() => {
        myAtem.disconnect();
        process.exit(0);
    }, 500);
});

myAtem.on('error', (e) => {
    console.error('[x] Connection Error:', e);
    process.exit(1);
});

myAtem.connect(ATEM_IP);
JSEOF

    # monitor.js
    cat > "$PROJECT_DIR/monitor.js" <<JSEOF
const { Atem, AtemConnectionStatus } = require('atem-connection');
const { exec, execFile } = require('child_process');
const fs = require('fs');

const configPath = '${CONFIG_FILE}';
const config = {};
function loadConfig() {
    try {
        const fileContent = fs.readFileSync(configPath, 'utf8');
        fileContent.split('\n').forEach(line => {
            const match = line.match(/^\s*([A-Z_]+)=["']?(.*?)["']?\s*$/);
            if (match) config[match[1]] = match[2];
        });
    } catch (e) { console.error('Config Load Error'); }
}
loadConfig();

const ATEM_IP = config.ATEM_IP || '${DEFAULT_ATEM_IP}';
const AGENT_SCRIPT = '${AGENT_SCRIPT}';
const SCRIPT_TO_RUN = AGENT_SCRIPT + ' --run';

const RETRY_MINUTES = 15;        // keep retrying a failed scheduled start this long
const COMMAND_TIMEOUT = 15000;   // ms to wait for the ATEM to acknowledge a command

console.log('-------------------------------------');
console.log('[*] ATEM MONITOR STARTED');
console.log('-------------------------------------');

const myAtem = new Atem();
let wasRecording = false;
let recordTriggered = false;
let streamTriggered = false;

myAtem.on('connected', () => {
    console.log(\`[+] Connected to ATEM\`);
    if (myAtem.state && myAtem.state.recording && myAtem.state.recording.status) {
        wasRecording = myAtem.state.recording.status.state === 1;
    }
});

myAtem.on('stateChanged', (state, pathToChange) => {
    if (pathToChange.some(path => path.includes('recording.status'))) {
        const isRecording = state.recording.status.state === 1;
        if (wasRecording !== isRecording) {
            if (isRecording) {
                console.log('[*] RECORDING STARTED');
            } else {
                console.log('[*] RECORDING STOPPED -> Triggering Download...');
                exec(\`\${SCRIPT_TO_RUN}\`, (error, stdout, stderr) => {
                    if (stdout) console.log(stdout.trim());
                });
            }
            wasRecording = isRecording;
        }
    }
});

// SCHEDULED STARTS
const sleep = (ms) => new Promise(resolve => setTimeout(resolve, ms));
const hhmm = (d) => \`\${String(d.getHours()).padStart(2, '0')}:\${String(d.getMinutes()).padStart(2, '0')}\`;

function isRecordingNow() {
    // State is stale while disconnected, so only trust it when connected
    if (myAtem.status !== AtemConnectionStatus.CONNECTED) return false;
    const rec = myAtem.state && myAtem.state.recording;
    return !!(rec && rec.status && rec.status.state === 1);
}

function sendAlert(subject, lines) {
    execFile(AGENT_SCRIPT, ['--alert', subject, lines.join('\n')], (error, stdout) => {
        if (stdout && stdout.trim()) console.log(stdout.trim());
        if (error) console.log(\`[x] Alert email failed: \${subject}\`);
    });
}

// Send one command; fails if the ATEM is offline, rejects it, or never answers
async function sendToAtem(command) {
    if (myAtem.status !== AtemConnectionStatus.CONNECTED) throw new Error('ATEM not connected');
    let timer;
    const timeout = new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error('ATEM did not respond')), COMMAND_TIMEOUT);
    });
    try { await Promise.race([command(), timeout]); } finally { clearTimeout(timer); }
}

async function startRecord(isRetry) {
    if (isRecordingNow()) {
        // On a retry, someone may have already started it by hand - leave it alone
        if (isRetry) return;
        if (config.FORCE_NEW_RECORDING === 'true') {
            console.log('[*] Recording already active - stopping for fresh start');
            await sendToAtem(() => myAtem.stopRecording());
            await sleep(10000);
        }
    }
    await sendToAtem(() => myAtem.startRecording());
}

async function startStream() {
    await sendToAtem(() => myAtem.startStreaming());
}

const jobs = {
    record: { name: 'Auto-Record', enableKey: 'ENABLE_AUTO_RECORD', start: startRecord, pending: false },
    stream: { name: 'Auto-Stream', enableKey: 'ENABLE_AUTO_STREAM', start: startStream, pending: false }
};

function triggerJob(job) {
    console.log(\`[*] TRIGGER: \${job.name}\`);
    job.pending = true;
    job.busy = false;
    job.failed = false;
    job.scheduled = hhmm(new Date());
    job.deadline = Date.now() + RETRY_MINUTES * 60000;
}

async function runJob(job) {
    if (!job.pending || job.busy) return;
    if (config[job.enableKey] !== 'true') { job.pending = false; return; }
    if (job.failed && Date.now() > job.deadline) {
        job.pending = false;
        console.log(\`[x] \${job.name} gave up after \${RETRY_MINUTES} minutes\`);
        return;
    }
    job.busy = true;
    try {
        await job.start(job.failed);
        job.pending = false;
        if (job.failed) {
            const at = hhmm(new Date());
            console.log(\`[+] \${job.name} started late at \${at}\`);
            sendAlert(\`\${job.name} started late\`, [
                \`\${job.name} was scheduled for \${job.scheduled} and started at \${at}.\`
            ]);
        }
    } catch (e) {
        // Log and email the first failure only; later retries stay quiet
        if (!job.failed) {
            job.failed = true;
            const reason = String((e && e.message) || e).split('\n')[0];
            const until = hhmm(new Date(job.deadline));
            console.log(\`[!] \${job.name} failed - \${reason}. Retrying until \${until}\`);
            sendAlert(\`\${job.name} FAILED\`, [
                \`\${job.name} did not start at \${job.scheduled}.\`,
                \`Reason: \${reason} (\${ATEM_IP})\`,
                '',
                \`Retrying until \${until}. You will get another email if it starts.\`,
                'If not, check that the ATEM is powered on and connected to the network.'
            ]);
        }
    } finally {
        job.busy = false;
    }
}

// SCHEDULER
setInterval(() => {
    loadConfig();
    const now = new Date();
    const day = now.getDay();
    const currentTime = hhmm(now);

    if (currentTime === '00:00') { recordTriggered = false; streamTriggered = false; }

    // DOWNLOAD_DAY uses ISO weekday (1=Mon...7=Sun); JS getDay() uses 0=Sun...6=Sat
    // Supports comma-separated list e.g. "3,7"
    const configDays = (config.DOWNLOAD_DAY || '7').split(',').map(d => {
        const n = parseInt(d.trim(), 10);
        return n === 7 ? 0 : n;
    });
    if (!configDays.includes(day)) return;

    if (config.ENABLE_AUTO_RECORD === 'true' && currentTime === config.RECORD_START_TIME && !recordTriggered) {
        recordTriggered = true;
        triggerJob(jobs.record);
    }
    if (config.ENABLE_AUTO_STREAM === 'true' && currentTime === config.STREAM_START_TIME && !streamTriggered) {
        streamTriggered = true;
        triggerJob(jobs.stream);
    }
    runJob(jobs.record);
    runJob(jobs.stream);
}, 10000);

myAtem.connect(ATEM_IP);
JSEOF

    chown -R "$CURRENT_USER:$CURRENT_USER" "$PROJECT_DIR"
    chown "$CURRENT_USER:$CURRENT_USER" "$TRIGGER_SCRIPT" 2>/dev/null || true
    info "JS files deployed."
}

# _setup_config - create config if absent, then add missing keys
_setup_config() {
    if [ -f "$CONFIG_FILE" ]; then
        info "Config file exists. Preserving settings."
    else
        info "Creating Central Config at $CONFIG_FILE..."
        cat > "$CONFIG_FILE" <<EOF
# ===================================================
# ATEM AUTOMATION CONFIGURATION
# ===================================================

# --- CONNECTION ---
ATEM_IP="${DEFAULT_ATEM_IP}"
ATEM_SOURCE_DIR="${DEFAULT_ATEM_SOURCE_DIR}"

# --- SCHEDULE (24-Hour Format: HH:MM) ---
ENABLE_AUTO_RECORD="true"
RECORD_START_TIME="09:55"
# If recording is already active at RECORD_START_TIME (e.g. a volunteer
# started it early for sunday school), stop it, wait 10 seconds, then
# start a fresh recording so the sermon is its own file.
FORCE_NEW_RECORDING="false"

ENABLE_AUTO_STREAM="true"
STREAM_START_TIME="09:58"

# --- DOWNLOAD & NOTIFICATION ---
ENABLE_DOWNLOAD="true"
ENABLE_EMAIL="true"
# Day(s) of week on which downloads are allowed. 1=Mon 2=Tue 3=Wed 4=Thu 5=Fri 6=Sat 7=Sun
# Single day or comma-separated list (e.g. "3,7" for Wed and Sun)
DOWNLOAD_DAY="7"
# Only download if recording stops at or after this hour (24h, no leading zero).
# There is no default - this must be set.
DOWNLOAD_AFTER_HOUR="11"

# --- AUDIO EXTRACTION ---
# Extract AAC audio from downloaded MP4 files as M4A (stream copy, no re-encoding)
ENABLE_AUDIO_EXTRACT="false"

# --- CLOUDFLARE TUNNEL ---
# Start a Cloudflare tunnel after download/extraction and include links in the email.
ENABLE_TUNNEL="false"
# Include a direct download link for each M4A audio file in the notification email.
EMAIL_LINK_AUDIO="true"
# Include a direct download link for each MP4 video file in the notification email.
EMAIL_LINK_VIDEO="false"

# --- EMAIL SETTINGS ---
SMTP_SERVER="smtp.gmail.com"
SMTP_PORT="587"
SMTP_USER="your_email@gmail.com"
SMTP_PASS="your_app_password"
EMAIL_FROM="your_email@gmail.com"
EMAIL_FROM_NAME="ATEM Monitor"
EMAIL_TO="your_email@gmail.com, second_email@gmail.com"
EMAIL_SUBJECT_PREFIX="[ATEM-Pi]"
EOF
        chown "$CURRENT_USER:$CURRENT_USER" "$CONFIG_FILE"
        chmod 600 "$CONFIG_FILE"
    fi

    info "Checking config for missing keys..."
    add_config_if_missing "ATEM_IP"              "$DEFAULT_ATEM_IP"     "IP address of the ATEM switcher"
    add_config_if_missing "ATEM_SOURCE_DIR"      "$DEFAULT_ATEM_SOURCE_DIR" "FTP directory on the ATEM to download from"
    add_config_if_missing "ENABLE_AUTO_RECORD"   "true"                 "Auto-start ATEM recording at RECORD_START_TIME"
    add_config_if_missing "RECORD_START_TIME"    "09:55"                "Time to start recording (24h HH:MM)"
    add_config_if_missing "FORCE_NEW_RECORDING"  "false"                "If recording is active at RECORD_START_TIME, stop it and start fresh"
    add_config_if_missing "ENABLE_AUTO_STREAM"   "true"                 "Auto-start ATEM streaming at STREAM_START_TIME"
    add_config_if_missing "STREAM_START_TIME"    "09:58"                "Time to start streaming (24h HH:MM)"
    add_config_if_missing "ENABLE_DOWNLOAD"      "true"                 "Enable FTP download from ATEM after recording stops"
    add_config_if_missing "DOWNLOAD_DAY"         "7"                    "Day(s) to allow downloads. 1=Mon...7=Sun. Comma-separated: 3,7"
    add_config_if_missing "DOWNLOAD_AFTER_HOUR"  "11"                   "Only download if recording stops at or after this hour (24h). Required."
    add_config_if_missing "ENABLE_EMAIL"         "true"                 "Send notification email when pipeline completes"
    add_config_if_missing "SMTP_SERVER"          "smtp.gmail.com"       "SMTP server hostname"
    add_config_if_missing "SMTP_PORT"            "587"                  "SMTP port"
    add_config_if_missing "SMTP_USER"            "your_email@gmail.com" "SMTP auth username"
    add_config_if_missing "SMTP_PASS"            "your_app_password"    "SMTP auth password (use an app password for Gmail)"
    add_config_if_missing "EMAIL_FROM"           "your_email@gmail.com" "Sender address"
    add_config_if_missing "EMAIL_FROM_NAME"      "ATEM Monitor"         "Sender display name"
    add_config_if_missing "EMAIL_TO"             "your_email@gmail.com" "Recipient(s) comma-separated"
    add_config_if_missing "EMAIL_SUBJECT_PREFIX" "[ATEM-Pi]"            "Prefix added to all email subjects"
    add_config_if_missing "ENABLE_AUDIO_EXTRACT" "false"                "Extract AAC audio from downloaded MP4s as M4A (stream copy)"
    add_config_if_missing "ENABLE_TUNNEL"        "false"                "Start a Cloudflare tunnel after processing"
    add_config_if_missing "EMAIL_LINK_AUDIO"     "true"                 "Include direct M4A links in email (requires ENABLE_TUNNEL + ENABLE_AUDIO_EXTRACT)"
    add_config_if_missing "EMAIL_LINK_VIDEO"     "false"                "Include direct MP4 links in email (requires ENABLE_TUNNEL)"
}

# _setup_aliases - manage ~/.bashrc aliases
_setup_aliases() {
    local BASHRC="$HOME_DIR/.bashrc"
    info "Setting up aliases..."

    # Remove old alias names from previous installs
    for OLD_ALIAS in checkatem logatem restartatem checkdrive ff atemcheck drivecheck; do
        sed -i "/^alias ${OLD_ALIAS}=/d" "$BASHRC"
    done

    declare -A ATEM_ALIASES=(
        ["atemstatus"]="sudo systemctl status atem-monitor --no-pager -l"
        ["atemlog"]="journalctl -u atem-monitor --no-pager"
        ["atemrestart"]="sudo systemctl restart atem-monitor"
    )

    for ALIAS_NAME in "${!ATEM_ALIASES[@]}"; do
        local ALIAS_CMD="${ATEM_ALIASES[$ALIAS_NAME]}"
        local ALIAS_LINE="alias ${ALIAS_NAME}='${ALIAS_CMD}'"
        sed -i "/^alias ${ALIAS_NAME}=/d" "$BASHRC"
        echo "$ALIAS_LINE" >> "$BASHRC"
        info "alias ${ALIAS_NAME} set."
    done

    # drivestatus - remove any previous form (alias or function) then write alias
    sed -i "/^alias drivestatus=/d" "$BASHRC"
    python3 -c "
import re
content = open('$BASHRC').read()
content = re.sub(r'# BEGIN drivestatus\n.*?# END drivestatus\n', '', content, flags=re.DOTALL)
open('$BASHRC', 'w').write(content)
"
    # Write alias via heredoc - avoids all shell quoting layers
    cat >> "$BASHRC" <<'DRIVESTATUS_ALIAS'
alias drivestatus='sudo smartctl -i -H -A /dev/sda | awk '\''/^SMART Attributes Data Structure/ {skip=1} !skip {print} /Wear_Leveling_Count|Media_Wearout_Indicator|Percent_Lifetime_Remain|SSD_Life_Left/ {h=$4+0} END {if (h!="") print "Drive health: " h "%\n"}'\'''
DRIVESTATUS_ALIAS
    info "alias drivestatus set."
}

# _deploy_service - write service unit and restart
_deploy_service() {
    info "Deploying systemd service..."

    # Copy this script to the user's home if it isn't there already
    if [ "$SCRIPT_REAL_PATH" != "$AGENT_SCRIPT" ]; then
        cp "$SCRIPT_REAL_PATH" "$AGENT_SCRIPT"
        chown "$CURRENT_USER:$CURRENT_USER" "$AGENT_SCRIPT"
        chmod 700 "$AGENT_SCRIPT"
        info "Installed script to $AGENT_SCRIPT"
    fi

    sudo bash -c "cat > $SERVICE_FILE" <<EOF
[Unit]
Description=ATEM Automation System
After=network-online.target
Wants=network-online.target
[Service]
User=$CURRENT_USER
WorkingDirectory=$PROJECT_DIR
ExecStart=/usr/bin/node monitor.js
Restart=always
RestartSec=5
SuccessExitStatus=143
[Install]
WantedBy=multi-user.target
EOF

    sudo systemctl daemon-reload
    sudo systemctl enable atem-monitor
    sudo systemctl restart atem-monitor
    info "Service deployed and restarted."
}

# _pipeline_run ON_DEMAND_BOOL
# Core download -> extract -> tunnel -> email pipeline
_pipeline_run() {
    local ON_DEMAND="${1:-false}"

    if [ "${ENABLE_DOWNLOAD:-true}" != "true" ] && [ "$ON_DEMAND" = "false" ]; then
        info "Downloads Disabled in Config. Exiting."
        exit 0
    fi

    local CURRENT_DAY CURRENT_HOUR
    CURRENT_DAY=$(date +%u)
    CURRENT_HOUR=$(date +%H)

    if [ "$ON_DEMAND" = "false" ]; then
        if [[ -z "${DOWNLOAD_DAY:-}" ]]; then die "DOWNLOAD_DAY is not set in config."; fi
        if [[ -z "${DOWNLOAD_AFTER_HOUR:-}" ]]; then die "DOWNLOAD_AFTER_HOUR is not set in config."; fi

        local DAY_MATCH=false
        IFS=',' read -ra DOWNLOAD_DAYS <<< "$DOWNLOAD_DAY"
        for D in "${DOWNLOAD_DAYS[@]}"; do
            if [ "$CURRENT_DAY" -eq "${D// /}" ]; then DAY_MATCH=true; break; fi
        done
        if [ "$DAY_MATCH" = false ]; then
            info "Not a configured download day (${DOWNLOAD_DAY}). Skipping."
            exit 0
        fi
        if [ "$CURRENT_HOUR" -lt "$DOWNLOAD_AFTER_HOUR" ]; then
            info "Before ${DOWNLOAD_AFTER_HOUR}:00. Skipping."
            exit 0
        fi
    fi

    info "Waiting 5 seconds..."
    sleep 5
    set -u

    local DEST_DIR="$HOME_DIR/atem"
    local TIMEOUT=5

    if ! command -v lftp >/dev/null 2>&1; then die "lftp missing."; fi
    mkdir -p "$DEST_DIR"
    if ! ping -c 1 -W 1 "$ATEM_IP" >/dev/null 2>&1; then die "ATEM unreachable."; fi

    info "Listing files..."
    local RAW_LIST
    RAW_LIST=$(lftp -c "set net:max-retries 1; set net:timeout $TIMEOUT; open ftp://anonymous:@$ATEM_IP; cd $ATEM_SOURCE_DIR; cls --long --time-style=long-iso") || die "FTP Error"
    if [[ -z "$RAW_LIST" ]]; then die "No files returned."; fi

    local TMP_LIST
    TMP_LIST=$(echo "$RAW_LIST" | awk '{
        date_idx = 0
        for (i=1; i<=NF; i++) { if ($i ~ /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/) { date_idx = i; break } }
        if (date_idx == 0) next
        date = $date_idx
        name_start = date_idx + 2
        name = ""
        for (i=name_start; i<=NF; i++) { name = name $i " " }
        sub(/ $/, "", name)
        if (name == "") next
        if (tolower(name) !~ /\.mp4$/) next
        if (name ~ /^\._/) next
        print date "|" name
    }')

    if [[ -z "$TMP_LIST" ]]; then die "No .mp4 files found."; fi

    local LATEST_DATE
    LATEST_DATE=$(echo "$TMP_LIST" | cut -d'|' -f1 | sort -u | tail -n 1)
    if [[ -z "$LATEST_DATE" ]]; then die "No date found."; fi
    email_log info "📅 " "Latest Date: $LATEST_DATE"

    local LATEST_MP4
    LATEST_MP4=$(echo "$TMP_LIST" | awk -F'|' -v d="$LATEST_DATE" '$1==d {print $2}' | sort)

    local FILE_PREFIX COUNT
    FILE_PREFIX=$(date -d "$LATEST_DATE" +"%Y-%m%d")
    COUNT=1
    local -a DOWNLOADED_FILES=()

    info "Downloading..."
    while IFS= read -r file; do
        local NEW_NAME="${FILE_PREFIX}-${COUNT}.mp4"
        local LOCAL_PATH="$DEST_DIR/$NEW_NAME"
        if [ -f "$LOCAL_PATH" ]; then
            email_log warn "   ⚠️ " "Exists: $NEW_NAME"
        else
            email_log info "   ➡️  " "$file -> $NEW_NAME"
            # Under a temporary name until it is complete: a dropped download used
            # to look finished to every later run
            rm -f "$LOCAL_PATH.part"
            lftp -c "set net:timeout $TIMEOUT; open ftp://anonymous:@$ATEM_IP; cd $ATEM_SOURCE_DIR; get \"$file\" -o \"$LOCAL_PATH.part\"" || { rm -f "$LOCAL_PATH.part"; die "Download failed"; }
            mv -f "$LOCAL_PATH.part" "$LOCAL_PATH"
            email_log ok "   ✅ " "Saved"
            DOWNLOADED_FILES+=("$LOCAL_PATH")
        fi
        COUNT=$((COUNT+1))
    done <<< "$LATEST_MP4"

    # Audio extraction
    local -a AUDIO_FILES=()

    if [ "${ENABLE_AUDIO_EXTRACT:-false}" = "true" ]; then
        if ! command -v ffmpeg >/dev/null 2>&1; then
            email_log warn "⚠️ " "ffmpeg not found - skipping audio extraction"
        elif [ "${#DOWNLOADED_FILES[@]}" -eq 0 ]; then
            info "No new files downloaded - skipping audio extraction."
        else
            info "Extracting audio..."
            for MP4_PATH in "${DOWNLOADED_FILES[@]}"; do
                local M4A_PATH="${MP4_PATH%.mp4}.m4a"
                if [ -f "$M4A_PATH" ]; then
                    email_log warn "   ⚠️ " "Audio exists: $(basename "$M4A_PATH")"
                    AUDIO_FILES+=("$M4A_PATH")
                else
                    info "$(basename "$MP4_PATH") -> $(basename "$M4A_PATH")"
                    if ffmpeg -i "$MP4_PATH" -vn -acodec copy "$M4A_PATH" -y -loglevel error 2>&1; then
                        email_log ok "   ✅ " "Audio extracted: $(basename "$M4A_PATH")"
                        AUDIO_FILES+=("$M4A_PATH")
                    else
                        rm -f "$M4A_PATH"
                        email_log err "   ❌ " "Audio extraction failed for $(basename "$MP4_PATH")"
                    fi
                fi
            done
        fi
    fi

    # Clean up old recordings if disk is above 90%
    _cleanup_old_recordings "$DEST_DIR" "$FILE_PREFIX"

    _tunnel_and_notify "$DEST_DIR" DOWNLOADED_FILES AUDIO_FILES
}

# _cleanup_old_recordings DEST_DIR CURRENT_PREFIX
# After a successful copy, remove oldest date-grouped recordings until disk usage
# on the atem partition is at or below 90%. Never deletes files from CURRENT_PREFIX.
_cleanup_old_recordings() {
    local DEST_DIR="$1"
    local CURRENT_PREFIX="$2"

    # Get disk usage % for the partition containing DEST_DIR
    local USAGE
    USAGE=$(df --output=pcent "$DEST_DIR" | tail -1 | tr -d ' %')

    if [[ "$USAGE" -le 90 ]]; then
        return 0
    fi

    info "Disk at ${USAGE}% - cleaning old recordings to get below 90%..."

    # Collect all date prefixes in DEST_DIR except the current run's
    local -a PREFIXES
    mapfile -t PREFIXES < <(
        find "$DEST_DIR" -maxdepth 1 \( -name "*.mp4" -o -name "*.m4a" \) \
        | sed 's|.*/||; s/-[0-9]*\.\(mp4\|m4a\)$//' \
        | sort -u \
        | grep -v "^${CURRENT_PREFIX}$"
    )

    if [[ ${#PREFIXES[@]} -eq 0 ]]; then
        email_log warn "⚠️ " "Disk at ${USAGE}% but no old recordings to remove - manual cleanup needed"
        return 0
    fi

    for PREFIX in "${PREFIXES[@]}"; do
        USAGE=$(df --output=pcent "$DEST_DIR" | tail -1 | tr -d ' %')
        if [[ "$USAGE" -le 90 ]]; then
            break
        fi
        local FILES_DELETED=()
        while IFS= read -r f; do
            rm -f "$f"
            FILES_DELETED+=("$(basename "$f")")
        done < <(find "$DEST_DIR" -maxdepth 1 -name "${PREFIX}-*" \( -name "*.mp4" -o -name "*.m4a" \))
        if [[ ${#FILES_DELETED[@]} -gt 0 ]]; then
            email_log info "🗑️  " "Removed old recording set ${PREFIX} ($(IFS=', '; echo "${FILES_DELETED[*]}"))"
        fi
    done

    USAGE=$(df --output=pcent "$DEST_DIR" | tail -1 | tr -d ' %')
    if [[ "$USAGE" -gt 90 ]]; then
        email_log warn "⚠️ " "Disk still at ${USAGE}% after removing all old recordings - manual cleanup needed"
    else
        email_log info "💾 " "Disk now at ${USAGE}% after cleanup"
    fi
}

# _tunnel_and_notify DEST_DIR DOWNLOADED_FILES_REF AUDIO_FILES_REF
# Shared tunnel + email block used by both _pipeline_run and cmd_renotify
_tunnel_and_notify() {
    local DEST_DIR="$1"
    # Indirect array references (bash nameref)
    local -n _DOWNLOADED="$2"
    local -n _AUDIO="$3"

    local TUNNEL_URL=""
    local CF_LOG="$PROJECT_DIR/atem-cloudflared.log"
    local HTTPD_LOG="$PROJECT_DIR/atem-httpd.log"

    # Remove logs from previous runs. They live in a folder the user owns, so
    # this also works on root-owned files left by a manual "sudo" run (in /tmp
    # it did not, and set -e then ended the run before the tunnel and email).
    rm -f "$CF_LOG" "$HTTPD_LOG"

    if [ "${ENABLE_TUNNEL:-false}" = "true" ]; then
        if ! command -v cloudflared >/dev/null 2>&1; then
            email_log warn "⚠️ " "cloudflared not found - skipping tunnel"
        else
            local CF_BIN_ARCH CF_URL
            CF_BIN_ARCH=$(_cf_arch)
            CF_URL="https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${CF_BIN_ARCH}"

            # Update before starting the tunnel. A failure never stops the run.
            local CF_INSTALLED CF_LATEST
            CF_INSTALLED=$(_cf_version)
            CF_LATEST=$(curl -fsSL "https://api.github.com/repos/cloudflare/cloudflared/releases/latest" \
                        | grep '"tag_name"' | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)

            if [[ -z "$CF_INSTALLED" ]]; then
                # Installed binary will not run - replace it
                if _cf_download_binary "$CF_URL"; then
                    email_log info "☁️  " "cloudflared reinstalled v$(_cf_version)"
                else
                    email_log warn "⚠️ " "cloudflared is broken and reinstall failed (${CF_ERROR})"
                fi
            elif [[ -z "$CF_LATEST" ]]; then
                email_log info "☁️  " "cloudflared v${CF_INSTALLED} (update check unavailable)"
            elif [[ "$CF_INSTALLED" == "$CF_LATEST" ]]; then
                email_log info "☁️  " "cloudflared up to date v${CF_INSTALLED}"
            elif _cf_download_binary "$CF_URL"; then
                email_log info "☁️  " "cloudflared updated v${CF_INSTALLED} -> v$(_cf_version)"
            else
                email_log warn "⚠️ " "cloudflared update to v${CF_LATEST} failed (${CF_ERROR}) - using v${CF_INSTALLED}"
            fi

            # Kill any previous tunnel and HTTP server
            pkill -f "cloudflared tunnel" 2>/dev/null || true
            pkill -f "AtemFileHandler" 2>/dev/null || true
            sleep 2

            # Start Python HTTP server (stays up across tunnel retries). The extra
            # argument is only there so the pkill above can find it.
            python3 - "$DEST_DIR" AtemFileHandler <<'PYEOF' > "$HTTPD_LOG" 2>&1 &
import http.server
import socketserver
import os
import sys

DIRECTORY = sys.argv[1] if len(sys.argv) > 1 else '.'
PORT = 8080
DOWNLOAD_EXTENSIONS = {'.mp4', '.m4a'}

class AtemFileHandler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=DIRECTORY, **kwargs)

    def send_head(self):
        path = self.translate_path(self.path)
        _, ext = os.path.splitext(path)
        if os.path.isfile(path) and ext.lower() in DOWNLOAD_EXTENSIONS:
            try:
                f = open(path, 'rb')
            except OSError:
                self.send_error(404, 'File not found')
                return None
            stat = os.fstat(f.fileno())
            filename = os.path.basename(path)
            self.send_response(200)
            self.send_header('Content-Type', 'application/octet-stream')
            self.send_header('Content-Disposition', f'attachment; filename="{filename}"')
            self.send_header('Content-Length', str(stat.st_size))
            self.send_header('Last-Modified', self.date_time_string(stat.st_mtime))
            self.end_headers()
            return f
        return super().send_head()

    def log_message(self, format, *args):
        pass  # suppress per-request console noise

class AtemServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = True   # restart at once after a previous run
    daemon_threads = True        # several downloads at the same time

with AtemServer(('', PORT), AtemFileHandler) as httpd:
    httpd.serve_forever()
PYEOF
            sleep 1

            local TUNNEL_MAX_ATTEMPTS=5
            local TUNNEL_RETRY_DELAY=30
            local TUNNEL_ATTEMPT=0

            while [ $TUNNEL_ATTEMPT -lt $TUNNEL_MAX_ATTEMPTS ]; do
                TUNNEL_ATTEMPT=$((TUNNEL_ATTEMPT + 1))
                pkill -f "cloudflared tunnel" 2>/dev/null || true
                sleep 1
                > "$CF_LOG"  # clear log before each attempt so stale URLs can't bleed through
                cloudflared tunnel --url "http://localhost:8080" --no-autoupdate > "$CF_LOG" 2>&1 &

                TUNNEL_URL=""
                for i in $(seq 1 30); do
                    # Subdomain may contain dots; strip trailing pipe/space from banner output
                    TUNNEL_URL=$(grep -oE 'https://[-a-zA-Z0-9.]+\.trycloudflare\.com' "$CF_LOG" 2>/dev/null \
                                 | grep -v 'api\.trycloudflare\.com' | tail -1 || true)
                    [[ -n "$TUNNEL_URL" ]] && break
                    sleep 1
                done

                if [[ -n "$TUNNEL_URL" ]]; then
                    email_log ok "✅ " "Tunnel active"
                    break
                fi

                if [ $TUNNEL_ATTEMPT -lt $TUNNEL_MAX_ATTEMPTS ]; then
                    email_log warn "⚠️ " "Tunnel attempt ${TUNNEL_ATTEMPT}/${TUNNEL_MAX_ATTEMPTS}: no URL returned within 30s - retrying in ${TUNNEL_RETRY_DELAY}s..."
                    sleep $TUNNEL_RETRY_DELAY
                else
                    email_log err "❌ " "Tunnel failed after ${TUNNEL_MAX_ATTEMPTS} attempts - use --renotify when Cloudflare recovers"
                fi
            done
        fi
    fi

    # Build and send email
    email_log info "🎉 " "Complete"

    local EMAIL_BODY="$LOG_BUFFER"
    if [[ -n "$TUNNEL_URL" ]]; then
        local LINKS_SECTION=""

        if [ "${EMAIL_LINK_AUDIO:-true}" = "true" ] && [ "${ENABLE_AUDIO_EXTRACT:-false}" = "true" ] && [ "${#_AUDIO[@]}" -gt 0 ]; then
            LINKS_SECTION+="🎵 Audio (M4A):\n"
            for M4A_PATH in "${_AUDIO[@]}"; do
                local FNAME
                FNAME=$(basename "$M4A_PATH")
                LINKS_SECTION+="   ${TUNNEL_URL}/${FNAME}\n"
            done
            LINKS_SECTION+="\n"
        fi

        if [ "${EMAIL_LINK_VIDEO:-false}" = "true" ] && [ "${#_DOWNLOADED[@]}" -gt 0 ]; then
            LINKS_SECTION+="🎬 Video (MP4):\n"
            for MP4_PATH in "${_DOWNLOADED[@]}"; do
                local FNAME
                FNAME=$(basename "$MP4_PATH")
                LINKS_SECTION+="   ${TUNNEL_URL}/${FNAME}\n"
            done
            LINKS_SECTION+="\n"
        fi

        if [[ -n "$LINKS_SECTION" ]]; then
            EMAIL_BODY+="
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
📥 DOWNLOAD LINKS
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
${LINKS_SECTION}"
        fi

        EMAIL_BODY+="📁 Full folder (video + audio):\n"
        EMAIL_BODY+="   ${TUNNEL_URL}/\n\n"
        EMAIL_BODY+="Links are active until the Pi reboots or next Sunday's run.\n"
    fi

    send_notification "SUCCESS" "$EMAIL_BODY"
}

# ---- Main ----------------------------------------------------
case "${1:-}" in
    ""|--install)         cmd_install                ;;
    --update)             cmd_update                 ;;
    --status)             cmd_status                 ;;
    --run)                cmd_run                    ;;
    --on-demand)          cmd_on_demand              ;;
    --renotify)           cmd_renotify "${2:-}"      ;;
    --test-email)         cmd_test_email             ;;
    --alert)              cmd_alert "${2:-}" "${3:-}" ;;
    --test-record)        cmd_test_record            ;;
    --test-stream)        cmd_test_stream            ;;
    --help|-h)            cmd_help                   ;;
    *)  err "Unknown option: ${1}"; echo; cmd_help; exit 1 ;;
esac
