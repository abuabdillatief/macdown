# macdown

A lightweight, native macOS SwiftUI notch overlay app inspired by NotchNook — built with fluid spring morphing, multi-monitor support, **multi-session AI usage tracking**, **system-wide Now Playing media controls**, and documented Antigravity account/quota controls.

## Features

- **NotchNook-Style Fluid Multi-Monitor Notch**:
  - Automatically renders on **every connected display** (`NSScreen.screens`) and updates live when monitors are connected, disconnected, or rearranged.
  - Continuous `animatableData` Bezier notch ear morphing (flush on built-in notch MacBooks, floating Dynamic Island pill on external displays), instant hover peek, blur-scale transitions, tactile press-down feedback, and pointer pass-through outside the notch.
  - Two-finger horizontal swipe over an expanded notch skips tracks.
- **Multi-Session AI & Usage Tracking**:
  - **Antigravity (`agy` & `Antigravity.app`)**: Tracks **every concurrent session** simultaneously (e.g. `Neon`, `Hydrogen`, `Carbon`, `Argon`), showing each session's model badge, effort, workspace, context %, and tokens alongside shared account email, plan tier, and quota reset countdowns.
  - **Claude Code (`claude` & `Claude.app`)**: Model, effort, context %, multi-session list, and 5h / 7d rate-limit windows.
  - **Codex (`codex` & `Codex.app`)**: Model, context %, recent rollout sessions, and 5h / 7d rate-limit windows.
  - **Desktop AI Apps**: Detects running/frontmost state for `Antigravity.app`, `ChatGPT.app`, `Codex.app`, and `Claude.app` with 1-click Focus/Launch.
- **System-Wide Media Player**:
  - Detects playing audio/video across Apple Music, Spotify, Arc, Chrome, Safari, VLC, and any macOS Now Playing source via `MediaRemote`.
  - Shows album artwork, dominant-color ambient glow, animated compact equalizer bars, clickable source app badge, interactive draggable timeline scrubber, Play/Pause, Rewind `-10s`, Forward `+10s`, Previous, and Next.
- **Antigravity Quota & Account Controls** (documented paths only):
  - Low-quota alerts & optional macOS notifications.
  - One-click `useG1Credits` AI Credits fallback toggle in `~/.gemini/antigravity-cli/settings.json`.
  - Guided official account switching (`Antigravity.app` or Terminal `agy` with `/logout` copied to clipboard).
  - Non-destructive, reversible live `statusLine` v2 bridge scripts (per-`conversation_id` files + chaining any existing hook).

## Requirements

- macOS 14 (Sonoma) or later
- Swift 5.10+ (Xcode or Xcode Command Line Tools)

## Build & Run

```bash
cd /Users/macmini/Development/personal/macdown
chmod +x scripts/build_app.sh
./scripts/build_app.sh
open build/macdown.app
```

To install in `/Applications`:

```bash
cp -R build/macdown.app /Applications/macdown.app
open /Applications/macdown.app
```
