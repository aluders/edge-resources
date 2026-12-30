#!/bin/bash
# ==============================================================
# oracle-server.sh - Cloudflare Tunnel + file server (Oracle Linux ARM64)
# Edge Integrated - Edge Tools
#
# Usage:
#   ./oracle-server.sh             Install (idempotent)
#   ./oracle-server.sh --status
#
# Options (all optional):
#   --status     Tunnel, config, services, versions
#   --logs       Recent journalctl for both services
#   --restart    Restart cloudflared + fileserver
#   --update     Update cloudflared, fastfetch, speedtest
#   --uninstall  Remove services, binary, configs
#   --version    Print script version
#   --help       Show help
#
# Notes:
#   Installs and manages a Cloudflare Tunnel paired with a Python
#   file server on an Oracle Linux ARM64 instance. Also installs
#   fastfetch and Ookla Speedtest CLI (latest upstream releases,
#   bypassing dnf).
#
# Changelog:
#   3.3 - House style: standard header, DarkCyan bars with a Cyan
#         title. --update keeps the tunnel running while it
#         downloads, so a failed download no longer takes it down.
#         Running the installer again no longer stops at the
#         SELinux step, saves a copy of a changed config.yml
#         before replacing it, restarts the services, and always
#         uses this tunnel's own credentials file. Failed
#         fastfetch and speedtest downloads show their error
#   3.2 - Directory listings now use a dark theme (dark bg, light
#         text, blue links). Still shows human-readable sizes.
#   3.1 - Directory listings now show human-readable file sizes
#         (KB/MB/GB etc., similar to ls -lh). Custom Python
#         handler replaces stock http.server. Version scheme
#         switched to sequential 2-digit (1.9 -> 2.0 -> 2.1 ...).
#   3.0 - Call remove_impostor_speedtest() *before* install/check
#         (step 11 + --update) so pip uninstall can't delete our
#         binary as collateral. Removed the reactive reinstall
#         from 2.9.
#   2.9 - After pip uninstall, re-verify $SPEEDTEST_BIN and
#         reinstall Ookla if it was deleted (pip removes every
#         path in its record).
#   2.8 - Also uninstall pip-installed speedtest-cli even if not
#         in PATH (dead weight; real conflict was a shell alias we
#         leave alone).
#   2.7 - Confirm remove_impostor_speedtest() outcome with
#         [+]/[x].
#   2.6 - remove_impostor_speedtest(): remove non-Ookla
#         'speedtest' earlier in PATH (dnf if rpm-owned, else rm).
#         Called from step 11 and --update.
#   2.5 - Skip cloudflared download if already present (idempotent
#         re-runs; --update is for upgrades).
#   2.4 - Capture DNS route output; report via [+]/[x] instead of
#         dumping cloudflared's raw log.
#   2.3 - DOMAIN fixed to files.edgeintegrated.net (was
#         placeholder; prior runs left a stray CNAME - remove
#         manually in dashboard).
#   2.2 - fastfetch version: take field 2 (not the arch suffix).
#         speedtest checks use $SPEEDTEST_BIN (sudo secure_path
#         issue).
#   2.1 - Pin HOME=/home/opc for tunnel route dns too.
#   2.0 - Idempotent auth + tunnel create: skip login if cert.pem
#         exists; reuse existing tunnel by name.
#   1.9 - Call "$CLOUDFLARED_BIN" directly (sudo secure_path). Pin
#         HOME=/home/opc for login/create/delete.
#   1.8 - Atomic download (temp + mv) to avoid ETXTBSY on live
#         binary.
#   1.7 - Added fastfetch + Ookla speedtest (latest upstream
#         aarch64).
#   1.6 - Capture full curl response before grep (avoid SIGPIPE
#         noise).
#   1.5 - --update: skip download if already on latest GitHub tag.
#   1.4 - Dropped DNS lookup from --status.
#   1.3 - --status DNS lookup: 3s/1-try timeout.
#   1.2 - --update reports version before/after; --status reuses
#         helper.
#   1.1 - Versioned header, colorized status, --version / --help.
#   1.0 - Initial: install, --status, --logs, --restart, --update,
#         --uninstall.
# ==============================================================

