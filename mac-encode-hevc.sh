#!/bin/bash
# ==============================================================
# encode-hevc.sh - Re-encode videos to H.265/HEVC with HandBrake (macOS)
# Edge Integrated - Edge Tools
#
# Usage:
#   ./encode-hevc.sh [OPTIONS] [FILE|DIRECTORY]
#   ./encode-hevc.sh --help             Every option, with examples
#
# Notes:
#   Recursively finds video files in a directory (or takes a
#   single file) and re-encodes them to H.265/HEVC using
#   HandBrakeCLI. Output files are saved alongside the source as
#   <name>-HEVC.<ext>. Already-converted files (*-HEVC.*) are
#   never re-processed. Until an encode is complete it is called
#   <name>-HEVC.<ext>.partial.
#
#   Needs: brew install handbrake fd
#
#     - Supports input formats: mp4, m4v, mov, mkv, avi, wmv, ts,
#       mts, m2ts, flv
#     - Output is always mp4 or mkv (prompt or --out flag)
#     - MP4-family inputs default to mp4 output; all others
#       default to mkv
#     - Cross-container warning shown for mkv to mp4 (track loss
#       risk)
#     - Hardware encoding via Apple VideoToolbox (--hardware flag)
#
# Changelog:
#   2.2 - A failed or cancelled encode no longer leaves a partial file
#         that the next run skips as if it were finished. Encodes go
#         to <name>-HEVC.<ext>.partial and are renamed when complete,
#         so --force also keeps the old output if the new encode
#         fails. Ctrl-C stops the whole run, not just one file
#   2.1 - --hardware uses quality 65 when --q isn't given. It used the
#         x265 default of 18, which is very low on Apple's scale
#   2.0 - House style: standard header, DarkCyan bars with a Cyan
#         title, [+]/[*]/[!]/[x] messages in place of emoji. The
#         mkv to mp4 confirmation no longer crashes on the Mac's
#         built-in bash. A mistyped format no longer ends up in
#         the output file name, and Enter picks a valid output
#         format for every input type. Single files with
#         upper-case extensions (.MOV) work. The help had the
#         --hardware quality scale backwards. --delete-source
#         keeps the source if the output is missing or empty
#   1.9 - Fixed audio passthrough silently dropping tracks - added
#         --audio-copy-mask (ac3, eac3, dts, dtshd, truehd, aac,
#         mp3, flac) and --audio-fallback av_aac so HandBrake
#         knows which codecs to copy and what to do when
#         passthrough isn't possible
#   1.8 - Fixed eval echo crash on filenames containing
#         parentheses or special characters - replaced with safe
#         tilde expansion (${var/#\~/$HOME})
#   1.7 - Expanded input format support: m4v, mov, avi, wmv, ts,
#         mts, m2ts, flv Smart output format defaults per input
#         type
#   1.6 - Added single-file mode (format inferred from extension)
#   1.5 - Added output format prompt in interactive mode; fixed
#         empty array unbound variable error on macOS bash 3.2
#   1.4 - Fixed audio args subshell bug (array expansion); fixed
#         --optimize being passed to HandBrakeCLI for MKV output
#         (MP4-only flag)
#   1.3 - Added mkv input/output support with --in/--out flags and
#         prompts
#   1.2 - Added --help, --list, --audio, final encode tally
#   1.1 - Added --hardware (vt_h265), --preset, --force, --dry-run
#   1.0 - Initial release - mp4-only, software x265, basic flags
# ==============================================================

set -euo pipefail
IFS=$'\n'

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="2.2"
ENCODER="x265"
DEFAULT_SOFT_PRESET="medium"    # x265:    ultrafast superfast veryfast faster fast medium slow slower veryslow placebo
DEFAULT_HARD_PRESET="speed"     # vt_h265: speed balanced quality
CURRENT_PRESET="$DEFAULT_SOFT_PRESET"
DEFAULT_SOFT_QUALITY=18         # x265:    lower = better
DEFAULT_HARD_QUALITY=65         # vt_h265: 0-100, higher = better
QUALITY="$DEFAULT_SOFT_QUALITY"
AUDIO_MODE="copy"               # copy | aac | opus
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

