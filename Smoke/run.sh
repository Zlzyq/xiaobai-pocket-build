#!/bin/bash
set -euo pipefail
UDID=$(xcrun simctl list -j devices available | python3 -c '
import json, sys
devices = [d for runtime in json.load(sys.stdin)["devices"].values() for d in runtime if d.get("name", "").startswith("iPhone")]
preferred = [d for d in devices if d["name"].startswith(("iPhone 17", "iPhone 16"))]
print((preferred or devices)[0]["udid"])
')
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
<key>CFBundleVersion</key><string>69.8</string>
<key>CADisableMinimumFrameDurationOnPhone</key><true/>
<key>MinimumOSVersion</key><string>16.0</string>
<key>UILaunchScreen</key><dict/>
<key>UIDeviceFamily</key><array><integer>1</integer></array>
</dict></plist>
EOF
# Compile the fixtures once before booting CoreSimulator to avoid competing for RAM.
echo "Compiling native fixtures for $(uname -m)"
xcrun --sdk iphonesimulator swiftc -whole-module-optimization -Onone -parse-as-library -swift-version 5 \
    -target "$(uname -m)-apple-ios16.0-simulator" -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
    XiaoBaiPocket/ChatLayout/*.swift XiaoBaiPocket/ChatLayout/Extensions/*.swift XiaoBaiPocket/ChatLayout/Model/*.swift \
    XiaoBaiPocket/Ripple{History,Controls,Scene,Composer,Chat,Timeline,Library,Settings,Picker,Markdown,Activity,LaunchEntry,Drawing,TaskNotice}.swift \
    XiaoBaiPocket/RippleUsage.swift XiaoBaiPocket/RippleVoiceBackdrop.swift \
    XiaoBaiPocket/RippleVoiceKit.swift XiaoBaiPocket/RippleVoiceEngine.swift XiaoBaiPocket/DirectDownload.swift \
    XiaoBaiPocket/LaunchAnimationView.swift Smoke/Preview.swift -o "$APP/Preview"
cp XiaoBaiPocket/voices.json "$APP/voices.json"
codesign --force -s - "$APP"
echo "Booting simulator for the regression suite"
xcrun simctl boot "$UDID"
trap 'xcrun simctl shutdown "$UDID"' EXIT
xcrun simctl bootstatus "$UDID" -b
# Isolate each preview run so leftover ready markers and PNGs cannot pass a failed launch.
xcrun simctl install "$UDID" "$APP"
DATA=$(xcrun simctl get_app_container "$UDID" com.ripple.preview data)
export SIMCTL_CHILD_RIPPLE_PREVIEW_RUN="$(uuidgen)"
RESULTS="$DATA/Documents/$SIMCTL_CHILD_RIPPLE_PREVIEW_RUN"
mkdir -p "$RESULTS"
launch_args=(-AppleLanguages '(zh-Hans)' -AppleLocale zh_CN)
if [[ "${DSH_ONLY:-false}" == true ]]; then launch_args+=(-dshOnly); fi
launch=$(xcrun simctl launch --stderr="$PWD/preview-stderr.log" "$UDID" com.ripple.preview "${launch_args[@]}")
pid="${launch##*: }"
echo "$launch"
for i in {1..240}; do
  if test -f "$RESULTS/typing" && ! test -f previews/keyboard.png; then
    xcrun simctl io "$UDID" screenshot previews/keyboard.png
  fi
  if test -f "$RESULTS/ready"; then break; fi
  if test -f "$RESULTS/step"; then
    STEP=$(cat "$RESULTS/step")
    if [[ "$STEP" != "${LAST_STEP:-}" ]]; then echo "Rendering $STEP"; LAST_STEP=$STEP; fi
  fi
  if [[ "$pid" =~ ^[0-9]+$ ]] && ! kill -0 "$pid" 2>/dev/null; then break; fi
  sleep 1
done
if test -s "$RESULTS/viewport.txt"; then cat "$RESULTS/viewport.txt"; fi
if ! test -f "$RESULTS/ready"; then
  tail -40 preview-stderr.log || true
  if test -s "$RESULTS/keyboard.csv"; then cp "$RESULTS/keyboard.csv" previews/keyboard.csv; fi
  if compgen -G "$RESULTS/*.png" > /dev/null; then cp "$RESULTS/"*.png previews/; fi
  xcrun simctl spawn "$UDID" log show --last 3m --predicate 'process == "Preview" AND (messageType == error OR messageType == fault)' --style compact | tail -30 || true
  exit 1
fi
cp "$RESULTS/"*.png previews/
if test -s "$RESULTS/keyboard.csv"; then
  cp "$RESULTS/keyboard.csv" previews/keyboard.csv
  cat previews/keyboard.csv
fi
if [[ "${DSH_ONLY:-false}" == true ]]; then
  for screen in dsh-home dsh-typing dsh-long dsh-busy dsh-files actions-dark actions-light select-text answer-skeleton answer-live share-retry; do test -s "$RESULTS/$screen.png"; done
  echo DSH_SMOKE_OK
  exit 0
fi
test "$(ls "$RESULTS"/*.png | wc -l)" -ge 25
for screen in home home-running home-unread chat desktop small small-tasks small-unread tasks activity collapsed summary-light summary-narrow bottom-before-keyboard bottom-keyboard-reopened bottom-typing sent-photo file-loading file-retry photos-aspect voice voice-cancel chat-light chat-ipad chat-landscape chat-xxl wallpaper-album; do
  test -s "$RESULTS/$screen.png"
done
echo NATIVE_SMOKE_OK
