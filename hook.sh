#!/bin/sh
# Hook Claude Code: zapisuje stan sesji dla wskaźnika na Touch Barze.
# Użycie: hook.sh thinking|writing|tool|waiting|done|end   (JSON hooka na stdin)
dir="$HOME/.claude/touchbar/sessions"
input=$(cat)
field() {
  printf '%s' "$input" | grep -o "\"$1\" *: *\"[^\"]*\"" | head -1 | sed 's/.*: *"\(.*\)"/\1/'
}
sid=$(field session_id | tr -cd 'A-Za-z0-9_-')
[ -n "$sid" ] || exit 0
mkdir -p "$dir"
state="$1"
# Pytanie do użytkownika albo plan do akceptacji = Claude czeka, a nie pracuje.
if [ "$state" = tool ]; then
  case "$(field tool_name)" in
    AskUserQuestion|ExitPlanMode) state=waiting ;;
  esac
fi
# „Piszę” to sygnał pomocniczy (leci w tle): może tylko podmienić „myślę”,
# nigdy nie nadpisuje pracy narzędzia, czekania ani zakończenia.
if [ "$state" = writing ]; then
  [ "$(head -1 "$dir/$sid" 2>/dev/null)" = thinking ] || exit 0
fi
if [ "$state" = end ]; then
  rm -f "$dir/$sid"
else
  printf '%s\n%s\n' "$state" "$(field transcript_path)" > "$dir/$sid.tmp" && mv "$dir/$sid.tmp" "$dir/$sid"
fi
exit 0
