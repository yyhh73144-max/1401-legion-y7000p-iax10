#!/bin/bash
set -euo pipefail
UID_NUM="$(id -u)"
launchctl bootout "gui/$UID_NUM/local.swap-win-ctrl" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/local.swap-win-ctrl.plist"
/usr/bin/hidutil property --set '{"UserKeyMapping":[]}' >/dev/null
echo "Removed Win(Cmd) <-> Ctrl swap and restored default modifier keys."
