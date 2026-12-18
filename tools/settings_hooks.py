#!/usr/bin/env python3
"""Add or remove the Touch Bar indicator hooks in Claude Code's settings.json.

Usage: settings_hooks.py add|remove <path to hook.sh> <path to settings.json> [--basic]

Everything else in the settings file is left untouched. A backup of the previous
file is written next to it as settings.json.bak-touchbar.
"""
import json
import os
import shutil
import sys

# Hook event -> state written by hook.sh ("end" removes the session's state file).
EVENTS = {
    "UserPromptSubmit": "thinking",
    "PreToolUse": "tool",
    "PostToolUse": "thinking",
    "PostToolUseFailure": "thinking",
    "PermissionRequest": "waiting",
    "PermissionDenied": "thinking",
    "Stop": "done",
    "StopFailure": "end",
    "Interrupt": "end",
    "SessionEnd": "end",
}
# Events that older Claude Code versions already know (--basic).
BASIC = ("UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop", "SessionEnd")


def main():
    args = [a for a in sys.argv[1:] if a != "--basic"]
    basic = "--basic" in sys.argv[1:]
    if len(args) != 3 or args[0] not in ("add", "remove"):
        sys.exit(__doc__)
    action, hook, settings = args

    data = {}
    if os.path.exists(settings):
        with open(settings, encoding="utf-8") as f:
            data = json.load(f)  # invalid JSON: stop here rather than overwrite it
        shutil.copy2(settings, settings + ".bak-touchbar")
    if not isinstance(data, dict):
        sys.exit(f"{settings}: expected a JSON object")

    hooks = data.get("hooks") or {}
    # Drop our previous entries (recognised by the hook.sh path), keep everyone else's.
    for event in list(hooks):
        groups = []
        for group in hooks[event]:
            kept = [h for h in group.get("hooks", []) if hook not in h.get("command", "")]
            if kept:
                groups.append(dict(group, hooks=kept))
        if groups:
            hooks[event] = groups
        else:
            del hooks[event]

    if action == "add":
        quoted = "'" + hook.replace("'", "'\\''") + "'"
        for event, state in EVENTS.items():
            if basic and event not in BASIC:
                continue
            hooks.setdefault(event, []).append({
                "hooks": [{
                    "type": "command",
                    "command": f"{quoted} {state} 2>/dev/null || true",
                    "timeout": 5,
                }]
            })

    if hooks:
        data["hooks"] = hooks
    else:
        data.pop("hooks", None)

    os.makedirs(os.path.dirname(os.path.abspath(settings)), exist_ok=True)
    tmp = settings + ".tmp-touchbar"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
        f.write("\n")
    os.replace(tmp, settings)
    print(f"{settings}: hooks {'added' if action == 'add' else 'removed'}"
          + (" (basic set)" if basic and action == "add" else ""))


if __name__ == "__main__":
    main()
