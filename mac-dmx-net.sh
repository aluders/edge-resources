#!/bin/bash
# ==============================================================
# dmx-net.sh - DMX test tool for Art-Net and sACN
# Edge Integrated - Edge Tools
#
# Usage:
#   ./dmx-net.sh [NODE_IP] [UNIVERSE] [PROTOCOL]
#   ./dmx-net.sh 192.168.1.100
#   ./dmx-net.sh 192.168.1.100 2 artnet
#   ./dmx-net.sh 10.0.0.5 4 sacn
#
# Arguments (all optional):
#   NODE_IP   IP of the Art-Net/sACN node (default 192.168.1.50)
#   UNIVERSE  DMX universe number (default 1)
#   PROTOCOL  "artnet" or "sacn" (default sacn)
#
# Notes:
#   Sends DMX512 data over Art-Net or sACN (E1.31) from an
#   interactive prompt. Needs Python 3. Runs at about 40 frames a
#   second, and fades to black on exit or Ctrl-C.
#
#   Commands once running:
#
#     [ch] on/off     Turn channel on (255) or off (0)     e.g. 1 on, 5 off
#     [ch] [val]      Set channel to value 0-255           e.g. 12 128
#     val [0-255]     Set entire universe to level         e.g. val 255
#     fade            Slow pulse on all channels
#     rainbow         Rolling sine wave across channels
#     strobe          Rapid full-universe flash
#     off             Instant blackout
#     exit            Smooth fade to black and quit
#
# Changelog:
#   1.2 - House style: standard header, DarkCyan bars with a Cyan
#         title, [+]/[*]/[!]/[x] messages. The fade-out on exit
#         now works over sACN (its packets repeated one sequence
#         number, so receivers ignored them)
#   1.1 - Version before the changelog was added
# ==============================================================

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="1.2"       # NODE_IP, UNIVERSE and PROTOCOL defaults are under Settings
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
section "DMX NETWORK TEST V${SCRIPT_VERSION}"

# '-' makes Python read the code below and still receive the arguments
python3 - "$@" << 'EOF'
import socket
import time
import math
import threading
import sys

# ---- Output --------------------------------------------------
RESET = "\033[0m"; BOLD = "\033[1m"
CYAN = "\033[0;96m"; GREEN = "\033[0;32m"; YELLOW = "\033[1;33m"; RED = "\033[0;31m"
DARKCYAN = "\033[38;5;32m"   # fixed color; some themes make cyan and bright cyan identical

def ok(msg):   print(f"{GREEN}[+]{RESET} {msg}", flush=True)
def info(msg): print(f"{CYAN}[*]{RESET} {msg}", flush=True)
def warn(msg): print(f"{YELLOW}[!]{RESET} {msg}", flush=True)
def err(msg):  print(f"{RED}[x]{RESET} {msg}", file=sys.stderr, flush=True)
def rule():    print(f"{DARKCYAN}{'-' * 60}{RESET}")

# ---- Settings ------------------------------------------------
NODE_IP = "192.168.1.50"
UNIVERSE = 1
PROTOCOL = "sacn"  # "artnet" or "sacn"

# Parse CLI arguments if provided
if len(sys.argv) > 1: NODE_IP = sys.argv[1]
if len(sys.argv) > 2: UNIVERSE = int(sys.argv[2])
if len(sys.argv) > 3: PROTOCOL = sys.argv[3].lower()

ARTNET_PORT = 6454
SACN_PORT = 5568

# ---- State ---------------------------------------------------
universe_data = [0] * 512
running = True
mode = "static"
sacn_seq = 0  # sACN requires a sequence counter

def send_artnet(sock, ip, data):
    header = bytearray()
    header.extend(b'Art-Net\x00')
    header.extend([0x00, 0x50, 0x00, 0x0e, 0x00, 0x00])

    subuni = UNIVERSE & 0xFF
    net = (UNIVERSE >> 8) & 0x7F
    header.extend([subuni, net, 0x02, 0x00])
    packet = header + bytearray(data)
    try: sock.sendto(packet, (ip, ARTNET_PORT))
    except Exception: pass

def send_sacn(sock, ip, data, seq):
    header = bytearray()
    # 1. Root Layer (38 bytes)
    header.extend([0x00, 0x10, 0x00, 0x00]) # Preamble & Post-amble
    header.extend(b"ASC-E1.17\x00\x00\x00") # ACN PID
    header.extend([0x72, 0x6e])             # Flags & Length (622)
    header.extend([0x00, 0x00, 0x00, 0x04]) # Vector (E131_DATA)
    header.extend(b"CLI_DMX_TestTool")      # CID (16 bytes fixed)

    # 2. Framing Layer (77 bytes)
    header.extend([0x72, 0x58])             # Flags & Length (600)
    header.extend([0x00, 0x00, 0x00, 0x02]) # Vector (DATA_PACKET)
    header.extend(b"CLI Controller".ljust(64, b'\x00')) # Source Name
    header.extend([100])                    # Priority (default 100)
    header.extend([0x00, 0x00])             # Sync Address
    header.extend([seq])                    # Sequence Number
    header.extend([0x00])                   # Options
    header.extend([(UNIVERSE >> 8) & 0xFF, UNIVERSE & 0xFF]) # Universe

    # 3. DMP Layer (11 bytes)
    header.extend([0x72, 0x0b])             # Flags & Length (523)
    header.extend([0x02])                   # Vector (SET_PROPERTY)
    header.extend([0xa1])                   # Address & Data Type
    header.extend([0x00, 0x00])             # First Property Address
    header.extend([0x00, 0x01])             # Address Increment
    header.extend([0x02, 0x01])             # Property Value Count (513)
    header.extend([0x00])                   # DMX Start Code
    packet = header + bytearray(data)
    try: sock.sendto(packet, (ip, SACN_PORT))
    except Exception: pass

