#!/bin/bash
# ==============================================================
# edgerouter-failover.sh - EdgeRouter WAN failover config generator
# Edge Integrated - Edge Tools
#
# Usage:
#   ./edgerouter-failover.sh
#   ./edgerouter-failover.sh --help
#
# Notes:
#   Interactively walks through a multi-WAN EdgeOS
#   load-balance/failover setup and generates the matching `set`
#   commands, ready to paste into an EdgeRouter `configure`
#   session. Runs on your Mac and changes nothing by itself.
#
#   Asks for:
#
#     - Load-balance group name (default WLB) and LAN interface
#       (default switch0)
#     - Number of WAN interfaces (default 2, range 2-9)
#     - Per WAN: interface name, dhcp or static, static gateway
#       IP, ping target for route-test
#     - Primary WAN
#     - Per secondary WAN: failover-only, route distance (static
#       only)
#     - Extra private/bypass networks (blank line to finish)
#
#   Prints the commands grouped by section and copies a clean,
#   comment-free list to the clipboard with pbcopy. Works with the
#   macOS default bash (3.2).
#
#   NAT masquerade rules, DHCP DNS no-update and per-WAN firewall
#   rulesets still have to be set by hand. A checklist is printed
#   at the end.
#
# Changelog:
#   1.2 - House style: standard header, DarkCyan bars with a Cyan
#         title, one-line prompts. Default route distances stay
#         within the EdgeOS limit of 255 with six or more WANs. No
#         longer needs python3, and says so if the clipboard is
#         not available
#   1.1 - Version before the changelog was added
# ==============================================================

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="1.2"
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

# ---- Help ----------------------------------------------------
show_help() {
    cat << 'EOF'
EdgeRouter WAN Failover Config Generator

Usage:
  bash edgerouter-failover.sh
  ./edgerouter-failover.sh
  edgerouter-failover.sh -h | --help

Interactively prompts for:
  - Load-balance group name (default: WLB)
  - LAN interface (default: switch0)
  - Number of WAN interfaces (default: 2, range 2-9)
  - Per-WAN interface name, connection type, gateway/ping target
  - Primary WAN selection and failover flags for secondaries
  - Route distances for static secondary interfaces
  - Extra private networks to bypass the load balancer

Output:
  - Prints the generated EdgeOS 'set' commands, grouped by section
  - Copies a clean, comment-free version of the commands to the clipboard
  - Prints a manual-configuration checklist (NAT masquerade, DHCP DNS
    no-update, per-WAN firewall ruleset assignment)

Requirements:
  bash 3.2+, pbcopy (macOS) for the clipboard
EOF
}

for arg in "$@"; do
    case "$arg" in
        -h|--help)
            show_help
            exit 0
            ;;
    esac
done

section "EDGEROUTER FAILOVER GENERATOR V${SCRIPT_VERSION}"

# ---- Load-balance group name ---------------------------------
read -r -p "Load-balance group name [default: WLB]: " LB_GROUP
LB_GROUP="${LB_GROUP:-WLB}"

# ---- LAN Interface -------------------------------------------
echo ""
read -r -p "LAN interface [default: switch0]: " LAN_IFACE
LAN_IFACE="${LAN_IFACE:-switch0}"

# ---- Number of WAN interfaces --------------------------------
echo ""
read -r -p "How many WAN interfaces? [default: 2]: " WAN_COUNT
WAN_COUNT="${WAN_COUNT:-2}"

if ! echo "$WAN_COUNT" | grep -qE '^[2-9]$'; then
    warn "Must be a number between 2 and 9. Defaulting to 2."
    WAN_COUNT=2
fi

# Ping target defaults per slot
PING_DEFAULTS="1.0.0.1 1.0.0.2 8.8.8.8 8.8.4.4 9.9.9.9 149.112.112.112 208.67.222.222 208.67.220.220 1.1.1.1"

# Distance ladder for non-primary static interfaces (EdgeOS allows up to 255)
DISTANCE_DEFAULTS="200 220 230 240 250 251 252 253 254"

get_field() {
    local list="$1"
    local idx="$2"
    echo "$list" | tr ' ' '\n' | sed -n "${idx}p"
}

# ---- Phase 1: Interface details ------------------------------
IFACE_LIST=""
CONN_TYPES=""
GATEWAYS=""
PING_TARGETS=""

