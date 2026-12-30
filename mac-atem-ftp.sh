#!/bin/bash
# ==============================================================
# atem-ftp.sh - Download ATEM recordings over FTP (macOS)
# Edge Integrated - Edge Tools
#
# Usage:
#   ./atem-ftp.sh
#   ./atem-ftp.sh --date 2025-0131
#
# Options (all optional):
#   --date YYYY-MMDD  Download recordings from a specific date
#   --help            Show usage
#
# Notes:
#   Downloads every .mp4 recorded on one date from the ATEM and
#   names them YYYY-MMDD-1.mp4, -2.mp4 and so on. If no date is
#   given, the latest available date is used. Files already there
#   are left alone.
#
#   Needs lftp (brew install lftp). Uses the macOS date command.
#
# Changelog:
#   1.0 - First numbered version. House-style header, title and
#         [+]/[*]/[!]/[x] messages in place of emoji. A mistyped
#         --date now stops instead of downloading the latest date.
#         Reports failed downloads at the end
# ==============================================================

set -uo pipefail

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="1.0"
ATEM_IP="10.1.0.40"
ATEM_DIR="CPC"
DEST_DIR="/Users/admin/Desktop"
TIMEOUT=5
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
MANUAL_DATE=""

usage() {
    echo "Usage: $(basename "$0") [--date YYYY-MMDD] [--help]"
    echo ""
    echo "Options:"
    echo "  --date YYYY-MMDD   Download recordings from a specific date (e.g. 2025-0131)"
    echo "  --help             Show this help message"
    echo ""
    echo "If no date is specified, the latest available date is used."
}

while [[ $# -gt 0 ]]; do
    case $1 in
        --date)
            # Input format expected: YYYY-MMDD
            # Convert YYYY-MMDD to YYYY-MM-DD for internal logic
            RAW_VAL="${2:-}"
            if [[ "$RAW_VAL" =~ ^[0-9]{4}-[0-9]{4}$ ]]; then
                MANUAL_DATE=$(date -j -f "%Y-%m%d" "$RAW_VAL" "+%Y-%m-%d" 2>/dev/null || echo "")
            fi
            [[ -n "$MANUAL_DATE" ]] || die "Not a valid date: $RAW_VAL. Use YYYY-MMDD, e.g. 2025-0131"
            shift 2
            ;;
        --help)
            usage
            exit 0
            ;;
        *)
            die "Unknown option: $1. Run with --help for usage."
            ;;
    esac
done

# ---- Dependency check ----------------------------------------
if ! command -v lftp >/dev/null 2>&1; then
    die "lftp is not installed. Run: brew install lftp"
fi

# ---- Directory listing ---------------------------------------
section "ATEM DOWNLOAD V${SCRIPT_VERSION}"
info "Connecting to ATEM at $ATEM_IP..."
# ISO style: permissions links owner group size YYYY-MM-DD HH:MM filename
RAW_LIST=$(lftp -c "
set net:max-retries 1;
set net:timeout $TIMEOUT;
open ftp://anonymous:@$ATEM_IP;
cd \"$ATEM_DIR\";
cls --long --time-style=long-iso
" 2>/dev/null)
if [[ -z "$RAW_LIST" ]]; then
    die "No files found or ATEM unreachable."
fi

# ---- Parse list ----------------------------------------------
# $6 = YYYY-MM-DD, $8+ = filename
TMP_LIST=$(echo "$RAW_LIST" | awk '{
    date=$6
    name=$8; for (i=9; i<=NF; i++) name=name" "$i

    if (name ~ /^._/) next
    if (tolower(name) !~ /\.mp4$/) next
    if (date !~ /[0-9]{4}-[0-9]{2}-[0-9]{2}/) next

    print date "|" name
}')
if [[ -z "$TMP_LIST" ]]; then
    die "No valid .mp4 files found."
fi

# ---- Target date ---------------------------------------------
if [[ -n "$MANUAL_DATE" ]]; then
    TARGET_DATE="$MANUAL_DATE"
    info "Manual Date Requested: $TARGET_DATE"
    # Check if this date actually exists in the list
    if ! echo "$TMP_LIST" | grep -q "^$TARGET_DATE"; then
        die "No recordings found on ATEM for $TARGET_DATE"
    fi
else
    TARGET_DATE=$(echo "$TMP_LIST" | cut -d'|' -f1 | sort -u | tail -n 1)
    info "Latest Date Found: $TARGET_DATE"
fi
# Filter files from the target date
LATEST_MP4=$(echo "$TMP_LIST" | awk -F'|' -v d="$TARGET_DATE" '$1==d {print $2}' | sort)

# ---- Download and rename -------------------------------------
FILE_PREFIX=$(date -j -f "%Y-%m-%d" "$TARGET_DATE" "+%Y-%m%d")
COUNT=1
FAILED=0
info "Downloading $(echo "$LATEST_MP4" | wc -l | xargs) files from $TARGET_DATE..."
echo
while IFS= read -r file; do
    NEW_NAME="${FILE_PREFIX}-${COUNT}.mp4"
    LOCAL_PATH="$DEST_DIR/$NEW_NAME"
    if [ -f "$LOCAL_PATH" ]; then
        warn "Already exists: $NEW_NAME"
    else
        info "$file -> $NEW_NAME"
        lftp -c "
        set net:timeout $TIMEOUT;
        open ftp://anonymous:@$ATEM_IP;
        cd \"$ATEM_DIR\";
        get \"$file\" -o \"$LOCAL_PATH\"
        "
        if [[ -f "$LOCAL_PATH" ]]; then ok "Saved $NEW_NAME"; else err "Failed: $file"; ((FAILED++)); fi
    fi
    ((COUNT++))
done <<< "$LATEST_MP4"
echo
if (( FAILED > 0 )); then
    warn "$FAILED download(s) failed. Run it again to retry them."
    exit 1
fi
ok "All downloads complete."
