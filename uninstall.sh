#!/bin/sh
# Stops the app, removes the login item and takes the hooks out of settings.json.
# The repository folder and ~/.claude/touchbar (state files, tap.log) are left alone.
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
LABEL="local.claude-touchbar"
SETTINGS="${CLAUDE_SETTINGS:-$HOME/.claude/settings.json}"
AGENTS="${LAUNCH_AGENTS_DIR:-$HOME/Library/LaunchAgents}"
PLIST="$AGENTS/$LABEL.plist"

if [ -z "$NO_LOAD" ]; then
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
fi
if [ -f "$PLIST" ]; then
  rm "$PLIST"
  echo "Removed $PLIST"
fi
if [ -f "$SETTINGS" ]; then
  python3 "$DIR/tools/settings_hooks.py" remove "$DIR/hook.sh" "$SETTINGS"
fi
echo "Done. To delete the leftover state files as well, remove the folder ~/.claude/touchbar yourself."
