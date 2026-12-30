#!/usr/bin/env bash
# ==============================================================
# encode-hls.sh - Adaptive bitrate HLS encoder (macOS)
# Edge Integrated - Edge Tools
#
# Usage:
#   ./encode-hls.sh -i <input_file> -o <output_dir> [-f]
#
# Options:
#   -i, --input   Path to source video file (required)
#   -o, --output  Destination directory for HLS output (required)
#   -f, --force   Overwrite an existing, non-empty output
#                 directory
#   -h, --help    Show help
#
# Notes:
#   Wraps ffmpeg to produce a multi-rendition HLS package (master
#   playlist + per-rendition variant playlists and segments) from
#   a single input video file.
#
#   Needs ffmpeg with libx264 and aac; installs it with Homebrew
#   if it is missing.
#
#     - The rendition ladder lives in RENDITIONS in the CONFIG
#       block. Add, remove, or edit entries there; the filter
#       graph, stream maps, and var_stream_map are all built from
#       that list, so nothing else needs to change for a 2-rung or
#       5-rung ladder.
#     - VIDEO_CODEC defaults to libx264 (software). You can swap
#       in h264_videotoolbox for hardware-accelerated encoding,
#       but X264_PRESET is ignored in that case.
#
# Changelog:
#   1.3 - House style: standard header, DarkCyan bars with a Cyan
#         title. --force refuses to clear a folder that holds the
#         input file. h264_videotoolbox works on the Mac's
#         built-in bash. No longer says libx264 or aac is missing
#         when it is installed
#   1.2 - Add 360p/400k floor rung for weak/cellular connections
#   1.1 - Fix: resolve INPUT_FILE to an absolute path before the
#         pushd into OUTPUT_DIR (relative paths broke)
#   1.0 - Initial release
# ==============================================================

set -euo pipefail

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="1.3"

# Rendition ladder: "label:width:height:video_bitrate:audio_bitrate"
RENDITIONS=(
  "1080p:1920:1080:4500k:128k"
  "720p:1280:720:2000k:128k"
  "480p:854:480:800k:128k"
  "360p:640:360:400k:96k"
)

VIDEO_CODEC="libx264"        # or h264_videotoolbox for HW-accelerated encode
AUDIO_CODEC="aac"
X264_PRESET="veryfast"       # only applies when VIDEO_CODEC=libx264
HLS_SEGMENT_TIME=6
HLS_PLAYLIST_TYPE="vod"
MASTER_PLAYLIST_NAME="master.m3u8"
FFMPEG_LOGLEVEL="warning"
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

# ---- Help ----------------------------------------------------
usage() {
  cat <<EOF
Adaptive HLS encoder v${SCRIPT_VERSION}

Usage: $(basename "$0") -i <input_file> -o <output_dir> [-f]

  -i, --input     Path to source video file
  -o, --output    Destination directory for HLS output
  -f, --force     Overwrite existing (non-empty) output directory
  -h, --help      Show this help text
EOF
}

# ---- Options -------------------------------------------------
INPUT_FILE=""
OUTPUT_DIR=""
FORCE=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    -i|--input)
      INPUT_FILE="$2"; shift 2 ;;
    -o|--output)
      OUTPUT_DIR="$2"; shift 2 ;;
    -f|--force)
      FORCE=true; shift ;;
    -h|--help)
      usage; exit 0 ;;
    *)
      err "Unknown argument: $1"
      usage
      exit 1 ;;
  esac
done

if [[ -z "$INPUT_FILE" || -z "$OUTPUT_DIR" ]]; then
  err "Both --input and --output are required."
  usage
  exit 1
fi

# ---- Prerequisites -------------------------------------------
check_prerequisites() {
  info "Checking prerequisites..."

  if ! command -v ffmpeg >/dev/null 2>&1; then
    warn "ffmpeg not found."
    if command -v brew >/dev/null 2>&1; then
      info "Homebrew detected. Installing ffmpeg..."
      brew install ffmpeg
    else
      err "Homebrew not found. Install it from https://brew.sh, then run:"
      err "    brew install ffmpeg"
      exit 1
    fi
  fi

  # Read the list first: with pipefail, piping ffmpeg into grep -q can fail
  # even when the encoder is there (grep quits early and ffmpeg is cut off)
  local encoders
  encoders="$(ffmpeg -hide_banner -encoders 2>/dev/null)"

  if ! grep -q "libx264" <<< "$encoders"; then
    err "ffmpeg build is missing libx264 support. Reinstall via: brew reinstall ffmpeg"
    exit 1
  fi

  if ! grep -q " aac" <<< "$encoders"; then
    err "ffmpeg build is missing aac support. Reinstall via: brew reinstall ffmpeg"
    exit 1
  fi

  ok "ffmpeg $(ffmpeg -version | head -n1 | awk '{print $3}') ready."
}

