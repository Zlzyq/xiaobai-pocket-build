#!/bin/bash
set -euo pipefail
UDID=$(xcrun simctl list -j devices available | python3 -c '
import json, sys
devices = [d for runtime in json.load(sys.stdin)["devices"].values() for d in runtime if d.get("name", "").startswith("iPhone")]
preferred = [d for d in devices if d["name"].startswith(("iPhone 17", "iPhone 16"))]
print((preferred or devices)[0]["udid"])
')
mkdir -p previews
xcodebuild -version
xcrun simctl list devices available | awk '/^--/{runtime=$0} /'"$UDID"'/{print runtime, $0}'

# Generate Xcode project so SwiftPM dependencies (swift-markdown) match the production app.
if command -v xcodegen >/dev/null 2>&1; then
  xcodegen generate
else
  XG_DIR="${RUNNER_TEMP:-/tmp}/xcodegen-dist"
  mkdir -p "$XG_DIR"
  if [ ! -x "$XG_DIR/xcodegen/bin/xcodegen" ]; then
    curl -fsSL -o "$XG_DIR/xcodegen.zip" "https://github.com/yonaskolb/XcodeGen/releases/latest/download/xcodegen.zip"
    unzip -oq "$XG_DIR/xcodegen.zip" -d "$XG_DIR"
  fi
  "$XG_DIR/xcodegen/bin/xcodegen" generate
fi

# Compile the fixtures once before booting CoreSimulator to avoid competing for RAM.
echo "Compiling native fixtures for $(uname -m)"
xcodebuild -downloadComponent MetalToolchain || true
xcodebuild \
  -project XiaoBaiPocket.xcodeproj \
  -scheme Preview \
  -configuration Debug \
  -destination "id=$UDID" \
  -derivedDataPath build/PreviewDerivedData \
  -skipMacroValidation \
  ONLY_ACTIVE_ARCH=YES \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

APP="build/PreviewDerivedData/Build/Products/Debug-iphonesimulator/Preview.app"
test -x "$APP/Preview"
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
if [[ "${MARKDOWN_ONLY:-false}" == true ]]; then
  launch_args+=(-markdownOnly)
elif [[ "${DSH_ONLY:-false}" == true ]]; then
  # Verify the setting survives process termination with a fresh SwiftUI scene.
  xcrun simctl launch --stderr="$PWD/preview-stderr.log" "$UDID" com.ripple.preview "${launch_args[@]}" -disableRemote
  for i in {1..60}; do
    if test -s "$RESULTS/remote-disabled"; then break; fi
    sleep 1
  done
  if ! test -s "$RESULTS/remote-disabled"; then
    tail -40 preview-stderr.log || true
    exit 1
  fi
  xcrun simctl terminate "$UDID" com.ripple.preview
  launch_args+=(-dshOnly -expectRemoteOff)
fi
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
if test -s "$RESULTS/viewport.txt"; then cp "$RESULTS/viewport.txt" previews/; cat previews/viewport.txt; fi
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
if [[ "${MARKDOWN_ONLY:-false}" == true ]]; then
  for screen in clear-home progress first-text burst-wait burst-partial burst-heading burst-final stream-short stream-live stream-finished stream-tail stream-history stream-boundary markdown-dark markdown-light markdown-narrow markdown-live markdown-scrolled markdown-large markdown-header-start markdown-header; do
    test -s "$RESULTS/$screen.png"
  done
  echo MARKDOWN_SMOKE_OK
  exit 0
fi
if [[ "${DSH_ONLY:-false}" == true ]]; then
  for screen in b80-settings-on b80-settings-off b80-after-relaunch b79-modes b79-desktop b79-adventure b79-character b83-rpg-bag b83-materials dsh-home dsh-typing dsh-long dsh-busy dsh-files actions-dark actions-light select-text answer-skeleton answer-live share-retry; do test -s "$RESULTS/$screen.png"; done
  echo DSH_SMOKE_OK
  exit 0
fi
test "$(ls "$RESULTS"/*.png | wc -l)" -ge 25
for screen in home home-running home-unread chat desktop small small-tasks small-unread tasks activity collapsed summary-light summary-narrow bottom-before-keyboard bottom-keyboard-reopened bottom-typing sent-photo file-loading file-retry photos-aspect voice voice-cancel chat-light chat-ipad chat-landscape chat-xxl wallpaper-album; do
  test -s "$RESULTS/$screen.png"
done
echo NATIVE_SMOKE_OK
