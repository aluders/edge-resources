#!/usr/bin/env bash
# ==============================================================
# debian-mpv.sh - Boot-to-video mpv kiosk for Debian 12
# Edge Integrated - Edge Tools
#
# Usage:
#   su -c 'bash debian-mpv.sh'     First run on a new machine
#   sudo ./debian-mpv.sh
#   sudo ./debian-mpv.sh --status
#   sudo ./debian-mpv.sh --update --only fastfetch
#   sudo ./debian-mpv.sh --overlay-on
#
# Options (all optional):
#   --status        Component status, overlay, display, video,
#                   Wi-Fi, battery and the mpv service, then exit
#   --restart       Reload systemd, restart the mpv service, show
#                   its status
#   --update        Upgrade mpv, fastfetch and speedtest if newer
#                   versions exist. With the overlay on it asks
#                   first, applies them to the real disk and
#                   reboots
#   -y, --yes       Answer yes to that prompt
#   --force         Rewrite mpv.service from CONFIG, discarding
#                   hand edits
#   --overlay-on    Enable the read-only overlay. Last step before
#                   deploying
#   --overlay-off   Disable the overlay until --overlay-on, then
#                   offer to reboot
#   --overlay-temp  Overlay stays on: open a shell on the real
#                   disk for permanent changes, then offer to
#                   reboot
#   --only LIST     Only act on the components in LIST
#   --skip LIST     Act on all components except those in LIST
#   -h, --help      Show usage and exit
#
# Notes:
#   LIST is comma-separated: sudo, dns, mpv, fastfetch, speedtest,
#   audio, battery, rebootmethod, blockdrivers, service, reboot,
#   aliases.
#
#   Turns a minimal (no desktop) Debian 12 box into a
#   boot-to-video kiosk: mpv loops video fullscreen over HDMI from
#   a systemd service. Videos come from a USB stick labelled
#   VIDEO, with a video on the tablet (VIDEO_PATH) as the
#   fallback. Safe to re-run: components that already pass are
#   left alone.
#
#   THE TABLET this was built for: Chuwi Hi12 (Intel Atom), Debian
#   12 "bookworm" minimal, user edgeadmin. The CONFIG defaults are
#   for its hardware; check these first on anything else:
#
#     - Display: HDMI-A-1 is the HDMI port, eDP-1 is the tablet's
#       own screen. mpv drives one output, so the built-in screen
#       just shows the console, dimmed to save power. --status
#       lists the connectors.
#     - Sound: HDMI is the card "Intel HDMI/DP LPE Audio" (ALSA
#       name "Audio"), device 2, driver snd_hdmi_lpe_audio.
#       `aplay -l` lists the cards.
#     - Built-in speakers: card bytcht-es8316, driver
#       snd_intel_sst_acpi. Its firmware is not installed, so it
#       logs "failed to load intel/fw_sst_22a8.bin". Not used, so
#       the driver is blocked.
#     - Touchscreen: driver goodix_ts. Logs "Goodix-TS ... Error
#       reading 1 bytes" at boot. Not used, so it is blocked.
#     - Reboot: the kernel's default method here is acpi (falling
#       back to kbd). It hung at "Rebooting." / "kvm: exiting
#       hardware virtualization", and the hardware watchdog did
#       not rescue it, so the tablet stayed dark until it was
#       power-cycled. Hence efi.
#     - Battery: 4.2 V cell on an AXP288 charger chip. There is no
#       "stop at 80%" setting, but the chip accepts a lower charge
#       voltage: 4100000, 4150000 or 4200000 (full). It resets at
#       every boot, so the edge-battery service sets it each time.
#
#   NEW MACHINE:
#
#     - First run as root, from the kiosk user's home folder:
#       su -c 'bash debian-mpv.sh'
#       It installs sudo and adds the user to the sudo group. Log
#       out and back in.
#     - Set up and test Wi-Fi, video, sound, the stick and a few
#       reboots with the disk still writable.
#     - Last step: --overlay-on, then sudo reboot.
#
#   OVERLAY: once on, the real disk is read-only and every write
#   goes to RAM until the nightly reboot, so a power cut cannot
#   corrupt it. Permanent changes need one of these:
#
#     - Quick edit, overlay stays on: --overlay-temp opens a root
#       shell on the real disk, then offers to reboot. No services
#       start in there, and the script inside is the copy on the
#       real disk, so put a newer copy there first.
#     - Longer work: --overlay-off, reboot, make and test changes,
#       then --overlay-on and reboot. Use this for anything that
#       registers itself on first run, like a remote-management
#       agent.
#     - --update needs neither; it handles the overlay itself.
#     - A file copied over SSH also lands in RAM. To put it on the
#       real disk: sudo mount -o remount,rw /media/root-ro, then
#       sudo cp FILE /media/root-ro/home/edgeadmin/
#
#   VIDEO: every video on the stick plays in alphabetical order
#   and loops. Plugging in or pulling a stick restarts playback.
#
#     - Format the stick exFAT (or FAT32 for files under 4 GB).
#       Files are found up to one folder deep; hidden files and
#       folders are skipped. Plays mp4 m4v mkv mov avi mpg mpeg
#       webm ts.
#     - To add a video remotely: --overlay-off and reboot, scp
#       film.mkv edgeadmin@TABLET:/media/video/, mpvrestart, then
#       --overlay-on and reboot. The stick is only writable while
#       the overlay is off. A copy that drops leaves a partial
#       file that mpv will try to play: delete it and copy again.
#     - No stick and no fallback: mpv exits and retries every 5s.
#
#   mpv.service is only written when it does not exist, so mpvedit
#   changes survive a re-run. Changing MPV_OPTS, VIDEO_PATH,
#   SUBTITLES, PANEL_BRIGHTNESS or DRM_CONNECTOR in CONFIG needs
#   --force on a box that already has the unit.
#
#   SUBTITLES: "" follows the flags in each file. on shows English
#   when the file has it. forced shows only foreign-language
#   scenes and works with DVD and Blu-ray image subtitles, not
#   text ones. A .srt with the video's exact name still loads in
#   every mode but off.
#
#   DISPLAY AND SOUND:
#
#     - Video goes to DRM_CONNECTOR. mpv retries every 5s until
#       the TV is connected. To test on the tablet's own screen
#       use eDP-1 and --force.
#     - --gpu-context=drm is deliberate: without it mpv tries
#       Wayland first and logs an error on every start.
#     - PANEL_BRIGHTNESS is set 10 seconds after each start,
#       because mpv taking the display resets it to full. To read
#       the console, turn it up until the next service start:
#       echo 500 | sudo tee /sys/class/backlight/*/brightness
#     - Test AUDIO_DEVICE with a long tone, since TVs swallow
#       short clips:
#       speaker-test -D plughw:CARD=Audio,DEV=2 -c 2 -t pink -l 3
#
#   DNS_SERVERS overrides DHCP's DNS only; address and gateway
#   stay DHCP. On a network that blocks outside DNS, video still
#   plays but MeshCentral and updates stop. "" goes back to DHCP's
#   DNS.
#
#   BLOCK_MODULES keeps the unused touchscreen and built-in
#   speaker drivers from loading, which only log errors. HDMI
#   sound uses a different driver. Takes effect at the next boot.
#
#   REBOOT_METHOD: efi, pci, acpi, kbd, bios or triple; "" leaves
#   the kernel's default. If efi ever hangs, pci is next to try.
#   To test one, run this, then sudo reboot, several times. It
#   only lasts until that reboot:
#   echo pci | sudo tee /sys/kernel/reboot/type
#
#   BATTERY_CHARGE_VOLTAGE: a cell held at 100% wears faster and
#   can swell. 4.1 V holds it at very roughly 85-90%. The charge
#   drifts down over days. Check the case for bulging now and then
#   regardless.
#
#   fastfetch is not packaged for Debian 12, so it comes from
#   GitHub. The first `speedtest` run asks for a license;
#   --accept-license --accept-gdpr skips it.
#
#   Aliases: mpvstatus, mpvedit and mpvrestart. Log out and back
#   in to pick them up.
#
# Changelog:
#   4.1 - Put the notes about the tablet's hardware back, in one
#         section. No change to what the script does
#   4.0 - House style: standard header, DarkCyan bars with a Cyan
#         title. Files already on a tablet are unchanged. --only
#         and --skip with no list stop with an error (--only ran
#         everything). A failed update is reported and no longer
#         reboots. An empty BATTERY_CHARGE_VOLTAGE removes the
#         edge-battery service
#   3.9 - Added the blockdrivers component: BLOCK_MODULES (default
#         goodix_ts, snd_intel_sst_acpi) keeps the unused
#         touchscreen and built-in speaker drivers from loading,
#         which removes their error messages at boot. Rebuilds the
#         initramfs when it changes.
#   3.8 - Fixed --status: an apostrophe in the new Subtitles line
#         broke bash's parsing, which cut the status report short
#         after "Video source" and fell through into a normal
#         install run. --status now also stops itself if anything
#         cuts it short.
#   3.7 - Added the rebootmethod component: REBOOT_METHOD (default
#         efi) is written to /sys/kernel/reboot/type at each boot
#         by an edge-reboot-method service. The Hi12's default
#         (acpi) hung at the end of a nightly reboot. --status
#         shows the method in use.
#   3.6 - Added SUBTITLES ("" / off / on / forced), passed to the
#         launcher as an Environment= line and turned into mpv
#         options there. --status shows the mode. Existing boxes
#         need --force once to get the new unit line.
#   3.5 - The USB stick's mount now follows the overlay: read-only
#         when the overlay is on, writable by the kiosk user when
#         it's off, so a video can be scp'd onto it in maintenance
#         mode. --status shows which. Applied by a normal run (the
#         launcher is rewritten; no --force needed).
#   3.4 - Added the dns component: DNS_SERVERS (default Google,
#         8.8.8.8 and 8.8.4.4) supersedes DHCP's DNS in
#         dhclient.conf, and /etc/resolv.conf is written to match.
#         Address and gateway stay DHCP. Fixes stale DNS inside
#         overlayroot-chroot on a new network. --status shows the
#         DNS servers in use.
#   3.3 - Added --overlay-temp (method A in NOTES): copies the
#         current DNS settings to the real disk, prints what to
#         do, opens a shell in overlayroot-chroot, then offers to
#         reboot on exit.
#   3.2 - --overlay renamed to --overlay-on. Added --overlay-off:
#         disables the overlay on the real disk until --overlay-on
#         (method B in NOTES), then offers to reboot (-y reboots
#         without asking).
#   3.1 - Added the battery component: an edge-battery service
#         that sets the charger's maximum charge voltage
#         (BATTERY_CHARGE_VOLTAGE, default 4.1 V, roughly 85-90%)
#         at each boot, so an always-on tablet isn't held at 100%.
#         --status shows the battery.
#   3.0 - The overlay is now opt-in. A normal run no longer
#         installs or enables it; `--overlay` does, as the last
#         step before deploying. overlay is no longer a component
#         (not valid for --only/--skip). --status says whether it
#         is active, enabled for the next reboot, or not enabled.
#         NOTES rewritten as a start-to-finish new-machine
#         sequence.
#   2.9 - Panel dimming moved from before mpv starts to 10 seconds
#         after (ExecStartPost): mpv's display takeover was
#         resetting the backlight to full right after it had been
#         dimmed. Existing boxes need --force once.
#   2.8 - Added PANEL_BRIGHTNESS (default 0): the launcher dims
#         the built-in panel's backlight each time the service
#         starts. --status shows the current level. Existing boxes
#         need --force once to get the new unit line.
#   2.7 - --status counted every file on the USB stick, including
#         the hidden bookkeeping files macOS writes, so one video
#         showed as "5 file(s)". It now counts videos only, with
#         the launcher's filter. The launcher also skips videos
#         inside hidden folders (e.g. .Trashes), not just hidden
#         files.
#   2.6 - Fixed "usermod: command not found" on the first run via
#         `su -c`: su keeps the user's PATH, which has no sbin
#         directories. The script now sets a full PATH itself.
#   2.5 - NOTES: first run on a new machine now uses --skip
#         overlay, with the normal install (which enables the
#         overlay) run once setup is complete.
#   2.4 - Added the sudo component (runs first): installs sudo and
#         adds the kiosk user to the sudo group, since base Debian
#         doesn't include it. First run on a fresh install is done
#         as root via su.
#   2.3 - USB video source. The service now runs the edge-mpv-play
#         launcher: it plays every video on a USB stick labelled
#         VIDEO (alphabetical, looping the set) and falls back to
#         the video on the tablet when no stick is present. A udev
#         rule restarts the service on plug/unplug. --loop=inf
#         moved out of MPV_OPTS (the launcher picks the loop
#         mode). --status shows the video source. A missing
#         fallback video no longer stops the service starting.
#         Existing boxes need --force once to get the new unit.
#   2.2 - --status now also shows the Wi-Fi network the box is
#         connected to and its IP address (from wpa_cli on
#         WIFI_IFACE).
#   2.1 - --update now checks before it acts: it lists which
#         components have an update and stops there if none do.
#         With the overlay active it then asks once whether to
#         apply them to the real disk and reboot, instead of
#         applying first and asking after. Added -y/--yes to
#         answer that prompt for unattended runs.
#   2.0 - --update with the overlay active now applies itself to
#         the real disk: it re-runs the update pass inside
#         overlayroot-chroot and, if anything was upgraded,
#         prompts to reboot so the saved versions are loaded.
#         Nothing to upgrade means no prompt.
#   1.9 - Added the overlay component (overlayroot, read-only root
#         with a tmpfs overlay), run last. --status shows whether
#         the overlay is active; install and --update runs warn
#         when their changes will be lost at reboot. The script is
#         chroot-aware so it can be run inside overlayroot-chroot.
#         Documented the overlayroot-chroot procedure in NOTES and
#         --help. Reboot changed from weekly (Saturday) to nightly
#         at 00:00; the old weekly crontab line is replaced.
#   1.8 - HDMI output. Added DRM_CONNECTOR and AUDIO_DEVICE to
#         CONFIG and to the mpv command line
#         (--drm-connector=HDMI-A-1,
#         --audio-device=alsa/plughw:CARD=Audio,DEV=2). Added the
#         audio component: installs alsa-utils and makes sure the
#         kiosk user is in the audio group.
#   1.7 - --status now also lists the DRM display connectors and
#         whether each is connected (eDP-1, HDMI-A-1, ...), read
#         from /sys/class/drm. The names are what --drm-connector
#         takes.
#   1.6 - MPV_OPTS: added --gpu-context=drm so mpv goes straight
#         to DRM instead of probing Wayland first, which logged
#         "XDG_RUNTIME_DIR is invalid or not set" on every start
#         (a system service has no login session). Removed
#         --image-display-duration=inf.
#   1.5 - Added --update: checks mpv (apt), fastfetch (GitHub
#         release) and speedtest (Ookla tarball) against the
#         latest available version and upgrades only the ones that
#         are behind. Versions only - no config repair, no status
#         report. Honors --only / --skip.
#   1.4 - mpv.service is no longer overwritten on a repeat run: an
#         existing unit is kept even when it differs from CONFIG,
#         so `mpvedit` changes survive. Added --force to rewrite
#         it from CONFIG. Added the speedtest component (Ookla
#         Speedtest CLI, static binary, same method as the Ubuntu
#         baseline script).
#   1.3 - Removed the smart component: the Hi12's eMMC storage
#         doesn't report SMART, so there was nothing for smartd to
#         monitor. Listed the aliases and what they run in NOTES.
#   1.2 - Renamed to edge-mpv.sh. Restored the .bashrc aliases
#         (mpvstatus / mpvedit / mpvrestart) as the aliases
#         component; the --status and --restart flags from v1.1
#         stay. Added the smart component: installs smartmontools
#         and enables smartd when a SMART-capable drive is
#         present.
#   1.1 - Replaced the .bashrc aliases (mpvstatus / mpvedit /
#         mpvrestart) with script flags. --status now also prints
#         the mpv service status, and --restart reloads systemd
#         and restarts the service. The aliases component is gone;
#         the script no longer touches .bashrc. Unit changes are
#         made in the CONFIG block and applied by re-running.
#   1.0 - Initial release.
# ==============================================================

