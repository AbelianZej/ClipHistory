#!/usr/bin/env bash
# Build ClipHistory into a launchable .app bundle and ad-hoc sign it.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$ROOT/Sources/ClipHistory"
APP="$ROOT/ClipHistory.app"
BIN="$APP/Contents/MacOS/ClipHistory"

echo "==> Cleaning"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "==> Compiling (optimized)"
swiftc -O -o "$BIN" \
  "$SRC/main.swift" \
  "$SRC/AppController.swift" \
  "$SRC/ClipStore.swift" \
  "$SRC/ClipItem.swift" \
  "$SRC/ClipImage.swift" \
  "$SRC/GlobalHotKey.swift" \
  "$SRC/HotKeySpec.swift" \
  "$SRC/CLI.swift" \
  -framework AppKit -framework Carbon -framework Foundation

echo "==> Writing Info.plist"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>ClipHistory</string>
  <key>CFBundleDisplayName</key><string>ClipHistory</string>
  <key>CFBundleIdentifier</key><string>com.abelianzej.cliphistory</string>
  <key>CFBundleVersion</key><string>1.1</string>
  <key>CFBundleShortVersionString</key><string>1.1</string>
  <key>CFBundleExecutable</key><string>ClipHistory</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>10.13</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

echo "==> Ad-hoc signing"
codesign --force --deep --sign - "$APP" 2>&1 || echo "(codesign skipped / ad-hoc failed, app still runnable)"

echo "==> Done: $APP"
