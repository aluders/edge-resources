#!/usr/bin/env bash
# ==============================================================
# fileshare.sh - Share a folder over the internet with Cloudflare (macOS)
# Edge Integrated - Edge Tools
#
# Usage:
#   ./fileshare.sh            Asks for the directory (default: current)
#   ./fileshare.sh --help
#
# Notes:
#   Instantly shares a local directory over the internet via a
#   temporary Cloudflare Tunnel. Starts a Python HTTP server and
#   exposes it through cloudflared. The public HTTPS URL is copied
#   to the clipboard. Anyone with the URL can download the files
#   until you quit with q or Ctrl+C.
#
#   Dotfiles and hidden directories are not listed or served. Only
#   Cloudflare-compatible ports above 1024 are used, so no root is
#   needed.
#
#   Needs Homebrew, python3 and cloudflared. One-time setup:
#
#     brew install cloudflared python
#     cloudflared tunnel login
#
# Changelog:
#   1.2 - House style: standard header, DarkCyan bars with a Cyan
#         title, [+]/[*]/[!]/[x] messages in place of emoji.
#         Dotfiles can no longer be downloaded by typing their
#         name (they were only left out of the listing).
#         Restarting right after quitting no longer gives a dead
#         link, and it stops if the file server didn't start
#   1.1 - Improved header documentation and versioning. Cleaner
#         structure and comments
#   1.0 - Initial release. Auto-selects Cloudflare-compatible
#         non-privileged ports, hides dotfiles from directory
#         listings, copies public URL to clipboard, clean
#         single-key quit (q / Ctrl+C)
# ==============================================================

set -euo pipefail

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="1.2"

# Ports Cloudflare allows (non-privileged only)
ALLOWED_PORTS=(8080 8880 2052 2082 2086 2095 2053 2083 2087 2096 8443)

TMP_CF_LOG="/tmp/cfshare-cloudflared.log"
TMP_PY_LOG="/tmp/cfshare-python.log"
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
Usage: $(basename "$0") [OPTIONS]

Instantly share a local directory over the internet via a Cloudflare tunnel.
Dotfiles are automatically hidden from the browser listing.

OPTIONS:
  -h, --help      Show this help message and exit

PREREQUISITES:
  brew install cloudflared python
  cloudflared tunnel login     # one-time Cloudflare auth

INTERACTIVE CONTROLS (while sharing):
  q               Quit and stop sharing
  Ctrl+C          Also quits and stops sharing

NOTES:
  - A public HTTPS URL is automatically copied to your clipboard.
  - Only Cloudflare-compatible ports are used (no root required).
  - Dotfiles and hidden directories are not listed or served.

EXAMPLES:
  $(basename "$0")                     # prompts for directory
  $(basename "$0") --help
EOF
  exit 0
}

# Parse flags before doing anything else
for arg in "$@"; do
  case "$arg" in
    -h|--help) usage ;;
    *)
      die "Unknown option: $arg. Run '$(basename "$0") --help' for usage."
      ;;
  esac
done

PY_PID=""
CF_PID=""
_CLEANUP_DONE=0

# ---- Cleanup -------------------------------------------------
cleanup() {
  [[ $_CLEANUP_DONE -eq 1 ]] && return
  _CLEANUP_DONE=1
  echo  # move to a clean line (handles ^C mid-prompt)
  stty sane 2>/dev/null || true
  info "Stopping services..."
  [[ -n "$CF_PID" ]] && kill "$CF_PID" >/dev/null 2>&1 || true
  [[ -n "$PY_PID" ]] && kill "$PY_PID" >/dev/null 2>&1 || true
  ok "File sharing stopped."
}

# INT/TERM: cleanup then exit explicitly so bash doesn't continue the script
# EXIT: catches normal exits - the guard above prevents double-running
trap 'cleanup; exit 130' INT TERM
trap 'cleanup' EXIT

section "CLOUDFLARE FILE SHARE V${SCRIPT_VERSION}"

# ---- Prerequisite checks -------------------------------------
[[ "$(uname)" == "Darwin" ]] || die "macOS only"
command -v brew >/dev/null || die "Install Homebrew: https://brew.sh"
command -v python3 >/dev/null || die "Install python3: brew install python"
command -v cloudflared >/dev/null || die "Install cloudflared: brew install cloudflared"
[[ -d "$HOME/.cloudflared" ]] || die "Run: cloudflared tunnel login"

ok "All prerequisites satisfied"
echo

# ---- Directory -----------------------------------------------
read -rp "Directory to share (default: current directory): " SHARE_DIR
SHARE_DIR="${SHARE_DIR:-$(pwd)}"
[[ -d "$SHARE_DIR" ]] || die "Directory does not exist"

# ---- Auto-select port ----------------------------------------
PORT=""
info "Scanning for an open allowed port..."
for CANDIDATE in "${ALLOWED_PORTS[@]}"; do
  if ! lsof -iTCP:"$CANDIDATE" -sTCP:LISTEN >/dev/null 2>&1; then
    PORT="$CANDIDATE"
    ok "Found available port: $PORT"
    break
  fi
done

if [[ -z "$PORT" ]]; then
  die "All allowed Cloudflare ports are currently in use."
fi

# ---- Start services ------------------------------------------
info "Sharing: $SHARE_DIR"
info "Starting services..."
echo

