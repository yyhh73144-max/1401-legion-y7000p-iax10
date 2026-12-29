#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/local.swap-win-ctrl.plist"
DST="$HOME/Library/LaunchAgents/local.swap-win-ctrl.plist"

mkdir -p "$HOME/Library/LaunchAgents"
cp -p "$SRC" "$DST"
plutil -lint "$DST" >/dev/null
UID_NUM="$(id -u)"
launchctl bootout "gui/$UID_NUM/local.swap-win-ctrl" 2>/dev/null || true
launchctl bootstrap "gui/$UID_NUM" "$DST"
echo "Installed and activated Win(Cmd) <-> Ctrl swap: $DST"
echo "Note: do NOT also swap Control <-> Command in System Settings (would double-swap)."
