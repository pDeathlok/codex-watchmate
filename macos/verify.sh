#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"

zsh "$ROOT/macos/test.sh"
node "$ROOT/macos/Tests/MarkdownWebTests.mjs"
PYTHONPYCACHEPREFIX="${TMPDIR:-/tmp}/codex-watchmate-pycache" \
  python3 -m unittest discover -s "$ROOT/tests" -v
zsh "$ROOT/macos/build.sh"
plutil -lint "$ROOT/dist/Watchmate for Codex.app/Contents/Info.plist"
codesign --verify --deep --strict --verbose=2 "$ROOT/dist/Watchmate for Codex.app"

test -f "$HOME/.codex/pets/miemie/pet.json"
test -f "$HOME/.codex/pets/miemie/spritesheet.webp"
test -f "$ROOT/dist/Watchmate for Codex.app/Contents/Resources/Markdown/chat.html"
test -f "$ROOT/dist/Watchmate for Codex.app/Contents/Resources/Markdown/katex.min.js"
test -f "$ROOT/dist/Watchmate for Codex.app/Contents/Resources/Markdown/fonts/KaTeX_Main-Regular.woff2"

echo "Watchmate for Codex and miemie baseline verification passed"
