#!/usr/bin/env bash
# CI only: installs this build as version 0.0.1 and checks that it updates itself to the latest release.
set -euo pipefail
cd "$(dirname "$0")/.."
APP=/Applications/ClaudeNook.app
PLIST="$APP/Contents/Info.plist"
LOG="$(mktemp)"
version() { /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST" 2>/dev/null || true; }

rm -rf "$APP"
ditto dist/ClaudeNook.app "$APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString 0.0.1" "$PLIST"
codesign --force --deep --sign - "$APP"
defaults write app.claudenook.ClaudeNook didWelcome -bool true
defaults delete app.claudenook.ClaudeNook autoUpdate 2>/dev/null || true

open --stderr "$LOG" "$APP"
sleep 3
OLD_PID="$(pgrep -x ClaudeNook)"

RESULT=1
for _ in $(seq 45); do
  NEW_PID="$(pgrep -x ClaudeNook || true)"
  if [[ "$(version)" != "0.0.1" && -n "$NEW_PID" && "$NEW_PID" != "$OLD_PID" ]]; then RESULT=0; break; fi
  sleep 2
done
echo "Version now: $(version), pid $OLD_PID -> ${NEW_PID:-none}"
if [[ $RESULT == 0 ]]; then
  codesign --verify --deep --strict "$APP" && echo "SELF-UPDATE OK"
else
  echo "SELF-UPDATE FAILED"; cat "$LOG"
fi
pkill -x ClaudeNook || true
rm -rf "$APP"
exit $RESULT
