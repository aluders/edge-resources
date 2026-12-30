#!/bin/bash
# ==============================================================
# ollama-bench.sh - Ollama speed benchmark (macOS)
# Edge Integrated - Edge Tools
#
# Usage:
#   ./ollama-bench.sh                          Offers a suggested test
#   ./ollama-bench.sh <model> <prompt> [trials] [tokens]
#   ./ollama-bench.sh llama3.2 "Explain WireGuard." 5 500
#
# Arguments:
#   model   Ollama model name
#   prompt  Prompt to benchmark
#   trials  Number of runs (default 5)
#   tokens  Max tokens to generate (default 300)
#
# Notes:
#   Runs a prompt several times and reports the first-token
#   latency and the average, lowest and highest speed. Speed is
#   counted in words, not real tokens.
#
#   Needs gdate for millisecond times; installs coreutils with
#   Homebrew if it is missing.
#
# Changelog:
#   1.0 - First numbered version. House-style header, title and
#         colors. The Max tokens/sec line shows again (a typo
#         stopped the script there). Words at line breaks are
#         counted separately. Stops with a message if ollama gives
#         no answer
# ==============================================================

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="1.0"
SUGGESTED_MODEL="llama3.2"
SUGGESTED_PROMPT="Explain how WireGuard works."
SUGGESTED_TRIALS=5
SUGGESTED_TOKENS=300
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

# ---- Usage / Help --------------------------------------------
usage() {
  section "OLLAMA BENCHMARK V${SCRIPT_VERSION}"
  echo "${BOLD}Usage:${RESET}   ./ollama-bench.sh ${CYAN}<model>${RESET} ${CYAN}<prompt>${RESET} ${DIM}[trials] [tokens]${RESET}"
  echo ""
  echo "${BOLD}model${RESET}    Ollama model name                  ${DIM}(required)${RESET}"
  echo "${BOLD}prompt${RESET}   Prompt string to benchmark         ${DIM}(required)${RESET}"
  echo "${BOLD}trials${RESET}   Number of runs                     ${DIM}(default: $SUGGESTED_TRIALS)${RESET}"
  echo "${BOLD}tokens${RESET}   Max tokens to generate             ${DIM}(default: $SUGGESTED_TOKENS)${RESET}"
  echo ""

  if command -v ollama >/dev/null 2>&1; then
    echo "${BOLD}${CYAN}Models available on this machine:${RESET}"
    ollama list 2>/dev/null | tail -n +2 | awk '{print $1}' | while read -r m; do
      echo "    ${GREEN}-${RESET} $m"
    done
    echo ""
  fi

  echo "${BOLD}Suggested test:${RESET}"
  echo "    ${DIM}./ollama-bench.sh $SUGGESTED_MODEL \"$SUGGESTED_PROMPT\" $SUGGESTED_TRIALS $SUGGESTED_TOKENS${RESET}"
  rule
  echo ""
}

# ---- Interactive Mode ----------------------------------------
interactive_mode() {
  usage

  printf "Run the suggested test now? [Y/n]: "
  read -r run_suggested
  run_suggested="${run_suggested:-Y}"

  if [[ "$run_suggested" =~ ^[Yy]$ ]]; then
    MODEL="$SUGGESTED_MODEL"
    PROMPT="$SUGGESTED_PROMPT"
    TRIALS="$SUGGESTED_TRIALS"
    TOKENS="$SUGGESTED_TOKENS"
  else
    exit 0
  fi
}

# ---- Entry point ---------------------------------------------
if [ -z "$1" ]; then
  interactive_mode
else
  MODEL="$1"
  PROMPT="$2"
  TRIALS="${3:-$SUGGESTED_TRIALS}"
  TOKENS="${4:-$SUGGESTED_TOKENS}"

  if [ -z "$MODEL" ] || [ -z "$PROMPT" ]; then
    usage
    exit 1
  fi
fi