set -uo pipefail

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="4.1"

KIOSK_USER="edgeadmin"
VIDEO_PATH="/home/${KIOSK_USER}/videos/loop-video.mp4"
BASHRC="/home/${KIOSK_USER}/.bashrc"

# USB video stick: label to look for and where it is mounted (read-only).
# VIDEO_PATH above is the fallback when no stick is present.
USB_LABEL="VIDEO"
USB_MOUNT="/media/video"
PLAY_BIN="/usr/local/bin/edge-mpv-play"
UDEV_RULE="/etc/udev/rules.d/99-edge-mpv-usb.rules"

SERVICE_NAME="mpv"
UNIT_PATH="/etc/systemd/system/${SERVICE_NAME}.service"
MPV_BIN="/usr/bin/mpv"
# Backlight level for the tablet's own panel, set each time the service
# starts. 0 = dimmest (very dim on the Hi12, saves power). Empty = leave alone.
PANEL_BRIGHTNESS="0"

# Subtitles: "" = mpv default (follow the file's own default/forced flags),
# off = never, on = English when the file has an English track,
# forced = only the forced parts of an English track (foreign-language scenes)
SUBTITLES=""

# Display output (see --status for names) and ALSA device for HDMI sound
DRM_CONNECTOR="HDMI-A-1"
AUDIO_DEVICE="alsa/plughw:CARD=Audio,DEV=2"
MPV_OPTS="--hwdec=drm --vo=gpu --gpu-context=drm --drm-connector=${DRM_CONNECTOR} --ao=alsa --audio-device=${AUDIO_DEVICE} --no-terminal --fullscreen"