def send_dmx(sock, data):
    # Every sACN packet needs a new sequence number; receivers drop repeats
    global sacn_seq
    if PROTOCOL == "sacn":
        send_sacn(sock, NODE_IP, data, sacn_seq)
        sacn_seq = (sacn_seq + 1) % 256
    else:
        send_artnet(sock, NODE_IP, data)

def dmx_loop():
    global universe_data, running, mode
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)

    try:
        counter = 0.0
        strobe_state = True

        while running:
            if mode == "fade":
                val = int((1 + math.sin(counter)) * 127.5)
                universe_data = [val] * 512
                counter += 0.05
            elif mode == "rainbow":
                for i in range(512):
                    universe_data[i] = int((1 + math.sin(counter + (i * 0.1))) * 127.5)
                counter += 0.1
            elif mode == "strobe":
                val = 255 if strobe_state else 0
                universe_data = [val] * 512
                strobe_state = not strobe_state
                time.sleep(0.06)
            send_dmx(sock, universe_data)
            time.sleep(0.025) # ~40fps refresh

        # Exit fade
        print()
        info("Fading out universe...")
        for s in range(25):
            f = (25 - s) / 25
            temp_data = [int(v * f) for v in universe_data]
            send_dmx(sock, temp_data)
            time.sleep(0.04)

        universe_data = [0] * 512
        send_dmx(sock, universe_data)
        sock.close()
        ok("Network socket released. Goodbye!")
    except Exception as e:
        print()
        err(f"DMX loop stopped: {e}")

if __name__ == "__main__":
    if PROTOCOL not in ["artnet", "sacn"]:
        err(f"Unknown protocol '{PROTOCOL}'. Use 'artnet' or 'sacn'.")
        sys.exit(1)

    dmx_thread = threading.Thread(target=dmx_loop)
    dmx_thread.start()

    ok(f"ACTIVE: {PROTOCOL.upper()} -> {NODE_IP} (Universe {UNIVERSE})")
    print(f"\n{BOLD}Commands:{RESET}")
    print("  [ch] on/off : Turn a specific channel on (255) or off (0). e.g., '1 on', '2 off'")
    print("  [ch] [val]  : Set a specific channel to a value. e.g., '1 128'")
    print("  val [0-255] : Set all channels to a specific level")
    print("  fade        : Pulse all channels together slowly")
    print("  rainbow     : Rolling wave across all 512 channels")
    print("  strobe      : Rapidly flash the entire universe")
    print("  off         : Blackout all channels instantly")
    print("  exit        : Smooth fade to black and quit")
    rule()

    try:
        while running:
            with open('/dev/tty', 'r') as tty:
                sys.stdout.write(f"{PROTOCOL.upper()}> ")
                sys.stdout.flush()
                cmd = tty.readline().lower().strip()

            if not cmd: continue
            parts = cmd.split()

            # Individual channel control
            if len(parts) == 2 and parts[0].isdigit():
                ch = int(parts[0])
                if 1 <= ch <= 512:
                    action = parts[1]
                    if action == 'on': v = 255
                    elif action == 'off': v = 0
                    elif action.isdigit(): v = max(0, min(255, int(action)))
                    else:
                        warn(f"Invalid value '{action}'. Use 'on', 'off', or a number 0-255.")
                        continue

                    mode = 'static'
                    universe_data[ch-1] = v
                    info(f"Channel {ch} set to {v}")
                else: warn("Channel must be between 1 and 512.")

            # Global commands
            elif cmd == 'exit': running = False
            elif cmd == 'strobe': mode = 'strobe'; info("Mode: STROBE")
            elif cmd == 'fade': mode = 'fade'; info("Mode: PULSE")
            elif cmd == 'rainbow': mode = 'rainbow'; info("Mode: RAINBOW")
            elif cmd == 'off':
                mode = 'static'; universe_data = [0] * 512
                info("Blackout")
            elif cmd.startswith('val'):
                try:
                    v = max(0, min(255, int(parts[1])))
                    mode = 'static'; universe_data = [v] * 512
                    info(f"Universe set to {v}")
                except: warn("Usage: val 255")
            else: warn(f"Unknown command: {cmd}")

    except (EOFError, KeyboardInterrupt):
        running = False

    dmx_thread.join()
EOF
