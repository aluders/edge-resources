#!/usr/bin/env bash
# ==============================================================
# password-gen.sh - Random password generator (macOS)
# Edge Integrated - Edge Tools
#
# Usage:
#   ./password-gen.sh
#   ./password-gen.sh -l 32
#   ./password-gen.sh --length 24 --symbols
#   ./password-gen.sh -s -l 16
#
# Options (all optional):
#   -l, --length   Password length (default 20)
#   -s, --symbols  Include symbols / special characters
#   -h, --help     Show usage
#
# Notes:
#   Generates a cryptographically random password from
#   /dev/urandom, prints it and copies it to the clipboard with
#   pbcopy.
#
#   Uses LC_ALL=C tr -dc for safe character filtering.
#
# Changelog:
#   1.2 - House style: standard header, DarkCyan bars with a Cyan
#         title. --length with no value no longer hangs. Symbols
#         no longer include / and \, which were never in the list
#   1.1 - Improved header documentation
#   1.0 - Initial version
# ==============================================================

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="1.2"
LENGTH=20            # Default password length
USE_SYMBOLS=false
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
usage() {
  section "PASSWORD GENERATOR V${SCRIPT_VERSION}"
  echo "${BOLD}Usage:${RESET}  $(basename "$0") [-l LENGTH] [-s] [-h]"
  echo
  echo "  ${CYAN}-l, --length LENGTH${RESET}   Password length ${DIM}(default: ${LENGTH})${RESET}"
  echo "  ${CYAN}-s, --symbols${RESET}         Include symbols ${DIM}(!@#\$%^&* ...)${RESET}"
  echo "  ${CYAN}-h, --help${RESET}            Show this help message"
  echo
  exit 0
}

# Handle long options manually before getopts processes short ones
while [[ $# -gt 0 ]]; do
  case "$1" in
    --help)     usage ;;
    --symbols)  USE_SYMBOLS=true; shift ;;
    --length)   [[ $# -ge 2 ]] || die "--length needs a value."
                LENGTH="$2"; shift 2 ;;
    --length=*) LENGTH="${1#*=}"; shift ;;
    *)          break ;;  # Hand off remaining args to getopts
  esac
done

while getopts ":l:sh" opt; do
  case $opt in
    l) LENGTH="$OPTARG" ;;
    s) USE_SYMBOLS=true ;;
    h) usage ;;
    :) die "-$OPTARG requires an argument." ;;
    \?) die "Unknown option -$OPTARG." ;;
  esac
done

# Validate length is a positive integer
if ! [[ "$LENGTH" =~ ^[1-9][0-9]*$ ]]; then
  die "Length must be a positive integer."
fi

# ---- Generate ------------------------------------------------
ALPHANUM='abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789'
SYMBOLS='!@#$%^&*()_=+[]{}|;:,.<>?-'     # - goes last, or tr reads it as a range

if $USE_SYMBOLS; then
  CHARSET="${ALPHANUM}${SYMBOLS}"
else
  CHARSET="$ALPHANUM"
fi

# Generate password using /dev/urandom for cryptographic randomness
PASSWORD=$(LC_ALL=C tr -dc "$CHARSET" < /dev/urandom | head -c "$LENGTH")

# Copy to clipboard via pbcopy (macOS built-in)
printf '%s' "$PASSWORD" | pbcopy

# ---- Result --------------------------------------------------
if $USE_SYMBOLS; then MODE="alphanumeric + symbols"; else MODE="alphanumeric"; fi

section "PASSWORD GENERATOR V${SCRIPT_VERSION}"
echo "${BOLD}Length:${RESET}    ${LENGTH}"
echo "${BOLD}Mode:${RESET}      ${MODE}"
printf '%s\n' "${BOLD}Password:${RESET}  ${CYAN}${PASSWORD}${RESET}"
rule
ok "Copied to clipboard"
echo
