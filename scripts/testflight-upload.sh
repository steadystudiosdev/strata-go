#!/bin/zsh
# Archives the iPhone/iPad app in Release and uploads it to App Store Connect for TestFlight.
#
#   scripts/testflight-upload.sh --team <id>       archive, sign for App Store, upload
#   scripts/testflight-upload.sh --no-upload       archive and export an .ipa only (build/testflight/)
#
# Needs: a paid Apple Developer Program team (a free personal team can't upload), an app
# record in App Store Connect with your bundle id (Config/Local.xcconfig), Xcode signed in
# to that team's Apple ID (Xcode > Settings > Accounts), and the Mac unlocked (signing waits
# on the login keychain otherwise).
#
# Options: --team <id> (default: $SUBSTRATA_RELEASE_TEAM, else the last one used,
#          else DEVELOPMENT_TEAM in Config/Local.xcconfig), --build <number> (default: date and time, e.g.
#          20261207.1630, so every upload is newer than the last), --no-upload.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$PWD
SCHEME=SubstrataClient
OUT=$ROOT/build/testflight
mkdir -p "$OUT"

TEAM=${SUBSTRATA_RELEASE_TEAM:-}; BUILD_NUMBER=""; UPLOAD=1
while (( $# )); do
  case $1 in
    --team) TEAM=$2; shift 2;;
    --build) BUILD_NUMBER=$2; shift 2;;
    --no-upload) UPLOAD=0; shift;;
    *) echo "Unknown option $1" >&2; exit 2;;
  esac
done
[[ -n $TEAM || ! -f $OUT/team ]] || TEAM=$(<"$OUT/team")
source scripts/config.sh
[[ -n $TEAM ]] || TEAM=$(setting DEVELOPMENT_TEAM)
[[ -n $TEAM ]] || { echo "No team. Pass --team <id> (developer.apple.com/account, Membership details)." >&2; exit 1; }
print -r -- "$TEAM" > "$OUT/team"
[[ -n $BUILD_NUMBER ]] || BUILD_NUMBER=$(date +%Y%m%d.%H%M)
VERSION=$(awk -F'"' '/MARKETING_VERSION/ {print $2; exit}' project.yml)
COMMIT=$(git rev-parse --short HEAD)
ARCHIVE=$OUT/Substrata-$VERSION-$BUILD_NUMBER.xcarchive

say() { print -P "%F{cyan}==>%f $*"; }

say "xcodegen generate"
xcodegen generate --quiet

say "Archiving $VERSION ($BUILD_NUMBER) from $COMMIT, team $TEAM"
xcodebuild -project SubstrataClient.xcodeproj -scheme "$SCHEME" -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$ARCHIVE" \
  -allowProvisioningUpdates DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_STYLE=Automatic \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  archive > "$OUT/archive.log" 2>&1 || {
    grep -E 'error:' "$OUT/archive.log" | sort -u | head -40 >&2
    echo "Archive failed, full log in $OUT/archive.log" >&2; exit 1; }

DESTINATION=export; (( UPLOAD )) && DESTINATION=upload
cat > "$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$DESTINATION</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
PLIST

if (( UPLOAD )); then say "Uploading to App Store Connect"; else say "Exporting the .ipa"; fi
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$OUT/export-$BUILD_NUMBER" \
  -exportOptionsPlist "$OUT/ExportOptions.plist" -allowProvisioningUpdates \
  > "$OUT/export.log" 2>&1 || {
    grep -E 'error|Error' "$OUT/export.log" | sort -u | head -40 >&2
    echo "Export failed, full log in $OUT/export.log" >&2; exit 1; }

if (( UPLOAD )); then
  say "Uploaded $VERSION ($BUILD_NUMBER). It shows in App Store Connect > TestFlight after Apple's processing (usually 5-30 min)."
else
  say "Exported to $OUT/export-$BUILD_NUMBER"
fi