set -euo pipefail

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="3.3"
TUNNEL_NAME="oracle"
DOMAIN="files.edgeintegrated.net"
FILE_DIR="/home/opc/files"
CUSTOM_SERVER="/home/opc/fileserver.py"
CLOUDFLARED_BIN="/usr/local/sbin/cloudflared"
SPEEDTEST_BIN="/usr/local/bin/speedtest"
CONFIG_DIR="/home/opc/.cloudflared"
CONFIG_YAML="$CONFIG_DIR/config.yml"
SYSTEMD_CF="/etc/systemd/system/cloudflared.service"
SYSTEMD_FS="/etc/systemd/system/fileserver.service"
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

# Heading for a step or a block of output
header() { echo; echo "${CYAN}$*${RESET}"; rule; }

# ---- Helpers -------------------------------------------------
get_cloudflared_version() {
    if [[ -x "$CLOUDFLARED_BIN" ]]; then
        "$CLOUDFLARED_BIN" --version 2>/dev/null | awk '{print $3}'
    else
        echo "not installed"
    fi
}
download_cloudflared_binary() {
    local tmp_bin="${CLOUDFLARED_BIN}.new"
    if ! sudo curl -fL https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-arm64 \
        -o "$tmp_bin"; then
        sudo rm -f "$tmp_bin"
        err "Could not download cloudflared."
        return 1
    fi
    sudo chmod 755 "$tmp_bin"
    sudo mv -f "$tmp_bin" "$CLOUDFLARED_BIN"
}
get_fastfetch_version() {
    if command -v fastfetch >/dev/null 2>&1; then
        fastfetch --version 2>/dev/null | head -n1 | awk '{print $2}'
    else
        echo "not installed"
    fi
}
install_fastfetch_latest_rpm() {
    local tmp ff_json rpm_url
    tmp=$(mktemp -d)
    chmod 755 "$tmp"
    ff_json=$(curl -fsSL https://api.github.com/repos/fastfetch-cli/fastfetch/releases/latest 2>/dev/null || true)
    rpm_url=$(echo "$ff_json" | grep '"browser_download_url"' | grep -i 'aarch64' | grep -i '\.rpm"' \
        | head -n1 | sed -E 's/.*"browser_download_url": *"([^"]+)".*/\1/' || true)
    if [[ -z "$rpm_url" ]]; then
        err "Could not find an aarch64 .rpm asset for fastfetch."
        rm -rf "$tmp"
        return 1
    fi
    info "Downloading $(basename "$rpm_url")..."
    if ! curl -fsSL "$rpm_url" -o "$tmp/fastfetch.rpm" || ! sudo dnf install -y "$tmp/fastfetch.rpm"; then
        err "fastfetch download or install failed."
        rm -rf "$tmp"
        return 1
    fi
    rm -rf "$tmp"
}
# Reads the text first: piping into grep -q can fail under pipefail
is_ookla() {
    local v
    v=$("$1" --version 2>/dev/null) || true
    grep -qi ookla <<< "$v"
}
get_speedtest_version() {
    if [[ -x "$SPEEDTEST_BIN" ]] && is_ookla "$SPEEDTEST_BIN"; then
        "$SPEEDTEST_BIN" --version 2>/dev/null | head -n1 | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -n1
    else
        echo "not installed"
    fi
}
speedtest_latest_tgz_url() {
    curl -fsSL https://www.speedtest.net/apps/cli 2>/dev/null \
        | grep -Eo 'https://install\.speedtest\.net/app/cli/ookla-speedtest-[0-9.]+-linux-aarch64\.tgz' \
        | head -n1 || true
}
install_speedtest_binary() {
    local tgz_url tmp
    tgz_url=$(speedtest_latest_tgz_url)
    if [[ -z "$tgz_url" ]]; then
        err "Could not find a static speedtest tarball URL for aarch64."
        return 1
    fi
    tmp=$(mktemp -d)
    info "Downloading $(basename "$tgz_url")..."
    if curl -fsSL "$tgz_url" -o "$tmp/speedtest.tgz" && tar -xzf "$tmp/speedtest.tgz" -C "$tmp" speedtest; then
        sudo install -m 0755 "$tmp/speedtest" "$SPEEDTEST_BIN"
    else
        err "Static tarball download/extract failed."
        rm -rf "$tmp"
        return 1
    fi
    rm -rf "$tmp"
}
remove_impostor_speedtest() {
    local found pkg
    found=$(command -v speedtest 2>/dev/null || true)
    if [[ -n "$found" && "$found" != "$SPEEDTEST_BIN" ]] && ! is_ookla "$found"; then
        warn "Found a non-Ookla 'speedtest' shadowing ours in PATH at $found -- removing it."
        if pkg=$(rpm -qf "$found" 2>/dev/null); then
            sudo dnf remove -y "$pkg" >/dev/null 2>&1 || sudo rm -f "$found"
        else
            sudo rm -f "$found"
        fi
        if command -v speedtest >/dev/null 2>&1 && [[ "$(command -v speedtest)" == "$found" ]]; then
            err "Failed to remove $found -- it's still shadowing $SPEEDTEST_BIN in PATH."
        else
            ok "Removed impostor speedtest at $found."
        fi
    fi
    if command -v pip3 >/dev/null 2>&1 && pip3 show speedtest-cli >/dev/null 2>&1; then
        warn "Found pip-installed speedtest-cli package -- uninstalling it."
        if sudo pip3 uninstall -y speedtest-cli >/dev/null 2>&1; then
            ok "Uninstalled speedtest-cli (pip)."
        else
            err "Failed to uninstall speedtest-cli via pip3 -- remove manually with 'sudo pip3 uninstall -y speedtest-cli'."
        fi
    fi
}

# ---- Version / help ------------------------------------------
if [[ "${1:-}" == "--version" ]]; then
    echo "oracle-server.sh v$SCRIPT_VERSION"
    exit 0
fi
if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    cat <<EOF
Oracle Cloudflare Tunnel + File Server (v$SCRIPT_VERSION)
Usage: $0 [MODE]
Modes:
  (none)       Install tunnel + file server + fastfetch + speedtest
  --status     Show status of tunnel, config, and services
  --logs       Show recent logs for both services
  --restart    Restart both services
  --update     Update cloudflared, fastfetch, and speedtest
  --uninstall  Remove services, binary, and configs
  --version    Print script version
  --help       Show this help text
EOF
    exit 0
fi

# ---- Status mode ---------------------------------------------
if [[ "${1:-}" == "--status" ]]; then
    section "ORACLE SERVER STATUS V${SCRIPT_VERSION}"
    header "Cloudflared version"
    CF_VERSION=$(get_cloudflared_version)
    if [[ "$CF_VERSION" == "not installed" ]]; then
        err "cloudflared not installed"
    else
        ok "$CF_VERSION"
    fi
    header "Fastfetch version"
    FF_VERSION=$(get_fastfetch_version)
    if [[ "$FF_VERSION" == "not installed" ]]; then
        err "fastfetch not installed"
    else
        ok "$FF_VERSION"
    fi
    header "Speedtest version"
    ST_VERSION=$(get_speedtest_version)
    if [[ "$ST_VERSION" == "not installed" ]]; then
        err "speedtest not installed"
    else
        ok "$ST_VERSION"
    fi
    header "config.yml"
    if [[ -f "$CONFIG_YAML" ]]; then
        ok "Found: $CONFIG_YAML"
        grep hostname "$CONFIG_YAML" || true
    else
        err "Missing!"
    fi
    header "Cloudflared service"
    systemctl status cloudflared --no-pager || true
    header "Fileserver service"
    systemctl status fileserver --no-pager || true
    header "File directory"
    if [[ -d "$FILE_DIR" ]]; then
        ok "Exists: $FILE_DIR"
    else
        err "Missing!"
    fi
    echo
    exit 0
fi

# ---- Logs mode -----------------------------------------------
if [[ "${1:-}" == "--logs" ]]; then
    header "Cloudflared logs"
    journalctl -u cloudflared -n 50 --no-pager || true
    header "Fileserver logs"
    journalctl -u fileserver -n 50 --no-pager || true
    exit 0
fi

# ---- Restart mode --------------------------------------------
if [[ "${1:-}" == "--restart" ]]; then
    info "Restarting both services..."
    sudo systemctl restart cloudflared
    sudo systemctl restart fileserver
    ok "Done."
    exit 0
fi

# ---- Update mode ---------------------------------------------
if [[ "${1:-}" == "--update" ]]; then
    section "ORACLE SERVER UPDATE V${SCRIPT_VERSION}"
    header "Updating cloudflared"
    OLD_CF=$(get_cloudflared_version)
    info "Currently installed: $OLD_CF"
    info "Checking latest release..."
    CF_JSON=$(curl -fsSL https://api.github.com/repos/cloudflare/cloudflared/releases/latest 2>/dev/null || true)
    LATEST_CF=$(echo "$CF_JSON" | grep '"tag_name"' | head -n1 | sed -E 's/.*"tag_name": *"([^"]+)".*/\1/' || true)
    CF_NEEDS_UPDATE=1
    if [[ -z "$LATEST_CF" ]]; then
        warn "Could not determine latest version from GitHub; updating anyway."
    elif [[ "$OLD_CF" == "$LATEST_CF" ]]; then
        ok "cloudflared already on latest ($OLD_CF) -- nothing to do."
        CF_NEEDS_UPDATE=0
    else
        info "Latest available: $LATEST_CF"
    fi
    if [[ "$CF_NEEDS_UPDATE" -eq 1 ]]; then
        # The tunnel keeps running until the new file is in place
        info "Downloading latest cloudflared ARM64..."
        download_cloudflared_binary || die "cloudflared was not updated. The tunnel is still running the old version."
        info "Restoring SELinux label..."
        sudo semanage fcontext -a -t bin_t "$CLOUDFLARED_BIN" 2>/dev/null || true
        sudo restorecon -v "$CLOUDFLARED_BIN"
        info "Restarting cloudflared..."
        sudo systemctl restart cloudflared
        NEW_CF=$(get_cloudflared_version)
        ok "cloudflared updated: $OLD_CF -> $NEW_CF"
    fi
    header "Updating fastfetch"
    if ! command -v fastfetch >/dev/null 2>&1; then
        warn "fastfetch not installed -- run without --update first to install it."
    else
        OLD_FF=$(get_fastfetch_version)
        info "Currently installed: $OLD_FF"
        info "Checking latest release..."
        FF_JSON=$(curl -fsSL https://api.github.com/repos/fastfetch-cli/fastfetch/releases/latest 2>/dev/null || true)
        LATEST_FF_TAG=$(echo "$FF_JSON" | grep '"tag_name"' | head -n1 | sed -E 's/.*"tag_name": *"([^"]+)".*/\1/' || true)
        if [[ -z "$LATEST_FF_TAG" ]]; then
            warn "Could not determine latest fastfetch release; updating anyway."
            if install_fastfetch_latest_rpm; then
                ok "fastfetch updated ($(get_fastfetch_version))."
            fi
        elif [[ "$OLD_FF" == *"${LATEST_FF_TAG#v}"* ]]; then
            ok "fastfetch already on latest ($OLD_FF) -- nothing to do."
        else
            info "Latest available: $LATEST_FF_TAG"
            if install_fastfetch_latest_rpm; then
                ok "fastfetch updated: $OLD_FF -> $(get_fastfetch_version)"
            fi
        fi
    fi
    header "Updating Ookla speedtest"
    if [[ ! -x "$SPEEDTEST_BIN" ]]; then
        warn "speedtest not installed -- run without --update first to install it."
    else
        remove_impostor_speedtest
        OLD_ST=$(get_speedtest_version)
        info "Currently installed: $OLD_ST"
        info "Checking latest release..."
        ST_URL=$(speedtest_latest_tgz_url)
        LATEST_ST=$(echo "$ST_URL" | grep -Eo 'speedtest-[0-9.]+' | grep -Eo '[0-9.]+$' || true)
        if [[ -z "$LATEST_ST" ]]; then
            warn "Could not determine latest speedtest version; updating anyway."
            if install_speedtest_binary; then
                ok "speedtest updated ($(get_speedtest_version))."
            fi
        elif [[ "$OLD_ST" == "$LATEST_ST" ]]; then
            ok "speedtest already on latest ($OLD_ST) -- nothing to do."
        else
            info "Latest available: $LATEST_ST"
            if install_speedtest_binary; then
                ok "speedtest updated: $OLD_ST -> $(get_speedtest_version)"
            fi
        fi
    fi
    echo
    ok "Update pass complete"
    exit 0
fi

# ---- Uninstall mode ------------------------------------------
if [[ "${1:-}" == "--uninstall" ]]; then
    section "ORACLE SERVER UNINSTALL V${SCRIPT_VERSION}"
    info "[1/7] Stopping services..."
    sudo systemctl stop cloudflared fileserver 2>/dev/null || true
    sudo systemctl disable cloudflared fileserver 2>/dev/null || true
    info "[2/7] Removing systemd files..."
    sudo rm -f "$SYSTEMD_CF" "$SYSTEMD_FS"
    sudo systemctl daemon-reload
    info "[3/7] Removing cloudflared binary..."
    sudo rm -f "$CLOUDFLARED_BIN"
    info "[4/7] Removing cloudflared configs..."
    rm -rf "$CONFIG_DIR" || true
    sudo rm -rf /etc/cloudflared || true
    info "[5/7] Removing custom file server..."
    rm -f "$CUSTOM_SERVER" || true
    info "[6/7] Removing SELinux labels..."
    sudo semanage fcontext -d "$CLOUDFLARED_BIN" 2>/dev/null || true
    sudo restorecon -R -v /usr/local/sbin 2>/dev/null || true
    info "[7/7] File directory cleanup"
    if [[ -d "$FILE_DIR" ]]; then
        read -r -p "Delete file directory ($FILE_DIR)? [y/N]: " ans
        if [[ "$ans" == "y" || "$ans" == "Y" ]]; then
            rm -rf "$FILE_DIR"
            ok "Removed file directory."
        else
            warn "Kept file directory."
        fi
    fi
    echo
    ok "Uninstall complete"
    exit 0
fi

# ---- Install mode (default) ----------------------------------
section "ORACLE SERVER INSTALLER V${SCRIPT_VERSION}"
info "[1/11] Installing dependencies..."
sudo dnf install -y policycoreutils-python-utils python3
info "[2/11] Downloading cloudflared..."
if [[ -x "$CLOUDFLARED_BIN" ]]; then
    ok "cloudflared already installed ($(get_cloudflared_version))."
else
    download_cloudflared_binary || die "cloudflared install failed."
    if [[ -x "$CLOUDFLARED_BIN" ]]; then
        ok "cloudflared installed ($(get_cloudflared_version))."
    else
        err "cloudflared install failed."
    fi
fi
info "[SELinux] Labeling cloudflared..."
sudo semanage fcontext -a -t bin_t "$CLOUDFLARED_BIN" 2>/dev/null || true     # fails if already there
sudo restorecon -v "$CLOUDFLARED_BIN"
info "[3/11] Logging into Cloudflare..."
if [[ -f "${CONFIG_DIR}/cert.pem" ]]; then
    ok "Already authenticated (cert.pem found in ${CONFIG_DIR})."
else
    HOME=/home/opc "$CLOUDFLARED_BIN" tunnel login
fi
info "[4/11] Creating tunnel: $TUNNEL_NAME"
tunnel_id() {
    HOME=/home/opc "$CLOUDFLARED_BIN" tunnel list 2>/dev/null \
        | awk -v name="$TUNNEL_NAME" '$2==name && !n++ {print $1}'
}
EXISTING_TUNNEL_ID=$(tunnel_id || true)
if [[ -n "$EXISTING_TUNNEL_ID" ]]; then
    ok "Tunnel '$TUNNEL_NAME' already exists (ID: $EXISTING_TUNNEL_ID) -- reusing it."
    if [[ ! -f "${CONFIG_DIR}/${EXISTING_TUNNEL_ID}.json" ]]; then
        err "Tunnel exists in Cloudflare but its credentials file is missing locally"
        err "(expected ${CONFIG_DIR}/${EXISTING_TUNNEL_ID}.json)."
        err "Delete it with '${CLOUDFLARED_BIN} tunnel delete ${TUNNEL_NAME}' and re-run to recreate cleanly."
        exit 1
    fi
else
    HOME=/home/opc "$CLOUDFLARED_BIN" tunnel create "$TUNNEL_NAME"
    EXISTING_TUNNEL_ID=$(tunnel_id || true)
fi
CRED_FILE="${CONFIG_DIR}/${EXISTING_TUNNEL_ID}.json"
[[ -n "$EXISTING_TUNNEL_ID" && -f "$CRED_FILE" ]] || die "Could not find the credentials file for tunnel '$TUNNEL_NAME' in $CONFIG_DIR."
info "[5/11] Writing config.yml..."
NEW_CONFIG=$(cat <<EOF
tunnel: $TUNNEL_NAME
credentials-file: $CRED_FILE
ingress:
  - hostname: $DOMAIN
    service: http://localhost:8080
  - service: http_status:404
EOF
)
if [[ -f "$CONFIG_YAML" && "$(cat "$CONFIG_YAML")" != "$NEW_CONFIG" ]]; then
    CONFIG_BACKUP="${CONFIG_YAML}.$(date +%Y%m%d-%H%M%S).bak"
    cp "$CONFIG_YAML" "$CONFIG_BACKUP"
    warn "config.yml was different and is being replaced. Any hostnames you added are in:"
    warn "$CONFIG_BACKUP"
fi
echo "$NEW_CONFIG" > "$CONFIG_YAML"
info "[6/11] Creating DNS route..."
ROUTE_OUT=$(HOME=/home/opc "$CLOUDFLARED_BIN" tunnel route dns "$TUNNEL_NAME" "$DOMAIN" 2>&1) && ROUTE_RC=0 || ROUTE_RC=$?
if [[ $ROUTE_RC -eq 0 ]]; then
    if echo "$ROUTE_OUT" | grep -q "already configured"; then
        ok "DNS route already configured for $DOMAIN."
    else
        ok "DNS route created for $DOMAIN."
    fi
else
    err "Failed to create DNS route for $DOMAIN:"
    echo "$ROUTE_OUT" | sed 's/^/    /'
    exit 1
fi
info "[7/11] Installing cloudflared systemd service..."
sudo tee "$SYSTEMD_CF" >/dev/null <<EOF
[Unit]
Description=Cloudflare Tunnel
After=network-online.target
Wants=network-online.target
[Service]
Type=simple
ExecStart=$CLOUDFLARED_BIN --config $CONFIG_YAML tunnel run $TUNNEL_NAME
Restart=always
RestartSec=3
User=root
NoNewPrivileges=no
PrivateTmp=no
[Install]
WantedBy=multi-user.target
EOF
sudo systemctl daemon-reload
sudo systemctl enable cloudflared
info "[8/11] Installing Python file server with human-readable sizes..."
mkdir -p "$FILE_DIR"
cat << 'PYEOF' > "$CUSTOM_SERVER"
#!/usr/bin/env python3
import os
import urllib.parse
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from html import escape

def human_readable(size):
    for unit in ['B', 'KB', 'MB', 'GB', 'TB']:
        if size < 1024.0:
            return f"{size:.1f}{unit}"
        size /= 1024.0
    return f"{size:.1f}PB"

class HumanSizeHandler(SimpleHTTPRequestHandler):
    def list_directory(self, path):
        try:
            listdir = os.listdir(path)
        except OSError:
            self.send_error(404, "No permission to list directory")
            return None
        listdir.sort(key=lambda a: a.lower())
        displaypath = urllib.parse.unquote(self.path)
        enc = 'utf-8'
        title = f"Directory listing for {escape(displaypath)}"
        r = []
        r.append('<!DOCTYPE HTML>')
        r.append('<html lang="en">')
        r.append('<head>')
        r.append(f'<meta charset="{enc}">')
        r.append(f'<title>{title}</title>')
        r.append('''<style>
            :root {
                color-scheme: dark;
            }
            body {
                background: #0d1117;
                color: #c9d1d9;
                font-family: system-ui, -apple-system, Segoe UI, Roboto, sans-serif;
                margin: 2rem;
                line-height: 1.5;
            }
            h1 { color: #f0f6fc; font-size: 1.4rem; }
            hr { border: 0; border-top: 1px solid #30363d; margin: 1rem 0; }
            ul { list-style: none; padding: 0; margin: 0; }
            li { margin: 0.25rem 0; }
            a {
                color: #58a6ff;
                text-decoration: none;
            }
            a:hover { text-decoration: underline; color: #79c0ff; }
            .size { color: #8b949e; font-variant-numeric: tabular-nums; }
        </style>''')
        r.append('</head>')
        r.append('<body>')
        r.append(f'<h1>{title}</h1>')
        r.append('<hr>')
        r.append('<ul>')
        # Parent directory link
        if displaypath != '/':
            r.append('<li><a href="../">..</a></li>')
        for name in listdir:
            fullname = os.path.join(path, name)
            displayname = linkname = name
            if os.path.isdir(fullname):
                displayname = name + "/"
                linkname = name + "/"
            if os.path.islink(fullname):
                displayname = name + "@"
            size_str = ""
            if os.path.isfile(fullname):
                try:
                    size = os.path.getsize(fullname)
                    size_str = f' <span class="size">({human_readable(size)})</span>'
                except OSError:
                    size_str = ' <span class="size">(size unknown)</span>'
            r.append(f'<li><a href="{urllib.parse.quote(linkname)}">{escape(displayname)}</a>{size_str}</li>')
        r.append('</ul>')
        r.append('<hr>')
        r.append('</body>')
        r.append('</html>')
        encoded = '\n'.join(r).encode(enc, 'surrogateescape')
        self.send_response(200)
        self.send_header("Content-type", f"text/html; charset={enc}")
        self.send_header("Content-Length", str(len(encoded)))
        self.end_headers()
        self.wfile.write(encoded)
        return None

if __name__ == '__main__':
    os.chdir('/home/opc/files')
    server = ThreadingHTTPServer(('', 8080), HumanSizeHandler)
    print("Serving /home/opc/files on port 8080 with human-readable sizes (dark mode)")
    server.serve_forever()
PYEOF
chmod 755 "$CUSTOM_SERVER"
sudo tee "$SYSTEMD_FS" >/dev/null <<EOF
[Unit]
Description=Python File Server (human-readable sizes)
After=network.target
[Service]
Type=simple
WorkingDirectory=$FILE_DIR
ExecStart=/usr/bin/python3 $CUSTOM_SERVER
Restart=always
RestartSec=3
User=opc
[Install]
WantedBy=multi-user.target
EOF
sudo systemctl daemon-reload
sudo systemctl enable fileserver
sudo systemctl restart fileserver
info "[9/11] Starting Cloudflare Tunnel..."
sudo systemctl restart cloudflared
info "[10/11] Installing fastfetch..."
if command -v fastfetch >/dev/null 2>&1; then
    ok "fastfetch already installed ($(get_fastfetch_version))."
else
    install_fastfetch_latest_rpm || true
    if command -v fastfetch >/dev/null 2>&1; then
        ok "fastfetch installed ($(get_fastfetch_version))."
    else
        err "fastfetch install failed."
    fi
fi
info "[11/11] Installing Ookla speedtest..."
remove_impostor_speedtest
if [[ -x "$SPEEDTEST_BIN" ]] && is_ookla "$SPEEDTEST_BIN"; then
    ok "Ookla speedtest already installed ($(get_speedtest_version))."
else
    if [[ -x "$SPEEDTEST_BIN" ]]; then
        warn "Found a non-Ookla binary at $SPEEDTEST_BIN -- removing it first."
        sudo rm -f "$SPEEDTEST_BIN"
    fi
    install_speedtest_binary || true
    if [[ -x "$SPEEDTEST_BIN" ]]; then
        ok "Ookla Speedtest CLI installed ($(get_speedtest_version))."
    else
        err "Ookla speedtest install failed."
    fi
fi
echo
ok "Installation complete"
echo "Public URL:  https://$DOMAIN/"
echo "File Dir:    $FILE_DIR"
systemctl status cloudflared --no-pager || true
echo
systemctl status fileserver --no-pager || true