# Nightly reboot at 00:00
REBOOT_SCHEDULE="0 0 * * *"
REBOOT_CMD="/sbin/shutdown -r now"
REBOOT_CRON="${REBOOT_SCHEDULE} ${REBOOT_CMD}"

WIFI_IFACE="wlan0"

# Fixed DNS servers, space-separated; address and gateway stay DHCP.
# Empty = use whatever DNS the network hands out.
DNS_SERVERS="8.8.8.8 8.8.4.4"
DHCLIENT_CONF="/etc/dhcp/dhclient.conf"
DNS_MARK="# edge-mpv: fixed DNS"

# Battery charge cap: maximum charge voltage in microvolts, applied at each
# boot. 4100000 = 4.1 V, roughly 85-90% on the Hi12's 4.2 V cell. Valid:
# 4100000, 4150000, 4200000 (full). Empty = leave the charger alone.
BATTERY_CHARGE_VOLTAGE="4100000"
BATTERY_UNIT="/etc/systemd/system/edge-battery.service"

# How the kernel resets the hardware on reboot, set at each boot. The Hi12's
# default (acpi) can hang at the end of a reboot; efi is the next to try,
# then pci. Valid: efi pci acpi kbd bios triple. Empty = kernel default.
REBOOT_METHOD="efi"
REBOOT_METHOD_UNIT="/etc/systemd/system/edge-reboot-method.service"
REBOOT_TYPE_FILE="/sys/kernel/reboot/type"

# Kernel drivers for unused hardware, kept from loading (space-separated).
# goodix_ts = built-in touchscreen, snd_intel_sst_acpi = built-in speakers.
# Empty = block nothing.
BLOCK_MODULES="goodix_ts snd_intel_sst_acpi"
BLOCK_CONF="/etc/modprobe.d/edge-mpv-block.conf"

OVERLAY_CONF="/etc/overlayroot.conf"
OVERLAY_SETTING='overlayroot="tmpfs"'

FASTFETCH_URL_BASE="https://github.com/fastfetch-cli/fastfetch/releases/latest/download"

SPEEDTEST_BIN="/usr/local/bin/speedtest"

ALIAS_BEGIN="# >>> mpv kiosk aliases >>>"
ALIAS_END="# <<< mpv kiosk aliases <<<"

ALL_COMPONENTS=(sudo dns mpv fastfetch speedtest audio battery rebootmethod blockdrivers service reboot aliases)
UPDATABLE_COMPONENTS=(mpv fastfetch speedtest)
# --------------------------------------------------------------

# `su -c` keeps the calling user's PATH, which on Debian has no sbin
# directories - usermod, wpa_cli, overlayroot-chroot etc. live there.
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH}"

# ---- Output --------------------------------------------------
RESET=$'\033[0m'; BOLD=$'\033[1m'; DIM=$'\033[2m'
CYAN=$'\033[0;96m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'; RED=$'\033[0;31m'
DARKCYAN=$'\033[38;5;32m'   # fixed color; some themes make cyan and bright cyan identical
[[ -t 1 ]] || { RESET=''; BOLD=''; DIM=''; CYAN=''; GREEN=''; YELLOW=''; RED=''; DARKCYAN=''; }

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

# ---- Usage ---------------------------------------------------
usage() {
  cat <<EOF
Debian mpv kiosk setup (v${SCRIPT_VERSION})

  --status          Print component status, overlay state, display
                    connectors, Wi-Fi and the mpv service status, then exit
  --restart         Reload systemd, restart the mpv service, show its
                    status, then exit
  --update          Check mpv, fastfetch and speedtest for newer versions
                    and upgrade the ones that have one, then exit. With
                    the overlay active it asks first, then applies them
                    to the real disk and reboots
  -y, --yes         Answer yes to that prompt (apply and reboot unattended)
  --force           Rewrite mpv.service from the CONFIG block even if it
                    already exists (discards hand edits)
  --overlay-on      Enable the read-only overlay (overlayroot), then exit.
                    Not part of a normal run: do this last, when the
                    machine is set up, tested and ready to deploy
  --overlay-off     Disable the overlay until --overlay-on, then offer to
                    reboot. Survives reboots; the disk is writable again
  --overlay-temp    Overlay stays on: open a shell on the real disk for
                    one-off permanent changes, then offer to reboot
  --only LIST       Only act on the components in LIST
  --skip LIST       Act on all components except those in LIST
  -h, --help        Show this help and exit

  LIST is a comma-separated list drawn from: ${ALL_COMPONENTS[*]}

  Once the overlay is active, nothing written to disk survives a reboot.
  --update handles this itself. For any other permanent change (edit the
  unit, copy a video, run apt, re-run this script), work inside the real
  root filesystem:

    sudo overlayroot-chroot
    # make changes here: edit the unit, copy a video, run apt
    exit
    sudo reboot
EOF
}

# ---- Options -------------------------------------------------
STATUS_ONLY=0
RESTART_ONLY=0
UPDATE_MODE=0
OVERLAY_MODE=0
OVERLAY_OFF_MODE=0
OVERLAY_TEMP_MODE=0
ASSUME_YES=0
FORCE=0
ONLY_LIST=""
SKIP_LIST=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --status)  STATUS_ONLY=1 ;;
    --restart) RESTART_ONLY=1 ;;
    --update)  UPDATE_MODE=1 ;;
    --force)   FORCE=1 ;;
    --overlay-on)  OVERLAY_MODE=1 ;;
    --overlay-off) OVERLAY_OFF_MODE=1 ;;
    --overlay-temp) OVERLAY_TEMP_MODE=1 ;;
    -y|--yes)  ASSUME_YES=1 ;;
    --only|--skip)
      # Without a list, --only used to run every component
      [[ -n "${2:-}" ]] || die "$1 needs a list of components: ${ALL_COMPONENTS[*]}"
      if [[ "$1" == "--only" ]]; then ONLY_LIST="$2"; else SKIP_LIST="$2"; fi
      shift ;;
    -h|--help) usage; exit 0 ;;
    *) err "Unknown option: $1"; usage; exit 1 ;;
  esac
  shift
done

