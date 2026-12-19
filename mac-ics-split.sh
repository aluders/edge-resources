#!/usr/bin/env bash
#
# split-ics.sh
# Splits large iCalendar (.ics) exports into smaller files that Google
# Calendar's web importer will accept. Each chunk keeps the original
# calendar header (including VTIMEZONE blocks), and all events sharing a
# UID (a recurring series plus its edited occurrences) stay together.
#
# Usage:
#   ./split-ics.sh                     Split every .ics in the current directory
#   ./split-ics.sh /path/to/file.ics   Split one specific file
#
# Output:
#   ./<name>_split/<name>_part01.ics, _part02.ics, ... in the working directory
#
# Changelog:
#   1.2 - Runs on all .ics files in the current directory when no file is given;
#         output folders now go in the working directory
#   1.1 - Lowered chunk size to 500 KB (896 KB chunks failed to import)
#   1.0 - Initial release
#

VERSION="1.2"

# ---------------- CONFIG ----------------
MAX_BYTES=500000        # Target max size per chunk (~0.5 MB)
# ----------------------------------------

GREEN='\033[0;32m'; CYAN='\033[0;36m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'
ok()   { echo -e "${GREEN}[+]${NC} $*"; }
info() { echo -e "${CYAN}[*]${NC} $*"; }
warn() { echo -e "${YELLOW}[!]${NC} $*"; }
err()  { echo -e "${RED}[x]${NC} $*"; }
fail() { err "$*"; exit 1; }

split_ics() {
    local SRC="$1"
    local BASE OUT_DIR SRC_BYTES EVENTS SERIES PARTS OVERSIZE

    echo
    if ! grep -q "BEGIN:VCALENDAR" "$SRC"; then
        err "Not an iCalendar file, skipping: $SRC"
        return 1
    fi

    BASE="$(basename "$SRC" .ics)"
    OUT_DIR="${PWD}/${BASE}_split"
    SRC_BYTES=$(wc -c < "$SRC" | tr -d ' ')
    info "Source: $SRC ($(( SRC_BYTES / 1024 )) KB)"

    if (( SRC_BYTES <= MAX_BYTES )); then
        warn "Already under the chunk size; skipping (splitting won't help)."
        return 0
    fi

    # Idempotent: clear previous output from an earlier run
    mkdir -p "$OUT_DIR"
    rm -f "${OUT_DIR}/${BASE}"_part*.ics

    LC_ALL=C awk -v max="$MAX_BYTES" -v outdir="$OUT_DIR" -v base="$BASE" '
    {
        line = $0 "\n"
        clean = $0; sub(/\r$/, "", clean)

        if (state == "") state = "header"

        if (clean == "BEGIN:VEVENT") { state = "event"; ev = ""; uid = "" }

        if (state == "header") {
            if (clean != "END:VCALENDAR") hdr = hdr line
            next
        }

        if (state == "event") {
            ev = ev line
            if (uid == "" && clean ~ /^UID:/) uid = substr(clean, 5)
            if (clean == "END:VEVENT") {
                if (uid == "") uid = "__nouid_" NR
                if (!(uid in grp)) order[++n] = uid
                grp[uid] = grp[uid] ev
                events++
                state = "between"
            }
        }
    }
    END {
        footer = "END:VCALENDAR\r\n"
        hlen = length(hdr) + length(footer)
        part = 0; cur = 0; file = ""

        for (i = 1; i <= n; i++) {
            g = grp[order[i]]
            glen = length(g)
            if (file == "" || (cur + glen > max && cur > hlen)) {
                if (file != "") { printf "%s", footer > file; close(file) }
                part++
                file = sprintf("%s/%s_part%02d.ics", outdir, base, part)
                printf "%s", hdr > file
                cur = hlen
            }
            printf "%s", g > file
            cur += glen
            if (glen + hlen > max) oversize++
        }
        if (file != "") { printf "%s", footer > file; close(file) }

        print (events + 0) " " (n + 0) " " part " " (oversize + 0)
    }' "$SRC" > "${OUT_DIR}/.summary" || { err "awk processing failed: $SRC"; return 1; }

    read -r EVENTS SERIES PARTS OVERSIZE < "${OUT_DIR}/.summary"
    rm -f "${OUT_DIR}/.summary"

    if (( PARTS == 0 )); then
        err "No events found in $SRC"
        rmdir "$OUT_DIR" 2>/dev/null
        return 1
    fi

    ok "Split ${EVENTS} events (${SERIES} unique UIDs) into ${PARTS} files"
    (( OVERSIZE > 0 )) && warn "${OVERSIZE} event series exceed the chunk size on their own (kept intact)"
    ok "Output: ${OUT_DIR}"
    ls -lh "$OUT_DIR"/*.ics | awk '{print "    " $5 "\t" $NF}'
}

info "split-ics.sh v${VERSION}"

if [[ -n "$1" ]]; then
    [[ -f "$1" ]] || fail "File not found: $1"
    FILES=("$1")
else
    shopt -s nullglob nocaseglob
    FILES=(./*.ics)
    shopt -u nullglob nocaseglob
    (( ${#FILES[@]} > 0 )) || fail "No .ics files found in $PWD"
    info "Found ${#FILES[@]} .ics file(s) in $PWD"
fi

for f in "${FILES[@]}"; do
    split_ics "$f"
done
