#!/bin/bash
# Builds Claude Progress into ~/Applications, sets it to open at login, and starts it.
set -euo pipefail
cd "$(dirname "$0")"

APP="$HOME/Applications/Claude Progress.app"
BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT

swiftc -O -swift-version 5 -target arm64-apple-macos14.0 app/main.swift -o "$BUILD/ClaudeProgress"
swift app/make-icon.swift "$BUILD/AppIcon.iconset"
iconutil -c icns "$BUILD/AppIcon.iconset" -o "$BUILD/AppIcon.icns"

pkill -x ClaudeProgress 2>/dev/null || true
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BUILD/ClaudeProgress" "$APP/Contents/MacOS/"
cp "$BUILD/AppIcon.icns" "$APP/Contents/Resources/"
cp app/Info.plist "$APP/Contents/"
codesign --force --sign - "$APP"

# Open at login.
PLIST="$HOME/Library/LaunchAgents/com.claudeprogress.app.plist"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>com.claudeprogress.app</string>
	<key>ProgramArguments</key>
	<array>
		<string>/usr/bin/open</string>
		<string>-a</string>
		<string>$APP</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
</dict>
</plist>
EOF

open "$APP"
echo "Installed $APP"
