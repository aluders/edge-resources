#!/bin/bash
# ==============================================================
# ping-watch.sh - Subnet IP monitor with per-host ping tracking (macOS)
# Edge Integrated - Edge Tools
#
# Usage:
#   ./ping-watch.sh
#   ./ping-watch.sh --interval 5
#
# Options (all optional):
#   --interval <sec>  Seconds between full ping sweeps (default 3)
#   -h, --help        Show help
#
# Notes:
#   Pings the hosts you pick over and over, shows whether each one
#   is up or down and since when, and prints a line whenever one
#   changes.
#
#   How it works:
#
#     1. Enter a subnet (e.g. 10.1.0.0/24 or 192.168.1.0/23)
#     2. Enter IP addresses to monitor one at a time:
#          /24: just the last octet, e.g. 50 for 10.1.0.50
#          /23: the last two octets, e.g. 1.50 for 10.1.1.50
#     3. Type "done" when finished adding hosts
#     4. The monitor runs until Ctrl+C, then prints a summary
#
#   Supports common prefix lengths (/16, /23, /24, etc.).
#
# Changelog:
#   1.2 - House style: standard header, DarkCyan bars with a Cyan
#         title. --interval with no number no longer hangs. Ctrl+D
#         at a prompt quits. Fixed the /23 example in the help
#   1.1 - Version before the changelog was added
# ==============================================================

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="1.2"
PING_INTERVAL=3   # seconds between full sweeps
PING_TIMEOUT=1    # ping wait timeout per host
PING_COUNT=1      # pings per check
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

# ---- Options -------------------------------------------------
usage() {
    section "PING WATCH V${SCRIPT_VERSION}"
    cat <<EOF
${BOLD}Usage:${RESET}
  $(basename "$0")                    Interactive subnet monitor
  $(basename "$0") --interval <sec>   Set ping sweep interval (default: ${PING_INTERVAL}s)
  $(basename "$0") --help             Show this help message

${BOLD}How it works:${RESET}
  1. Enter a subnet (e.g. 10.1.0.0/24 or 192.168.1.0/23)
  2. Enter IP addresses to monitor one at a time using the last octet(s)
     For /24: just enter the last octet   e.g. 50 for 10.1.0.50
     For /23: enter the last two octets   e.g. 1.50 for 10.1.1.50
  3. Type ${BOLD}done${RESET} when finished adding hosts
  4. Monitor runs continuously, alerting you when hosts go up or down
EOF
    echo
    exit 0
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help) usage ;;
        --interval)
            [[ "${2:-}" =~ ^[0-9]+([.][0-9]+)?$ ]] || die "--interval needs a number of seconds."
            PING_INTERVAL="$2"
            shift 2
            ;;
        *)
            die "Unknown option: $1. Run '$(basename "$0") --help' for usage."
            ;;
    esac
done

# ---- Helpers -------------------------------------------------
# Utility: extract prefix length from CIDR
prefix_len() {
    echo "${1##*/}"
}

# Utility: extract base network from CIDR (e.g. 10.1.0)
base_from_cidr() {
    local cidr="$1"
    local prefix
    prefix=$(prefix_len "$cidr")
    local ip="${cidr%%/*}"
    IFS='.' read -r o1 o2 o3 o4 <<< "$ip"
    if [[ $prefix -ge 24 ]]; then
        echo "${o1}.${o2}.${o3}"
    elif [[ $prefix -ge 16 ]]; then
        echo "${o1}.${o2}"
    else
        echo "${o1}"
    fi
}

# Utility: how many octets the user needs to supply
octets_needed() {
    local prefix="$1"
    if [[ $prefix -ge 24 ]]; then
        echo 1
    elif [[ $prefix -ge 16 ]]; then
        echo 2
    else
        echo 3
    fi
}

# Validate CIDR notation
validate_cidr() {
    local cidr="$1"
    if [[ ! "$cidr" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/([0-9]|[1-2][0-9]|3[0-2])$ ]]; then
        return 1
    fi
    local ip="${cidr%%/*}"
    IFS='.' read -r o1 o2 o3 o4 <<< "$ip"
    for oct in $o1 $o2 $o3 $o4; do
        if (( oct > 255 )); then return 1; fi
    done
    return 0
}

