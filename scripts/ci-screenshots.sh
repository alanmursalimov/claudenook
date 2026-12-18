#!/usr/bin/env bash
# CI only: launches the built app on the runner and takes screenshots of the closed and open notch.
set -uo pipefail
cd "$(dirname "$0")/.."
mkdir -p dist/screens
defaults write app.claudenook.ClaudeNook didWelcome -bool true
defaults write app.claudenook.ClaudeNook mascotSize -float 3

cat > /tmp/mouse.swift <<'SWIFT'
import CoreGraphics
let args = CommandLine.arguments
let point = CGPoint(x: Double(args[1])!, y: Double(args[2])!)
CGWarpMouseCursorPosition(point)
CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
SWIFT
swiftc -O /tmp/mouse.swift -o /tmp/mouse

WIDTH=$(swift -e 'import AppKit; print(Int(NSScreen.main!.frame.width))' 2>/dev/null || echo 1920)
MID=$((WIDTH / 2))

/tmp/mouse 50 600
open dist/ClaudeNook.app
sleep 6
screencapture -x dist/screens/1-desktop.png
sleep 2
screencapture -x dist/screens/2-desktop-later.png

/tmp/mouse "$MID" 4
sleep 2
screencapture -x dist/screens/3-chat-open.png

defaults write app.claudenook.ClaudeNook nookMode box
osascript -e 'tell application "ClaudeNook" to quit' 2>/dev/null || pkill -x ClaudeNook
sleep 1
/tmp/mouse 50 600
open dist/ClaudeNook.app
sleep 4
/tmp/mouse "$MID" 4
sleep 3
screencapture -x dist/screens/4-box-open.png

# A normal window so he walks on the menu bar edge.
/tmp/mouse 50 600
open -a TextEdit
sleep 4
screencapture -x dist/screens/5-windowed.png
sleep 1.5
screencapture -x dist/screens/6-windowed-later.png

# Fake a Claude Code session through the hook endpoint.
curl -s -m 2 -X POST --data '{"hook_event_name":"UserPromptSubmit","session_id":"ci","cwd":"/tmp/demo"}' http://127.0.0.1:47823/hook
curl -s -m 2 -X POST --data '{"hook_event_name":"PreToolUse","session_id":"ci","cwd":"/tmp/demo","tool_name":"Bash"}' http://127.0.0.1:47823/hook
sleep 2
screencapture -x dist/screens/7-working.png
curl -s -m 2 -X POST --data '{"hook_event_name":"Notification","session_id":"ci","cwd":"/tmp/demo","message":"Claude needs your permission to use Bash"}' http://127.0.0.1:47823/hook
sleep 2
screencapture -x dist/screens/8-needs-permission.png
pkill -x ClaudeNook || true
ls -la dist/screens

# The artifact host may not be reachable from every machine that reads these runs, so also put the
# top strip of each screenshot (where everything happens) into the log as base64.
for f in dist/screens/*.png; do
  W=$(sips -g pixelWidth "$f" | awk '/pixelWidth/ {print $2}')
  H=$(sips -g pixelHeight "$f" | awk '/pixelHeight/ {print $2}')
  CROP_H=$(( H < 460 ? H : 460 ))
  sips -c "$CROP_H" "$W" --cropOffset 0 0 "$f" --out "/tmp/top.png" >/dev/null
  echo "=====BEGIN $(basename "$f")====="
  base64 -i /tmp/top.png | fold -w 1000
  echo "=====END $(basename "$f")====="
done
