#!/bin/bash
# Build WIPad.dylib on macOS with Xcode installed. No Theos / Substrate needed:
# the tweak uses plain Objective-C runtime swizzling, so it works as a bare
# dylib injected by TrollFools into a TrollStore / App Store WeChat.
set -uo pipefail
cd "$(dirname "$0")"

xcodebuild -version || true
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
echo "SDK: $SDK"
OUT="WIPad.dylib"

if ! clang -arch arm64 \
  -isysroot "$SDK" \
  -miphoneos-version-min=15.0 \
  -fobjc-arc \
  -dynamiclib \
  -install_name "@rpath/$OUT" \
  -framework Foundation \
  -framework UIKit \
  -framework AVFoundation \
  -framework AVFAudio \
  -framework CoreGraphics \
  -o "$OUT" \
  Sources/WIPad.m 2>build.log; then
  cat build.log
  # Surface the compiler errors as annotations so they are visible
  # through the public API without opening the full log.
  grep -E "error:|warning: .*deprecated|ld:|clang:|Undefined symbols|^\s+\"" build.log | head -20 | while IFS= read -r line; do
    esc=$(printf '%s' "$line" | sed 's/%/%25/g')
    echo "::error::$esc"
  done
  exit 1
fi
cat build.log

# Ad-hoc sign; TrollFools repairs signing on injection. If you have ldid,
# prefer: ldid -S "$OUT"
codesign -f -s - "$OUT" || true

echo "Built $OUT"
file "$OUT"
