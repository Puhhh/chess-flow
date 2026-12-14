#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
python3 scripts/prepare-engine.py
sh scripts/swift.sh build -c release
app_bin_dir="$(sh scripts/swift.sh build -c release --show-bin-path)"
app="$PWD/dist/Chess Flow.app"
xcrun swift -module-cache-path "$PWD/.build/icon-module-cache" scripts/render-app-icon.swift "$PWD/.build/AppIcon.icns"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Engine" "$app/Contents/Resources/Licenses"
cp "$app_bin_dir/ChessFlow" "$app/Contents/MacOS/ChessFlow"
rm -f "$app/Contents/MacOS/ChessTrainer"
install -m 644 .build/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
install -m 644 .build/AppIcon.png "$app/Contents/Resources/AppIcon.png"
cp .build/engine-stage/stockfish .build/engine-stage/Copying.txt .build/engine-stage/SOURCE.txt .build/engine-stage/stockfish-19-official-source-and-binary.tar.gz "$app/Contents/Resources/Engine/"
install -m 644 .build/checkouts/ZIPFoundation/LICENSE "$app/Contents/Resources/Licenses/ZIPFoundation.txt"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.chess.ChessTrainer</string>
<key>CFBundleName</key><string>Chess Flow</string>
<key>CFBundleDisplayName</key><string>Chess Flow</string>
<key>CFBundleExecutable</key><string>ChessFlow</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleShortVersionString</key><string>0.2.11</string>
<key>CFBundleVersion</key><string>16</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
printf '%s\n' "$app"