validate_list() {
  local item
  for item in ${1//,/ }; do
    if [[ ! " ${ALL_COMPONENTS[*]} " == *" ${item} "* ]]; then
      err "Unknown component: ${item} (valid: ${ALL_COMPONENTS[*]})"
      exit 1
    fi
  done
}
validate_list "$ONLY_LIST"
validate_list "$SKIP_LIST"

component_selected() {
  local c="$1"
  if [[ -n "$ONLY_LIST" && ! ",${ONLY_LIST}," == *",${c},"* ]]; then return 1; fi
  if [[ -n "$SKIP_LIST" &&   ",${SKIP_LIST}," == *",${c},"* ]]; then return 1; fi
  return 0
}

# ---- Checks --------------------------------------------------
check_root() {
  if [[ $EUID -ne 0 ]]; then
    err "Must be run as root (use sudo, or on a fresh install: su -c 'bash $0')."
    exit 1
  fi
}

check_os() {
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    if [[ "${ID:-}" != "debian" ]]; then
      warn "This doesn't look like Debian (ID=${ID:-unknown}). Continuing anyway."
    elif [[ "${VERSION_ID:-}" != "12" ]]; then
      warn "Built for Debian 12 (bookworm), detected ${VERSION_ID:-unknown}. Continuing anyway."
    fi
  else
    warn "Could not read /etc/os-release; skipping OS version check."
  fi
}

check_user() {
  if ! id "$KIOSK_USER" >/dev/null 2>&1; then
    err "User '${KIOSK_USER}' does not exist - set KIOSK_USER in the CONFIG block."
    exit 1
  fi
}

# True when / is the overlayroot overlay (writes go to RAM).
root_is_overlay() {
  [[ "$(findmnt -n -o FSTYPE / 2>/dev/null)" == "overlay" ]]
}

# True inside overlayroot-chroot, where systemd isn't running.
in_chroot() {
  systemd-detect-virt --chroot --quiet 2>/dev/null
}

warn_if_overlay() {
  if root_is_overlay; then
    warn "The overlay is active - changes made by this run are lost at the next reboot."
    warn "For permanent changes run inside 'sudo overlayroot-chroot' (see --help)."
  fi
}

apt_updated=0
ensure_apt_updated() {
  if [[ $apt_updated -eq 0 ]]; then
    info "Running apt-get update..."
    apt-get update -qq && apt_updated=1
  fi
}

ensure_curl() {
  if ! command -v curl >/dev/null 2>&1; then
    info "Installing curl..."
    ensure_apt_updated
    DEBIAN_FRONTEND=noninteractive apt-get install -y curl ca-certificates
  fi
}

# ---- Component: sudo -----------------------------------------
user_in_group() {
  id -nG "$KIOSK_USER" 2>/dev/null | tr ' ' '\n' | grep -qx "$1"
}

status_sudo() {
  command -v sudo >/dev/null 2>&1 && user_in_group sudo
}

install_sudo() {
  if ! command -v sudo >/dev/null 2>&1; then
    info "Installing sudo..."
    ensure_apt_updated
    DEBIAN_FRONTEND=noninteractive apt-get install -y sudo
  fi
  if ! user_in_group sudo; then
    info "Adding ${KIOSK_USER} to the sudo group..."
    usermod -aG sudo "$KIOSK_USER"
  fi
  if status_sudo; then
    ok "sudo installed, ${KIOSK_USER} is in the sudo group."
    info "Log out and back in as ${KIOSK_USER} for the group to apply."
  else
    err "sudo setup did not verify - check 'groups ${KIOSK_USER}'."
  fi
}

# ---- Component: dns ------------------------------------------
dns_line() {
  echo "supersede domain-name-servers ${DNS_SERVERS// /, }; ${DNS_MARK}"
}

resolv_matches() {
  local want got
  want=$(printf '%s\n' $DNS_SERVERS)
  got=$(awk '/^nameserver/{print $2}' /etc/resolv.conf 2>/dev/null)
  [[ "$want" == "$got" ]]
}

status_dns() {
  if [[ -z "$DNS_SERVERS" ]]; then
    ! grep -qF "$DNS_MARK" "$DHCLIENT_CONF" 2>/dev/null
    return
  fi
  grep -qxF "$(dns_line)" "$DHCLIENT_CONF" 2>/dev/null && resolv_matches
}

install_dns() {
  touch "$DHCLIENT_CONF"
  sed -i "/${DNS_MARK}\$/d" "$DHCLIENT_CONF"
  if [[ -z "$DNS_SERVERS" ]]; then
    ok "Fixed DNS removed - DHCP's DNS is used from the next reconnect."
    return
  fi
  info "Setting DNS to ${DNS_SERVERS} (address and gateway stay DHCP)..."
  dns_line >> "$DHCLIENT_CONF"
  # Apply now without reconnecting Wi-Fi (which would drop an SSH session).
  if [[ -L /etc/resolv.conf ]]; then
    warn "/etc/resolv.conf is a link - the new DNS applies at the next reconnect or reboot."
  else
    printf 'nameserver %s\n' $DNS_SERVERS > /etc/resolv.conf
  fi
  if status_dns; then
    ok "DNS fixed to ${DNS_SERVERS}."
  else
    err "DNS setup did not verify - check ${DHCLIENT_CONF} and /etc/resolv.conf."
  fi
}

# ---- Component: mpv ------------------------------------------
status_mpv() {
  [[ -x "$MPV_BIN" ]]
}

install_mpv() {
  info "Installing mpv..."
  ensure_apt_updated
  DEBIAN_FRONTEND=noninteractive apt-get install -y mpv
  if status_mpv; then
    ok "mpv installed."
  else
    err "mpv install failed - ${MPV_BIN} not found."
  fi
}

# check_update_<c> prints the component's state and returns 0 when an update
# (or a missing install) is pending; apply_update_<c> carries it out.
check_update_mpv() {
  if ! status_mpv; then
    warn "mpv not installed - will be installed."
    return 0
  fi
  local current candidate
  ensure_apt_updated
  current=$(dpkg-query -W -f='${Version}' mpv 2>/dev/null)
  candidate=$(apt-cache policy mpv 2>/dev/null | awk '/Candidate:/{print $2}')
  if [[ -z "$candidate" || "$current" == "$candidate" ]]; then
    ok "mpv up to date (${current})."
    return 1
  fi
  warn "mpv update available: ${current} -> ${candidate}"
  return 0
}

apply_update_mpv() {
  if ! status_mpv; then
    install_mpv
    return
  fi
  ensure_apt_updated
  info "Upgrading mpv..."
  if ! DEBIAN_FRONTEND=noninteractive apt-get install -y --only-upgrade mpv; then
    err "mpv upgrade failed."
    return 1
  fi
  ok "mpv now at $(dpkg-query -W -f='${Version}' mpv 2>/dev/null)."
  if ! in_chroot && systemctl is-active --quiet "$SERVICE_NAME"; then
    info "Restarting ${SERVICE_NAME}.service to pick up the new mpv..."
    systemctl restart "$SERVICE_NAME"
  fi
}

# ---- Component: fastfetch ------------------------------------
status_fastfetch() {
  command -v fastfetch >/dev/null 2>&1
}

install_fastfetch() {
  local arch tmp deb failed=0
  case "$(dpkg --print-architecture)" in
    amd64) arch="amd64" ;;
    arm64) arch="aarch64" ;;
    *) err "Unsupported architecture for fastfetch .deb: $(dpkg --print-architecture)"; return ;;
  esac

  ensure_curl

  tmp=$(mktemp -d)
  chmod 755 "$tmp"   # lets apt's sandbox user read the .deb
  deb="${tmp}/fastfetch.deb"
  info "Downloading fastfetch-linux-${arch}.deb from GitHub..."
  if curl -fsSL "${FASTFETCH_URL_BASE}/fastfetch-linux-${arch}.deb" -o "$deb"; then
    DEBIAN_FRONTEND=noninteractive apt-get install -y "$deb" || failed=1
  else
    err "fastfetch download failed."
    failed=1
  fi
  rm -rf "$tmp"
  # An older copy may still be installed, so don't report success below
  if [[ $failed -eq 1 ]]; then
    err "fastfetch was not installed or updated."
    return 1
  fi

  if status_fastfetch; then
    ok "fastfetch installed ($(fastfetch --version 2>/dev/null | head -n1))."
  else
    err "fastfetch install failed - check manually."
  fi
}

check_update_fastfetch() {
  if ! status_fastfetch; then
    warn "fastfetch not installed - will be installed."
    return 0
  fi
  local current latest
  ensure_curl
  current=$(dpkg-query -W -f='${Version}' fastfetch 2>/dev/null)
  # .../releases/latest redirects to .../releases/tag/<version>
  latest=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "${FASTFETCH_URL_BASE%/download}" 2>/dev/null)
  latest=${latest##*/}
  latest=${latest#v}
  if [[ ! "$latest" =~ ^[0-9]+(\.[0-9]+)+$ ]]; then
    err "Could not determine the latest fastfetch version from GitHub."
    return 1
  fi
  if [[ "$current" == "$latest" ]]; then
    ok "fastfetch up to date (${current})."
    return 1
  fi
  warn "fastfetch update available: ${current:-unknown} -> ${latest}"
  return 0
}

apply_update_fastfetch() { install_fastfetch; }

# ---- Component: speedtest ------------------------------------
status_speedtest() {
  [[ -x "$SPEEDTEST_BIN" ]]
}

speedtest_arch() {
  case "$(uname -m)" in
    x86_64)  echo "linux-x86_64" ;;
    aarch64) echo "linux-aarch64" ;;
    armv7l)  echo "linux-armhf" ;;
    *) return 1 ;;
  esac
}

# Latest static tarball URL for the given arch, scraped from Ookla's CLI page.
speedtest_tgz_url() {
  curl -fsSL https://www.speedtest.net/apps/cli 2>/dev/null \
    | grep -Eo "https://install\.speedtest\.net/app/cli/ookla-speedtest-[0-9.]+-${1}\.tgz" \
    | head -n1
}

install_speedtest() {
  local arch tgz_url tmp failed=0
  if ! arch=$(speedtest_arch); then
    err "Unsupported architecture for static speedtest binary: $(uname -m)"
    return
  fi

  ensure_curl

  tgz_url=$(speedtest_tgz_url "$arch")
  if [[ -z "$tgz_url" ]]; then
    err "Could not find a static speedtest tarball URL for ${arch}."
    return 1
  fi

  tmp=$(mktemp -d)
  info "Downloading ${tgz_url}..."
  if curl -fsSL "$tgz_url" -o "${tmp}/speedtest.tgz" && tar -xzf "${tmp}/speedtest.tgz" -C "$tmp" speedtest; then
    install -m 0755 "${tmp}/speedtest" "$SPEEDTEST_BIN" || failed=1
  else
    err "Static tarball download/extract failed."
    failed=1
  fi
  rm -rf "$tmp"
  if [[ $failed -eq 1 ]]; then
    err "speedtest was not installed or updated."
    return 1
  fi

  if status_speedtest; then
    ok "Ookla Speedtest CLI installed ($("$SPEEDTEST_BIN" --version 2>/dev/null | head -n1))."
  else
    err "speedtest install failed - check manually (https://www.speedtest.net/apps/cli)."
  fi
}

