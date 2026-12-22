#!/bin/bash
set -euo pipefail
UDID=$(xcrun simctl list -j devices available | python3 -c '
import json, sys
devices = [d for runtime in json.load(sys.stdin)["devices"].values() for d in runtime if d.get("name", "").startswith("iPhone")]
preferred = [d for d in devices if d["name"].startswith(("iPhone 17", "iPhone 16"))]
print((preferred or devices)[0]["udid"])
')
xcrun simctl boot "$UDID"
trap 'xcrun simctl shutdown "$UDID"' EXIT
APP="$PWD/Preview.app"
mkdir -p "$APP" previews
cat > "$APP/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.ripple.preview</string>
<key>CFBundleExecutable</key><string>Preview</string>
<key>CFBundleName</key><string>Preview</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>2.0.0</string>
<key>CFBundleVersion</key><string>62</string>
<key>CADisableMinimumFrameDurationOnPhone</key><true/>
<key>MinimumOSVersion</key><string>16.0</string>
<key>UILaunchScreen</key><dict/>
<key>UIDeviceFamily</key><array><integer>1</integer></array>
</dict></plist>
EOF
xcrun --sdk iphonesimulator swiftc -parse-as-library -swift-version 5 \
    -target "$(uname -m)-apple-ios16.0-simulator" -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
    XiaoBaiPocket/Ripple{History,Controls,Scene,Composer,Chat,Timeline,Library,Settings,Picker,Markdown,Activity,LaunchEntry,Drawing,TaskNotice}.swift \
    XiaoBaiPocket/RippleUsage.swift XiaoBaiPocket/RippleVoiceBackdrop.swift \
    XiaoBaiPocket/LaunchAnimationView.swift Smoke/Preview.swift -o "$APP/Preview"
codesign --force -s - "$APP"
xcrun simctl bootstatus "$UDID" -b
xcrun simctl install "$UDID" "$APP"
if [[ "${DSH_ONLY:-false}" == true ]]; then
  xcrun simctl launch "$UDID" com.ripple.preview -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN -dshOnly
else
  xcrun simctl launch "$UDID" com.ripple.preview -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
fi
DATA=$(xcrun simctl get_app_container "$UDID" com.ripple.preview data)
for i in {1..150}; do
  if test -f "$DATA/Documents/typing" && ! test -f previews/keyboard.png; then
    xcrun simctl io "$UDID" screenshot previews/keyboard.png
  fi
  if test -f "$DATA/Documents/ready"; then break; fi
  if test -f "$DATA/Documents/step"; then
    STEP=$(cat "$DATA/Documents/step")
    if [[ "$STEP" != "${LAST_STEP:-}" ]]; then echo "Rendering $STEP"; LAST_STEP=$STEP; fi
  fi
  sleep 1
done
if test -s "$DATA/Documents/viewport.txt"; then cat "$DATA/Documents/viewport.txt"; fi
cp "$DATA/Documents/"*.png previews/
if test -s "$DATA/Documents/keyboard.csv"; then
  cp "$DATA/Documents/keyboard.csv" previews/keyboard.csv
  cat previews/keyboard.csv
fi
if ! test -f "$DATA/Documents/ready"; then
  xcrun simctl spawn "$UDID" log show --last 3m --predicate 'process == "Preview" AND (messageType == error OR messageType == fault)' --style compact | tail -30 || true
  exit 1
fi
if [[ "${DSH_ONLY:-false}" == true ]]; then
  for screen in dsh-home dsh-typing dsh-long dsh-busy dsh-files actions-dark actions-light select-text answer-skeleton answer-live share-retry; do test -s "previews/$screen.png"; done
  echo DSH_SMOKE_OK
  exit 0
fi
test "$(ls previews/*.png | wc -l)" -ge 25
for screen in home home-running home-unread chat desktop small small-tasks small-unread tasks activity collapsed summary-light summary-narrow bottom-typing sent-photo file-loading file-retry photos-aspect; do
  test -s "previews/$screen.png"
done
echo NATIVE_SMOKE_OK
