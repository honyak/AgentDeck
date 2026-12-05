#!/bin/zsh
# Builds AgentDeck.app into ./build.
#   --open     launch the build afterwards
#   --local-only  suppress usage endpoint requests when opening the app
#   --install  copy it to /Applications (replacing the old one) and launch it from there
# The version comes from ./VERSION, and the commit is stamped into Info.plist, so the
# installed app can always be matched to a commit (scripts/status.sh, AgentDeck --version).
set -euo pipefail
cd "$(dirname "$0")"
BUILD_ACTION=build
OPEN_ARGS=()
for arg in "$@"; do
  case "$arg" in
    --open) BUILD_ACTION=open ;;
    --install) BUILD_ACTION=install ;;
    --local-only) OPEN_ARGS=(--args --local-only) ;;
    *) echo "Unknown option: $arg" >&2; exit 1 ;;
  esac
done
VERSION=$(cat VERSION)
COMMIT=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
[[ -n "$(git status --porcelain 2>/dev/null)" ]] && COMMIT="$COMMIT+dirty"
BRANCH=$(git branch --show-current 2>/dev/null || echo "")
COMMITS=$(git rev-list --count HEAD 2>/dev/null || echo 1)
BUILT=$(date '+%Y-%m-%d %H:%M')
if [[ $BUILD_ACTION == install && ( $BRANCH != main || $COMMIT == *+dirty ) ]]; then
  echo "Note: installing $COMMIT from '${BRANCH:-detached}', not a clean build of main." >&2
fi
swift build -c release
APP=build/AgentDeck.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/AgentDeck "$APP/Contents/MacOS/AgentDeck"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>AgentDeck</string>
  <key>CFBundleDisplayName</key><string>AgentDeck</string>
  <key>CFBundleIdentifier</key><string>local.agentdeck</string>
  <key>CFBundleExecutable</key><string>AgentDeck</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$COMMITS</string>
  <key>AgentDeckCommit</key><string>$COMMIT</string>
  <key>AgentDeckBranch</key><string>$BRANCH</string>
  <key>AgentDeckBuiltAt</key><string>$BUILT</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSAppleEventsUsageDescription</key><string>AgentDeck talks to iTerm to send prompts and model changes to your agent sessions, and to open new ones.</string>
  <key>NSMicrophoneUsageDescription</key><string>AgentDeck listens only while you have switched on a prompt field's microphone, to type what you say.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>AgentDeck turns what you say into prompt text on this Mac. Your voice is not sent anywhere.</string>
</dict>
</plist>
PLIST
# Sign with a stable identity when there is one, so macOS keeps Microphone, Speech Recognition
# and iTerm automation permissions across rebuilds; an ad-hoc signature is a new app to it every
# time. AGENTDECK_SIGN_IDENTITY picks one; otherwise the first Apple Development certificate.
# The hardened runtime stops code being injected through DYLD_* variables and inheriting those
# permissions; the entitlements re-allow only Apple Events (iTerm) and the microphone (dictation).
IDENTITY=${AGENTDECK_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}')}
SIGN_ARGS=(--force --options runtime --entitlements Resources/AgentDeck.entitlements)
if [[ -n "$IDENTITY" ]] && codesign "${SIGN_ARGS[@]}" --sign "$IDENTITY" "$APP" >/dev/null 2>&1; then
  SIGNED="signed: $IDENTITY"
else
  codesign "${SIGN_ARGS[@]}" --sign - "$APP" >/dev/null 2>&1
  SIGNED="signed ad hoc"
fi
echo "Built $PWD/$APP  ($VERSION, $COMMIT, $SIGNED)"
case "$BUILD_ACTION" in
  open) open "$APP" "${OPEN_ARGS[@]}" ;;
  install)
    osascript -e 'tell application id "local.agentdeck" to quit' >/dev/null 2>&1 || true
    sleep 1
    rm -rf /Applications/AgentDeck.app
    ditto "$APP" /Applications/AgentDeck.app
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/AgentDeck.app
    touch /Applications/AgentDeck.app
    echo "Installed /Applications/AgentDeck.app"
    open /Applications/AgentDeck.app "${OPEN_ARGS[@]}" ;;
esac
