#!/bin/zsh
# Plays a promo shot on a cable-connected iPhone with the app already installed, for recording
# its screen. The camera moves by itself; see SubstrataClient/Film/FilmScript.swift for the
# steps. Prints when each clip starts and ends, in seconds since 1970, to find it in the
# recording.
#
#   scripts/film.sh scripts/film/15-joblank.txt
#   scripts/film.sh -s "settle; fly on; stick 1; wait 8"     a script given here
#
# Options: --device <udid|name> (default: the first connected one).
set -euo pipefail
BUNDLE_ID=$(cd "$(dirname "$0")/.." && source scripts/config.sh && setting APP_BUNDLE_ID)
DEVICE=""; SCRIPT=""
while (( $# )); do
  case $1 in
    --device) DEVICE=$2; shift 2;;
    -s) SCRIPT=$2; shift 2;;
    -h|--help) sed -n '2,11p' "$0"; exit 0;;
    *) SCRIPT=$(<"$1"); shift;;
  esac
done
[[ -n $SCRIPT ]] || { echo "Which shot? See scripts/film/." >&2; exit 2; }

if [[ -z $DEVICE ]]; then
  LIST=$(mktemp)
  xcrun devicectl list devices --json-output "$LIST" >/dev/null 2>&1
  DEVICE=$(python3 -I - "$LIST" <<'EOF'
import json, sys
for d in json.load(open(sys.argv[1]))["result"]["devices"]:
    hw, conn = d.get("hardwareProperties", {}), d.get("connectionProperties", {})
    if hw.get("reality") == "physical" and conn.get("tunnelState") != "unavailable" and hw.get("udid"):
        print(hw["udid"]); break
EOF
)
  rm -f "$LIST"
  [[ -n $DEVICE ]] || { echo "No connected iPhone. Plug it in, unlock it and trust this Mac." >&2; exit 1; }
fi

# The app stays open after the shot; only the console is let go.
LOG=$(mktemp)
xcrun devicectl device process launch --device "$DEVICE" --terminate-existing --console "$BUNDLE_ID" -- \
  -SubstrataFilm "$SCRIPT" > "$LOG" 2>&1 &
CONSOLE_PID=$!
trap 'kill $CONSOLE_PID 2>/dev/null || true; rm -f "$LOG"' EXIT
shown=0
while true; do
  running=1; kill -0 $CONSOLE_PID 2>/dev/null || running=0
  lines=$(grep -F '[film]' "$LOG" || true)
  count=$(print -r -- "$lines" | grep -c . || true)
  if (( count > shown )); then print -r -- "$lines" | tail -n $(( count - shown )); shown=$count; fi
  [[ $lines != *' done'* && $lines != *'film script:'* ]] || break
  if (( ! running )); then cat "$LOG" >&2; echo "The app quit, or didn't start. Is the phone unlocked?" >&2; exit 1; fi
  sleep 1
done
