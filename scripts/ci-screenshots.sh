#!/usr/bin/env bash
# CI only: launches the built app on the runner and takes screenshots of the closed and open notch.
set -uo pipefail
cd "$(dirname "$0")/.."
mkdir -p dist/screens
defaults write app.claudenook.ClaudeNook didWelcome -bool true
defaults write app.claudenook.ClaudeNook mascotSize -float 3
defaults write app.claudenook.ClaudeNook autoUpdate -bool false

cat > /tmp/mouse.swift <<'SWIFT'
import CoreGraphics
let args = CommandLine.arguments
let point = CGPoint(x: Double(args[1])!, y: Double(args[2])!)
CGWarpMouseCursorPosition(point)
CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
if args.count > 3 && args[3] == "click" {
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
}
SWIFT
swiftc -O /tmp/mouse.swift -o /tmp/mouse

WIDTH=$(swift -e 'import AppKit; print(Int(NSScreen.main!.frame.width))' 2>/dev/null || echo 1920)
MID=$((WIDTH / 2))

/tmp/mouse 50 600
open dist/ClaudeNook.app
sleep 6
screencapture -x dist/screens/1-desktop.png

# Hover: the notch only peeks.
/tmp/mouse "$MID" 4
sleep 1.5
screencapture -x dist/screens/2-peek.png

# Click: it opens; little Claude runs over to watch the chat.
/tmp/mouse "$MID" 12 click
sleep 4
screencapture -x dist/screens/3-chat-open.png

# The + menu next to the send button (bottom right of the 480x330 chat panel).
/tmp/mouse $((MID + 169)) 301 click
sleep 1.5
screencapture -x dist/screens/3b-plus-menu.png

# The effort menu, left of the model menu in the chat header (about 47 pt from the top, the
# header's right end is 218 pt right of the middle). First a click in the empty chat closes the + menu.
/tmp/mouse "$MID" 160 click
sleep 1
/tmp/mouse $((MID + 98)) 47 click
sleep 1.5
screencapture -x dist/screens/3c-effort-menu.png

defaults write app.claudenook.ClaudeNook nookMode box
# A menu may still be open, which would hold up a polite quit.
pkill -x ClaudeNook
sleep 1
/tmp/mouse 50 600
open dist/ClaudeNook.app
sleep 4
/tmp/mouse "$MID" 4
sleep 1
/tmp/mouse "$MID" 12 click
sleep 3
screencapture -x dist/screens/4-box-open.png

# Click the month in the calendar card: the month/year picker.
/tmp/mouse $((MID - 250)) 55 click
sleep 1
screencapture -x dist/screens/4b-month-picker.png

# A small window at the top left: he walks on it and takes the hoverboard elsewhere.
/tmp/mouse 50 600
osascript -e 'tell application "TextEdit" to activate' \
          -e 'tell application "TextEdit" to make new document' \
          -e 'tell application "TextEdit" to set bounds of front window to {60, 25, 560, 420}' 2>/dev/null
sleep 4
screencapture -x dist/screens/5-small-window.png
sleep 3
screencapture -x dist/screens/6-small-window-later.png

# Fake a Claude Code session through the hook endpoint: he should go to the right of the notch.
curl -s -m 2 -X POST --data '{"hook_event_name":"UserPromptSubmit","session_id":"ci","cwd":"/tmp/demo"}' http://127.0.0.1:47823/hook
curl -s -m 2 -X POST --data '{"hook_event_name":"PreToolUse","session_id":"ci","cwd":"/tmp/demo","tool_name":"Bash"}' http://127.0.0.1:47823/hook
sleep 6
screencapture -x dist/screens/7-working.png
curl -s -m 2 -X POST --data '{"hook_event_name":"Notification","session_id":"ci","cwd":"/tmp/demo","message":"Claude needs your permission to use Bash"}' http://127.0.0.1:47823/hook
sleep 2
screencapture -x dist/screens/8-needs-permission.png

# A permission request through the hook endpoint: the notch opens with Deny / Allow.
curl -s -m 20 -X POST --data '{"hook_event_name":"PermissionRequest","session_id":"ci","cwd":"/tmp/demo","tool_name":"Bash","tool_input":{"command":"rm -rf build && swift build -c release","description":"Clean and rebuild"},"permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"swift build:*"}],"behavior":"allow","destination":"localSettings"}]}' http://127.0.0.1:47823/permission > /tmp/permission-answer.txt &
sleep 3
screencapture -x dist/screens/9-permission.png
pkill -x ClaudeNook || true
ls -la dist/screens

# The artifact host may not be reachable from every machine that reads these runs, so also put each
# screenshot into the log as base64.
for f in dist/screens/*.png; do
  echo "=====BEGIN $(basename "$f")====="
  base64 -i "$f" | fold -w 1000
  echo "=====END $(basename "$f")====="
done
