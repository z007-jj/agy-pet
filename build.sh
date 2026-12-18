#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_BUNDLE="$ROOT_DIR/dist/AgyPet.app"
MACOS_DIR="$APP_BUNDLE/Contents/MacOS"
RESOURCES_DIR="$APP_BUNDLE/Contents/Resources"

mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

echo "Compiling AgyPet.app..."
swiftc -O \
  -framework AppKit \
  -framework ImageIO \
  -o "$MACOS_DIR/AgyPet" \
  "$ROOT_DIR/Sources/AgyPet/SpriteSheet.swift" \
  "$ROOT_DIR/Sources/AgyPet/EventWatcher.swift" \
  "$ROOT_DIR/Sources/AgyPet/PetWindow.swift" \
  "$ROOT_DIR/Sources/AgyPet/PetController.swift" \
  "$ROOT_DIR/Sources/AgyPet/main.swift"

cat > "$APP_BUNDLE/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>AgyPet</string>
  <key>CFBundleIdentifier</key>
  <string>com.agy.pet</string>
  <key>CFBundleName</key>
  <string>AgyPet</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
EOF

echo "Compiling agy-pet-hook..."
swiftc -O \
  -o "$ROOT_DIR/dist/agy-pet-hook" \
  "$ROOT_DIR/Sources/AgyPetHook/main.swift"

chmod +x "$MACOS_DIR/AgyPet" "$ROOT_DIR/dist/agy-pet-hook"
echo "Build complete:"
echo "  App:  $APP_BUNDLE"
echo "  Hook: $ROOT_DIR/dist/agy-pet-hook"
