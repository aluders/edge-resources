#!/bin/bash
# ==============================================================
# dmx-usb.sh - DMX controller for FT232RL / USB-DMX adapters
# Edge Integrated - Edge Tools
#
# Usage:
#   ./dmx-usb.sh
#   ./dmx-usb.sh --test
#
# Options (all optional):
#   --test  Virtual mode, no hardware needed
#
# Notes:
#   Sends DMX512 data over a USB-serial adapter from an
#   interactive prompt. FT232RL / usbserial devices are found
#   automatically. Fades to black on exit or Ctrl-C.
#
#   Needs Python 3. The first run creates a hidden virtual
#   environment (~/.dmx_env); every run installs or updates
#   pyserial in it.
#
#   Commands once running:
#
#     val [0-255]     Set entire universe to level         e.g. val 255
#     fade            Slow pulse on all channels
#     rainbow         Rolling sine wave across channels
#     strobe          Rapid full-universe flash
#     off             Instant blackout
#     exit            Smooth fade to black and quit
#
# Changelog:
#   1.2 - House style: standard header, DarkCyan bars with a Cyan
#         title, [+]/[*]/[!]/[x] messages. No change to what it
#         does
#   1.1 - Version before the changelog was added
# ==============================================================

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="1.2"
VENV_PATH="$HOME/.dmx_env"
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

# ---- Python environment --------------------------------------
section "DMX USB CONTROLLER V${SCRIPT_VERSION}"

if [ ! -d "$VENV_PATH" ]; then
    info "First run: creating hidden environment at $VENV_PATH..."
    python3 -m venv "$VENV_PATH"
fi

# Silently ensure pip and pyserial are current
"$VENV_PATH/bin/python3" -m pip install --upgrade --quiet pip pyserial

# ---- Main ----------------------------------------------------
# '-' makes Python read the code below and still receive --test
"$VENV_PATH/bin/python3" - "$@" << 'EOF'
import serial
import serial.tools.list_ports
import time
import math
import threading
import sys
import os

# ---- Output --------------------------------------------------
RESET = "\033[0m"; BOLD = "\033[1m"
CYAN = "\033[0;96m"; GREEN = "\033[0;32m"; YELLOW = "\033[1;33m"; RED = "\033[0;31m"
DARKCYAN = "\033[38;5;32m"   # fixed color; some themes make cyan and bright cyan identical

def ok(msg):   print(f"{GREEN}[+]{RESET} {msg}", flush=True)
def info(msg): print(f"{CYAN}[*]{RESET} {msg}", flush=True)
def warn(msg): print(f"{YELLOW}[!]{RESET} {msg}", flush=True)
def err(msg):  print(f"{RED}[x]{RESET} {msg}", file=sys.stderr, flush=True)
def rule():    print(f"{DARKCYAN}{'-' * 60}{RESET}")

# ---- State ---------------------------------------------------
universe = [0] * 512
running = True
mode = "static"
TEST_MODE = "--test" in sys.argv

def find_ftdi():
    if TEST_MODE: return "VIRTUAL_TEST_PORT"
    ports = serial.tools.list_ports.comports()
    for p in ports:
        if "usbserial" in p.device.lower() or "ft232" in p.description.lower():
            return p.device
    return None

def send_dmx(ser, data):
    if TEST_MODE: return
    try:
        # Precise DMX512 timing for the FT232RL
        ser.break_condition = True
        time.sleep(0.0001) # Break
        ser.break_condition = False
        time.sleep(0.00001) # Mark After Break (MAB)
        ser.write(bytearray([0x00] + data))
    except:
        pass

def dmx_loop(port):
    global universe, running, mode
    try:
        ser = None if TEST_MODE else serial.Serial(port, baudrate=250000, stopbits=2)
        counter = 0.0
        strobe_state = True

        while running:
            if mode == "fade":
                # Sine wave pulse from 0 to 255
                val = int((1 + math.sin(counter)) * 127.5)
                universe = [val] * 512
                counter += 0.05
            elif mode == "rainbow":
                for i in range(512):
                    universe[i] = int((1 + math.sin(counter + (i * 0.1))) * 127.5)
                counter += 0.1
            elif mode == "strobe":
                val = 255 if strobe_state else 0
                universe = [val] * 512
                strobe_state = not strobe_state
                time.sleep(0.06)
            send_dmx(ser, universe)
            time.sleep(0.04)

        # Exit fade
        print()
        info("Fading out universe...")
        for s in range(25):
            f = (25 - s) / 25
            send_dmx(ser, [int(v * f) for v in universe])
            time.sleep(0.04)

        send_dmx(ser, [0] * 512)
        if ser:
            ser.close()
        ok("Hardware released. Goodbye!")
    except Exception as e:
        print()
        err(f"DMX loop stopped: {e}")

if __name__ == "__main__":
    path = find_ftdi()
    if not path:
        err("FT232RL not found. (Use --test for virtual mode)")
        sys.exit(1)

    # Non-daemon thread ensures the script waits for the fade-out to finish
    dmx_thread = threading.Thread(target=dmx_loop, args=(path,))
    dmx_thread.start()

    header = "VIRTUAL TEST ACTIVE" if TEST_MODE else f"DMX ACTIVE: {path}"
    ok(f"{header}")
    print(f"\n{BOLD}Commands:{RESET}")
    print("  val [0-255] : Set all channels to a specific level")
    print("  fade        : Pulse all channels together slowly")
    print("  rainbow     : Rolling wave across all 512 channels")
    print("  strobe      : Rapidly flash the entire universe")
    print("  off         : Blackout all channels instantly")
    print("  exit        : Smooth fade to black and quit")
    rule()

    try:
        while running:
            # Re-opening TTY allows keyboard input during a script pipe
            with open('/dev/tty', 'r') as tty:
                sys.stdout.write("DMX Controller> ")
                sys.stdout.flush()
                cmd = tty.readline().lower().strip()

            if not cmd: continue
            if cmd == 'exit':
                running = False
            elif cmd == 'strobe': mode = 'strobe'; info("Mode: STROBE")
            elif cmd == 'fade': mode = 'fade'; info("Mode: PULSE")
            elif cmd == 'rainbow': mode = 'rainbow'; info("Mode: RAINBOW")
            elif cmd == 'off':
                mode = 'static'; universe = [0] * 512
                info("Blackout")
            elif cmd.startswith('val'):
                try:
                    v = max(0, min(255, int(cmd.split()[1])))
                    mode = 'static'; universe = [v] * 512
                    info(f"Universe set to {v}")
                except: warn("Usage: val 255")
            else:
                warn(f"Unknown command: {cmd}")
    except (EOFError, KeyboardInterrupt):
        running = False

    # Force the main process to wait until the fade thread finishes
    dmx_thread.join()
EOF
