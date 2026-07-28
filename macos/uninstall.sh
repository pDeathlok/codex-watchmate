#!/bin/zsh
set -euo pipefail

killall CodexWatchmate 2>/dev/null || true
rm -rf "/Applications/Watchmate for Codex.app"
rm -rf "$HOME/Library/Application Support/CodexWatchmate"

echo "Watchmate for Codex removed. ~/.codex/pets and the official Codex app were not modified."