for (( i=1; i<=WAN_COUNT; i++ )); do
    header "WAN Interface $i of $WAN_COUNT"

    # Interface name
    default_iface="eth${i}"
    read -r -p "Interface name [default: ${default_iface}]: " iface
    iface="${iface:-$default_iface}"
    IFACE_LIST="$IFACE_LIST $iface"

    # Connection type
    read -r -p "Connection type for $iface, (d)hcp or (s)tatic? [d]: " ctype
    ctype="${ctype:-d}"
    if echo "$ctype" | grep -iqE '^s'; then
        CONN_TYPES="$CONN_TYPES static"
        read -r -p "Static gateway IP for $iface: " gw || exit 1
        while [ -z "$gw" ]; do
            err "Gateway IP cannot be empty for static connections."
            read -r -p "Static gateway IP for $iface: " gw || exit 1
        done
        GATEWAYS="$GATEWAYS $gw"
    else
        CONN_TYPES="$CONN_TYPES dhcp"
        GATEWAYS="$GATEWAYS NONE"
    fi

    # Ping target
    default_ping=$(get_field "$PING_DEFAULTS" $i)
    read -r -p "Ping target IP for route-test on $iface [default: ${default_ping}]: " ptarget
    PING_TARGETS="$PING_TARGETS ${ptarget:-$default_ping}"
done

IFACE_LIST="${IFACE_LIST# }"
CONN_TYPES="${CONN_TYPES# }"
GATEWAYS="${GATEWAYS# }"
PING_TARGETS="${PING_TARGETS# }"

# ---- Phase 2: Primary, failover flags, distances -------------
header "Priority and failover"

# Show numbered list of interfaces
echo "Interfaces collected:"
for (( i=1; i<=WAN_COUNT; i++ )); do
    iface=$(get_field "$IFACE_LIST" $i)
    ctype=$(get_field "$CONN_TYPES" $i)
    echo "$i) $iface  (${ctype})"
done

echo ""
read -r -p "Which interface is the PRIMARY? [default: 1]: " primary_idx
primary_idx="${primary_idx:-1}"

# Validate
if ! echo "$primary_idx" | grep -qE '^[0-9]+$' || \
   [ "$primary_idx" -lt 1 ] || [ "$primary_idx" -gt "$WAN_COUNT" ]; then
    warn "Invalid selection, defaulting to 1."
    primary_idx=1
fi

primary_iface=$(get_field "$IFACE_LIST" $primary_idx)
info "$primary_iface will be PRIMARY (distance 200, beats DHCP default of 210)"

# Build failover flags and distances
FAILOVER_FLAGS=""
DISTANCES=""
secondary_slot=2

for (( i=1; i<=WAN_COUNT; i++ )); do
    iface=$(get_field "$IFACE_LIST" $i)

    if [ "$i" -eq "$primary_idx" ]; then
        FAILOVER_FLAGS="$FAILOVER_FLAGS no"
        DISTANCES="$DISTANCES 200"
    else
        echo ""
        read -r -p "Is $iface a failover-only interface? [Y/n]: " fo
        fo="${fo:-Y}"
        if echo "$fo" | grep -iqE '^n'; then
            FAILOVER_FLAGS="$FAILOVER_FLAGS no"
        else
            FAILOVER_FLAGS="$FAILOVER_FLAGS yes"
        fi

        ctype_i=$(get_field "$CONN_TYPES" $i)
        if [ "$ctype_i" = "static" ]; then
            default_dist=$(get_field "$DISTANCE_DEFAULTS" $secondary_slot)
            read -r -p "Route distance for $iface [default: ${default_dist}]: " dist
            dist="${dist:-$default_dist}"
            DISTANCES="$DISTANCES $dist"
        else
            info "$iface is DHCP, leaving distance at EdgeOS default (210), no override needed."
            DISTANCES="$DISTANCES SKIP"
        fi
        secondary_slot=$(( secondary_slot + 1 ))
    fi
done

FAILOVER_FLAGS="${FAILOVER_FLAGS# }"
DISTANCES="${DISTANCES# }"

# ---- Private Networks ----------------------------------------
header "Private network exclusions"
echo "Default private ranges (10/8, 172.16/12, 192.168/16) will be added."
echo "Add extra networks to bypass load balancer? (e.g. 203.0.113.0/24)"
echo "Enter one per line, blank line to finish:"
EXTRA_NETS=""
while true; do
    read -r extra
    [ -z "$extra" ] && break
    EXTRA_NETS="$EXTRA_NETS $extra"
done

# ---- Firewall rule numbers (Ubiquiti convention) -------------
RULE_BYPASS=10
RULE_LB=110

# ---- Build commands ------------------------------------------
# DISPLAY: formatted with section headers and blank lines for readability
# CLIP:    clean commands only - no comments, no blank lines - safe to paste into EdgeOS SSH
DISPLAY=""
CLIP=""

cmd() {
    DISPLAY="${DISPLAY}  $1
"
    CLIP="${CLIP}$1
"
}

heading() {
    DISPLAY="${DISPLAY}
${CYAN}# $1${RESET}
"
}

heading "Load-balance group"
for (( i=1; i<=WAN_COUNT; i++ )); do
    iface=$(get_field "$IFACE_LIST" $i)
    ptarget=$(get_field "$PING_TARGETS" $i)
    failover=$(get_field "$FAILOVER_FLAGS" $i)

    cmd "set load-balance group ${LB_GROUP} interface ${iface}"
    cmd "set load-balance group ${LB_GROUP} interface ${iface} route-test type ping target ${ptarget}"
    if [ "$failover" = "yes" ]; then
        cmd "set load-balance group ${LB_GROUP} interface ${iface} failover-only"
    fi
