# AgyPet — Native macOS Desktop Companion for Google Antigravity

**English** | [简体中文](./README_zh.md)

A lightweight, native macOS (Swift + AppKit) desktop companion for **Google Antigravity**, inspired by Codex's desktop pet. It attaches to Antigravity's global Lifecycle Hooks (`~/.gemini/config/hooks.json`) to display live multi-conversation status bubbles, completion alerts, and interactive single-request approvals right on your desktop.

## Features
- **Native Transparent Floating Panel**: Borderless, non-activating, click-through empty space, cross-Space persistent, with dynamic height (shrinks tightly around the pet when idle and expands upward only when bubbles are active).
- **Codex Pet Spritesheet Compatible**: Automatically discovers and loads `pet.json` + `spritesheet.webp` (8×9 pixel-art grid with automatic non-empty frame detection and nearest-neighbor scaling) from `~/.codex/pets/*`.
- **Multi-Conversation Stacked Bubbles**:
  - Tracks multiple concurrent Antigravity conversations independently with distinct accent colors.
  - Fetches real conversation titles via Antigravity's local `ConversationService/GetConversation`.
  - Persistent thinking / working status with live elapsed timer; detects background tasks (`fullyIdle: false`) so it won't falsely report completion while tests are running.
  - Persists active cards across restarts (`/tmp/agy-pet-events/.sessions.json`).
- **Interactive Bubble Approval & Notifications**:
  - Supports in-bubble **Approve Once (`✓ 本次同意`) / Deny (`✕ 拒绝`)** via synchronous `PreToolUse` hooks (with automatic `force_ask` fail-safe if `AgyPet` is closed).
  - Clicking a card activates and brings `Antigravity.app` to the foreground.
- **Minimal Menu Bar Control**: Clean monochrome template fox icon in the macOS menu bar to toggle visibility, wander mode, sound, scale (`Small / Medium / Large / XL`), bubble auth, and pet models.

## Requirements
- macOS 13+ with Xcode Command Line Tools (`swiftc`)
- Google Antigravity desktop app
- At least one pet asset folder under `~/.codex/pets/<pet-name>/` containing `pet.json` and `spritesheet.webp` (e.g., `~/.codex/pets/miyabi-2/`).

## Quick Start
```bash
git clone https://github.com/z007-jj/agy-pet.git
cd agy-pet

# 1. Build AgyPet.app and agy-pet-hook
./build.sh

# 2. Register global Antigravity lifecycle hooks (~/.gemini/config/hooks.json)
python3 ./install_hooks.py

# 3. Launch (and optionally install macOS login autostart via LaunchAgent)
./install_autostart.sh
```

Or launch once without autostart:
```bash
open ./dist/AgyPet.app
```

## Manual Test Notification
```bash
./dist/agy-pet-hook --notify "Build completed!"
```

## Uninstall Autostart
```bash
launchctl bootout gui/$(id -u)/com.agy.pet && rm ~/Library/LaunchAgents/com.agy.pet.plist
```

## License
MIT
