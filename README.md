# ClaudeNook

A small notch app for macOS in the spirit of NotchNook, but Claude-flavoured. Hover over the notch for a
Claude chat. Little Claude, a pixel creature in Claude orange, lives at the top of your screen: he works
when Claude works and sleeps when nothing is going on.

> A personal project. Not made by or affiliated with Anthropic.

## What it does

**Hover the notch** and it drops open. The pill at the very top switches between:

- **Claude**: just a chat, with a model picker (Opus 5.5, Sonnet 5.5, Haiku 5.5, Fable 5.2). Replies
  stream in. Messages go through your installed Claude Code (`claude`), so your Claude plan covers them
  and no API key is needed. The chat can't touch your files.
- **Box**: the NotchNook-style widgets:
  - Calendar for today, plus your reminders (tick them off right there)
  - CPU, RAM and GPU with small graphs, plus battery
  - AirDrop: drag files onto the notch and drop them
  - Focus timer (25 min of focus with a 5 min break: Claude works with you, then naps)
  - "Ask about clipboard": opens the chat with your clipboard ready to send
  - Claude Code sessions: every running session, its project, its current tool and how long it's been at it

**The closed notch** shows a live activity while Claude is busy: a tiny Claude typing, the current tool
and a timer, or "Needs you" when Claude Code is waiting for permission. Volume and brightness changes show
a small bar, and plugging in the charger shows your battery level.

**Permission requests**: when Claude Code (in the terminal or in the Claude desktop app's Code tab) asks
to run a tool, the notch opens by itself and shows what it wants to do, with **Deny**, **Always allow**
(when Claude Code suggests a rule) and **Allow**, or "Answer in terminal" to answer there instead.
Unanswered requests go back to the terminal after 5 minutes. Needs the hooks (below).

**Little Claude** roams along the top of the screen:

| Where you are | Awake | Working | Asleep |
|---|---|---|---|
| Desktop (no windows) | Cruises on his hoverboard, or drops from the notch on a thread like a spider | Types on his laptop on the hoverboard | Naps on the hoverboard, or upside down on his thread |
| Normal app window | Walks along the bottom edge of the menu bar, jumps, waves, sits, looks around | Sits and types | Curls up on the edge |
| Fullscreen app | Walks along the border between the black strip and the app | Sits and types | Sleeps on the border |

"Working" means Claude is thinking anywhere: Claude Code (through hooks), the notch chat, or (as an
experiment) the Claude desktop app. He falls asleep after 45 seconds of quiet. You can change that in Settings.

## Install

You need macOS 14 or later. A MacBook with a notch is best; other Macs get a virtual notch at the top center.

1. Download `ClaudeNook.zip` from the latest successful run under **Actions → Build** (Artifacts), or
   build it yourself (below). Unzip it and move `ClaudeNook.app` to Applications.
2. The app is ad-hoc signed, so the first time, **right-click → Open** and confirm.
3. Have [Claude Code](https://docs.claude.com/en/docs/claude-code) installed and signed in. Run
   `claude` in Terminal once if you haven't.
4. Settings opens on first launch. Press **Test** next to "claude command" to check that it's found.
5. To make little Claude react to Claude Code, press **Install…** next to "Claude Code hooks". This
   adds a small hook to `~/.claude/settings.json` after showing you what it adds, and keeps a backup.
   Restart running Claude Code sessions afterwards. If Settings says "Outdated", press **Update…** to
   get approve / deny in the notch.

Optional:

- **Calendar & Reminders**: click "Connect Calendar" in the Box, or allow access in Settings.
- **Claude desktop app watching** (experimental): turn it on in Settings and allow Accessibility.
  ClaudeNook then looks for the app's Stop button to tell when it's generating. It can miss or misfire
  when the app's interface changes. macOS may ask for Accessibility again after each update, because the
  app is ad-hoc signed.

## Build from source

```bash
swift test
```

```bash
scripts/bundle.sh
```

`bundle.sh` builds a universal `dist/ClaudeNook.app` and `dist/ClaudeNook.zip`. For quick runs during
development, `swift run ClaudeNook` works too (it shows a Dock icon then).

## How it's put together

- `Sources/NookCore`: pure logic with no AppKit, unit-tested on macOS and Linux. It holds the activity
  tracker, hook event decoding, the Claude Code stream-json parser, screen context classification,
  little Claude's brain, hook-settings merging and a tiny HTTP reader.
- `Sources/ClaudeNook`: the app. It has the notch panel and its views, the chat (runs
  `claude --print --output-format stream-json`), the Box widgets, the mascot window and pixel sprites,
  the local hook server on `127.0.0.1:47823`, and the system monitors.

## Things to check after an update

1. Hover the notch: the chat opens. Switch to Box and back.
2. Send a message with each model.
3. With hooks installed, run `claude` and ask it something: Claude types in the notch and on screen.
   When it asks for permission, the notch opens with Allow / Deny and he waves with a "!". Try Allow,
   Deny, Always allow and "Answer in terminal", and Ctrl-C in the terminal while the notch asks (the
   request disappears).
4. Show the desktop, use a normal window, then a fullscreen app: hoverboard or spider, menu-bar walk,
   black-strip walk.
5. Wait about 45 seconds: he falls asleep.
6. Drag a file onto the notch: AirDrop opens.
7. Plug in the charger, and change the volume and brightness.
