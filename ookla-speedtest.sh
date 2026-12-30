#!/usr/bin/env bash
# ==============================================================
# ookla-speedtest.sh - Install or update the Ookla Speedtest CLI (Linux)
# Edge Integrated - Edge Tools
#
# Usage:
#   ./ookla-speedtest.sh
#
# Notes:
#   Installs (or updates) the official Ookla Speedtest CLI binary
#   directly from Ookla's download CDN, bypassing their
#   apt/packagecloud repo. Re-run it any time to check for updates
#   (idempotent).
#
#   Why this exists: Ookla's published apt repo (packagecloud.io /
#   install.deb.sh) does not currently have a build for Ubuntu
#   26.04's codename, so `apt install speedtest` fails with an
#   unrecognized-distribution error on this release.
#
#   What it does:
#
#     - Removes any stale apt source/keyring left behind by a
#       previous install.deb.sh attempt, so they don't conflict
#       with future `apt update` runs
#     - Detects CPU architecture (x86_64 / aarch64 / armhf / i386)
#       and scrapes https://www.speedtest.net/apps/cli for the
#       matching .tgz download URL
#     - Compares the upstream version against any currently
#       installed `speedtest` binary; skips reinstalling if
#       already current
#     - Downloads and extracts the binary into a temp dir, then
#       moves it to /usr/local/bin/speedtest
#     - Verifies the install and prints the resulting version
#
#   Official install methods on other platforms:
#
#     Windows (PowerShell):
#       winget install --id Ookla.Speedtest.CLI -e
#     macOS (Homebrew):
#       brew tap teamookla/speedtest
#       brew update
#       brew install speedtest --force
#     Debian/Ubuntu (official apt repo, on supported releases):
#       curl -s https://install.speedtest.net/app/cli/install.deb.sh | sudo bash
#       sudo apt install speedtest
#     Raspberry Pi (packagecloud repo):
#       curl -s https://packagecloud.io/install/repositories/ookla/speedtest-cli/script.deb.sh | sudo bash
#       sudo apt install speedtest
#
# Changelog:
#   1.0 - First numbered version. House-style header, title and
#         messages. Shows its error message when the download link
#         can't be found (it used to just stop). The installed
#         binary is now owned by root
# ==============================================================

set -euo pipefail

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="1.0"
INSTALL_PATH="/usr/local/bin/speedtest"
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
section "OOKLA SPEEDTEST INSTALLER V${SCRIPT_VERSION}"

# Clean up stale repository configurations left over from previous methods
sudo rm -f /etc/apt/sources.list.d/ookla_speedtest-cli.list
sudo rm -f /etc/apt/keyrings/ookla_speedtest-cli-archive-keyring.gpg

# Detect architecture -> Ookla's tarball suffix
case "$(uname -m)" in
    x86_64)         ARCH="x86_64" ;;
    aarch64|arm64)  ARCH="aarch64" ;;
    armv7l|armv6l)  ARCH="armhf" ;;
    i386|i686)      ARCH="i386" ;;
    *)
        die "Unsupported architecture $(uname -m)"
        ;;
esac
info "Architecture: $ARCH"

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

info "Checking upstream version..."
LATEST_URL=$(curl -fsSL https://www.speedtest.net/apps/cli \
    | grep -oP "https://install\.speedtest\.net/app/cli/ookla-speedtest-[0-9.]+-linux-${ARCH}\.tgz" \
    | head -n 1 || true)

if [ -z "$LATEST_URL" ]; then
    die "Could not dynamically resolve the latest Speedtest URL for arch $ARCH."
fi

UPSTREAM_VERSION=$(echo "$LATEST_URL" | grep -oP 'ookla-speedtest-\K[0-9.]+(?=-linux)')

# Check current local version if it exists
# NOTE: `speedtest --version` output starts with "Speedtest by Ookla <version> ...",
# so we match on "Ookla" (case-insensitive as a safety margin), not "speedtest".
if command -v speedtest &> /dev/null; then
    LOCAL_VERSION=$(speedtest --version 2>/dev/null | head -n 1 | grep -oiP 'ookla \K[0-9.]+' || echo "")

    if [ -n "$LOCAL_VERSION" ] && [[ "$LOCAL_VERSION" == "$UPSTREAM_VERSION"* ]]; then
        ok "Speedtest CLI is already up to date (version $LOCAL_VERSION). No changes made."
        exit 0
    fi

    if [ -n "$LOCAL_VERSION" ]; then
        info "Update available. Local version: $LOCAL_VERSION | Upstream version: $UPSTREAM_VERSION"
    else
        warn "Could not determine local version string; proceeding with reinstall."
    fi
else
    info "Speedtest CLI is not installed."
fi

info "Downloading official Ookla Speedtest binary ($ARCH)..."
curl -fL -o "$WORKDIR/speedtest.tgz" "$LATEST_URL"

info "Extracting binary..."
tar -xzf "$WORKDIR/speedtest.tgz" -C "$WORKDIR" speedtest
chmod +x "$WORKDIR/speedtest"

info "Installing to $INSTALL_PATH..."
# mv (rename) avoids "Text file busy" errors during live updates as long as
# WORKDIR and /usr/local/bin are on the same filesystem; falls back to cp+rm otherwise.
sudo chown root:root "$WORKDIR/speedtest"
sudo mv -f "$WORKDIR/speedtest" "$INSTALL_PATH"

if command -v speedtest &> /dev/null; then
    NEW_VERSION=$(speedtest --version 2>/dev/null | head -n 1 | grep -oiP 'ookla \K[0-9.]+' || echo "unknown")
    ok "Speedtest CLI version $NEW_VERSION is ready."
else
    die "Installation verification failed."
fi
