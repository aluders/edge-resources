#!/usr/bin/env bash
# ==============================================================
# wan-info.sh - Public IP address and location lookup
# Edge Integrated - Edge Tools
#
# Usage:
#   ./wan-info.sh
#   ./wan-info.sh -4 --raw
#
# Options (all optional):
#   -4          IPv4 only
#   -6          IPv6 only
#   --raw       Print the raw JSON, with no title or colors
#   -h, --help  Show usage
#
# Notes:
#   Looks up the public IPv4 and IPv6 addresses and their details
#   with ipinfo.io. An address family with no connection is left
#   out.
#
# Changelog:
#   1.0 - First numbered version. House-style header, title and
#         colors. Says so when no public address is found
# ==============================================================

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="1.0"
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

# ---- Options -------------------------------------------------
ONLY4=0
ONLY6=0
RAW=0

usage() {
  echo "Usage: $(basename "$0") [-4] [-6] [--raw]"
  exit "${1:-0}"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -4) ONLY4=1 ;;
    -6) ONLY6=1 ;;
    --raw) RAW=1 ;;
    -h|--help) usage ;;
    *) err "Unknown option: $1"; usage 1 ;;
  esac
  shift
done

# ---- Raw JSON mode -------------------------------------------
raw_output() {
  curl -s "https://ipinfo.io/$1/json" | sed '/"readme"/d'
}

# ---- Pretty human output -------------------------------------
pretty_output() {
  local section="$1"
  local ip="$2"

  raw=$(curl -s "https://ipinfo.io/$ip/json" | sed '/"readme"/d')

  echo
  echo "${CYAN}${section}${RESET}"

  cleaned=$(echo "$raw" \
    | sed 's/[{}"]//g' \
    | sed 's/^ *//g' \
    | sed '/^$/d'
  )

  cleaned=$(echo "$cleaned" \
    | sed 's/,$//g' \
    | sed 's/: /:/g'
  )

  while IFS= read -r line; do
    key="${line%%:*}"
    val="${line#*:}"
    printf '%s\n' "${BOLD}${key}:${RESET} ${val}"
  done <<< "$cleaned"
}

# ---- Lookup helper -------------------------------------------
lookup() {
  local curlflag="$1"
  local url="$2"
  local label="$3"

  ip=$(curl $curlflag -s "$url")
  [[ -z "$ip" ]] && return
  FOUND=1

  if [[ $RAW -eq 1 ]]; then
    raw_output "$ip"
  else
    pretty_output "$label" "$ip"
  fi
}

# ---- Execute lookups -----------------------------------------
FOUND=0
[[ $RAW -eq 1 ]] || section "WAN INFO V${SCRIPT_VERSION}"
[[ $ONLY6 -eq 0 ]] && lookup "-4" "https://ipinfo.io/ip" "IPv4"
[[ $ONLY4 -eq 0 ]] && lookup "-6" "https://v6.ipinfo.io/ip" "IPv6"

[[ $FOUND -eq 1 ]] || die "No public address found. Is this machine online?"