# ---- Defaults ------------------------------------------------
DELETE_SOURCE=false
DRY_RUN=false
FORCE=false
LIST_ONLY=false
USER_PROVIDED_PRESET=false
USER_PROVIDED_QUALITY=false
TARGET=""          # positional arg - resolved later to INPUT_FILE or START_DIR
INPUT_FILE=""      # set when TARGET is a file
START_DIR=""       # set when TARGET is a directory (or prompted)

# Container format flags - empty means "prompt the user"
IN_FMT=""
OUT_FMT=""
OUT_FMT_SET=false   # true only when --out was explicitly passed

# Supported input extensions
# Add new formats here; everything else is derived automatically.
#
#   VALID_IN_EXTS   - used to validate --in flag and single-file extensions
#   default_out_fmt - preferred output container per input type:
#                     mp4-family stays mp4; everything else defaults to mkv
#                     (mkv carries subtitles/multi-audio more safely)
#
VALID_IN_EXTS="mp4 m4v mov mkv avi wmv ts mts m2ts flv"

default_out_fmt() {
    case "$1" in
        mp4|m4v|mov|flv) echo "mp4" ;;
        *)               echo "mkv" ;;
    esac
}

# ---- Help ----------------------------------------------------
usage() {
    cat <<EOF
Usage: encode-hevc.sh [OPTIONS] [FILE|DIRECTORY]

  Re-encode video files to H.265/HEVC using HandBrakeCLI.
  Output is saved alongside the source as <name>-HEVC.<ext>.
  Already-converted files (*-HEVC.*) are never re-processed.

  Pass a single FILE to encode just that file (format is inferred from its
  extension - no --in prompt needed). Pass a DIRECTORY to recursively encode
  all matching files inside it. If omitted, you will be prompted for a
  directory (defaults to current dir).

CONTAINER FORMAT
  --in  FORMAT        Input container to search for (directory mode):
                        mp4  m4v  mov  mkv  avi  wmv  ts  mts  m2ts  flv
                        (default: prompt)
  --out FORMAT        Output container to write:  mp4 | mkv  (default: smart per input)
                        mp4-family inputs (mp4, m4v, mov, flv) -> mp4
                        Everything else (mkv, avi, wmv, ts...)   -> mkv

  Cross-container warning: inputs with ASS/SSA subtitles or multi-stream
  audio (mkv, ts, m2ts, avi...) may lose tracks when written to mp4.
  MKV output is always the safest choice for preserving all tracks.

ENCODER
  (default)           Software x265 - best compatibility & quality control
  --hardware          Apple VideoToolbox (vt_h265) - GPU-accelerated, much faster on Mac

QUALITY
  --q VALUE           Quality value (default: $DEFAULT_SOFT_QUALITY, or $DEFAULT_HARD_QUALITY with --hardware)
                        x265 typical range:    18-28  (lower = better, 18 about visually lossless)
                        vt_h265 typical range: 60-65  (0-100, HIGHER = better)

PRESET  (encode speed vs. compression efficiency)
  --preset NAME       x265 software presets:
                        ultrafast  superfast  veryfast  faster  fast
                        medium (default)  slow  slower  veryslow  placebo
                      vt_h265 hardware presets:
                        speed (default)  balanced  quality

AUDIO
  --audio copy        Pass through all audio tracks unchanged (default)
  --audio aac         Re-encode all tracks to AAC
  --audio opus        Re-encode all tracks to Opus

FILE HANDLING
  --force             Re-encode even if a -HEVC output already exists
  --delete-source     Delete the original file after a successful encode
  --dry-run           Show what would be encoded without doing anything
  --list              List matched files and exit (no encoding)

OTHER
  -h, --help          Show this help and exit

EXAMPLES
  # Prompted for format, current directory
  encode-hevc.sh

  # MP4->MP4, hardware encode
  encode-hevc.sh --in mp4 --hardware ~/Movies/Vacation

  # MKV->MKV, high quality, slow preset, delete originals
  encode-hevc.sh --in mkv --preset slow --q 16 --delete-source ~/Movies

  # MKV->MP4 (cross-container, see warning above)
  encode-hevc.sh --in mkv --out mp4 ~/Movies

  # Preview what would be processed without touching anything
  encode-hevc.sh --in mp4 --list ~/Movies
  encode-hevc.sh --in mkv --dry-run ~/Movies

  # Encode a single file (format inferred from extension)
  encode-hevc.sh "Doctor Who S02E01.mkv"
  encode-hevc.sh --hardware --q 65 "Movie.mp4"

  # Single file, cross-container
  encode-hevc.sh --out mp4 "Episode.mkv"

  # Re-encode existing HEVC outputs at a different quality
  encode-hevc.sh --in mp4 --force --q 20 ~/Movies
EOF
    exit 0
}

