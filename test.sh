#!/bin/zsh
# ロックの動作テスト。テスト用の別アプリを使うので、普段のアプリや設定には触らない
cd "${0:A:h}"
if ioreg -n Root -d1 -a | grep -A1 ScreenIsLocked | grep -q true; then echo "Macの画面がロック中なのでテストできません"; exit 2; fi
rm -rf build/test; mkdir -p build/test
./build.sh test >/dev/null 2>&1 & b=$!
xcrun swiftc -swift-version 5 Tests/Target.swift -o build/test/T & c=$!
xcrun swiftc -swift-version 5 Tests/Runner.swift -o build/test/runner & d=$!
wait $b && wait $c && wait $d || { echo "ビルド失敗"; exit 1; }
for p in timeout main reclick launch relaunch; do
  mkdir -p build/test/$p/LockTarget.app/Contents/MacOS
  cp -R build/test/AppLockTest.app build/test/$p/
  plutil -replace CFBundleIdentifier -string local.halau20.applock.test.$p build/test/$p/AppLockTest.app/Contents/Info.plist
  cp build/test/T build/test/$p/LockTarget.app/Contents/MacOS/T
  echo '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.halau20.applock.target.'$p'</string><key>CFBundleName</key><string>LockTarget</string><key>CFBundleExecutable</key><string>T</string><key>CFBundlePackageType</key><string>APPL</string><key>NSHighResolutionCapable</key><true/></dict></plist>' > build/test/$p/LockTarget.app/Contents/Info.plist
  codesign --force --sign - build/test/$p/AppLockTest.app build/test/$p/LockTarget.app 2>/dev/null
done
T=$(mktemp -d)
for p in timeout main reclick launch relaunch; do mkdir $T/$p; done
[[ -n "$1" ]] && { build/test/runner "$PWD" $T/$1 $1; exit; }
build/test/runner "$PWD" $T/timeout timeout > $T/timeout.txt & a=$!
sleep 5
build/test/runner "$PWD" $T/main main > $T/main.txt; r=$?
build/test/runner "$PWD" $T/reclick reclick > $T/reclick.txt || r=1
wait $a || r=1
cat $T/timeout.txt $T/main.txt $T/reclick.txt; exit $r