check_update_speedtest() {
  if ! status_speedtest; then
    warn "speedtest not installed - will be installed."
    return 0
  fi
  local arch tgz_url current latest
  if ! arch=$(speedtest_arch); then
    err "Unsupported architecture for static speedtest binary: $(uname -m)"
    return 1
  fi
  ensure_curl
  tgz_url=$(speedtest_tgz_url "$arch")
  if [[ -z "$tgz_url" ]]; then
    err "Could not determine the latest speedtest version from Ookla."
    return 1
  fi
  latest=$(sed -E 's/.*ookla-speedtest-([0-9.]+)-.*/\1/' <<<"$tgz_url")
  current=$("$SPEEDTEST_BIN" --version 2>/dev/null | head -n1 | grep -Eo '[0-9]+(\.[0-9]+)+' | head -n1)
  # The binary reports a build number after the release (1.2.0.84 vs 1.2.0).
  if [[ "$current" == "$latest" || "$current" == "$latest".* ]]; then
    ok "speedtest up to date (${current})."
    return 1
  fi
  warn "speedtest update available: ${current:-unknown} -> ${latest}"
  return 0
}

apply_update_speedtest() { install_speedtest; }

# ---- Component: audio ----------------------------------------
# The service has no login session, so the kiosk user needs the audio group
# to open the sound device.
user_in_audio_group() {
  user_in_group audio
}

status_audio() {
  command -v aplay >/dev/null 2>&1 && user_in_audio_group
}

install_audio() {
  if ! command -v aplay >/dev/null 2>&1; then
    info "Installing alsa-utils..."
    ensure_apt_updated
    DEBIAN_FRONTEND=noninteractive apt-get install -y alsa-utils
  fi
  if ! user_in_audio_group; then
    info "Adding ${KIOSK_USER} to the audio group..."
    usermod -aG audio "$KIOSK_USER"
  fi
  if status_audio; then
    ok "alsa-utils installed, ${KIOSK_USER} is in the audio group."
  else
    err "audio setup did not verify - check alsa-utils and 'groups ${KIOSK_USER}'."
  fi
}

# ---- Component: battery --------------------------------------
# The charger's sysfs setting, if this hardware has one (AXP288 on the Hi12).
battery_cv_file() {
  local f
  for f in /sys/class/power_supply/*/constant_charge_voltage; do
    [[ -w "$f" ]] && { echo "$f"; return 0; }
  done
  return 1
}

battery_unit_content() {
  # $$ escapes $ for systemd, which would otherwise expand $f itself.
  cat <<EOF
[Unit]
Description=Cap battery charge voltage (edge-mpv)

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'for f in /sys/class/power_supply/*/constant_charge_voltage; do [ -w "\$\$f" ] && echo ${BATTERY_CHARGE_VOLTAGE} > "\$\$f"; done; exit 0'

[Install]
WantedBy=multi-user.target
EOF
}

status_battery() {
  if [[ -z "$BATTERY_CHARGE_VOLTAGE" ]]; then
    [[ ! -f "$BATTERY_UNIT" ]]
    return
  fi
  battery_cv_file >/dev/null || return 0
  [[ -f "$BATTERY_UNIT" ]] && [[ "$(cat "$BATTERY_UNIT")" == "$(battery_unit_content)" ]] || return 1
  systemctl is-enabled --quiet edge-battery 2>/dev/null || return 1
  in_chroot && return 0
  [[ "$(cat "$(battery_cv_file)")" == "$BATTERY_CHARGE_VOLTAGE" ]]
}

install_battery() {
  if [[ -z "$BATTERY_CHARGE_VOLTAGE" ]]; then
    info "BATTERY_CHARGE_VOLTAGE is empty - removing edge-battery; the charger's default applies from the next boot."
    systemctl disable edge-battery >/dev/null 2>&1
    rm -f "$BATTERY_UNIT"
    in_chroot || systemctl daemon-reload
    return
  fi
  if ! battery_cv_file >/dev/null; then
    warn "No writable charge-voltage setting on this hardware - battery left alone."
    return
  fi
  info "Writing ${BATTERY_UNIT} (charge voltage ${BATTERY_CHARGE_VOLTAGE} uV)..."
  battery_unit_content > "$BATTERY_UNIT"
  chmod 644 "$BATTERY_UNIT"
  if in_chroot; then
    systemctl enable edge-battery >/dev/null 2>&1
    ok "edge-battery enabled (in chroot - it applies at the next boot)."
    return
  fi
  systemctl daemon-reload
  systemctl enable edge-battery >/dev/null 2>&1
  systemctl restart edge-battery
  if status_battery; then
    ok "Battery charge voltage capped at ${BATTERY_CHARGE_VOLTAGE} uV, applied at each boot."
  else
    err "Battery cap did not verify - read $(battery_cv_file) and check 'systemctl status edge-battery'."
  fi
}

# ---- Component: rebootmethod ---------------------------------
reboot_method_valid() {
  [[ " efi pci acpi kbd bios triple " == *" $1 "* ]]
}

reboot_method_unit_content() {
  cat <<EOF
[Unit]
Description=Set kernel reboot method (edge-mpv)

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'echo ${REBOOT_METHOD} > ${REBOOT_TYPE_FILE}'

[Install]
WantedBy=multi-user.target
EOF
}

status_rebootmethod() {
  if [[ -z "$REBOOT_METHOD" ]]; then
    [[ ! -f "$REBOOT_METHOD_UNIT" ]]
    return
  fi
  [[ -w "$REBOOT_TYPE_FILE" ]] || return 0   # kernel without the setting
  [[ -f "$REBOOT_METHOD_UNIT" ]] && [[ "$(cat "$REBOOT_METHOD_UNIT")" == "$(reboot_method_unit_content)" ]] || return 1
  systemctl is-enabled --quiet edge-reboot-method 2>/dev/null || return 1
  in_chroot && return 0
  [[ "$(cat "$REBOOT_TYPE_FILE")" == "$REBOOT_METHOD" ]]
}

install_rebootmethod() {
  if [[ -z "$REBOOT_METHOD" ]]; then
    info "REBOOT_METHOD is empty - removing edge-reboot-method; the kernel default applies from the next boot."
    systemctl disable edge-reboot-method >/dev/null 2>&1
    rm -f "$REBOOT_METHOD_UNIT"
    in_chroot || systemctl daemon-reload
    return
  fi
  if ! reboot_method_valid "$REBOOT_METHOD"; then
    err "REBOOT_METHOD='${REBOOT_METHOD}' is not one of: efi pci acpi kbd bios triple."
    return
  fi
  if [[ ! -w "$REBOOT_TYPE_FILE" ]]; then
    warn "${REBOOT_TYPE_FILE} not available on this kernel - reboot method left alone."
    return
  fi
  info "Writing ${REBOOT_METHOD_UNIT} (reboot method ${REBOOT_METHOD})..."
  reboot_method_unit_content > "$REBOOT_METHOD_UNIT"
  chmod 644 "$REBOOT_METHOD_UNIT"
  if in_chroot; then
    systemctl enable edge-reboot-method >/dev/null 2>&1
    ok "edge-reboot-method enabled (in chroot - it applies at the next boot)."
    return
  fi
  systemctl daemon-reload
  systemctl enable edge-reboot-method >/dev/null 2>&1
  systemctl restart edge-reboot-method
  if status_rebootmethod; then
    ok "Reboot method set to ${REBOOT_METHOD}, applied at each boot."
  else
    err "Reboot method did not verify - read ${REBOOT_TYPE_FILE} and check 'systemctl status edge-reboot-method'."
  fi
}

# ---- Component: blockdrivers ---------------------------------
block_conf_content() {
  local m
  echo "# Written by edge-mpv.sh (BLOCK_MODULES). Don't edit; re-run edge-mpv.sh."
  for m in $BLOCK_MODULES; do
    # "blacklist" stops automatic loading; "install ... /bin/false" also
    # stops it being pulled in as another driver's dependency.
    echo "blacklist ${m}"
    echo "install ${m} /bin/false"
  done
}

status_blockdrivers() {
  if [[ -z "$BLOCK_MODULES" ]]; then
    [[ ! -f "$BLOCK_CONF" ]]
    return
  fi
  [[ -f "$BLOCK_CONF" ]] && [[ "$(cat "$BLOCK_CONF")" == "$(block_conf_content)" ]]
}

install_blockdrivers() {
  if [[ -z "$BLOCK_MODULES" ]]; then
    info "BLOCK_MODULES is empty - removing ${BLOCK_CONF}."
    rm -f "$BLOCK_CONF"
  else
    info "Blocking drivers: ${BLOCK_MODULES}..."
    block_conf_content > "$BLOCK_CONF"
    chmod 644 "$BLOCK_CONF"
  fi
  # The initramfs carries its own copy of modprobe.d; rebuild it to match.
  if command -v update-initramfs >/dev/null 2>&1; then
    info "Rebuilding the initramfs (takes a minute)..."
    update-initramfs -u >/dev/null 2>&1 || warn "update-initramfs reported a problem - check with 'sudo update-initramfs -u'."
  fi
  if status_blockdrivers; then
    ok "Driver blocking set - takes effect at the next boot."
  else
    err "Driver blocking did not verify - check ${BLOCK_CONF}."
  fi
}

