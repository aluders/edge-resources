#!/bin/bash
# ==============================================================
# desec-generator.sh - deSEC dynamic DNS generator
# Edge Integrated - Edge Tools
#
# Usage:
#   ./desec-generator.sh
#   ./desec-generator.sh --token TOKEN --domain test.example.com
#   ./desec-generator.sh --remove --token TOKEN --domain test.example.com
#
# Options (all optional):
#   --email     deSEC account email, with --password
#   --password  deSEC account password, with --email
#   --token     deSEC API token (instead of email/password, needed
#               with 2FA)
#   --domain    Full name, e.g. test.example.com
#   --remove    Remove the entry instead of creating it
#   --help      Show usage
#
# Notes:
#   Sets up or tears down a complete DDNS entry on deSEC for a
#   single subdomain. Needs curl and jq. PowerShell version:
#   ps-desec.ps1.
#
#   Create:
#
#     - Verifies the domain exists on the account
#     - Creates an A record (1.1.1.1 placeholder) if there isn't
#       one; the router updates it on its first DDNS check
#     - Creates a restricted API token named for the subdomain
#     - Attaches a default deny-all policy, then grants write
#       access to just the A and AAAA records for that name
#     - Prints the router settings and copies them to the
#       clipboard
#
#   Remove:
#
#     - Finds tokens with the matching name (e.g. test-com) whose
#       policies cover this exact domain, and confirms first
#     - Deletes those token(s); policies are removed automatically
#     - Deletes the A and AAAA records for the name
#
# Changelog:
#   1.5 - Remove checks each token's policies and leaves tokens for
#         other domains alone (test.a.com and test.b.com share a
#         token name). A new token is deleted if its policies fail
#         or the script is stopped, so an unrestricted one isn't
#         left behind. Remove says so if something failed
#   1.4 - House style: standard header, DarkCyan bars with a Cyan
#         title, [+]/[*]/[!]/[x] messages, 1) style menu. An
#         option with no value no longer hangs
#   1.3 - Added --remove mode to delete a DDNS token and its
#         RRsets
#   1.2 - Removed apostrophes from comments to avoid nano syntax
#         highlighting artifacts; bumped version and date
#   1.1 - Auto-copy the final DDNS settings summary to the
#         clipboard (pbcopy / xclip / xsel / clip.exe, with
#         fallback notice)
#   1.0 - Initial version
# ==============================================================

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="1.5"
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
EMAIL=""
PASSWORD=""
AUTH_TOKEN=""
FULLDOMAIN=""
REMOVE_MODE=false

need_value() { [[ $# -ge 2 ]] || die "$1 needs a value."; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --email)    need_value "$@"; EMAIL="$2";      shift 2 ;;
    --password) need_value "$@"; PASSWORD="$2";   shift 2 ;;
    --token)    need_value "$@"; AUTH_TOKEN="$2"; shift 2 ;;
    --domain)   need_value "$@"; FULLDOMAIN="$2"; shift 2 ;;
    --remove)   REMOVE_MODE=true; shift ;;
    --help)
      echo ""
      echo "Usage: $0 [OPTIONS]"
      echo ""
      echo "Options:"
      echo "  --email EMAIL       deSEC account email (use with --password)"
      echo "  --password PASSWORD deSEC account password (use with --email)"
      echo "  --token TOKEN       deSEC API token (use instead of email/password, recommended with 2FA)"
      echo "  --domain DOMAIN     Full domain to create/remove DDNS entry for (e.g. test.example.com)"
      echo "  --remove            Remove the DDNS token and RRsets for the given domain"
      echo "  --help              Show this help message"
      echo ""
      exit 0
      ;;
    *)
      die "Unknown flag: $1. Run '$0 --help' for usage."
      ;;
  esac
done

section "DESEC DDNS GENERATOR V${SCRIPT_VERSION}"

# ---- Login ---------------------------------------------------
if [[ -n "$AUTH_TOKEN" ]]; then
  ok "Using provided API token."

