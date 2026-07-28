#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
APP="$ROOT/dist/Watchmate for Codex.app"

if [[ ! -d "$APP" ]]; then
  zsh "$ROOT/macos/build.sh"
fi

killall CodexWatchmate 2>/dev/null || true
ditto "$APP" "/Applications/Watchmate for Codex.app"
open -n "/Applications/Watchmate for Codex.app"

echo "Installed /Applications/Watchmate for Codex.app"