# ---- Requirements check --------------------------------------
check_deps() {
    command -v fd           >/dev/null 2>&1 || die "fd not found. Install via: brew install fd"
    command -v HandBrakeCLI >/dev/null 2>&1 || die "HandBrakeCLI not found. Install via: brew install handbrake"
}

# ---- Parse args ----------------------------------------------
while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help) usage ;;

        --in)
            if [[ " $VALID_IN_EXTS " == *" $2 "* ]]; then
                IN_FMT="$2"
            else
                die "Unknown --in format '$2'. Supported: $VALID_IN_EXTS"
            fi
            shift 2 ;;

        --out)
            case "$2" in
                mp4|mkv) OUT_FMT="$2"; OUT_FMT_SET=true ;;
                *) die "Unknown --out format '$2'. Choose: mp4 | mkv" ;;
            esac
            shift 2 ;;   # output is always mp4 or mkv regardless of input type

        --hardware)
            ENCODER="vt_h265"
            [[ "$USER_PROVIDED_PRESET" = false ]] && CURRENT_PRESET="$DEFAULT_HARD_PRESET"
            [[ "$USER_PROVIDED_QUALITY" = false ]] && QUALITY="$DEFAULT_HARD_QUALITY"
            shift ;;

        --q)       QUALITY="$2"; USER_PROVIDED_QUALITY=true; shift 2 ;;

        --preset)
            CURRENT_PRESET="$2"
            USER_PROVIDED_PRESET=true
            shift 2 ;;

        --audio)
            case "$2" in
                copy|aac|opus) AUDIO_MODE="$2" ;;
                *) die "Unknown --audio mode '$2'. Choose: copy | aac | opus" ;;
            esac
            shift 2 ;;

        --force)         FORCE=true;         shift ;;
        --delete-source) DELETE_SOURCE=true; shift ;;
        --dry-run)       DRY_RUN=true;       shift ;;
        --list)          LIST_ONLY=true;     shift ;;

        -*) die "Unknown flag: $1  (try --help)" ;;

        *)
            if [[ -z "$TARGET" ]]; then
                TARGET="$1"; shift
            else
                die "Unexpected argument: $1  (try --help)"
            fi ;;
    esac
done

# ---- Format prompt -------------------------------------------
prompt_format() {
    local label="$1"      # "input" or "output"
    local choices="$2"    # display string, e.g. "mp4 | mkv"
    local default="$3"    # default value
    local result=""

    while true; do
        read -r -p "$label container format [$choices, default: $default]: " result
        result="${result:-$default}"
        # Output is always mp4/mkv; input accepts any supported extension
        if [[ "$label" = "Output" ]]; then
            case "$result" in
                mp4|mkv) echo "$result"; return ;;
                *) warn "Please enter mp4 or mkv." >&2 ;;
            esac
        else
            if [[ " $VALID_IN_EXTS " == *" $result "* ]]; then
                echo "$result"; return
            else
                warn "Please enter one of: $VALID_IN_EXTS" >&2
            fi
        fi
    done
}

# ---- Resolve target ------------------------------------------
section "HEVC ENCODER V${SCRIPT_VERSION}"
check_deps

TARGET="${TARGET/#\~/$HOME}"

