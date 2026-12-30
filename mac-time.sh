#!/bin/bash
# ==============================================================
# time.sh - Sync system time with Apple NTP (macOS)
# Edge Integrated - Edge Tools
#
# Usage:
#   ./time.sh --check     Query offset only, no changes, no sudo needed
#   sudo ./time.sh        Set the system time
#
# Notes:
#   --check queries the server with `sntp` and prints the offset
#   only. It does NOT touch the system clock.
#
#   The default mode needs root. It runs `sntp -sS`, which both
#   queries AND immediately sets the system time in one step.
#   There's no separate "set only" mode, so the server ends up
#   queried twice if you run --check first.
#
# Changelog:
#   1.1 - House style: standard header, [+]/[*]/[x] messages.
#         Reports whether setting the time worked
#   1.0 - Initial version. --check flag for unprivileged offset
#         query, root-gated set mode against Apple's NTP server
# ==============================================================

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="1.1"
SERVER="time.apple.com"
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

# ---- Main ----------------------------------------------------
section "TIME SYNC V${SCRIPT_VERSION}"

if [[ "$1" == "--check" ]]; then
    info "Checking offset with $SERVER..."
    # sntp without -s or -S only queries the time
    sntp "$SERVER"
    exit 0
fi

if [[ $EUID -ne 0 ]]; then
    err "Setting the system time needs root."
    echo "    Set it:     sudo $0" >&2
    echo "    Check only: $0 --check" >&2
    exit 1
fi

info "Setting system time from $SERVER..."
if sntp -sS "$SERVER"; then ok "System time set."; else die "sntp could not set the time."; fi
