#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build"
OBJ_DIR="${BUILD_DIR}/obj"
OUT_DYLIB="${BUILD_DIR}/RedditRuTranslateBark.dylib"

mkdir -p "${OBJ_DIR}"

SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
echo "[*] Using iphoneos SDK: ${SDK_PATH}"
xcrun swiftc --version

echo "[1/3] Compiling Objective-C runtime hook loader (arm64-apple-ios18.0)..."
xcrun --sdk iphoneos clang \
  -arch arm64 \
  -mios-version-min=18.0 \
  -isysroot "${SDK_PATH}" \
  -fobjc-arc \
  -fmodules \
  -O2 \
  -Wall -Wextra \
  -I "${ROOT_DIR}/Tweak/ObjC" \
  -c "${ROOT_DIR}/Tweak/ObjC/RRTBLoader.m" \
  -o "${OBJ_DIR}/RRTBLoader.o"

echo "[2/3] Compiling Swift core + tweak & linking RedditRuTranslateBark.dylib..."
xcrun --sdk iphoneos swiftc \
  -target arm64-apple-ios18.0 \
  -sdk "${SDK_PATH}" \
  -O \
  -parse-as-library \
  -module-name RedditRuTranslateBark \
  -import-objc-header "${ROOT_DIR}/Tweak/ObjC/RRTBLoader.h" \
  -emit-library \
  -o "${OUT_DYLIB}" \
  "${ROOT_DIR}/Sources/RedditRuCore/TranslationFilter.swift" \
  "${ROOT_DIR}/Sources/RedditRuCore/TranslationCache.swift" \
  "${ROOT_DIR}/Sources/RedditRuCore/InboxNotificationParser.swift" \
  "${ROOT_DIR}/Sources/RedditRuCore/BarkPushClient.swift" \
  "${ROOT_DIR}/Tweak/Swift/SettingsStore.swift" \
  "${ROOT_DIR}/Tweak/Swift/AppleTranslationEngine.swift" \
  "${ROOT_DIR}/Tweak/Swift/ViewTranslationController.swift" \
  "${ROOT_DIR}/Tweak/Swift/SettingsSheetView.swift" \
  "${OBJ_DIR}/RRTBLoader.o" \
  -framework Foundation \
  -framework UIKit \
  -framework SwiftUI \
  -framework Combine \
  -Xlinker -weak_framework -Xlinker Translation \
  -Xlinker -install_name -Xlinker "@rpath/RedditRuTranslateBark.dylib" \
  -Xlinker -rpath -Xlinker "@executable_path/Frameworks" \
  -Xlinker -rpath -Xlinker "@loader_path/Frameworks"

echo "[3/3] Ad-hoc signing & verifying dylib..."
codesign --force --sign - --timestamp=none "${OUT_DYLIB}"

file "${OUT_DYLIB}"
otool -L "${OUT_DYLIB}"
ls -lh "${OUT_DYLIB}"
echo "[+] Built: ${OUT_DYLIB}"