# Validate a partial octet input (e.g. "50" or "1.50")
validate_partial() {
    local partial="$1"
    local needed="$2"
    IFS='.' read -ra parts <<< "$partial"
    if [[ ${#parts[@]} -ne $needed ]]; then return 1; fi
    for p in "${parts[@]}"; do
        if [[ ! "$p" =~ ^[0-9]{1,3}$ ]] || (( p > 255 )); then return 1; fi
    done
    return 0
}

# ---- Subnet input --------------------------------------------
section "PING WATCH V${SCRIPT_VERSION}"

SUBNET=""
while true; do
    echo -n "${BOLD}Subnet to monitor${RESET} ${DIM}(e.g. 10.1.0.0/24)${RESET}: "
    read -r SUBNET || exit 1
    if validate_cidr "$SUBNET"; then
        break
    else
        err "Invalid CIDR. Use format: 192.168.1.0/24"
    fi
done

PREFIX=$(prefix_len "$SUBNET")
BASE=$(base_from_cidr "$SUBNET")
NEEDED=$(octets_needed "$PREFIX")

if [[ $NEEDED -eq 1 ]]; then
    PROMPT_HINT="last octet, e.g. 50 for ${BASE}.50"
elif [[ $NEEDED -eq 2 ]]; then
    PROMPT_HINT="last 2 octets, e.g. 0.50 for ${BASE}.0.50"
else
    PROMPT_HINT="last 3 octets, e.g. 0.0.50 for ${BASE}.0.0.50"
fi

# ---- Collect IPs ---------------------------------------------
echo
echo "${CYAN}Subnet:${RESET} ${BOLD}${SUBNET}${RESET}   ${DIM}(Base: ${BASE}.x)${RESET}"
echo "Enter IPs using the ${PROMPT_HINT}"
echo "Type ${BOLD}done${RESET} when finished."
echo

declare -a HOSTS=()
declare -a LABELS=()

while true; do
    echo -n "${BOLD}+${RESET} IP ${DIM}[or 'done']${RESET}: "
    read -r INPUT || exit 1
    INPUT="${INPUT// /}"
    INPUT_LOWER=$(echo "$INPUT" | tr '[:upper:]' '[:lower:]')

    if [[ "$INPUT_LOWER" == "done" || "$INPUT_LOWER" == "d" ]]; then
        if [[ ${#HOSTS[@]} -eq 0 ]]; then
            warn "No IPs added yet. Add at least one host."
            continue
        fi
        break
    fi

    if ! validate_partial "$INPUT" "$NEEDED"; then
        err "Invalid input. Enter ${NEEDED} octet(s), e.g. 50 or 1.50"
        continue
    fi

    FULL_IP="${BASE}.${INPUT}"

    # Duplicate check
    DUPE=0
    for h in "${HOSTS[@]}"; do
        if [[ "$h" == "$FULL_IP" ]]; then
            DUPE=1; break
        fi
    done
    if [[ $DUPE -eq 1 ]]; then
        warn "${FULL_IP} already added."
        continue
    fi

    HOSTS+=("$FULL_IP")
    LABELS+=("$INPUT")
    ok "Added ${BOLD}${FULL_IP}${RESET}"
done

HOST_COUNT=${#HOSTS[@]}

# ---- Start monitoring ----------------------------------------
echo
echo "${BOLD}Monitoring ${HOST_COUNT} host(s) on ${SUBNET}${RESET}  ${DIM}(sweep every ${PING_INTERVAL}s)${RESET}"
echo "${DIM}Press Ctrl+C to stop.${RESET}"
rule
echo

# State tracking: 0=unknown, 1=up, 2=down
declare -a STATE=()
declare -a DOWN_SINCE=()
declare -a UP_SINCE=()
for (( i=0; i<HOST_COUNT; i++ )); do
    STATE+=(0)
    DOWN_SINCE+=("")
    UP_SINCE+=("")
done

# Initial status board
print_status_board() {
    echo "${BOLD}${DIM}Status as of $(date '+%H:%M:%S')${RESET}"
    for (( i=0; i<HOST_COUNT; i++ )); do
        local ip="${HOSTS[$i]}"
        local label="${LABELS[$i]}"
        local st="${STATE[$i]}"
        local badge
        if [[ $st -eq 1 ]]; then
            local since="${UP_SINCE[$i]}"
            badge="${GREEN}●  UP${RESET}    ${DIM}since ${since}${RESET}"
        elif [[ $st -eq 2 ]]; then
            local since="${DOWN_SINCE[$i]}"
            badge="${RED}●  DOWN${RESET}  ${DIM}since ${since}${RESET}"
        else
            badge="${DIM}●  Checking...${RESET}"
        fi
        printf "${BOLD}%-18s${RESET}  %s\n" "$ip" "$badge"
    done
    rule
}

# Trap Ctrl+C for clean exit
trap_handler() {
    echo
    section "PING WATCH STOPPED"
    echo "Monitored ${BOLD}${HOST_COUNT} host(s)${RESET} on ${BOLD}${SUBNET}${RESET}"
    echo
    for (( i=0; i<HOST_COUNT; i++ )); do
        local ip="${HOSTS[$i]}"
        local st="${STATE[$i]}"
        if [[ $st -eq 1 ]]; then
            echo "${GREEN}●${RESET}  ${BOLD}${ip}${RESET}  ${GREEN}UP${RESET}   ${DIM}last seen up: ${UP_SINCE[$i]}${RESET}"
        elif [[ $st -eq 2 ]]; then
            echo "${RED}●${RESET}  ${BOLD}${ip}${RESET}  ${RED}DOWN${RESET} ${DIM}went down: ${DOWN_SINCE[$i]}${RESET}"
        else
            echo "${DIM}●  ${ip}  Unknown${RESET}"
        fi
    done
    rule
    echo
    exit 0
}
trap trap_handler INT TERM

# ---- Monitor loop --------------------------------------------
# Do an initial sweep silently to populate state, then print board
FIRST_SWEEP=1

while true; do
    CHANGES=()

    for (( i=0; i<HOST_COUNT; i++ )); do
        ip="${HOSTS[$i]}"
        NOW=$(date '+%H:%M:%S')

        if ping -c "$PING_COUNT" -W "$PING_TIMEOUT" -t "$PING_TIMEOUT" "$ip" &>/dev/null; then
            if [[ "${STATE[$i]}" -ne 1 ]]; then
                PREV="${STATE[$i]}"
                STATE[$i]=1
                UP_SINCE[$i]="$NOW"
                if [[ $PREV -eq 2 ]]; then
                    CHANGES+=("${GREEN}▲  RESTORED${RESET}  ${BOLD}${ip}${RESET}  ${DIM}(back up at ${NOW})${RESET}")
                elif [[ $FIRST_SWEEP -eq 0 ]]; then
                    CHANGES+=("${GREEN}●  UP${RESET}       ${BOLD}${ip}${RESET}  ${DIM}(confirmed up at ${NOW})${RESET}")
                fi
            fi
        else
            if [[ "${STATE[$i]}" -ne 2 ]]; then
                PREV="${STATE[$i]}"
                STATE[$i]=2
                DOWN_SINCE[$i]="$NOW"
                if [[ $FIRST_SWEEP -eq 0 || $PREV -eq 1 ]]; then
                    CHANGES+=("${RED}▼  DOWN${RESET}     ${BOLD}${ip}${RESET}  ${DIM}(went down at ${NOW})${RESET}")
                fi
            fi
        fi
    done

    # On first sweep, always print the board
    if [[ $FIRST_SWEEP -eq 1 ]]; then
        print_status_board
        FIRST_SWEEP=0
    fi

    # Print any state changes
    if [[ ${#CHANGES[@]} -gt 0 ]]; then
        for msg in "${CHANGES[@]}"; do
            echo "[$(date '+%H:%M:%S')]  ${msg}"
        done
        rule
    fi

    sleep "$PING_INTERVAL"
done
