#!/bin/sh
# Builds the app, registers it to start at login and adds the Claude Code hooks.
# Safe to run again after pulling an update.
#
# Environment:
#   BASIC_HOOKS=1        only the hook events older Claude Code versions know
#   NO_LOAD=1            write the files but do not (re)start the app
#   CLAUDE_SETTINGS=…    settings file to edit (default ~/.claude/settings.json)
#   LAUNCH_AGENTS_DIR=…  where to put the login item (default ~/Library/LaunchAgents)
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
LABEL="local.claude-touchbar"
SETTINGS="${CLAUDE_SETTINGS:-$HOME/.claude/settings.json}"
AGENTS="${LAUNCH_AGENTS_DIR:-$HOME/Library/LaunchAgents}"
PLIST="$AGENTS/$LABEL.plist"

[ "$(uname)" = Darwin ] || { echo "This only works on macOS."; exit 1; }
command -v clang >/dev/null 2>&1 || { echo "clang not found. Install the Command Line Tools: xcode-select --install"; exit 1; }
pgrep -x TouchBarServer >/dev/null 2>&1 || echo "Warning: no Touch Bar found on this Mac. Installing anyway."

"$DIR/build.sh"
chmod +x "$DIR/hook.sh"

mkdir -p "$AGENTS"
BIN="$(printf '%s' "$DIR/ClaudeTouchBar.app/Contents/MacOS/ClaudeTouchBar" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g')"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>$BIN</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<dict>
		<key>SuccessfulExit</key>
		<false/>
	</dict>
	<key>ThrottleInterval</key>
	<integer>30</integer>
	<key>LimitLoadToSessionType</key>
	<string>Aqua</string>
	<key>ProcessType</key>
	<string>Interactive</string>
</dict>
</plist>
EOF
echo "Login item: $PLIST"

python3 "$DIR/tools/settings_hooks.py" add "$DIR/hook.sh" "$SETTINGS" ${BASIC_HOOKS:+--basic}

if [ -z "$NO_LOAD" ]; then
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  sleep 1
  launchctl bootstrap "gui/$(id -u)" "$PLIST"
  echo "Started. Look for the spark next to the brightness control on the Touch Bar."
fi
