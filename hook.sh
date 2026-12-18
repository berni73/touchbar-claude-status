#!/bin/sh
# Claude Code hook: records the session state for the Touch Bar indicator.
# Usage: hook.sh thinking|writing|tool|waiting|done|end   (the hook's JSON on stdin)
dir="$HOME/.claude/touchbar/sessions"
input=$(cat)
field() {
  printf '%s' "$input" | grep -o "\"$1\" *: *\"[^\"]*\"" | head -1 | sed 's/.*: *"\(.*\)"/\1/'
}
sid=$(field session_id | tr -cd 'A-Za-z0-9_-')
[ -n "$sid" ] || exit 0
mkdir -p "$dir"
state="$1"
# A question to the user or a plan to approve = Claude is waiting, not working.
if [ "$state" = tool ]; then
  case "$(field tool_name)" in
    AskUserQuestion|ExitPlanMode) state=waiting ;;
  esac
fi
# “Writing” is an auxiliary signal (it runs in the background): it may only replace
# “thinking”, never a running tool, waiting or done.
if [ "$state" = writing ]; then
  [ "$(head -1 "$dir/$sid" 2>/dev/null)" = thinking ] || exit 0
fi
if [ "$state" = end ]; then
  rm -f "$dir/$sid"
else
  printf '%s\n%s\n' "$state" "$(field transcript_path)" > "$dir/$sid.tmp" && mv "$dir/$sid.tmp" "$dir/$sid"
fi
exit 0
