#!/bin/zsh
# Build Beacon.app (universal binary not needed: Apple silicon) and install it to ~/Applications.
set -e
cd "${0:A:h}"
APP=build/Beacon.app
rm -rf $APP; mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
# Command Line Tools build works without the Xcode license; SwiftUI's macro plugin (@State) ships only inside Xcode.app
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Library/Developer/CommandLineTools}
PLUG=/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins
PLUGARGS=(); [ -d $PLUG ] && PLUGARGS=(-plugin-path $PLUG)
swiftc -O -swift-version 5 -target arm64-apple-macos14 -module-name Beacon $PLUGARGS Sources/*.swift -o $APP/Contents/MacOS/Beacon
VER=$(git describe --tags --always 2>/dev/null || echo 0.1)
cat > $APP/Contents/Info.plist <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.aravindh.beacon</string>
  <key>CFBundleName</key><string>Beacon</string>
  <key>CFBundleDisplayName</key><string>Beacon</string>
  <key>CFBundleExecutable</key><string>Beacon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>$VER</string>
  <key>CFBundleIconFile</key><string>Beacon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PL
if [ ! -f build/Beacon.icns ]; then
  swift scripts/icon.swift build/icon.iconset >/dev/null
  iconutil -c icns build/icon.iconset -o build/Beacon.icns
fi
cp build/Beacon.icns $APP/Contents/Resources/Beacon.icns
codesign --force --deep -s - $APP
if [ "$1" = "test" ]; then            # a separate copy (own settings, own data) for the UI self-test: never touches your window
  T=build/BeaconTest.app; rm -rf $T; cp -R $APP $T
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.aravindh.beacon.test" $T/Contents/Info.plist
  codesign --force --deep -s - $T 2>/dev/null
  # every run starts clean: the test copy remembers its frames, and the resize checks grew the pill 60 pt per run until
  # it hit its 1000 pt cap and the layout checks failed on stale state (2026-11-09)
  defaults delete com.aravindh.beacon.test > /dev/null 2>&1 || true
  rm -rf build/testhome
  mkdir -p build/testhome
  BEACON_HOME=$PWD/build/testhome BEACON_NO_LAUNCH=1 $T/Contents/MacOS/Beacon > /dev/null 2>&1 &
  TP=$!; sleep 4
  BEACON_HOME=$PWD/build/testhome BEACON_BUNDLE=com.aravindh.beacon.test $APP/Contents/MacOS/Beacon uitest; rc=$?
  kill $TP; exit $rc
fi
if [ "$1" = "install" ]; then
  mkdir -p ~/Applications; pkill -x Beacon || true; sleep 0.5
  rm -rf ~/Applications/Beacon.app; cp -R $APP ~/Applications/
  ln -sf ~/Applications/Beacon.app/Contents/MacOS/Beacon /opt/homebrew/bin/beacon
  open -g ~/Applications/Beacon.app
fi
echo built $APP