done
cmd "set load-balance group ${LB_GROUP} flush-on-active enable"

heading "Firewall modify - private nets and WAN address bypass"
cmd "set firewall group network-group PRIVATE_NETS description \"Private Networks\""
for net in "10.0.0.0/8" "172.16.0.0/12" "192.168.0.0/16"; do
    cmd "set firewall group network-group PRIVATE_NETS network ${net}"
done
for net in $EXTRA_NETS; do
    cmd "set firewall group network-group PRIVATE_NETS network ${net}"
done
cmd "set firewall modify balance rule ${RULE_BYPASS} action modify"
cmd "set firewall modify balance rule ${RULE_BYPASS} destination group network-group PRIVATE_NETS"
cmd "set firewall modify balance rule ${RULE_BYPASS} modify table main"

wan_rule=$(( RULE_BYPASS + 10 ))
for (( i=1; i<=WAN_COUNT; i++ )); do
    iface=$(get_field "$IFACE_LIST" $i)
    cmd "set firewall modify balance rule ${wan_rule} action modify"
    cmd "set firewall modify balance rule ${wan_rule} destination group address-group ADDRv4_${iface}"
    cmd "set firewall modify balance rule ${wan_rule} modify table main"
    wan_rule=$(( wan_rule + 10 ))
done

heading "Firewall modify - load-balance action (rule $RULE_LB)"
cmd "set firewall modify balance rule ${RULE_LB} action modify"
cmd "set firewall modify balance rule ${RULE_LB} modify lb-group ${LB_GROUP}"

heading "Apply firewall modify to LAN ingress"
if echo "$LAN_IFACE" | grep -q '^switch'; then
    cmd "set interfaces switch ${LAN_IFACE} firewall in modify balance"
else
    cmd "set interfaces ethernet ${LAN_IFACE} firewall in modify balance"
fi

heading "Route distances"
for (( i=1; i<=WAN_COUNT; i++ )); do
    iface=$(get_field "$IFACE_LIST" $i)
    ctype=$(get_field "$CONN_TYPES" $i)
    dist=$(get_field "$DISTANCES" $i)
    gw=$(get_field "$GATEWAYS" $i)

    if [ "$ctype" = "static" ]; then
        cmd "set protocols static route 0.0.0.0/0 next-hop ${gw} distance ${dist}"
    elif [ "$dist" != "SKIP" ]; then
        # Primary DHCP - override to 200 so it wins over failover's default 210
        cmd "set interfaces ethernet ${iface} dhcp-options default-route-distance ${dist}"
    fi
    # DHCP failover (SKIP) - no command needed, EdgeOS default of 210 is correct
done

# ---- Output --------------------------------------------------
header "Generated commands"
printf '%b\n' "$DISPLAY"
rule

echo ""
if command -v pbcopy >/dev/null 2>&1; then
    printf '%s' "$CLIP" | pbcopy
    ok "Commands copied to clipboard (without the # headings)."
else
    warn "pbcopy not found (macOS only). Copy the commands above by hand."
fi
echo "SSH into your EdgeRouter, type ${BOLD}configure${RESET}, then paste."
echo "When done: ${BOLD}commit${RESET}, ${BOLD}save${RESET}, ${BOLD}exit${RESET}"
header "Still to do by hand"
echo "${BOLD}NAT Masquerade${RESET}"
echo "Ensure outbound masquerade rules cover ${BOLD}all${RESET} WAN interfaces, e.g.:"
for (( i=1; i<=WAN_COUNT; i++ )); do
    iface=$(get_field "$IFACE_LIST" $i)
    echo "    set service nat rule <n> outbound-interface ${iface}"
    echo "    set service nat rule <n> type masquerade"
done
echo "${BOLD}DHCP DNS: prevent lease renewals from overwriting DNS settings${RESET}"
echo "For each DHCP WAN interface, run:"
for (( i=1; i<=WAN_COUNT; i++ )); do
    iface=$(get_field "$IFACE_LIST" $i)
    ctype=$(get_field "$CONN_TYPES" $i)
    if [ "$ctype" = "dhcp" ]; then
        echo "    set interfaces ethernet ${iface} dhcp-options name-server no-update"
    fi
done
echo ""
echo "Each WAN interface needs its own firewall rule sets applied, e.g.:"
for (( i=1; i<=WAN_COUNT; i++ )); do
    iface=$(get_field "$IFACE_LIST" $i)
    echo "    set interfaces ethernet ${iface} firewall in name <WAN_IN_RULESET>"
    echo "    set interfaces ethernet ${iface} firewall local name <WAN_LOCAL_RULESET>"
done
echo ""
echo "Without these, failover traffic may be unmasqueraded or unfiltered."
rule
echo ""
