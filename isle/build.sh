#!/bin/sh
set -eu
cd "$(dirname "$0")"
MEDIA_CONTROL="${MEDIA_CONTROL:-/Applications/Humbar.app/Contents/Resources/media-control}"

swift build -c release
APP=build/Isle.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Isle "$APP/Contents/MacOS/Isle"
if [ -d "$MEDIA_CONTROL" ]; then
  cp -R "$MEDIA_CONTROL" "$APP/Contents/Resources/media-control"
else
  echo "media-control not found at $MEDIA_CONTROL: music will stay empty" >&2
fi
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.isle</string>
  <key>CFBundleName</key><string>Isle</string>
  <key>CFBundleExecutable</key><string>Isle</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.2.0</string>
  <key>CFBundleVersion</key><string>10</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Isle записывает голос во вкладке «Главное», когда вы включаете диктофон.</string>
  <key>NSCalendarsFullAccessUsageDescription</key><string>Isle показывает события на сегодня и завтра во вкладке «Календарь».</string>
  <key>NSRemindersFullAccessUsageDescription</key><string>Isle показывает напоминания и отмечает их выполненными во вкладке «Календарь».</string>
</dict>
</plist>
PLIST
KEYCHAIN="$HOME/Library/Keychains/isle-signing.keychain-db"
PASS_FILE="$HOME/Library/Application Support/Isle/signing-keychain-password"
if [ -f "$KEYCHAIN" ] && [ -f "$PASS_FILE" ] \
  && security unlock-keychain -p "$(cat "$PASS_FILE")" "$KEYCHAIN" \
  && codesign --force --deep --keychain "$KEYCHAIN" --sign "Isle Local Signing" "$APP"; then
  echo "signed with Isle Local Signing"
else
  echo "signing identity unavailable, using an ad-hoc signature" >&2
  codesign --force --deep --sign - "$APP"
fi
echo "built $APP"