elif [[ -n "$EMAIL" && -n "$PASSWORD" ]]; then
  info "Logging into deSEC..."

  LOGIN_PAYLOAD=$(jq -c -n --arg email "$EMAIL" --arg password "$PASSWORD" '$ARGS.named')

  LOGIN_RESPONSE=$(curl -s -X POST https://desec.io/api/v1/auth/login/ \
    -H "Content-Type: application/json" \
    -d "$LOGIN_PAYLOAD")

  AUTH_TOKEN=$(echo "$LOGIN_RESPONSE" | jq -r '.token')

  if [[ "$AUTH_TOKEN" == "null" || -z "$AUTH_TOKEN" ]]; then
    err "Login failed:"
    echo "    $LOGIN_RESPONSE"
    exit 1
  fi

  ok "Login successful."

else
  echo
  echo "1) Email + password (no 2FA)"
  echo "2) API token (needed if 2FA is enabled)"
  rule
  read -r -p "Select [1]: " AUTH_METHOD
  echo ""

  if [[ "$AUTH_METHOD" == "2" ]]; then
    read -r -s -p "API Token: " AUTH_TOKEN
    echo ""
    if [[ -z "$AUTH_TOKEN" ]]; then
      err "No token provided."
      exit 1
    fi
    ok "Using provided API token."

  else
    read -r -p "Email: " EMAIL
    read -r -s -p "Password: " PASSWORD
    echo ""

    LOGIN_PAYLOAD=$(jq -c -n --arg email "$EMAIL" --arg password "$PASSWORD" '$ARGS.named')

    info "Logging into deSEC..."

    LOGIN_RESPONSE=$(curl -s -X POST https://desec.io/api/v1/auth/login/ \
      -H "Content-Type: application/json" \
      -d "$LOGIN_PAYLOAD")

    AUTH_TOKEN=$(echo "$LOGIN_RESPONSE" | jq -r '.token')

    if [[ "$AUTH_TOKEN" == "null" || -z "$AUTH_TOKEN" ]]; then
      err "Login failed:"
      echo "    $LOGIN_RESPONSE"
      exit 1
    fi

    ok "Login successful."
  fi
fi

# ---- Domain --------------------------------------------------
if [[ -z "$FULLDOMAIN" ]]; then
  read -r -p "Full domain (example: test.example.com): " FULLDOMAIN
fi

SUBNAME="${FULLDOMAIN%%.*}"
DOMAIN="${FULLDOMAIN#*.}"
TLD="${DOMAIN##*.}"
TOKEN_NAME="${SUBNAME}-${TLD}"

info "Parsed:"
echo "    Subname: $SUBNAME"
echo "    Domain:  $DOMAIN"
echo "    TLD:     $TLD"
echo "    Token:   $TOKEN_NAME"

# ---- Check domain --------------------------------------------
info "Checking if domain '$DOMAIN' exists..."

DOMAIN_LIST=$(curl -s -X GET https://desec.io/api/v1/domains/ \
  -H "Authorization: Token $AUTH_TOKEN")

DOMAIN_EXISTS=$(echo "$DOMAIN_LIST" | jq -r --arg d "$DOMAIN" '.[] | select(.name == $d)')

if [[ -z "$DOMAIN_EXISTS" ]]; then
  err "Domain '$DOMAIN' not found."
  info "Available domains:"
  echo "$DOMAIN_LIST" | jq -r '.[].name'
  exit 1
fi

ok "Domain exists."

