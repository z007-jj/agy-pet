# AgyPet — Cross-Platform Desktop Companion for Google Antigravity

[中文文档](README_zh.md)

A lightweight desktop companion for **Google Antigravity** supporting both **macOS** (native Swift + AppKit) and **Windows** (PySide6 + Win32), inspired by Codex's desktop pet. It attaches to Antigravity's global Lifecycle Hooks (`~/.gemini/config/hooks.json`) to display live multi-conversation status bubbles, completion alerts, and interactive single-request approvals right on your desktop.

## Features
- **Transparent Floating Panel**: Borderless, non-activating, click-through empty space, always-on-top, with dynamic height (shrinks tightly around the pet when idle and expands upward only when bubbles are active).
- **Codex Pet Spritesheet Compatible**: Automatically discovers and loads `pet.json` + `spritesheet.webp` (8×9 pixel-art grid with automatic non-empty frame detection and nearest-neighbor scaling) from `~/.codex/pets/*`.
- **Multi-Conversation Stacked Bubbles**:
  - Tracks multiple concurrent Antigravity conversations independently with distinct accent colors.
  - Fetches real conversation titles via Antigravity's local `ConversationService/GetConversation`.
  - Persistent thinking / working status with live elapsed timer; detects background tasks (`fullyIdle: false`) so it won't falsely report completion while tests are running.
  - Persists active cards across restarts.
- **Interactive Bubble Approval & Notifications**:
  - Supports in-bubble **Approve Once (`✓ 本次同意`) / Deny (`✕ 拒绝`)** via synchronous `PreToolUse` hooks (with automatic `force_ask` fail-safe if `AgyPet` is closed).
  - Clicking a card activates and brings `Antigravity` to the foreground.
- **Minimal Tray / Menu Bar Control**: Monochrome fox icon in the macOS menu bar / Windows system tray to toggle visibility, wander mode, sound, scale (`Small / Medium / Large / XL`), bubble auth, and pet models.

## Prerequisites
- Google Antigravity desktop app
- At least one pet asset folder under `~/.codex/pets/<pet-name>/` (on Windows: `%USERPROFILE%\.codex\pets\<pet-name>\`) containing `pet.json` and `spritesheet.webp` (e.g., `miyabi-2`).

---

## macOS Quick Start
Requires macOS 13+ with Xcode Command Line Tools (`swiftc`).

```bash
git clone https://github.com/z007-jj/agy-pet.git
cd agy-pet

# 1. Build AgyPet.app and agy-pet-hook
./build.sh

# 2. Register global Antigravity lifecycle hooks (~/.gemini/config/hooks.json)
python3 ./install_hooks.py

# 3. Launch and install macOS login autostart (LaunchAgent)
./install_autostart.sh
```

- **Launch once without autostart**:
  ```bash
  open ./dist/AgyPet.app
  ```
- **Send a manual test notification**:
  ```bash
  ./dist/agy-pet-hook --notify "Build completed!"
  ```
- **Uninstall autostart**:
  ```bash
  launchctl bootout gui/$(id -u)/com.agy.pet && rm ~/Library/LaunchAgents/com.agy.pet.plist
  ```

---

## Windows Quick Start
Requires Windows 10/11 with Python 3.10+.

```powershell
git clone https://github.com/z007-jj/agy-pet.git
cd agy-pet

# 1. Install PySide6, register global hooks, and launch AgyPet
.\windows\install.ps1

# 2. (Optional) Enable Windows Startup autostart
.\windows\install_autostart.ps1
```

- **Send a manual test notification**:
  ```powershell
  python .\windows\agy_pet_hook.py --notify "Build completed!"
  ```
- **Uninstall autostart**: delete `%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup\AgyPet.lnk`.

---

> **Tip (One-Click In-Bubble Approval)**: To avoid a second native Antigravity confirmation popup, you can set **Non-Workspace File Access** to `allow` and **Tool Execution Policy** to `always-proceed` in Antigravity's **Settings → Agent Settings & Permissions**, letting AgyPet act as your single per-request approval gate (when AgyPet is not running, the hook automatically falls back to `force_ask` so Antigravity prompts safely).

## License
[MIT](./LICENSE)
