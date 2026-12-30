#!/bin/zsh
# ==============================================================
# length.sh - Count the characters in a piece of text
# Edge Integrated - Edge Tools
#
# Usage:
#   ./length.sh                Asks for the text
#   ./length.sh "some text"
#
# Notes:
#   Counts characters, not bytes, so accented letters and emoji
#   are handled correctly. Reads one line when it asks for the
#   text.
#
# Changelog:
#   1.0 - First numbered version. House-style header and messages.
#         Backslashes and leading or trailing spaces in pasted
#         text are now counted
# ==============================================================

# ---- CONFIG --------------------------------------------------
SCRIPT_VERSION="1.0"
# --------------------------------------------------------------

# ---- Output --------------------------------------------------
GREEN=$'\033[0;32m'; RESET=$'\033[0m'
ok() { echo -E "${GREEN}[+]${RESET} $*"; }

# ---- Main ----------------------------------------------------
count_length() {
    # printf, because echo adds a newline. wc -m counts characters (UTF-8 aware).
    local length=$(printf "%s" "$1" | wc -m)
    echo "${length// /}"     # wc pads its result with spaces
}

if [ -z "$1" ]; then
    echo -n "Enter/Paste text: "
    IFS= read -r input_data
else
    input_data="$1"
fi
ok "Length: $(count_length "$input_data") characters"
