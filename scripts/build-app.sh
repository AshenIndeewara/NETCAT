#!/bin/zsh
# Builds a release NETCAT.app into ./build and ad-hoc signs it.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
APP=build/NETCAT.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/NETCAT" "$APP/Contents/MacOS/NETCAT"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/" && \
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Built $APP — run: open $APP"
