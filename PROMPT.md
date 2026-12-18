# Prompts for Claude Code

Two prompts you can paste into Claude Code on a MacBook Pro with a Touch Bar. The first installs this repository. The second explains the whole solution, so Claude can build it from scratch or change it to your taste.

Polska wersja: [PROMPT.pl.md](PROMPT.pl.md)

## 1. Install this repository and check that it works

```text
I want the Touch Bar status indicator for Claude from
https://github.com/berni73/touchbar-claude-status installed on this Mac.

It is a small app that puts one button on the MacBook Touch Bar showing what Claude Code
is doing (thinking, working, waiting for me, done). It learns the state from hooks in
~/.claude/settings.json, and it starts at login through a LaunchAgent.

Please do it in this order:

1. Check that this Mac has a Touch Bar (the TouchBarServer process is running) and that
   clang is available. If either is missing, stop and tell me.
2. Clone the repository into ~/touchbar-claude-status. Read install.sh, hook.sh and
   tools/settings_hooks.py before running anything, and tell me in a few lines what they
   will change on my machine: the LaunchAgent, and the hooks added to my settings file.
   Wait for my OK.
3. Run ./install.sh. If Claude Code then reports unknown hook events, run it again with
   BASIC_HOOKS=1.
4. Verify it instead of asking me to look:
   - the agent is running: launchctl print gui/$(id -u)/local.claude-touchbar
   - while you run a command, ~/.claude/touchbar/current says "working" (or "pracuję")
   - my other settings and hooks in ~/.claude/settings.json are unchanged (a backup is at
     settings.json.bak-touchbar)
   - take a picture of the bar with `screencapture -b`. If it comes out black, the bar has
     switched itself off because I have not touched the keyboard for a minute. That is not
     a failure; say so rather than guessing.
5. Tell me what you verified and what you could not (you cannot physically tap the bar,
   so ask me to tap the button once and read ~/.claude/touchbar/tap.log afterwards).

Do not change the app's code unless something fails, and do not remove anything from my
settings file that the installer did not add.
```

## 2. Build it from scratch

```text
I want a small native macOS app that shows on my MacBook Pro's Touch Bar what Claude Code
is doing, so I can see at a glance whether it is thinking, working, waiting for me or
done, also when I am in another app. When several conversations run at once I want to see
all of them and switch to one with a tap.

Behaviour I am after:
- One button next to the brightness control: a spark icon animated by the most urgent
  state across all sessions, with a one-word caption (thinking / working / waiting / done).
  Orange background when any session waits for me. With several active sessions, a small
  "×N" counter, and a green dot when one of them has finished.
- Tapping it when two or more sessions are active shows large buttons in the app area of
  the Touch Bar, one per session, each with the conversation title and its state. Tapping
  one opens that conversation in the Claude desktop app. The large buttons STAY after
  that, so I can hop between conversations; they hide when I tap the small button again,
  use the close box, or leave them untouched for 30 seconds.
- With exactly one active session, a tap opens that conversation directly.
- A finished session keeps its "done" mark until I look at that conversation, 15 minutes
  at most.
- It starts at login and comes back by itself after a crash.

What I already know, so you do not have to rediscover it:

State comes from Claude Code hooks in ~/.claude/settings.json. Each hook calls a tiny
shell script with the state as its argument; the script reads the hook's JSON from stdin
and writes one file per session under ~/.claude/touchbar/sessions/<session_id> (line 1:
state, line 2: transcript_path). Mapping: UserPromptSubmit, PostToolUse,
PostToolUseFailure and PermissionDenied mean thinking; PreToolUse means working, except
AskUserQuestion and ExitPlanMode, which mean waiting; PermissionRequest means waiting;
Stop means done; StopFailure, Interrupt and SessionEnd remove the file. The app polls
that folder a few times a second. Merge the hooks into the existing settings file, never
replace it, and keep a backup.

The Touch Bar side uses Apple's private DFRFoundation API, the way MTMR and Pock do:
+[NSTouchBarItem addSystemTrayItem:] plus DFRElementSetControlStripPresenceForIdentifier
put a custom item into the Control Strip, and
+[NSTouchBar presentSystemModalTouchBar:systemTrayItemIdentifier:] shows a bar over the
app area. Load the symbols with dlopen/dlsym so nothing private is linked. A single
Objective-C file compiled with clang from the Command Line Tools is enough; Xcode is not
needed. Sign it ad hoc and run it as an accessory app (LSUIElement).

Facts measured on a 2019 16" MacBook Pro with macOS 26:
- The Control Strip shows only ONE extra item at a time (a second addSystemTrayItem
  replaces the first) and its width is fixed at about 55 pt; a wider view is clipped.
  That is why per-session buttons have to live in the system-modal bar.
- The working arrangement is two processes: the main one owns the Control Strip item and
  launches a helper that presents the modal bar (identifier nil). Start the helper a
  couple of seconds after the item is registered, and dismiss before presenting again.
  They talk through small files in ~/.claude/touchbar.
- The Control Strip can drop the item after sleep, so re-assert its presence on wake and
  every 30 seconds or so.
- A conversation opens in the Claude desktop app with
  claude://code/continue?session=local_<id>. The hook's session_id maps to that id through
  ~/Library/Application Support/Claude/claude-code-sessions/*/*/local_*.json (fields
  cliSessionId, sessionId, title, lastFocusedAt in milliseconds, written a few seconds
  late). These are undocumented internals; expect them to change.
- Thinking and writing cannot be told apart live. The transcript .jsonl is written only
  after a whole message, and the MessageDisplay hook fires for some short messages only,
  after the fact. Do not spend time on a "writing" state.
- If the user interrupts a turn and no hook fires, the last user entry in the transcript
  starts with "[Request interrupted by user". Use it as a fallback, and only trust an
  entry that is newer than the state file.

How to verify, since you cannot touch the bar:
- `screencapture -b out.png` photographs the Touch Bar. It is BLACK whenever the bar has
  switched itself off after about a minute without keyboard input (check HIDIdleTime with
  `ioreg -c IOHIDSystem`). Never conclude from a black screenshot that the app hid
  something. Crop to the right part before looking, because the middle shows the typing
  suggestions of whatever I am writing.
- Give the app a file-based test tap (for example, writing to ~/.claude/touchbar/tap acts
  like a tap) and a log of taps, a `--render file.png` mode that draws its button images
  to a file, and a file with the current state. Then you can test every path yourself.
- Test the hook script by piping sample JSON into it before wiring it into settings.

Ask me before you start about anything that is a matter of taste (captions and language,
whether the large buttons should appear by themselves or only on tap), and before changing
~/.claude/settings.json or adding the login item. At the end tell me plainly what you
tested and what only I can test by tapping.

A finished implementation is at https://github.com/berni73/touchbar-claude-status if you
want to compare or start from it.
```
