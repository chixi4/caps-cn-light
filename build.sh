#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$HOME/Applications/CapsCNLight.app"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"

cat > "$APP_DIR/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>CapsCNLight</string>
    <key>CFBundleIdentifier</key><string>com.user.caps-cn-light</string>
    <key>CFBundleName</key><string>CapsCNLight</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
    <key>NSInputMonitoringUsageDescription</key>
    <string>需要此权限来检测输入法的中英文切换</string>
</dict>
</plist>
EOF

xcrun swiftc -o "$APP_DIR/Contents/MacOS/CapsCNLight" "$SCRIPT_DIR/CapsCNLight.swift" 2>&1
echo "✅ 编译完成: $APP_DIR"
