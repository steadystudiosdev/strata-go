#!/bin/zsh
# Builds the Release app, installs it on a cable-connected iPhone or iPad, runs the 3D view
# benchmark (see SubstrataClient/Benchmark/Benchmark.swift) and pulls back its JSON report.
# With --profile it also records a Time Profiler trace of the measured stretch and prints the
# heaviest functions.
#
#   scripts/device-bench.sh                       build, install, run, print the report
#   scripts/device-bench.sh --profile             the same, plus a Time Profiler trace
#   scripts/device-bench.sh --skip-build          rerun the app that is already installed
#   scripts/device-bench.sh -- -SubstrataBenchShadows NO -SubstrataBenchObjects 800
#                                                 anything after -- goes to the app
#   scripts/device-bench.sh --skip-build -- -SubstrataSunLux 4000 -SubstrataSkyStopsDown 3
#                                                 try other sun and sky light levels
#   scripts/device-bench.sh --skip-build -- -SubstrataGroundBounce 0.5 -SubstrataEmissionGain 2
#                                                 light bounced up from the ground (0 is none, 2 the
#                                                 default) and how strong a glow is (default 5)
#   scripts/device-bench.sh --skip-build -- -SubstrataTerrain NO -SubstrataClouds NO
#                                                 flat ground and a plain sky, to see what the hills,
#                                                 water and clouds cost
#   scripts/device-bench.sh --skip-build -- -SubstrataCameraYaw 158
#                                                 start facing another way (degrees; about 158 should look
#                                                 from the plaza towards the McDonald's)
#   scripts/device-bench.sh --skip-build -- -SubstrataEmission NO
#                                                 also -SubstrataGloss NO, -SubstrataMips NO:
#                                                 take one part of the materials' look away
#   scripts/device-bench.sh --skip-build -- -SubstrataAnimation NO
#                                                 leave scripted objects still
#   scripts/device-bench.sh --skip-build -- -SubstrataBenchFly 20
#                                                 after the orbit, fly for 20 s as a player would: 40 m
#                                                 up (-SubstrataBenchFlyHeight), at 20 m/s
#                                                 (-SubstrataBenchFlySpeed; 0 = flat out), one circle
#                                                 in 40 s (-SubstrataBenchFlyTurn; 0 = straight)
#
# Options: --device <udid|name> (default: the first connected physical device),
#          --team <id> (default: $SUBSTRATA_TEAM, else the team in the current .xcodeproj,
#          else DEVELOPMENT_TEAM in Config/Local.xcconfig, else the last one used), --out <dir> (default build/bench/<run id>),
#          --label <text> (default: the git commit), --timeout <seconds> (default 300).
#
# Results: <out>/report.json, <out>/console.log, and with --profile <out>/time-profile.trace,
# <out>/time-profile.xml and <out>/profile-summary.txt.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$PWD
source scripts/config.sh
BUNDLE_ID=$(setting APP_BUNDLE_ID)
SCHEME='SubstrataClient (Release)'
DERIVED=$ROOT/build/DerivedData
APP=$DERIVED/Build/Products/Release-iphoneos/SubstrataClient.app

DEVICE=""; TEAM=${SUBSTRATA_TEAM:-}; OUT=""; LABEL=""; TIMEOUT=300
BUILD=1; PROFILE=0; APP_ARGS=()
while (( $# )); do
  case $1 in
    --device) DEVICE=$2; shift 2;;
    --team) TEAM=$2; shift 2;;
    --out) OUT=$2; shift 2;;
    --label) LABEL=$2; shift 2;;
    --timeout) TIMEOUT=$2; shift 2;;
    --skip-build) BUILD=0; shift;;
    --profile) PROFILE=1; shift;;
    --) shift; APP_ARGS=("$@"); break;;
    -h|--help) sed -n '2,22p' "$0"; exit 0;;
    *) echo "Unknown option $1" >&2; exit 2;;
  esac
done

say() { print -P "%B==> $*%b"; }