# ---- Remove --------------------------------------------------
if [[ "$REMOVE_MODE" == true ]]; then

  section "REMOVE $FULLDOMAIN"

  # Find all tokens matching the derived token name
  info "Looking for token(s) named '$TOKEN_NAME'..."

  ALL_TOKENS=$(curl -s -X GET https://desec.io/api/v1/auth/tokens/ \
    -H "Authorization: Token $AUTH_TOKEN")

  if ! NAMED_IDS=$(echo "$ALL_TOKENS" | jq -r --arg name "$TOKEN_NAME" \
    '.[] | select(.name == $name) | .id' 2>/dev/null); then
    err "Could not list tokens. An API token needs the \"manage tokens\" permission."
    echo "    $ALL_TOKENS"
    exit 1
  fi

  # test.a.com and test.b.com are both "test-com", so check what each
  # token is actually for before offering to delete it
  FOUND_IDS=()
  for TID in $NAMED_IDS; do
    POLICIES=$(curl -s -X GET "https://desec.io/api/v1/auth/tokens/$TID/policies/rrsets/" \
      -H "Authorization: Token $AUTH_TOKEN")

    if ! MINE=$(echo "$POLICIES" | jq -r --arg d "$DOMAIN" --arg s "$SUBNAME" \
      'if type == "array" then [.[] | select(.domain == $d and .subname == $s)] | length else error("not a list") end' 2>/dev/null) \
      || [[ -z "$MINE" ]]; then
      err "Could not read the policies on token $TID. Nothing was removed."
      echo "    $POLICIES"
      exit 1
    fi

    if [[ "$MINE" -gt 0 ]]; then
      FOUND_IDS+=("$TID")
    else
      info "Leaving token $TID: same name, not for $FULLDOMAIN"
    fi
  done

  if [[ ${#FOUND_IDS[@]} -eq 0 ]]; then
    err "No '$TOKEN_NAME' token found for $FULLDOMAIN. Nothing was removed."
    exit 1
  fi

  info "Found ${#FOUND_IDS[@]} token(s) for $FULLDOMAIN:"
  for TID in "${FOUND_IDS[@]}"; do echo "    ID: $TID  Name: $TOKEN_NAME"; done
  echo ""

  # Confirm before deleting
  read -r -p "Delete these and the A/AAAA RRsets for $FULLDOMAIN? [y/N]: " CONFIRM
  if [[ ! "$CONFIRM" =~ ^[Yy]$ ]]; then
    info "Aborted."
    exit 0
  fi
  echo ""

  # Delete each matching token
  FAILED=false
  for TID in "${FOUND_IDS[@]}"; do
    info "Deleting token ID: $TID..."

    DEL_TOKEN_RESPONSE=$(curl -s -w "\n%{http_code}" \
      -X DELETE "https://desec.io/api/v1/auth/tokens/$TID/" \
      -H "Authorization: Token $AUTH_TOKEN")

    DEL_TOKEN_CODE=$(echo "$DEL_TOKEN_RESPONSE" | tail -n1)

    if [[ "$DEL_TOKEN_CODE" == "204" ]]; then
      ok "Token $TID deleted."
    else
      DEL_TOKEN_BODY=$(echo "$DEL_TOKEN_RESPONSE" | sed '$d')
      FAILED=true
      err "Failed to delete token $TID"
      echo "    HTTP $DEL_TOKEN_CODE"
      echo "    $DEL_TOKEN_BODY"
    fi
  done
  echo ""

  # Delete A RRset
  info "Deleting A RRset for $FULLDOMAIN..."

  DEL_A_RESPONSE=$(curl -s -w "\n%{http_code}" \
    -X DELETE "https://desec.io/api/v1/domains/$DOMAIN/rrsets/$SUBNAME/A/" \
    -H "Authorization: Token $AUTH_TOKEN")

  DEL_A_CODE=$(echo "$DEL_A_RESPONSE" | tail -n1)

  if [[ "$DEL_A_CODE" == "204" ]]; then
    ok "A RRset deleted."
  elif [[ "$DEL_A_CODE" == "404" ]]; then
    warn "A RRset not found; skipping."
  else
    DEL_A_BODY=$(echo "$DEL_A_RESPONSE" | sed '$d')
    FAILED=true
    err "Failed to delete A RRset"
    echo "    HTTP $DEL_A_CODE"
    echo "    $DEL_A_BODY"
  fi

  # Delete AAAA RRset
  info "Deleting AAAA RRset for $FULLDOMAIN..."

  DEL_AAAA_RESPONSE=$(curl -s -w "\n%{http_code}" \
    -X DELETE "https://desec.io/api/v1/domains/$DOMAIN/rrsets/$SUBNAME/AAAA/" \
    -H "Authorization: Token $AUTH_TOKEN")

  DEL_AAAA_CODE=$(echo "$DEL_AAAA_RESPONSE" | tail -n1)

  if [[ "$DEL_AAAA_CODE" == "204" ]]; then
    ok "AAAA RRset deleted."
  elif [[ "$DEL_AAAA_CODE" == "404" ]]; then
    warn "AAAA RRset not found; skipping."
  else
    DEL_AAAA_BODY=$(echo "$DEL_AAAA_RESPONSE" | sed '$d')
    FAILED=true
    err "Failed to delete AAAA RRset"
    echo "    HTTP $DEL_AAAA_CODE"
    echo "    $DEL_AAAA_BODY"
  fi

  echo ""
  if [[ "$FAILED" == true ]]; then
    warn "Finished with errors, see above."
    exit 1
  fi
  ok "Removal complete for $FULLDOMAIN"
  exit 0
fi

# ---- A record ------------------------------------------------
info "Checking existing RRsets for '$DOMAIN'..."

RRSETS=$(curl -s -X GET https://desec.io/api/v1/domains/"$DOMAIN"/rrsets/ \
  -H "Authorization: Token $AUTH_TOKEN")

A_RRSET_EXISTS=$(echo "$RRSETS" | jq -r --arg s "$SUBNAME" '.[] | select(.subname == $s and .type == "A")')

if [[ -z "$A_RRSET_EXISTS" ]]; then
  info "No A record found for $FULLDOMAIN."
  info "Creating initial A RRset with 1.1.1.1 ..."

  A_CREATE_PAYLOAD=$(jq -c -n \
    --arg subname "$SUBNAME" \
    '{subname:$subname, type:"A", ttl:3600, records:["1.1.1.1"]}')

  A_CREATE_RESPONSE=$(curl -s -w "\n%{http_code}" \
    -X POST "https://desec.io/api/v1/domains/$DOMAIN/rrsets/" \
    -H "Authorization: Token $AUTH_TOKEN" \
    -H "Content-Type: application/json" \
    -d "$A_CREATE_PAYLOAD")

  A_CREATE_BODY=$(echo "$A_CREATE_RESPONSE" | sed '$d')
  A_CREATE_CODE=$(echo "$A_CREATE_RESPONSE" | tail -n1)

  if [[ "$A_CREATE_CODE" != "201" ]]; then
    err "Failed to create initial A RRset for $FULLDOMAIN"
    echo "    HTTP $A_CREATE_CODE"
    echo "    $A_CREATE_BODY"
    exit 1
  fi

  ok "A RRset created for $FULLDOMAIN with 1.1.1.1 (TTL 3600)."
else
  ok "A record already exists for $FULLDOMAIN; not creating a new RRset."
fi

# ---- Restricted token ----------------------------------------
info "Creating restricted token '$TOKEN_NAME'..."

TOKEN_CREATE_PAYLOAD=$(jq -c -n --arg name "$TOKEN_NAME" '$ARGS.named')

TOKEN_CREATE_RESPONSE=$(curl -s -X POST https://desec.io/api/v1/auth/tokens/ \
  -H "Authorization: Token $AUTH_TOKEN" \
  -H "Content-Type: application/json" \
  -d "$TOKEN_CREATE_PAYLOAD")

RESTRICTED_TOKEN=$(echo "$TOKEN_CREATE_RESPONSE" | jq -r '.token')
TOKEN_ID=$(echo "$TOKEN_CREATE_RESPONSE" | jq -r '.id')

if [[ -z "$TOKEN_ID" || "$TOKEN_ID" == "null" ]]; then
  err "Failed to create restricted token:"
  echo "    $TOKEN_CREATE_RESPONSE"
  exit 1
fi

ok "Token created. ID: $TOKEN_ID"

# Until its policies are in place the token can write to every domain,
# so delete it if the script stops before then
delete_unfinished_token() {
  local code
  code=$(curl -s -o /dev/null -w "%{http_code}" \
    -X DELETE "https://desec.io/api/v1/auth/tokens/$TOKEN_ID/" \
    -H "Authorization: Token $AUTH_TOKEN")
  if [[ "$code" == "204" ]]; then
    info "Deleted the unfinished token."
  else
    err "Delete token $TOKEN_ID at desec.io yourself, it may not be restricted."
  fi
}
trap delete_unfinished_token EXIT
trap 'exit 130' INT TERM

# ---- Default policy ------------------------------------------
info "Creating default policy..."

DEFAULT_POLICY_PAYLOAD=$(jq -c -n '{domain:null, subname:null, type:null, perm_write:false}')

DEFAULT_RESPONSE=$(curl -s -w "\n%{http_code}" \
  -X POST "https://desec.io/api/v1/auth/tokens/$TOKEN_ID/policies/rrsets/" \
  -H "Authorization: Token $AUTH_TOKEN" \
  -H "Content-Type: application/json" \
  -d "$DEFAULT_POLICY_PAYLOAD")

DEFAULT_BODY=$(echo "$DEFAULT_RESPONSE" | sed '$d')
DEFAULT_CODE=$(echo "$DEFAULT_RESPONSE" | tail -n1)

if [[ "$DEFAULT_CODE" != "201" ]]; then
  err "Failed to create DEFAULT policy"
  echo "    HTTP $DEFAULT_CODE"
  echo "    $DEFAULT_BODY"
  exit 1
fi

ok "Default policy created."

# ---- A record policy -----------------------------------------
info "Creating A-record policy..."

A_POLICY_PAYLOAD=$(jq -c -n \
  --arg domain "$DOMAIN" \
  --arg subname "$SUBNAME" \
  '{domain:$domain, subname:$subname, type:"A", perm_write:true}')

A_RESPONSE=$(curl -s -w "\n%{http_code}" \
  -X POST "https://desec.io/api/v1/auth/tokens/$TOKEN_ID/policies/rrsets/" \
  -H "Authorization: Token $AUTH_TOKEN" \
  -H "Content-Type: application/json" \
  -d "$A_POLICY_PAYLOAD")

A_BODY=$(echo "$A_RESPONSE" | sed '$d')
A_CODE=$(echo "$A_RESPONSE" | tail -n1)

if [[ "$A_CODE" != "201" ]]; then
  err "Failed to create A policy"
  echo "    HTTP $A_CODE"
  echo "    $A_BODY"
  exit 1
fi

ok "A record policy created."

# ---- AAAA record policy --------------------------------------
info "Creating AAAA-record policy..."

AAAA_POLICY_PAYLOAD=$(jq -c -n \
  --arg domain "$DOMAIN" \
  --arg subname "$SUBNAME" \
  '{domain:$domain, subname:$subname, type:"AAAA", perm_write:true}')

AAAA_RESPONSE=$(curl -s -w "\n%{http_code}" \
  -X POST "https://desec.io/api/v1/auth/tokens/$TOKEN_ID/policies/rrsets/" \
  -H "Authorization: Token $AUTH_TOKEN" \
  -H "Content-Type: application/json" \
  -d "$AAAA_POLICY_PAYLOAD")

AAAA_BODY=$(echo "$AAAA_RESPONSE" | sed '$d')
AAAA_CODE=$(echo "$AAAA_RESPONSE" | tail -n1)

if [[ "$AAAA_CODE" != "201" ]]; then
  err "Failed to create AAAA policy"
  echo "    HTTP $AAAA_CODE"
  echo "    $AAAA_BODY"
  exit 1
fi

ok "AAAA record policy created."
trap - EXIT INT TERM

# ---- Finish --------------------------------------------------
SUMMARY=$(cat <<EOF
Token name:   $TOKEN_NAME
Token ID:     $TOKEN_ID

FQDN:         $FULLDOMAIN
Username:     $FULLDOMAIN
Password:     $RESTRICTED_TOKEN
Server:       update.dedyn.io
UniFi:        update.dedyn.io/?myipv4=%i
Protocol:     dyndns2
EOF
)

section "DDNS SETTINGS"
echo "$SUMMARY"
echo ""

if command -v pbcopy >/dev/null 2>&1; then
  printf '%s' "$SUMMARY" | pbcopy
  ok "Settings copied to clipboard (pbcopy)."
elif command -v xclip >/dev/null 2>&1; then
  printf '%s' "$SUMMARY" | xclip -selection clipboard
  ok "Settings copied to clipboard (xclip)."
elif command -v xsel >/dev/null 2>&1; then
  printf '%s' "$SUMMARY" | xsel --clipboard --input
  ok "Settings copied to clipboard (xsel)."
elif command -v clip.exe >/dev/null 2>&1; then
  printf '%s' "$SUMMARY" | clip.exe
  ok "Settings copied to clipboard (clip.exe)."
else
  warn "No clipboard utility found (pbcopy/xclip/xsel/clip.exe); settings not copied automatically."
fi