cd "$SHARE_DIR"

# Python server that hides dotfiles
python3 -c "
import http.server
import socketserver
import os
PORT = $PORT
DIRECTORY = '.'

class HiddenFileHandler(http.server.SimpleHTTPRequestHandler):
    def send_head(self):
        # Refuse dotfiles even when someone asks for one by name
        path = urllib.parse.unquote(self.path.split('?', 1)[0].split('#', 1)[0])
        if any(part.startswith('.') for part in path.split('/')):
            self.send_error(404, 'File not found')
            return None
        return super().send_head()

    def list_directory(self, path):
        # Override list_directory to filter out dotfiles
        try:
            list = os.listdir(path)
        except OSError:
            self.send_error(404, 'No permission to list directory')
            return None
        # Sort and filter hidden files
        list.sort(key=lambda a: a.lower())
        list = [x for x in list if not x.startswith('.')]

        # Generate the HTML listing manually
        r = []
        try:
            displaypath = urllib.parse.unquote(self.path, errors='surrogatepass')
        except AttributeError:
            displaypath = urllib.parse.unquote(self.path)

        displaypath = html.escape(displaypath, quote=False)
        enc = sys.getfilesystemencoding()
        title = 'Directory listing for %s' % displaypath
        r.append('<!DOCTYPE HTML PUBLIC \"-//W3C//DTD HTML 4.01//EN\" \"http://www.w3.org/TR/html4/strict.dtd\">')
        r.append('<html>\n<head>')
        r.append('<meta http-equiv=\"Content-Type\" content=\"text/html; charset=%s\">' % enc)
        r.append('<title>%s</title>\n</head>' % title)
        r.append('<body>\n<h1>%s</h1>' % title)
        r.append('<hr>\n<ul>')

        for name in list:
            fullname = os.path.join(path, name)
            displayname = linkname = name
            # Append / for directories or @ for symlinks
            if os.path.isdir(fullname):
                displayname = name + '/'
                linkname = name + '/'
            if os.path.islink(fullname):
                displayname = name + '@'

            r.append('<li><a href=\"%s\">%s</a></li>' % (urllib.parse.quote(linkname, errors='surrogatepass'), html.escape(displayname, quote=False)))

        r.append('</ul>\n<hr>\n</body>\n</html>\n')
        encoded = '\n'.join(r).encode(enc, 'surrogateescape')
        f = io.BytesIO()
        f.write(encoded)
        f.seek(0)
        self.send_response(200)
        self.send_header('Content-type', 'text/html; charset=%s' % enc)
        self.send_header('Content-Length', str(len(encoded)))
        self.end_headers()
        return f

# Fallback to standard handler logic for serving files
import sys
import urllib.parse
import html
import io

Handler = HiddenFileHandler
# Lets a new share start right after an old one on the same port
socketserver.TCPServer.allow_reuse_address = True
with socketserver.TCPServer(('', PORT), Handler) as httpd:
    print('Serving at port', PORT)
    httpd.serve_forever()
" >"$TMP_PY_LOG" 2>&1 &
PY_PID=$!

sleep 1
kill -0 "$PY_PID" 2>/dev/null || die "The file server did not start. Check log: $TMP_PY_LOG"

cloudflared tunnel \
  --url "http://localhost:$PORT" \
  --no-autoupdate \
  >"$TMP_CF_LOG" 2>&1 &
CF_PID=$!

# ---- Fetch public URL ----------------------------------------
info "Waiting for public URL..."
echo

PUBLIC_URL=""
for _ in {1..25}; do
  PUBLIC_URL=$(grep -oE '(https:)?//[-a-zA-Z0-9.]*\.trycloudflare\.com' "$TMP_CF_LOG" | tail -1 || true)
  [[ -n "$PUBLIC_URL" ]] && break
  sleep 1
done

echo
if [[ -n "$PUBLIC_URL" ]]; then
  # Force https by stripping everything up to '//' and prepending https://
  PUBLIC_URL="https://${PUBLIC_URL#*//}"
  ok "Public URL:"
  echo "    ${CYAN}${PUBLIC_URL}${RESET}"

  # Use printf to avoid adding a newline character to the clipboard
  printf "%s" "$PUBLIC_URL" | pbcopy

  ok "URL copied to clipboard"
else
  warn "Tunnel started, but URL not detected yet."
  echo "    Check log: $TMP_CF_LOG"
fi

echo
echo "    Local URL: http://localhost:$PORT"
echo
rule
echo "Sharing live. Press 'q' or Ctrl+C to quit."
rule
echo

# ---- Single-key quit -----------------------------------------
# -icanon: raw (single-char) mode
# -echo:   don't echo keypresses
# isig:    KEEP signal processing so Ctrl+C still fires SIGINT
stty -icanon -echo isig

while true; do
  # Read one character; if the read is interrupted (e.g. by a signal
  # that the trap catches) the loop simply exits via the trap.
  if read -r -n 1 key 2>/dev/null; then
    # 'q' -> quit gracefully
    # $'\x03' -> Ctrl+C byte (belt-and-suspenders; isig usually fires first)
    [[ "$key" == "q" || "$key" == $'\x03' ]] && break
  fi
done

# cleanup() runs automatically via the EXIT trap
