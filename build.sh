#!/bin/zsh
# 使い方: ./build.sh（本番用） / ./build.sh test（テスト用）
set -e
cd "${0:A:h}"
if [[ "$1" == test ]]; then
  NAME="AppLockTest"; ID="local.halau20.applock.test"; OUT=build/test
  FLAGS=(-O -D TESTING Tests/FileAuthenticator.swift)
else
  NAME="アプリロック"; ID="local.halau20.applock"; OUT=build
  FLAGS=(-O)
fi
APP="$OUT/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$ID</string>
<key>CFBundleName</key><string>$NAME</string>
<key>CFBundleDisplayName</key><string>$NAME</string>
<key>CFBundleExecutable</key><string>AppLock</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleDevelopmentRegion</key><string>ja</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIconName</key><string>AppIcon</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
xcrun swiftc -swift-version 5 -target arm64-apple-macos15.0 $FLAGS Sources/*.swift -o "$APP/Contents/MacOS/AppLock"
# アイコン（Icon/AppIcon.icon はIcon Composerでも開ける）
mkdir -p "$APP/Contents/Resources"
xcrun actool Icon/AppIcon.icon --compile "$APP/Contents/Resources" --app-icon AppIcon --platform macosx --minimum-deployment-target 15.0 --output-partial-info-plist "$(mktemp)" --errors --warnings >/dev/null
codesign --force --options runtime --sign - "$APP"
echo "$PWD/$APP"
