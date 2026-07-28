#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
MACOS_ROOT="$ROOT/macos"
BUILD_ROOT="$ROOT/dist"
APP="$BUILD_ROOT/Watchmate for Codex.app"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
CACHE_ROOT="${TMPDIR:-/tmp}/codex-watchmate-build-cache"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$CACHE_ROOT/clang" "$CACHE_ROOT/swift"

CLANG_MODULE_CACHE_PATH="$CACHE_ROOT/clang" \
SWIFT_MODULECACHE_PATH="$CACHE_ROOT/swift" \
/usr/bin/swiftc \
  -parse-as-library \
  -O \
  -sdk "$SDK" \
  -target arm64-apple-macos13.0 \
  "$MACOS_ROOT/Sources/CompanionCore.swift" \
  "$MACOS_ROOT/Sources/MarkdownTextRenderer.swift" \
  "$MACOS_ROOT/Sources/MarkdownTranscriptView.swift" \
  "$MACOS_ROOT/Sources/CodexChatSession.swift" \
  "$MACOS_ROOT/Sources/PetCompanion.swift" \
  "$MACOS_ROOT/Sources/CodexWatchmateApp.swift" \
  -framework SwiftUI \
  -framework AppKit \
  -framework ApplicationServices \
  -framework CoreGraphics \
  -framework WebKit \
  -framework ServiceManagement \
  -framework UserNotifications \
  -o "$APP/Contents/MacOS/CodexWatchmate"

cp "$MACOS_ROOT/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/scripts/server.py" "$APP/Contents/Resources/server.py"
ditto "$MACOS_ROOT/Resources/Markdown" "$APP/Contents/Resources/Markdown"
ditto "$MACOS_ROOT/Resources/ThirdPartyLicenses" "$APP/Contents/Resources/ThirdPartyLicenses"
/usr/bin/codesign --force --deep --sign - "$APP"

echo "$APP"
