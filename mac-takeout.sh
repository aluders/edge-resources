#!/bin/bash
# ============================================================
#  TAKEOUT-MERGE.SH
# ============================================================
#  Expands every Google Takeout zip in a folder into one merged
#  output folder. All Takeout parts share the same "Takeout/"
#  root, so extracting them on top of each other produces a
#  single complete set.
#
#  Usage:
#    ./takeout-merge.sh [source_dir] [dest_dir]
#
#    source_dir  Folder containing takeout-*.zip (default: current dir)
#    dest_dir    Output folder (default: source_dir; the zips' own
#                "Takeout/" root lands there as <dest_dir>/Takeout)
#
#  Notes:
#    - Uses ditto (handles zip64 / large members, merges folders).
#    - Idempotent: each finished zip is recorded in
#      <dest_dir>/.takeout-merge/ and skipped on re-run. Delete
#      that folder to force a full re-extract.
#    - A zip that fails mid-extract is NOT marked done, so a
#      re-run retries it.
#
#  Changelog (newest first):
#    1.1  Default output is now the source folder itself (no
#         Takeout-merged wrapper; zips already contain Takeout/)
#    1.0  Initial version
# ============================================================

VERSION="1.1"

# ---------------- CONFIG ----------------
ZIP_PATTERN="takeout-*.zip"     # which zips to pick up
DELETE_ZIPS_AFTER=false         # true = delete each zip after it extracts OK
SPACE_HEADROOM_PCT=10           # warn if free space < total zip size + this %
# ----------------------------------------

C_RESET=$'\033[0m'; C_GREEN=$'\033[32m'; C_CYAN=$'\033[36m'
C_YELLOW=$'\033[33m'; C_RED=$'\033[31m'; C_WHITE=$'\033[97m'

ok()   { echo "${C_GREEN}[+]${C_RESET} $*"; }
info() { echo "${C_CYAN}[*]${C_RESET} $*"; }
warn() { echo "${C_YELLOW}[!]${C_RESET} $*"; }
err()  { echo "${C_RED}[x]${C_RESET} $*"; }

human() { # bytes -> human readable
    awk -v b="$1" 'BEGIN{split("B KB MB GB TB",u);i=1;while(b>=1024&&i<5){b/=1024;i++}printf "%.2f %s",b,u[i]}'
}

echo "${C_CYAN}============================================================${C_RESET}"
echo "${C_CYAN}  TAKEOUT MERGE  v${VERSION}${C_RESET}"
echo "${C_CYAN}============================================================${C_RESET}"

SRC="${1:-$PWD}"
SRC="$(cd "$SRC" 2>/dev/null && pwd)" || { err "Source folder not found: $1"; exit 1; }
DEST="${2:-$SRC}"
STATE="$DEST/.takeout-merge"

# Collect zips (sorted so parts go in order)
ZIPS=()
while IFS= read -r -d '' z; do ZIPS+=("$z"); done < <(
    find "$SRC" -maxdepth 1 -type f -name "$ZIP_PATTERN" -print0 | sort -z
)

if [ ${#ZIPS[@]} -eq 0 ]; then
    err "No files matching '$ZIP_PATTERN' in $SRC"
    exit 1
fi

mkdir -p "$STATE" || { err "Can't create $DEST"; exit 1; }

# Size / free-space check (only for zips not yet done)
TOTAL=0; PENDING=0
for z in "${ZIPS[@]}"; do
    [ -f "$STATE/$(basename "$z").done" ] && continue
    TOTAL=$(( TOTAL + $(stat -f%z "$z") ))
    PENDING=$(( PENDING + 1 ))
done
FREE=$(( $(df -k "$DEST" | awk 'NR==2{print $4}') * 1024 ))
NEED=$(( TOTAL + TOTAL * SPACE_HEADROOM_PCT / 100 ))

info "Source:  $SRC"
info "Output:  $DEST"
info "Zips:    ${#ZIPS[@]} found, $PENDING to extract ($(human $TOTAL))"
info "Free:    $(human $FREE)"

if [ "$PENDING" -eq 0 ]; then
    ok "Everything already extracted. Nothing to do."
    exit 0
fi

if [ "$FREE" -lt "$NEED" ]; then
    warn "Free space may be tight (need roughly $(human $NEED))."
    if ! $DELETE_ZIPS_AFTER; then
        warn "Set DELETE_ZIPS_AFTER=true to free space as you go."
    fi
    read -r -p "${C_WHITE}Continue anyway? [y/N]: ${C_RESET}" ans
    [[ "$ans" =~ ^[Yy]$ ]] || { info "Cancelled."; exit 0; }
fi

# Extract
FAILED=0; N=0
for z in "${ZIPS[@]}"; do
    N=$(( N + 1 ))
    name="$(basename "$z")"
    marker="$STATE/$name.done"

    if [ -f "$marker" ]; then
        info "[$N/${#ZIPS[@]}] $name already done, skipping"
        continue
    fi

    info "[$N/${#ZIPS[@]}] Extracting $name ($(human "$(stat -f%z "$z")"))..."
    if ditto -x -k "$z" "$DEST"; then
        date > "$marker"
        ok "  $name done"
        if $DELETE_ZIPS_AFTER; then
            rm -f "$z" && info "  Deleted $name"
        fi
    else
        err "  $name failed (will retry on next run)"
        FAILED=$(( FAILED + 1 ))
    fi
done

echo "${C_CYAN}------------------------------------------------------------${C_RESET}"
if [ "$FAILED" -gt 0 ]; then
    warn "$FAILED zip(s) failed. Re-run the script to retry them."
    exit 1
fi
ok "All done. Merged output: $DEST/Takeout"
