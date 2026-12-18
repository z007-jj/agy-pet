#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
PLIST_SRC="$ROOT_DIR/com.agy.pet.plist"
PET_BIN="$ROOT_DIR/dist/AgyPet.app/Contents/MacOS/AgyPet"
AGENTS_DIR="$HOME/Library/LaunchAgents"
PLIST_DST="$AGENTS_DIR/com.agy.pet.plist"
UID_NUM="$(id -u)"

mkdir -p "$AGENTS_DIR"
sed "s|__AGY_PET_BIN__|$PET_BIN|g" "$PLIST_SRC" > "$PLIST_DST"

# Unload if already registered
launchctl bootout "gui/$UID_NUM/com.agy.pet" 2>/dev/null || true

# Stop any manually launched instance so launchd owns the single running process
if [ -f /tmp/agy-pet-events/.pid ]; then
  OLD_PID="$(cat /tmp/agy-pet-events/.pid || true)"
  if [ -n "$OLD_PID" ]; then
    kill "$OLD_PID" 2>/dev/null || true
    sleep 0.3
  fi
fi

launchctl bootstrap "gui/$UID_NUM" "$PLIST_DST"
echo "Installed and loaded LaunchAgent: $PLIST_DST"