# ---- Component: service --------------------------------------
unit_content() {
  cat <<EOF
[Unit]
Description=mpv boot video
After=multi-user.target

[Service]
Type=simple
User=${KIOSK_USER}
Environment=USB_LABEL=${USB_LABEL}
Environment=USB_MOUNT=${USB_MOUNT}
Environment=FALLBACK_VIDEO=${VIDEO_PATH}
Environment=PANEL_BRIGHTNESS=${PANEL_BRIGHTNESS}
Environment=SUBTITLES=${SUBTITLES}
ExecStartPre=+${PLAY_BIN} --mount
ExecStart=${PLAY_BIN} ${MPV_OPTS}
ExecStartPost=+${PLAY_BIN} --dim
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
}

# The launcher the service runs. "--mount" (run as root via ExecStartPre=+)
# mounts the USB stick; otherwise it execs mpv with the options it was given,
# adding the video source and the matching loop mode.
play_script_content() {
  { cat <<'EOF'
#!/usr/bin/env bash
# edge-mpv-play — installed by edge-mpv.sh. Don't edit; re-run edge-mpv.sh.
EOF
  echo "KIOSK_USER=\"${KIOSK_USER}\""
  cat <<'EOF'
USB_LABEL="${USB_LABEL:-VIDEO}"
USB_MOUNT="${USB_MOUNT:-/media/video}"
FALLBACK_VIDEO="${FALLBACK_VIDEO:-}"
DEV="/dev/disk/by-label/${USB_LABEL}"

# Dim the built-in panel (the video goes out over HDMI). Run as root from
# ExecStartPost. mpv taking over the display resets the backlight to full, so
# this waits in the background until that has happened, then sets the level.
if [[ "${1:-}" == "--dim" ]]; then
  if [[ -n "${PANEL_BRIGHTNESS:-}" ]]; then
    (
      sleep 10
      for b in /sys/class/backlight/*/brightness; do
        [[ -w "$b" ]] && echo "$PANEL_BRIGHTNESS" > "$b"
      done
    ) >/dev/null 2>&1 &
  fi
  exit 0
fi

if [[ "${1:-}" == "--mount" ]]; then
  mkdir -p "$USB_MOUNT"
  # Always start clean: a stick pulled earlier leaves a stale mount behind.
  if mountpoint -q "$USB_MOUNT"; then umount -l "$USB_MOUNT"; fi
  if [[ -e "$DEV" ]]; then
    if [[ "$(findmnt -n -o FSTYPE / 2>/dev/null)" == "overlay" ]]; then
      # Overlay on (deployed): read-only, so pulling the stick can't corrupt it.
      mount -o ro,nosuid,nodev,noexec "$DEV" "$USB_MOUNT" \
        || echo "edge-mpv-play: could not mount ${DEV}" >&2
    else
      # Overlay off (maintenance): writable by the kiosk user, so videos can
      # be copied on over the network. uid/gid suit exFAT/FAT; a stick in
      # another format is mounted writable by root only.
      uid=$(id -u "$KIOSK_USER" 2>/dev/null) gid=$(id -g "$KIOSK_USER" 2>/dev/null)
      mount -o "rw,nosuid,nodev,noexec,uid=${uid},gid=${gid},fmask=0133,dmask=0022" "$DEV" "$USB_MOUNT" 2>/dev/null \
        || mount -o rw,nosuid,nodev,noexec "$DEV" "$USB_MOUNT" \
        || echo "edge-mpv-play: could not mount ${DEV}" >&2
    fi
  fi
  exit 0
fi

files=()
if mountpoint -q "$USB_MOUNT"; then
  mapfile -d '' files < <(find "$USB_MOUNT" -maxdepth 2 -type f ! -path '*/.*' \
    \( -iname '*.mp4' -o -iname '*.m4v' -o -iname '*.mkv' -o -iname '*.mov' \
       -o -iname '*.avi' -o -iname '*.mpg' -o -iname '*.mpeg' \
       -o -iname '*.webm' -o -iname '*.ts' \) -print0 | sort -z)
fi

# Subtitle mode (SUBTITLES from the unit) -> mpv options.
subs=()
case "${SUBTITLES:-}" in
  "")     ;;
  off)    subs=(--sid=no) ;;
  on)     subs=(--slang=en,eng) ;;
  forced)
    # An unknown option stops mpv starting, so check this mpv has it first.
    if /usr/bin/mpv --list-options 2>/dev/null | grep -q -- '--sub-forced-only'; then
      subs=(--slang=en,eng --sub-forced-only=yes)
    else
      echo "edge-mpv-play: this mpv has no --sub-forced-only — subtitles off instead" >&2
      subs=(--sid=no)
    fi
    ;;
  *) echo "edge-mpv-play: unknown SUBTITLES='${SUBTITLES}' — using mpv's default" >&2 ;;
esac
[[ "${SUBTITLES:-}" =~ ^(off|on|forced)$ ]] && echo "edge-mpv-play: subtitles ${SUBTITLES}"
set -- "$@" "${subs[@]}"

