#!/bin/zsh
# 编译并打包成 NotchBattery.app（不在 Dock 显示）
set -e
cd "${0:A:h}"
APP=NotchBattery.app
rm -rf $APP
mkdir -p $APP/Contents/MacOS
swiftc -O main.swift -o $APP/Contents/MacOS/NotchBattery
cat > $APP/Contents/Info.plist <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.notchbattery</string>
  <key>CFBundleName</key><string>NotchBattery</string>
  <key>CFBundleExecutable</key><string>NotchBattery</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
</dict></plist>
EOF
codesign -s - --force $APP
# 装到 ~/Applications（开机自启从这里启动；Documents 下的程序会被系统隐私权限拦）
mkdir -p ~/Applications
rm -rf ~/Applications/$APP
ditto $APP ~/Applications/$APP
echo "built $PWD/$APP -> ~/Applications/$APP"
