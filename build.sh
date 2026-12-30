#!/bin/bash
# Build WIPad.dylib on macOS with Xcode installed. No Theos / Substrate needed:
# the tweak uses plain Objective-C runtime swizzling, so it works as a bare
# dylib injected by TrollFools into a TrollStore / App Store WeChat.
set -euxo pipefail
cd "$(dirname "$0")"

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
OUT="WIPad.dylib"

clang -arch arm64 \
  -isysroot "$SDK" \
  -miphoneos-version-min=15.0 \
  -fobjc-arc \
  -dynamiclib \
  -install_name "@rpath/$OUT" \
  -framework Foundation \
  -framework UIKit \
  -framework AVFoundation \
  -o "$OUT" \
  Sources/WIPad.m

# Ad-hoc sign; TrollFools repairs signing on injection. If you have ldid,
# prefer: ldid -S "$OUT"
codesign -f -s - "$OUT" || true

echo "Built $OUT"
file "$OUT"
