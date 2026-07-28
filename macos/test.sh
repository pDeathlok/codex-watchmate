#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
MACOS_ROOT="$ROOT/macos"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
CACHE_ROOT="${TMPDIR:-/tmp}/codex-watchmate-build-cache"
BINARY="${TMPDIR:-/tmp}/CodexWatchmateCompanionTests"

mkdir -p "$CACHE_ROOT/clang" "$CACHE_ROOT/swift"

CLANG_MODULE_CACHE_PATH="$CACHE_ROOT/clang" \
SWIFT_MODULECACHE_PATH="$CACHE_ROOT/swift" \
/usr/bin/swiftc \
  -sdk "$SDK" \
  -target arm64-apple-macos13.0 \
  "$MACOS_ROOT/Sources/CompanionCore.swift" \
  "$MACOS_ROOT/Sources/MarkdownTextRenderer.swift" \
  "$MACOS_ROOT/Tests/CompanionCoreTests.swift" \
  -framework AppKit \
  -framework CoreGraphics \
  -framework Foundation \
  -o "$BINARY"

"$BINARY"