# ---- Validation ----------------------------------------------
validate_input() {
  if [[ ! -f "$INPUT_FILE" ]]; then
    err "Input file not found: $INPUT_FILE"
    exit 1
  fi

  if ! ffprobe -v error -select_streams v:0 -show_entries stream=codec_type \
      -of csv=p=0 "$INPUT_FILE" 2>/dev/null | grep -q "video"; then
    err "No video stream detected in: $INPUT_FILE"
    exit 1
  fi

  # Resolve to an absolute path now, before the encode step pushd's into
  # OUTPUT_DIR - otherwise a relative INPUT_FILE breaks once the cwd changes.
  INPUT_FILE="$(cd "$(dirname "$INPUT_FILE")" && pwd)/$(basename "$INPUT_FILE")"

  ok "Input validated: $INPUT_FILE"
}

prepare_output_dir() {
  if [[ -d "$OUTPUT_DIR" && -n "$(ls -A "$OUTPUT_DIR" 2>/dev/null)" ]]; then
    if [[ "$FORCE" == true ]]; then
      # Clearing the folder must not take the source video with it
      local in_real out_real
      in_real="$(cd "$(dirname "$INPUT_FILE")" && pwd -P)/"
      out_real="$(cd "$OUTPUT_DIR" && pwd -P)/"
      if [[ "$in_real" == "$out_real"* ]]; then
        die "The input file is inside the output directory, so --force would delete it. Choose a different output directory."
      fi
      warn "Output directory not empty, --force set. Clearing: $OUTPUT_DIR"
      rm -rf "${OUTPUT_DIR:?}"/*
    else
      err "Output directory not empty: $OUTPUT_DIR"
      err "Re-run with --force to overwrite, or choose a different directory."
      exit 1
    fi
  fi

  mkdir -p "$OUTPUT_DIR"
  ok "Output directory ready: $OUTPUT_DIR"
}

# ---- Encode --------------------------------------------------
build_and_run_encode() {
  local rendition_count=${#RENDITIONS[@]}
  local filter_complex=""
  local split_labels=""
  local map_args=()
  local var_stream_map=""
  local label width height vbitrate abitrate

  # split label list, e.g. [v1][v2][v3]
  for ((i = 0; i < rendition_count; i++)); do
    split_labels+="[v$((i+1))]"
  done
  filter_complex="[0:v]split=${rendition_count}${split_labels}; "

  # per-rendition scale filters
  for ((i = 0; i < rendition_count; i++)); do
    IFS=':' read -r label width height vbitrate abitrate <<< "${RENDITIONS[$i]}"
    filter_complex+="[v$((i+1))]scale=w=${width}:h=${height}[v$((i+1))out]; "
  done
  filter_complex="${filter_complex%; }"

  # video maps
  for ((i = 0; i < rendition_count; i++)); do
    IFS=':' read -r label width height vbitrate abitrate <<< "${RENDITIONS[$i]}"
    map_args+=(-map "[v$((i+1))out]" -c:v:${i} "$VIDEO_CODEC" -b:v:${i} "$vbitrate")
  done

  # audio maps (same source track, one AAC copy per rendition)
  for ((i = 0; i < rendition_count; i++)); do
    IFS=':' read -r label width height vbitrate abitrate <<< "${RENDITIONS[$i]}"
    map_args+=(-map a:0 -c:a:${i} "$AUDIO_CODEC" -b:a:${i} "$abitrate")
  done

  # var_stream_map, e.g. "v:0,a:0 v:1,a:1 v:2,a:2"
  for ((i = 0; i < rendition_count; i++)); do
    var_stream_map+="v:${i},a:${i} "
  done
  var_stream_map="${var_stream_map% }"

  local preset_args=()
  if [[ "$VIDEO_CODEC" == "libx264" ]]; then
    preset_args=(-preset "$X264_PRESET")
  fi

  info "Encoding ${rendition_count} renditions:"
  for entry in "${RENDITIONS[@]}"; do
    IFS=':' read -r label width height vbitrate abitrate <<< "$entry"
    info "    ${label}  ${width}x${height}  video=${vbitrate}  audio=${abitrate}"
  done

  pushd "$OUTPUT_DIR" >/dev/null

  for ((i = 0; i < rendition_count; i++)); do
    mkdir -p "v${i}"
  done

  ffmpeg -hide_banner -loglevel "$FFMPEG_LOGLEVEL" -stats \
    -i "$INPUT_FILE" \
    -filter_complex "$filter_complex" \
    "${map_args[@]}" \
    ${preset_args[@]+"${preset_args[@]}"} \
    -f hls -hls_time "$HLS_SEGMENT_TIME" -hls_playlist_type "$HLS_PLAYLIST_TYPE" \
    -master_pl_name "$MASTER_PLAYLIST_NAME" \
    -var_stream_map "$var_stream_map" \
    -hls_segment_filename "v%v/seg_%03d.ts" \
    "v%v/prog.m3u8"

  popd >/dev/null
}

# ---- Main ----------------------------------------------------
main() {
  section "HLS ENCODER V${SCRIPT_VERSION}"
  check_prerequisites
  validate_input
  prepare_output_dir
  build_and_run_encode
  ok "Encode complete."
  ok "Master playlist: ${OUTPUT_DIR%/}/${MASTER_PLAYLIST_NAME}"
}

main
