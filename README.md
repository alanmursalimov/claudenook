# ClaudeNook

A Claude-flavoured notch app for macOS. Hover over the notch for a Claude chat, keep your calendar and
system stats one swipe away, and approve Claude Code's tool requests right in the notch. Little Claude, a
pixel creature in Claude orange, lives at the top of your screen: he works when Claude works and sleeps
when nothing is going on.

[image description: the notch open on a MacBook, showing the Claude chat with a reply and little Claude typing next to it]

> A personal project. Not made by or affiliated with Anthropic.

**[⬇ Download the latest ClaudeNook.dmg](https://github.com/alanmursalimov/claudenook/releases/latest)** · macOS 14 or later

## Features

### Chat in the notch

Hover the notch for a peek, click it to open. The pill at the top switches between **Claude** and **Box**.

- **Chat or Code**: *Chat* is claude.ai inside the notch, with your saved memories and projects.
  *Code* runs your installed Claude Code (`claude`), so your Claude plan covers it and no API key is needed.
- **Model picker** (Opus 5.6, Sonnet 5.6, Haiku 5.5, Fable 5.2) and an **effort picker** (Default, Low,
  Medium, High, Extra high, Max).
- **+ menu**: share your screen, select an area, add a file, paste an image, or run one of your skills.
- A copy button under every reply.

[image description: the chat header with the Chat/Code switch, the effort menu open and the model picker]

### Approve tools in the notch

When Claude Code asks to run a tool, the notch opens by itself and shows what it wants to do. This
works from the terminal, the Claude desktop app's Code tab, and the notch chat itself. You get
**Deny**, **Always allow** (when Claude Code suggests a rule) and **Allow**, or "Answer in Claude Code".
Plans can be approved the same way, and when Claude asks a multiple-choice question you pick the answer in
the notch.

[image description: the notch open with "Allow Bash?", the command, and the Deny / Always allow / Allow buttons]

### Box

- **Calendar**: this week with clickable days. Swipe with two fingers to change weeks. Click the month to
  jump to any month and year. Events and reminders expand on hover. Shows Apple Calendar, Google
  Calendar, or both.
- **System**: CPU, RAM and GPU with small graphs, plus battery.
- **AirDrop**: drag files onto the notch and drop them. The notch opens on its own while you drag.
- **Now playing**: Spotify or Apple Music with artwork, progress and play / pause / skip. macOS asks once
  whether ClaudeNook may control the player.
- **Weather** for a city you type in, a **quick note**, a **world clock**, **favourite apps** and your
  **clipboard history** (kept in memory only; password managers' entries are skipped).
- Focus timer, "Ask about clipboard", and a list of running Claude Code sessions.

**Make it yours**: press **Customize** under the cards, click a card to swap it, ✕ to remove it or + to add
one. There are three columns with up to three widgets each; Calendar and System take a whole column. The same
choices, plus the weather city, clock cities and favourite apps, are under **Box** in Settings.

[image description: the Box tab with the week calendar, events, and the CPU/RAM/GPU graphs]

### Little Claude

| Where you are | Awake | Working | Asleep |
|---|---|---|---|
| Desktop (no windows) | Cruises on his hoverboard, or hangs from the notch like a spider | Types on his laptop on the hoverboard | Naps on the hoverboard or on his thread |
| Normal app windows | Walks along the menu bar edge, hops between window tops, peers into windows, sometimes swings on a web | Runs to the right of the notch and types with both hands | Curls up on the edge or on a window |
| Fullscreen app | Walks along the edge of the black strip | Sits and types | Sleeps on the edge |

His eyes follow your cursor, he watches the chat while you type, and he waves with a "!" when Claude
needs your permission. While you play a game he puts on a headset and watches. He keeps working while
Claude Code still has background tasks or subagents running.
"Working" means Claude is thinking anywhere: Claude Code (through hooks), the notch chat, or (as an
experiment) the Claude desktop app.

[image description: little Claude on his hoverboard on the desktop]
[image description: little Claude hanging from the notch on a thread]
[image description: little Claude walking along the menu bar edge above a window]

The closed notch shows a live activity while Claude works, plus volume, brightness and battery bars.

## Install

1. Download **ClaudeNook.dmg** from [Releases](https://github.com/alanmursalimov/claudenook/releases/latest), open it and drag ClaudeNook into
   Applications.
2. The app is ad-hoc signed, not notarized. The first time, **right-click → Open** and confirm. If
   macOS still refuses, go to System Settings → Privacy & Security and click **Open Anyway**.
3. Have [Claude Code](https://docs.claude.com/en/docs/claude-code) installed and signed in. Run
   `claude` in Terminal once if you haven't.
4. Settings opens on first launch. Press **Test** next to "claude command" to check that it's found.
5. Press **Install…** next to "Claude Code hooks", so little Claude reacts to Claude Code and approvals
   show in the notch. This adds a small hook to `~/.claude/settings.json`, after showing you what it
   adds, and keeps a backup. Restart running Claude Code sessions afterwards. If Settings says
   "Outdated", press **Update…** (ClaudeNook also offers this at launch), then restart your Claude Code
   sessions, both in the terminal and in the Claude app. Otherwise their permission requests don't reach the notch.

[image description: the Settings window]

After that, ClaudeNook updates itself: it looks for a new release every few hours and installs it when
Claude is idle, the notch and Settings are closed and the Code chat is empty. Turn that off, or update by
hand, under **Updates** in Settings. The app is ad-hoc signed, so macOS may ask for its permissions again
after an update. If Accessibility looks on but doesn't work, remove ClaudeNook from the list and add it again.

### Optional

- **Calendar & Reminders**: click "Connect Calendar" in the Box, or allow access in Settings.
- **Google Calendar**: uses your own read-only OAuth client.
  1. In [Google Cloud Console](https://console.cloud.google.com/apis/credentials), enable the Google Calendar API.
  2. Set up the consent screen and add yourself as a test user.
  3. Create an OAuth client ID of type *Desktop app*.
  4. Paste its ID and secret into Settings and press **Sign in with Google**. The secret and the sign-in stay in your Keychain.
- **Claude desktop app watching** (experimental): turn it on in Settings and allow Accessibility.
  Accessibility also helps little Claude tell when an app is fullscreen.
- **Menu bar icon**: can be hidden in Settings.

## Build from source

```bash
swift test
```

```bash
scripts/bundle.sh
```

`bundle.sh` builds a universal `dist/ClaudeNook.app`, `dist/ClaudeNook.zip` and `dist/ClaudeNook.dmg`.
For quick runs during development, `swift run ClaudeNook` works too (it shows a Dock icon then).

To publish a release, push a tag like `v0.2.0`, or push a commit whose message contains `[release]`; the version then comes from `VERSION` in `scripts/bundle.sh`. CI builds the app and attaches the .dmg to a GitHub Release.

## How it's put together

- `Sources/NookCore`: pure logic with no AppKit, unit-tested on macOS and Linux. It holds the activity
  tracker, hook event decoding, the Claude Code stream-json parser, screen context classification,
  little Claude's brain, hook-settings merging, permission replies, Google Calendar helpers and a tiny
  HTTP reader.
- `Sources/ClaudeNook`: the app. It has the notch panel and its views, the chat (claude.ai in a web
  view, or `claude --print --output-format stream-json`), the Box widgets, the mascot window and pixel
  sprites, the local hook server on `127.0.0.1:47823`, and the system monitors.

## Privacy

Everything runs on your Mac. With automatic updates on, ClaudeNook asks GitHub for its latest release; it sends nothing about you.
The hook server listens only on `127.0.0.1`. Chat goes through your own
Claude Code or claude.ai session. Google Calendar access is read-only and its tokens stay in your Keychain.
The Weather widget sends the city you search for, then its rounded coordinates, to
[Open-Meteo](https://open-meteo.com); nothing before you pick a city.
Now playing loads the cover from Spotify's servers.