if [[ -n "$TARGET" && -f "$TARGET" ]]; then
    # Single-file mode
    INPUT_FILE="$(realpath "$TARGET")"
    FILE_EXT="$(echo "${INPUT_FILE##*.}" | tr '[:upper:]' '[:lower:]')"

    # Validate extension
    if [[ " $VALID_IN_EXTS " != *" $FILE_EXT "* ]]; then
        die "Unsupported file type: .$FILE_EXT. Supported: $VALID_IN_EXTS"
    fi

    # Warn if --in was passed and conflicts with the actual extension
    if [[ -n "$IN_FMT" && "$IN_FMT" != "$FILE_EXT" ]]; then
        warn "--in $IN_FMT ignored - encoding a .$FILE_EXT file"
    fi
    IN_FMT="$FILE_EXT"

    # Prompt for output format only if not set via flag
    if [[ "$OUT_FMT_SET" = false ]]; then
        SMART_DEFAULT="$(default_out_fmt "$IN_FMT")"
        echo; echo "${CYAN}Container format${RESET}"; rule
        OUT_FMT="$(prompt_format "Output" "mp4 | mkv" "$SMART_DEFAULT")"
    fi

else
    # Directory mode
    if [[ -n "$TARGET" && ! -d "$TARGET" ]]; then
        die "Not a valid file or directory: '$TARGET'"
    fi

    # Prompt for input format if not set via flag
    if [[ -z "$IN_FMT" ]]; then
        echo; echo "${CYAN}Container format${RESET}"; rule
        IN_FMT="$(prompt_format "Input" "$VALID_IN_EXTS" "mp4")"
        if [[ "$OUT_FMT_SET" = false ]]; then
            OUT_FMT="$(prompt_format "Output" "mp4 | mkv" "$(default_out_fmt "$IN_FMT")")"
        fi
    fi

    # Prompt for directory if not provided
    if [[ -z "$TARGET" ]]; then
        echo
        read -r -p "Enter directory to encode [default: current directory]: " USER_INPUT
        TARGET="${USER_INPUT:-"."}"
        [[ -z "$USER_INPUT" ]] && echo "    Using current directory."
        echo
        TARGET="${TARGET/#\~/$HOME}"
    fi

    [[ ! -d "$TARGET" ]] && die "Not a valid directory: '$TARGET'"
    START_DIR="$(realpath "$TARGET")"
fi

# Silently default output format if still unset (smart per input type)
if [[ -z "$OUT_FMT" ]]; then
    OUT_FMT="$(default_out_fmt "$IN_FMT")"
fi

# ---- Cross-container warning ---------------------------------
CROSS_CONTAINER=false
if [[ "$IN_FMT" != "$OUT_FMT" ]]; then
    CROSS_CONTAINER=true
    if [[ "$IN_FMT" = "mkv" && "$OUT_FMT" = "mp4" ]]; then
        echo
        warn "Cross-container: MKV -> MP4"
        echo "    MP4 cannot carry ASS/SSA subtitles or some audio codecs."
        echo "    HandBrake may silently drop tracks. Consider --out mkv instead."
        echo
        read -r -p "Continue anyway? [y/N]: " CONFIRM
        [[ ! "$CONFIRM" =~ ^[Yy]$ ]] && { echo "Aborted."; exit 0; }
        echo
    fi
fi

# ---- Collect files -------------------------------------------
FILES=()

if [[ -n "$INPUT_FILE" ]]; then
    # Single-file mode - use directly
    info "Single file: $(basename "$INPUT_FILE")"
    FILES=("$INPUT_FILE")
else
    # Directory mode - search recursively
    info "Searching for .$IN_FMT files in: $START_DIR"
    while IFS= read -r file; do
        FILES+=("$file")
    done < <(fd -e "$IN_FMT" -t f --exclude "*-HEVC.$IN_FMT" --exclude "*-HEVC.$OUT_FMT" . "$START_DIR")
fi

TOTAL=${#FILES[@]}
if [[ $TOTAL -eq 0 ]]; then
    echo "No .$IN_FMT files found."
    exit 0
fi

# ---- List mode -----------------------------------------------
if [[ "$LIST_ONLY" = true ]]; then
    echo "Found $TOTAL file(s):"
    echo
    for f in "${FILES[@]}"; do
        base="${f%.*}"
        output="${base}-HEVC.${OUT_FMT}"
        if [[ -f "$output" && "$FORCE" = false ]]; then
            echo "  ${YELLOW}[exists]${RESET}  $(basename "$f")  ->  $(basename "$output")"
        else
            echo "            $(basename "$f")  ->  $(basename "$output")"
        fi
    done
    echo
    echo "[exists] = output already exists and would be skipped (use --force to override)"
    exit 0
fi

# ---- Audio args array ----------------------------------------
# Must be an array - a plain string passed via $() subshell
# gets treated as a single argument by HandBrakeCLI.
case "$AUDIO_MODE" in
    copy) AUDIO_ARGS=(
            --aencoder copy
            --audio-copy-mask ac3,eac3,dts,dtshd,truehd,aac,mp3,flac
            --audio-fallback av_aac
            --all-audio
          ) ;;
    aac)  AUDIO_ARGS=(--aencoder av_aac  --all-audio) ;;
    opus) AUDIO_ARGS=(--aencoder opus    --all-audio) ;;
