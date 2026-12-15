#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
out="${1:-$PWD/dist}"
build="${BUILD_DIR:-$PWD/.build}"
swift build -c release --scratch-path "$build" -Xswiftc -file-prefix-map -Xswiftc "$PWD=."
app="$out/StickLab.app/Contents"
mkdir -p "$app/MacOS"
cp "$build/release/StickLab" "$app/MacOS/StickLab"
strip -S "$app/MacOS/StickLab"
mkdir -p "$app/Resources"
cp LICENSE THIRD_PARTY_NOTICES.md "$app/Resources/"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>StickLab</string>
<key>CFBundleName</key><string>StickLab</string>
<key>CFBundleIdentifier</key><string>local.sticklab.DualSense</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.2.0</string>
<key>CFBundleVersion</key><string>2</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
plutil -lint "$app/Info.plist"
# File providers can add Finder metadata that invalidates strict signing.
xattr -dr com.apple.FinderInfo "$out/StickLab.app" 2>/dev/null || true
codesign --force --sign - "$out/StickLab.app"
codesign --verify --strict "$out/StickLab.app"