RUN_ID=$(date +%Y%m%d-%H%M%S)
OUT=${OUT:-$ROOT/build/bench/$RUN_ID}
mkdir -p "$OUT"
[[ -n $LABEL ]] || LABEL="$(git rev-parse --abbrev-ref HEAD)@$(git rev-parse --short HEAD)$(git diff --quiet || echo '+dirty')"

# The device: the first connected physical one unless named.
if [[ -z $DEVICE ]]; then
  xcrun devicectl list devices --json-output "$OUT/devices.json" >/dev/null 2>&1
  DEVICE=$(python3 -I - "$OUT/devices.json" <<'EOF'
import json, sys
devices = json.load(open(sys.argv[1]))["result"]["devices"]
for d in devices:
    hw, conn = d.get("hardwareProperties", {}), d.get("connectionProperties", {})
    if hw.get("reality") == "physical" and conn.get("tunnelState") != "unavailable" and hw.get("udid"):
        print(hw["udid"]); break
EOF
)
  [[ -n $DEVICE ]] || { echo "No connected iPhone or iPad. Plug one in, unlock it and trust this Mac." >&2; exit 1; }
fi
say "Device $DEVICE, run $RUN_ID ($LABEL)"

if (( BUILD )); then
  # The .xcodeproj is generated and gitignored, so the signing team lives outside the repo.
  if [[ -z $TEAM && -f SubstrataClient.xcodeproj/project.pbxproj ]]; then
    TEAM=$(grep -m1 -o 'DEVELOPMENT_TEAM = [A-Z0-9]*' SubstrataClient.xcodeproj/project.pbxproj | awk '{print $3}' || true)
  fi
  [[ -n $TEAM ]] || TEAM=$(setting DEVELOPMENT_TEAM)
  [[ -n $TEAM || ! -f build/bench/team ]] || TEAM=$(<build/bench/team)
  [[ -n $TEAM ]] || { echo "No signing team. Pass --team <id> or set SUBSTRATA_TEAM." >&2; exit 1; }
  mkdir -p build/bench && print -r -- "$TEAM" > build/bench/team

  say "xcodegen generate"
  xcodegen generate --quiet
  say "Building $SCHEME (team $TEAM)"
  build() {
    xcodebuild -project SubstrataClient.xcodeproj -scheme "$SCHEME" -configuration Release \
      -destination "platform=iOS,id=$DEVICE" -derivedDataPath "$DERIVED" \
      -allowProvisioningUpdates DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_STYLE=Automatic \
      build > "$OUT/build.log" 2>&1
  }
  # The first build after a clean sometimes fails with no error message; a second try passes.
  if ! build; then
    say "Build failed, trying once more"
    if ! build; then
      grep -E 'error:' "$OUT/build.log" | sort -u | head -40 >&2
      echo "Build failed, full log in $OUT/build.log" >&2
      exit 1
    fi
  fi
fi

[[ -d $APP ]] || { echo "No built app at $APP. Run without --skip-build." >&2; exit 1; }
if (( BUILD )); then
  say "Installing"
  xcrun devicectl device install app --device "$DEVICE" "$APP" > "$OUT/install.log" 2>&1 \
    || { cat "$OUT/install.log" >&2; echo "Install failed. Is the phone unlocked?" >&2; exit 1; }
fi

fetch() { # fetch <file in Documents> <destination>
  xcrun devicectl device copy from --device "$DEVICE" --domain-type appDataContainer \
    --domain-identifier "$BUNDLE_ID" --source "Documents/$1" --destination "$2" >/dev/null 2>&1
}

say "Launching the benchmark"
xcrun devicectl device process launch --device "$DEVICE" --terminate-existing --console "$BUNDLE_ID" -- \
  -SubstrataBench YES -SubstrataBenchRunID "$RUN_ID" -SubstrataBenchLabel "$LABEL" "${APP_ARGS[@]}" \
  > "$OUT/console.log" 2>&1 &
CONSOLE_PID=$!
trap 'kill $CONSOLE_PID 2>/dev/null || true' EXIT