esac

# ---- Container-specific args ---------------------------------
# --optimize enables MP4 fast-start (web streaming). Invalid for MKV.
# --format is needed because HandBrake can't tell it from ".partial".
CONTAINER_ARGS=(--format "av_${OUT_FMT}")
[[ "$OUT_FMT" = "mp4" ]] && CONTAINER_ARGS+=(--optimize)

# ---- Summary banner ------------------------------------------
echo "Found $TOTAL file(s)."
echo "Encoder: $ENCODER | Preset: $CURRENT_PRESET | Quality: $QUALITY | Audio: $AUDIO_MODE"
echo "Format:  .$IN_FMT -> .$OUT_FMT$([ "$CROSS_CONTAINER" = true ] && echo " (cross-container)" || true)"
[[ "$DRY_RUN"       = true ]] && warn "DRY RUN - no files will be written"
[[ "$FORCE"         = true ]] && warn "FORCE - existing outputs will be overwritten"
[[ "$DELETE_SOURCE" = true ]] && warn "DELETE SOURCE - originals deleted after successful encode"
echo

# ---- Encode loop ---------------------------------------------
SKIP=0; SUCCESS=0; FAIL=0
PARTIAL=""

# Bash runs this once HandBrake has stopped
cancelled() {
    trap - INT TERM
    [[ -n "$PARTIAL" ]] && rm -f "$PARTIAL"
    echo
    err "Cancelled. The unfinished file was removed."
    exit 130
}
trap cancelled INT TERM

for input in "${FILES[@]}"; do
    base="${input%.*}"
    output="${base}-HEVC.${OUT_FMT}"

    if [[ -f "$output" && "$FORCE" = false ]]; then
        warn "Skipping (output exists): $(basename "$output")"
        (( SKIP++ )) || true
        continue
    fi

    info "$(basename "$input")"
    echo "    -> $(basename "$output")"

    if [[ "$DRY_RUN" = true ]]; then
        echo "    Dry run - skipping encode"
        echo
        continue
    fi

    # Encoded under a temporary name, so a file called -HEVC is always complete
    PARTIAL="${output}.partial"
    rm -f "$PARTIAL"

    if HandBrakeCLI \
        --preset "Production Standard" \
        -i "$input" \
        -o "$PARTIAL" \
        -e "$ENCODER" \
        -q "$QUALITY" \
        --encoder-preset "$CURRENT_PRESET" \
        "${AUDIO_ARGS[@]}" \
        ${CONTAINER_ARGS[@]+"${CONTAINER_ARGS[@]}"} \
        --all-subtitles \
        --crop 0:0:0:0 \
        --verbose=0 && [[ -s "$PARTIAL" ]] && mv -f "$PARTIAL" "$output"; then

        PARTIAL=""
        ok "Done"
        (( SUCCESS++ )) || true

        if [[ "$DELETE_SOURCE" = true ]]; then
            rm -f "$input"
            ok "Source deleted"
        fi
    else
        rm -f "$PARTIAL"
        PARTIAL=""
        err "Encode failed"
        (( FAIL++ )) || true
    fi

    echo
done

# ---- Final summary -------------------------------------------
section "FINISHED"
echo "Encoded: $SUCCESS"
[[ $SKIP -gt 0 ]] && echo "Skipped: $SKIP"
[[ $FAIL -gt 0 ]] && echo "Failed:  $FAIL"
rule