# ---- Ensure coreutils (gdate) is installed -------------------
if ! command -v gdate >/dev/null 2>&1; then
  info "coreutils is required. Installing with Homebrew..."
  brew install coreutils || {
    die "Homebrew installation of coreutils failed."
  }
fi

DATE_CMD="gdate"

# ---- Benchmark header ----------------------------------------
section "OLLAMA BENCHMARK V${SCRIPT_VERSION}"
echo "${BOLD}Model:${RESET}       ${CYAN}$MODEL${RESET}"
echo "${BOLD}Prompt:${RESET}      ${YELLOW}\"$PROMPT\"${RESET}"
echo "${BOLD}Trials:${RESET}      $TRIALS"
echo "${BOLD}Max tokens:${RESET}  $TOKENS"
echo "${BOLD}Timer:${RESET}       ${DIM}$DATE_CMD (ms resolution)${RESET}"
rule

total_tps=0
total_latency=0
min_tps=""
max_tps=""

# ---- Trial loop ----------------------------------------------
for i in $(seq 1 $TRIALS); do
  echo ""
  echo "${CYAN}Trial $i / $TRIALS${RESET}"
  rule

  START=$($DATE_CMD +%s%3N)
  FIRST_BYTE_TIME=""
  OUTPUT=""

  while IFS= read -r -n1 char; do
    OUTPUT+="${char:-$'\n'}"     # read gives nothing for a line break
    if [ -z "$FIRST_BYTE_TIME" ]; then
      FIRST_BYTE_TIME=$($DATE_CMD +%s%3N)
    fi
  done < <(OLLAMA_NUM_PREDICT="$TOKENS" ollama run "$MODEL" "$PROMPT")

  [ -n "$FIRST_BYTE_TIME" ] || die "No answer from ollama. Is it running, and is '$MODEL' installed?"

  END_TIME=$($DATE_CMD +%s%3N)

  LATENCY=$((FIRST_BYTE_TIME - START))
  TOTAL_TIME=$((END_TIME - START))
  TOKEN_COUNT=$(echo "$OUTPUT" | wc -w | tr -d ' ')

  if [ "$TOTAL_TIME" -gt 0 ]; then
    TPS=$(echo "scale=2; $TOKEN_COUNT / ($TOTAL_TIME / 1000)" | bc)
  else
    TPS=0
  fi

  echo "${BOLD}First-token latency:${RESET}  ${GREEN}${LATENCY} ms${RESET}"
  echo "${BOLD}Total time:${RESET}           ${TOTAL_TIME} ms"
  echo "${BOLD}Tokens (words):${RESET}       $TOKEN_COUNT"
  echo "${BOLD}Tokens/sec:${RESET}           ${YELLOW}${TPS} tok/s${RESET}"

  total_latency=$(echo "$total_latency + $LATENCY" | bc)
  total_tps=$(echo "$total_tps + $TPS" | bc)

  if [ -z "$min_tps" ] || (echo "$TPS < $min_tps" | bc -l | grep -q 1); then
    min_tps=$TPS
  fi
  if [ -z "$max_tps" ] || (echo "$TPS > $max_tps" | bc -l | grep -q 1); then
    max_tps=$TPS
  fi
done

# ---- Summary -------------------------------------------------
avg_latency=$(echo "scale=2; $total_latency / $TRIALS" | bc)
avg_tps=$(echo "scale=2; $total_tps / $TRIALS" | bc)

section "RESULTS"
echo "${BOLD}Trials run:${RESET}           $TRIALS"
echo "${BOLD}Avg first-token lag:${RESET}  ${GREEN}${avg_latency} ms${RESET}"
echo "${BOLD}Avg tokens/sec:${RESET}       ${YELLOW}${avg_tps} tok/s${RESET}"
echo "${BOLD}Min tokens/sec:${RESET}       ${CYAN}${min_tps} tok/s${RESET}"
echo "${BOLD}Max tokens/sec:${RESET}       ${CYAN}${max_tps} tok/s${RESET}"
rule
echo ""