# Wait for the measured stretch to start, then (with --profile) record it.
deadline=$(( SECONDS + TIMEOUT ))
until fetch "bench-$RUN_ID.measuring" "$OUT/measuring"; do
  if (( SECONDS > deadline )); then echo "Timed out waiting for the 3D view to load. See $OUT/console.log" >&2; exit 1; fi
  if ! kill -0 $CONSOLE_PID 2>/dev/null; then echo "The app quit early. See $OUT/console.log" >&2; exit 1; fi
  sleep 2
done
grep '\[bench\]' "$OUT/console.log" | tail -1 || true

if (( PROFILE )); then
  say "Recording Time Profiler"
  # The still and orbit stretches last 30 s by default; leave a little at the end.
  # xctrace often can't find the app by name, so look up its pid.
  app_pid() {
    xcrun devicectl device info processes --device "$DEVICE" --json-output "$OUT/processes.json" >/dev/null 2>&1
    python3 -I -c 'import json, sys
for p in json.load(open(sys.argv[1]))["result"]["runningProcesses"]:
    if "/SubstrataClient.app/" in p.get("executable", ""): print(p["processIdentifier"]); break' "$OUT/processes.json"
  }
  recorded=0
  for attempt in 1 2 3; do
    TARGET=$(app_pid || true)
    if xcrun xctrace record --template 'Time Profiler' --device "$DEVICE" --attach "${TARGET:-SubstrataClient}" \
        --time-limit 25s --output "$OUT/time-profile.trace" --no-prompt >> "$OUT/xctrace.log" 2>&1; then
      recorded=1; break
    fi
    sleep 1
  done
  (( recorded )) || { echo "xctrace failed, see $OUT/xctrace.log" >&2; PROFILE=0; }
fi

until fetch "bench-$RUN_ID.json" "$OUT/report.json"; do
  if (( SECONDS > deadline )); then echo "Timed out waiting for the report. See $OUT/console.log" >&2; exit 1; fi
  sleep 2
done

fetch "bench-$RUN_ID.objects.tsv" "$OUT/objects.tsv" && say "Object table ($OUT/objects.tsv)" || true
fetch "bench-$RUN_ID.nearby.tsv" "$OUT/nearby.tsv" && say "Nearby objects, shown or not ($OUT/nearby.tsv)" || true

# What the server says about terrain, water and fog, and the terrain's own files.
if fetch "bench-$RUN_ID.world.txt" "$OUT/world.txt"; then
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    grep -q '^files done' "$OUT/world.txt" && break
    sleep 3
    fetch "bench-$RUN_ID.world.txt" "$OUT/world.txt" || break
  done
  mkdir -p "$OUT/terrain"
  sed -n 's/^file \(terrain-[^ ]*\) .*/\1/p' "$OUT/world.txt" | while read -r name; do
    fetch "bench-$RUN_ID.$name" "$OUT/terrain/$name" || true
  done
  say "World settings ($OUT/world.txt), terrain files ($OUT/terrain)"
fi

say "Report ($OUT/report.json)"
python3 -I "$ROOT/scripts/bench-summary.py" "$OUT/report.json" | tee "$OUT/summary.txt"

if (( PROFILE )); then
  say "Exporting the trace"
  # Name the app's own functions from its dSYM (and the system's from Xcode's device symbols),
  # so the summary isn't just addresses.
  DSYM=$DERIVED/Build/Products/Release-iphoneos/SubstrataClient.app.dSYM
  if [[ -d $DSYM ]]; then
    xcrun xctrace symbolicate --input "$OUT/time-profile.trace" --dsym "$DSYM" >> "$OUT/xctrace.log" 2>&1 \
      || echo "Couldn't symbolicate the trace, see $OUT/xctrace.log" >&2
  else
    echo "No dSYM at $DSYM, so the app's own functions show as addresses" >&2
  fi
  xcrun xctrace export --input "$OUT/time-profile.trace" \
    --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]' > "$OUT/time-profile.xml"
  python3 -I "$ROOT/scripts/trace-summary.py" "$OUT/time-profile.xml" | tee "$OUT/profile-summary.txt"
fi
say "Done: $OUT"