if (( ${#files[@]} > 0 )); then
  echo "edge-mpv-play: playing ${#files[@]} video(s) from USB stick ${USB_LABEL}"
  exec /usr/bin/mpv "$@" --loop-playlist=inf -- "${files[@]}"
fi

echo "edge-mpv-play: no USB videos — playing fallback ${FALLBACK_VIDEO}"
exec /usr/bin/mpv "$@" --loop-file=inf -- "$FALLBACK_VIDEO"
EOF
  }
}

# Restart playback when a stick with our label is plugged in or pulled.
# try-restart: only acts if the service is already running (not at early boot).
udev_rule_content() {
  echo "ACTION==\"add|remove\", SUBSYSTEM==\"block\", ENV{ID_FS_LABEL}==\"${USB_LABEL}\", RUN+=\"/bin/systemctl --no-block try-restart ${SERVICE_NAME}.service\""
}

play_script_matches() {
  [[ -x "$PLAY_BIN" ]] && [[ "$(cat "$PLAY_BIN")" == "$(play_script_content)" ]]
}

udev_rule_matches() {
  [[ -f "$UDEV_RULE" ]] && [[ "$(cat "$UDEV_RULE")" == "$(udev_rule_content)" ]]
}

# True when the unit on disk predates the launcher (runs mpv directly).
unit_is_legacy() {
  [[ -f "$UNIT_PATH" ]] && ! grep -qF "$PLAY_BIN" "$UNIT_PATH"
}

unit_matches() {
  [[ -f "$UNIT_PATH" ]] && [[ "$(cat "$UNIT_PATH")" == "$(unit_content)" ]]
}

# An existing unit is kept as-is (it may have been edited with mpvedit), so
# status only requires that it exists - unless --force asks for CONFIG's version.
status_service() {
  [[ -f "$UNIT_PATH" ]] || return 1
  play_script_matches && udev_rule_matches || return 1
  if [[ $FORCE -eq 1 ]] && ! unit_matches; then return 1; fi
  systemctl is-enabled --quiet "$SERVICE_NAME" 2>/dev/null || return 1
  in_chroot || systemctl is-active --quiet "$SERVICE_NAME"
}

install_service() {
  local video_dir unit_changed=0
  video_dir=$(dirname "$VIDEO_PATH")

  if [[ ! -d "$video_dir" ]]; then
    info "Creating ${video_dir}..."
    install -d -o "$KIOSK_USER" -g "$KIOSK_USER" "$video_dir"
  fi

  if ! play_script_matches; then
    info "Writing ${PLAY_BIN}..."
    play_script_content > "$PLAY_BIN"
    chmod 755 "$PLAY_BIN"
  fi
  if ! udev_rule_matches; then
    info "Writing ${UDEV_RULE}..."
    udev_rule_content > "$UDEV_RULE"
    chmod 644 "$UDEV_RULE"
    in_chroot || udevadm control --reload
  fi
  mkdir -p "$USB_MOUNT"

  if unit_matches; then
    ok "${UNIT_PATH} already correct."
  elif [[ -f "$UNIT_PATH" && $FORCE -eq 0 ]]; then
    info "${UNIT_PATH} differs from CONFIG - keeping it (use --force to rewrite)."
    if unit_is_legacy; then
      warn "This unit runs mpv directly, so USB playback is NOT active. Run with --force once to switch it to ${PLAY_BIN}."
    fi
  else
    info "Writing ${UNIT_PATH}..."
    unit_content > "$UNIT_PATH"
    chmod 644 "$UNIT_PATH"
    unit_changed=1
  fi

  if in_chroot; then
    systemctl enable "$SERVICE_NAME" >/dev/null 2>&1
    ok "${SERVICE_NAME}.service enabled (in chroot - it starts at the next boot)."
    return
  fi

  systemctl daemon-reexec
  systemctl daemon-reload
  systemctl enable "$SERVICE_NAME" >/dev/null 2>&1

  if [[ ! -f "$VIDEO_PATH" ]]; then
    warn "Fallback video not found at ${VIDEO_PATH} - playback needs a USB stick labelled ${USB_LABEL} until it's there."
  fi

  if [[ $unit_changed -eq 1 ]]; then
    systemctl restart "$SERVICE_NAME"
  else
    systemctl start "$SERVICE_NAME"
  fi
  sleep 2

  if status_service; then
    ok "${SERVICE_NAME}.service enabled and running."
  else
    err "${SERVICE_NAME}.service did not come up cleanly:"
    systemctl status "$SERVICE_NAME" --no-pager -l || true
  fi
}

restart_service() {
  if [[ ! -f "$UNIT_PATH" ]]; then
    err "${UNIT_PATH} not found - run this script without flags first."
    exit 1
  fi
  info "Reloading systemd and restarting ${SERVICE_NAME}.service..."
  systemctl daemon-reload
  systemctl restart "$SERVICE_NAME"
  sleep 2
  if systemctl is-active --quiet "$SERVICE_NAME"; then
    ok "${SERVICE_NAME}.service running."
  else
    err "${SERVICE_NAME}.service is not running."
  fi
  show_service_status
}

# Connector names as mpv's --drm-connector takes them (no "card0-" prefix).
show_display_status() {
  local f name
  header "Display"
  for f in /sys/class/drm/card*-*/status; do
    [[ -r "$f" ]] || continue
    name=${f%/status}
    name=${name##*/}
    echo "    ${name#card*-}: $(cat "$f")"
  done
  for f in /sys/class/backlight/*/brightness; do
    [[ -r "$f" ]] || continue
    echo "    built-in panel brightness: $(cat "$f") of $(cat "${f%/brightness}/max_brightness" 2>/dev/null)"
  done
}

show_video_source() {
  local n=0
  header "Video"
  if mountpoint -q "$USB_MOUNT" 2>/dev/null; then
    # Same filter as the launcher (edge-mpv-play): video files only, nothing
    # hidden or inside a hidden folder.
    n=$(find "$USB_MOUNT" -maxdepth 2 -type f ! -path '*/.*' \
      \( -iname '*.mp4' -o -iname '*.m4v' -o -iname '*.mkv' -o -iname '*.mov' \
         -o -iname '*.avi' -o -iname '*.mpg' -o -iname '*.mpeg' \
         -o -iname '*.webm' -o -iname '*.ts' \) 2>/dev/null | wc -l)
    local mode="read-only"
    findmnt -n -o OPTIONS "$USB_MOUNT" 2>/dev/null | grep -q '^rw' && mode="WRITABLE (overlay off)"
    info "Video source: USB stick ${USB_LABEL} mounted at ${USB_MOUNT}, ${mode} (${n} video(s))."
  elif [[ -e "/dev/disk/by-label/${USB_LABEL}" ]]; then
    info "Video source: USB stick ${USB_LABEL} is plugged in but not mounted - fallback ${VIDEO_PATH}."
  else
    info "Video source: no USB stick labelled ${USB_LABEL} - fallback ${VIDEO_PATH}."
  fi
  local sm
  sm=$(sed -n 's/^Environment=SUBTITLES=//p' "$UNIT_PATH" 2>/dev/null)
  info "Subtitles: ${sm:-default (follow the flags in each file)}"
}

show_battery_status() {
  local d cv
  for d in /sys/class/power_supply/*; do
    [[ "$(cat "$d/type" 2>/dev/null)" == "Battery" ]] || continue
    header "Battery"
    local v; v=$(cat "$d/voltage_now" 2>/dev/null); v=${v:-0}
    echo "    $(cat "$d/capacity" 2>/dev/null)% $(cat "$d/status" 2>/dev/null), $(( v / 1000 )) mV, health $(cat "$d/health" 2>/dev/null)"
    if cv=$(battery_cv_file); then
      v=$(cat "$cv" 2>/dev/null); v=${v:-0}
      echo "    charge limit: $(( v / 1000 )) mV (CONFIG: ${BATTERY_CHARGE_VOLTAGE:-not set})"
    fi
    return
  done
}

show_reboot_method() {
  [[ -r "$REBOOT_TYPE_FILE" ]] || return 0
  header "Reboot method"
  info "$(cat "$REBOOT_TYPE_FILE") (CONFIG: ${REBOOT_METHOD:-kernel default})"
}

show_wifi_status() {
  local out
  header "Wi-Fi (${WIFI_IFACE})"
  out=$(wpa_cli -i "$WIFI_IFACE" status 2>/dev/null | grep -E '^ssid|^ip_address')
  if [[ -n "$out" ]]; then
    sed -e 's/^/    /' -e 's/=/: /' <<<"$out"
  else
    echo "    not connected"
  fi
  echo "    dns: $(awk '/^nameserver/{printf "%s ", $2}' /etc/resolv.conf 2>/dev/null)"
}

show_service_status() {
  header "${SERVICE_NAME}.service"
  systemctl status "$SERVICE_NAME" --no-pager -l || true
}

# ---- Component: reboot ---------------------------------------
status_reboot() {
  crontab -u root -l 2>/dev/null | grep -qxF "$REBOOT_CRON"
}

install_reboot() {
  if ! command -v crontab >/dev/null 2>&1; then
    info "Installing cron..."
    ensure_apt_updated
    DEBIAN_FRONTEND=noninteractive apt-get install -y cron
  fi

  # Drop any earlier reboot entry (e.g. the weekly one) before adding ours.
  info "Setting the nightly reboot in root's crontab..."
  {
    crontab -u root -l 2>/dev/null \
      | grep -vF "$REBOOT_CMD" \
      | grep -vxE '# (weekly|nightly) reboot.*'
    echo "# nightly reboot"
    echo "$REBOOT_CRON"
  } | crontab -u root -

  if status_reboot; then
    ok "Nightly reboot scheduled (${REBOOT_CRON})."
  else
    err "Could not add the reboot entry to root's crontab."
  fi
}

# ---- Component: aliases --------------------------------------
alias_block() {
  cat <<EOF
${ALIAS_BEGIN}
alias mpvstatus='sudo systemctl status ${SERVICE_NAME} --no-pager -l'
alias mpvedit='sudo nano ${UNIT_PATH}'
alias mpvrestart='sudo systemctl daemon-reload && sudo systemctl restart ${SERVICE_NAME}'
${ALIAS_END}
EOF
}

status_aliases() {
  [[ -f "$BASHRC" ]] || return 1
  [[ "$(sed -n "/^${ALIAS_BEGIN}\$/,/^${ALIAS_END}\$/p" "$BASHRC")" == "$(alias_block)" ]]
}

install_aliases() {
  info "Writing mpv aliases to ${BASHRC}..."
  if [[ -f "$BASHRC" ]]; then
    sed -i "/^${ALIAS_BEGIN}\$/,/^${ALIAS_END}\$/d" "$BASHRC"
    # trim trailing blank lines so re-runs don't accumulate them
    sed -i -e :a -e '/^\n*$/{$d;N;ba' -e '}' "$BASHRC"
  fi
  { echo; alias_block; } >> "$BASHRC"
  chown "${KIOSK_USER}:${KIOSK_USER}" "$BASHRC"

  if status_aliases; then
    ok "Aliases installed: mpvstatus, mpvedit, mpvrestart."
    info "Log out and back in (or 'source ~/.bashrc') to pick them up."
  else
    err "Alias block did not verify in ${BASHRC}."
  fi
}

# ---- Overlay -------------------------------------------------
status_overlay() {
  command -v overlayroot-chroot >/dev/null 2>&1 \
    && grep -qxF "$OVERLAY_SETTING" "$OVERLAY_CONF" 2>/dev/null
}

install_overlay() {
  if ! command -v overlayroot-chroot >/dev/null 2>&1; then
    info "Installing overlayroot..."
    ensure_apt_updated
    DEBIAN_FRONTEND=noninteractive apt-get install -y overlayroot
  fi
  if ! command -v overlayroot-chroot >/dev/null 2>&1; then
    err "overlayroot install failed - overlayroot-chroot not found."
    return
  fi

  info "Setting ${OVERLAY_SETTING} in ${OVERLAY_CONF}..."
  if grep -q '^overlayroot=' "$OVERLAY_CONF" 2>/dev/null; then
    sed -i "s|^overlayroot=.*|${OVERLAY_SETTING}|" "$OVERLAY_CONF"
  else
    echo "$OVERLAY_SETTING" >> "$OVERLAY_CONF"
  fi

  if status_overlay; then
    ok "overlayroot configured."
    warn "It takes effect at the next reboot. After that, permanent changes need 'sudo overlayroot-chroot'."
  else
    err "overlayroot config did not verify - check ${OVERLAY_CONF}."
  fi
}

# ---- Status report -------------------------------------------
print_status_report() {
  header "Component status"
  local c
  for c in "${ALL_COMPONENTS[@]}"; do
    component_selected "$c" || continue
    if "status_${c}" >/dev/null 2>&1; then
      ok "$c"
    else
      warn "$c - not configured / needs attention"
    fi
  done
  if [[ -f "$UNIT_PATH" ]] && ! unit_matches; then
    info "${SERVICE_NAME}.service differs from CONFIG (hand-edited) - kept. --force rewrites it."
  fi
  if unit_is_legacy; then
    warn "${SERVICE_NAME}.service runs mpv directly - USB playback NOT active. Run with --force once."
  fi
  if root_is_overlay; then
    info "Root filesystem: overlay ACTIVE - writes go to RAM and are lost at reboot."
  elif in_chroot; then
    info "Root filesystem: inside overlayroot-chroot - changes here are permanent."
  elif status_overlay; then
    info "Root filesystem: writable for now - overlay is enabled and starts at the next reboot."
  else
    info "Root filesystem: writable - overlay not enabled (--overlay-on enables it when ready to deploy)."
  fi
}

# ---- Update --------------------------------------------------
# Check first, act second. If nothing has an update, nothing is touched.
run_update() {
  local c
  local -a pending=() failed=()

  header "Checking for updates"
  for c in "${UPDATABLE_COMPONENTS[@]}"; do
    component_selected "$c" || continue
    if "check_update_${c}"; then pending+=("$c"); fi
  done

  echo
  if [[ ${#pending[@]} -eq 0 ]]; then
    ok "Everything is up to date - nothing to do. (debian-mpv v${SCRIPT_VERSION})"
    return
  fi

  if root_is_overlay && ! in_chroot; then
    apply_updates_through_overlay "${pending[@]}"
    return
  fi

  for c in "${pending[@]}"; do
    header "${c} (update)"
    "apply_update_${c}" || failed+=("$c")
  done
  echo
  if [[ ${#failed[@]} -gt 0 ]]; then
    err "Not updated: ${failed[*]}"
    return 1
  fi
  ok "Update pass complete. (debian-mpv v${SCRIPT_VERSION})"
}

# With the overlay active an update would only land in RAM. After confirming,
# re-run the update for the pending components inside overlayroot-chroot (the
# real disk, remounted read-write), then reboot to load what was saved. The
# script text is handed to the chroot's bash directly, so this works even if
# this file only exists in the RAM overlay.
apply_updates_through_overlay() {
  local self="${BASH_SOURCE[0]}" list ans rc
  list=$(IFS=,; echo "$*")

  if [[ ! -f "$self" ]]; then
    err "Overlay is active and this script isn't running from a file - save it to disk and run it from there."
    exit 1
  fi
  if ! command -v overlayroot-chroot >/dev/null 2>&1; then
    err "Overlay is active but overlayroot-chroot was not found."
    exit 1
  fi

  warn "Overlay is active - updates only stick if they are applied to the real disk, followed by a reboot."
  if [[ $ASSUME_YES -ne 1 ]]; then
    if [[ ! -t 0 ]]; then
      info "No changes made (no terminal to confirm on). Re-run with --yes to apply and reboot."
      return
    fi
    read -r -p "Apply updates (${list}) to disk and reboot now? [y/N] " ans
    if [[ ! "$ans" =~ ^[Yy] ]]; then
      info "No changes made."
      return
    fi
  fi

  overlayroot-chroot bash -c "$(cat "$self")" edge-mpv --update --only "$list"
  rc=$?
  echo
  if [[ $rc -ne 0 ]]; then
    err "The update inside overlayroot-chroot failed (exit ${rc}) - not rebooting."
    info "Anything that did update is saved and loads at the next reboot."
    exit 1
  fi
  ok "Updates saved to disk. Rebooting to load them..."
  systemctl reboot
}

# ---- Main ----------------------------------------------------
section "DEBIAN MPV KIOSK V${SCRIPT_VERSION}"
check_root
check_os
check_user

if [[ $STATUS_ONLY -eq 1 ]]; then
  print_status_report
  show_display_status
  show_video_source
  show_wifi_status
  show_battery_status
  show_reboot_method
  show_service_status
  exit 0
fi
# Safety net: if an error ever cuts the status block short, stop here rather
# than falling through into a full install run.
if [[ $STATUS_ONLY -eq 1 ]]; then
  err "--status stopped early because of an error above - no changes made."
  exit 1
fi

if [[ $RESTART_ONLY -eq 1 ]]; then
  restart_service
  exit 0
fi

if [[ $OVERLAY_MODE -eq 1 ]]; then
  header "overlay"
  if status_overlay; then
    if root_is_overlay; then
      ok "The overlay is already active."
    else
      ok "The overlay is already enabled - it starts at the next reboot."
    fi
  elif root_is_overlay && ! in_chroot; then
    # Still active from before an --overlay-off: undo that on the real disk.
    overlayroot-chroot sed -i "s|^overlayroot=.*|${OVERLAY_SETTING}|" "$OVERLAY_CONF" \
      && sed -i "s|^overlayroot=.*|${OVERLAY_SETTING}|" "$OVERLAY_CONF" \
      && ok "Overlay re-enabled - it stays on after the next reboot." \
      || err "Could not change ${OVERLAY_CONF} through overlayroot-chroot."
  else
    install_overlay
  fi
  exit 0
fi

if [[ $OVERLAY_TEMP_MODE -eq 1 ]]; then
  header "overlay temp"
  if in_chroot; then
    ok "Already inside overlayroot-chroot - changes here are permanent."
    exit 0
  fi
  if ! root_is_overlay; then
    ok "The overlay isn't active - the disk is writable, so changes stick as normal."
    exit 0
  fi
  if ! command -v overlayroot-chroot >/dev/null 2>&1; then
    err "Overlay is active but overlayroot-chroot was not found."
    exit 1
  fi
  # The real disk's resolv.conf can hold an old network's DNS server, which
  # breaks downloads inside the chroot. Give it the current one.
  if cat /etc/resolv.conf | overlayroot-chroot sh -c 'cat > /etc/resolv.conf' 2>/dev/null; then
    ok "Current DNS settings copied to the real disk."
  else
    warn "Could not copy DNS settings - downloads inside may fail."
  fi
  cat <<EOF

    Opening a root shell on the REAL disk. Changes made here are permanent
    and take effect after a reboot. The overlay stays on.

      Run this script:   cd /home/${KIOSK_USER} && bash $(basename "$0")
      Edit the unit:     nano ${UNIT_PATH}
      Install packages:  apt-get install PACKAGE

    Services don't start in here. Type 'exit' when done.

EOF
  overlayroot-chroot
  echo
  info "Left the real disk."
  if [[ $ASSUME_YES -eq 1 ]]; then
    ans=y
  elif [[ -t 0 ]]; then
    read -r -p "Reboot now to load the changes? [y/N] " ans
  else
    ans=n
  fi
  if [[ "${ans:-n}" =~ ^[Yy] ]]; then
    info "Rebooting..."
    systemctl reboot
  else
    info "Changes load at the next reboot (sudo reboot, or the nightly one)."
  fi
  exit 0
fi

if [[ $OVERLAY_OFF_MODE -eq 1 ]]; then
  header "overlay off"
  if ! status_overlay && ! root_is_overlay; then
    ok "The overlay is already off."
    exit 0
  fi
  if root_is_overlay && ! in_chroot; then
    # Change the real disk's copy; the RAM copy is updated to match.
    if ! overlayroot-chroot sed -i 's/^overlayroot=.*/overlayroot=""/' "$OVERLAY_CONF"; then
      err "Could not change ${OVERLAY_CONF} through overlayroot-chroot."
      exit 1
    fi
  fi
  sed -i 's/^overlayroot=.*/overlayroot=""/' "$OVERLAY_CONF"
  ok "Overlay disabled - it stays off across reboots until --overlay-on."
  info "After the reboot the disk and the USB stick are writable."
  if ! root_is_overlay || in_chroot; then
    exit 0
  fi
  warn "The overlay is still active until the next reboot."
  if [[ $ASSUME_YES -eq 1 ]]; then
    ans=y
  elif [[ -t 0 ]]; then
    read -r -p "Reboot now? [y/N] " ans
  else
    ans=n
  fi
  if [[ "${ans:-n}" =~ ^[Yy] ]]; then
    info "Rebooting..."
    systemctl reboot
  else
    info "Reboot when ready (sudo reboot)."
  fi
  exit 0
fi

if [[ $UPDATE_MODE -eq 1 ]]; then
  run_update
  exit $?
fi

warn_if_overlay

for c in "${ALL_COMPONENTS[@]}"; do
  component_selected "$c" || continue
  header "${c}"
  if "status_${c}"; then
    ok "${c} already configured correctly - nothing to do."
  else
    "install_${c}"
  fi
done

print_status_report
echo
ok "Done. (debian-mpv v${SCRIPT_VERSION})"
