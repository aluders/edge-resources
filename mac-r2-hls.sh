#!/usr/bin/env bash
# ==============================================================
# r2-hls.sh - Upload an HLS folder to Cloudflare R2
# Edge Integrated - Edge Tools
#
# Usage:
#   ./r2-hls.sh
#
# Options (all optional):
#   -h, --help     Show help and exit
#   -V, --version  Print version and exit
#
# Notes:
#   Uploads an HLS output folder (master/variant .m3u8 playlists +
#   .ts segments) to a Cloudflare R2 bucket, setting the correct
#   Content-Type on each file type so Safari's native HLS player
#   and hls.js will play it back:
#
#     - .m3u8: application/vnd.apple.mpegurl
#     - .ts: video/mp2t
#     - Remaining files are uploaded without special headers
#
#   Asks for the Cloudflare account ID, R2 access key ID and
#   secret (hidden), bucket name, local folder, and an optional
#   path inside the bucket.
#
#   Credentials live only in this process's environment for the
#   duration of the run. It uses an in-memory rclone remote, so
#   nothing is written to disk.
#
#   Needs rclone; offers to install it with Homebrew if it is
#   missing.
#
# Changelog:
#   1.3 - House style: standard header, DarkCyan bars with a Cyan
#         title. No change to what it does
#   1.2 - Added --help / --version; two-digit versioning
#   1.1 - Added formal header, versioning, and usage documentation
#   1.0 - Initial version
# ==============================================================

set -euo pipefail

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="1.3"
REMOTE_NAME="r2upload"
SCRIPT_NAME="$(basename "$0")"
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
Cloudflare R2 HLS uploader v${SCRIPT_VERSION}

Usage:
  ${SCRIPT_NAME}
  ${SCRIPT_NAME} -h | --help
  ${SCRIPT_NAME} -V | --version

Interactively uploads an HLS output folder (master/variant .m3u8 playlists
and .ts segments) to a Cloudflare R2 bucket with the correct Content-Type
headers for Safari HLS and hls.js.

The script prompts for:
  - Cloudflare Account ID
  - R2 Access Key ID
  - R2 Secret Access Key (hidden input)
  - Bucket name
  - Local HLS output folder
  - Optional destination path inside the bucket

Options:
  -h, --help      Show this help and exit
  -V, --version   Print version and exit

Notes:
  - Uses an in-memory rclone remote (nothing written to disk)
  - Content-Type: application/vnd.apple.mpegurl  for .m3u8
  - Content-Type: video/mp2t                     for .ts
  - Remaining files are uploaded without special headers
  - Credentials exist only in this process environment and are unset after upload

Requirements:
  rclone, Bash; Homebrew only if rclone needs to be installed
EOF
}

# ---- Options -------------------------------------------------
while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        -V|--version)
            echo "${SCRIPT_NAME} v${SCRIPT_VERSION}"
            exit 0
            ;;
        -*)
            err "Unknown option: $1"
            echo "Try '${SCRIPT_NAME} --help' for usage." >&2
            exit 1
            ;;
        *)
            err "Unexpected argument: $1"
            echo "Try '${SCRIPT_NAME} --help' for usage." >&2
            exit 1
            ;;
    esac
done

section "R2 HLS UPLOAD V${SCRIPT_VERSION}"

# ---- rclone --------------------------------------------------
if ! command -v rclone >/dev/null 2>&1; then
    warn "rclone not found."
    if command -v brew >/dev/null 2>&1; then
        read -rp "Install rclone via Homebrew now? [Y/n]: " INSTALL_CONFIRM
        INSTALL_CONFIRM=${INSTALL_CONFIRM:-Y}
        if [[ "$INSTALL_CONFIRM" =~ ^[Yy]$ ]]; then
            brew install rclone || die "Homebrew install failed."
        else
            err "rclone is required. Exiting."
            exit 1
        fi
    else
        err "Homebrew not found. Install it from https://brew.sh (or install rclone manually), then re-run this script."
        exit 1
    fi
fi
ok "rclone is available."
echo

# ---- R2 details ----------------------------------------------
read -rp "Cloudflare Account ID: " ACCOUNT_ID
read -rp "R2 Access Key ID: " ACCESS_KEY_ID
read -rsp "R2 Secret Access Key: " SECRET_ACCESS_KEY
echo
read -rp "Bucket name: " BUCKET_NAME
read -rp "Local folder to upload (HLS output folder): " LOCAL_DIR
read -rp "Destination path inside bucket (optional, Enter for bucket root): " DEST_PREFIX
echo

# ---- Validate ------------------------------------------------
if [[ -z "${ACCOUNT_ID}" || -z "${ACCESS_KEY_ID}" || -z "${SECRET_ACCESS_KEY}" || -z "${BUCKET_NAME}" || -z "${LOCAL_DIR}" ]]; then
    err "Account ID, access key, secret, bucket, and local folder are required."
    exit 1
fi

LOCAL_DIR="${LOCAL_DIR%/}"
if [[ ! -d "$LOCAL_DIR" ]]; then
    err "Folder not found: $LOCAL_DIR"
    exit 1
fi
if ! find "$LOCAL_DIR" -iname "*.m3u8" -print -quit | grep -q .; then
    warn "No .m3u8 files found in that folder - double check this is the right one."
fi

DEST_PREFIX="${DEST_PREFIX%/}"
DEST_PREFIX="${DEST_PREFIX#/}"
if [[ -n "$DEST_PREFIX" ]]; then
    TARGET="${REMOTE_NAME}:${BUCKET_NAME}/${DEST_PREFIX}"
else
    TARGET="${REMOTE_NAME}:${BUCKET_NAME}"
fi

# ---- In-memory rclone remote ---------------------------------
export RCLONE_CONFIG_R2UPLOAD_TYPE="s3"
export RCLONE_CONFIG_R2UPLOAD_PROVIDER="Cloudflare"
export RCLONE_CONFIG_R2UPLOAD_ACCESS_KEY_ID="$ACCESS_KEY_ID"
export RCLONE_CONFIG_R2UPLOAD_SECRET_ACCESS_KEY="$SECRET_ACCESS_KEY"
export RCLONE_CONFIG_R2UPLOAD_ENDPOINT="https://${ACCOUNT_ID}.r2.cloudflarestorage.com"
export RCLONE_CONFIG_R2UPLOAD_REGION="auto"

cleanup() {
    unset RCLONE_CONFIG_R2UPLOAD_ACCESS_KEY_ID
    unset RCLONE_CONFIG_R2UPLOAD_SECRET_ACCESS_KEY
}
trap cleanup EXIT

# ---- Upload --------------------------------------------------
info "Uploading playlists (.m3u8)..."
rclone copy "$LOCAL_DIR" "$TARGET" \
    --include "*.m3u8" \
    --header-upload "Content-Type: application/vnd.apple.mpegurl" \
    --progress

info "Uploading segments (.ts)..."
rclone copy "$LOCAL_DIR" "$TARGET" \
    --include "*.ts" \
    --header-upload "Content-Type: video/mp2t" \
    --progress

info "Uploading any remaining files..."
rclone copy "$LOCAL_DIR" "$TARGET" \
    --exclude "*.m3u8" \
    --exclude "*.ts" \
    --progress

echo
ok "Upload complete."
echo "    Bucket: $BUCKET_NAME"
echo "    Path:   ${DEST_PREFIX:-/}"
