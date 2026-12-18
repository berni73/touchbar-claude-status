# Touch Bar status for Claude

A small macOS app that shows on the MacBook Touch Bar what Claude Code is doing right now: thinking, running a tool, waiting for you, or done. With several conversations running at once, one tap lists them with their titles and states, and tapping one switches the Claude desktop app to it.

Polska wersja: [README.pl.md](README.pl.md)

![Small button states (left) and the conversation buttons (right)](docs/preview.png)

Unofficial project. Not affiliated with or endorsed by Anthropic or Apple.

## What you get

- **One button next to the brightness control.** A spark animated by the most urgent state across all your sessions, with a one-word caption.
- **Orange background** when any conversation is waiting for your permission or answer.
- **`×N` and a green dot** when several conversations are active and one of them has already finished.
- **Tap with two or more active conversations:** large buttons appear in the app area of the Touch Bar, one per conversation, with its title and state. Tap one to open that conversation in the Claude desktop app. The buttons stay, so you can hop between conversations; they hide when you tap the small button again, use the close box, or leave them untouched for 30 seconds.
- **Tap with one active conversation:** opens it directly.
- A finished conversation keeps its "done" mark until you look at it (15 minutes at most).

Captions are in Polish on a Mac whose system language is Polish and in English everywhere else.

## Requirements

- A MacBook Pro with a Touch Bar.
- Xcode Command Line Tools (`xcode-select --install`). Full Xcode is not needed.
- Claude Code with hooks support. Switching conversations needs the Claude desktop app; sessions started from a terminal still show their state.

Tested on a MacBook Pro 16" 2019 (Intel) with macOS 26.5.

## Install

```bash
git clone https://github.com/berni73/touchbar-claude-status.git
cd touchbar-claude-status
./install.sh
```

The installer does three things:

1. Builds `ClaudeTouchBar.app` in this folder.
2. Adds a login item (`~/Library/LaunchAgents/local.claude-touchbar.plist`) so the app starts with your session and comes back if it crashes.
3. Adds hooks to `~/.claude/settings.json`. The previous file is saved next to it as `settings.json.bak-touchbar`; your other settings and hooks are kept.

Keep the folder where you cloned it: the login item and the hooks point at files inside it. Run `./install.sh` again after moving it or after pulling an update.

If Claude Code complains about unknown hook events (older versions), install with the smaller set:

```bash
BASIC_HOOKS=1 ./install.sh
```

To remove everything:

```bash
./uninstall.sh
```

## How it works

```
Claude Code hooks ──> hook.sh ──> ~/.claude/touchbar/sessions/<session_id>
                                              │
                    ClaudeTouchBar.app polls these files (2.5 times a second)
                                              │
                     small button in the Control Strip + large buttons on demand
```

- **Hooks.** Each hook calls `hook.sh <state>`, which writes one small file per session: the state on the first line, the transcript path on the second.

  | Hook event | State |
  |---|---|
  | `UserPromptSubmit`, `PostToolUse`, `PostToolUseFailure`, `PermissionDenied` | thinking |
  | `PreToolUse` | working (waiting, if the tool is a question to you or a plan to approve) |
  | `PermissionRequest` | waiting |
  | `Stop` | done |
  | `StopFailure`, `Interrupt`, `SessionEnd` | session removed |

- **Small button.** Placed in the Control Strip through the private `DFRFoundation` API (the same approach as MTMR and Pock). The Control Strip accepts a single extra button of fixed width (about 55 pt), which is why everything is packed into one.
- **Large buttons.** A second process (`ClaudeTouchBar --overlay`, started by the main one) presents them as a system-modal Touch Bar.
- **Switching conversations.** The app maps the hook's `session_id` to a desktop conversation by reading `~/Library/Application Support/Claude/claude-code-sessions/*/*/local_*.json` (fields `cliSessionId`, `sessionId`, `title`, `lastFocusedAt`) and opens `claude://code/continue?session=local_<id>`.
- **Interrupted turns.** If the `Interrupt` hook does not fire, the app notices the `[Request interrupted by user]` entry at the end of the transcript and clears the state.

Everything stays on your Mac. The app reads local files and sends nothing anywhere.

## Limits you should know about

- **Private and undocumented interfaces.** The Touch Bar API is private to Apple, and the deep link and the session store are internals of the Claude desktop app. Any of them can change with an update and break the app.
- **No separate "writing" state.** Claude Code gives no reliable live signal for the moment thinking ends and the reply starts, so both show as "thinking". The transcript is only written after a whole message, and the `MessageDisplay` hook fires for some short messages only, and after the fact.
- **Global hooks.** They run in every Claude Code session on the Mac. Each call takes about 35 ms.
- **The large buttons cover the app's own Touch Bar controls** (typing suggestions, for example) while they are shown.
- **Not notarized.** The app is built and ad-hoc signed locally, so it runs on the Mac that built it.

## Testing without touching the bar

| What | How |
|---|---|
| Current state | `cat ~/.claude/touchbar/current` (first line: states; then one line per active conversation) |
| Simulate a tap on the small button | `echo 1 > ~/.claude/touchbar/tap` |
| Simulate picking a conversation | `echo sid:<start of session id> > ~/.claude/touchbar/tap` |
| What taps did | `tail ~/.claude/touchbar/tap.log` |
| Draw sample looks to a file | `ClaudeTouchBar.app/Contents/MacOS/ClaudeTouchBar --render out.png en` |
| Use a separate set of state files | `CLAUDE_TOUCHBAR_DIR=/some/dir` |
| Restart after a rebuild | `launchctl kickstart -k gui/$(id -u)/local.claude-touchbar` |

`screencapture -b file.png` takes a picture of the Touch Bar, but the picture is black whenever the bar has switched itself off after about a minute without keyboard input. Check the idle time before drawing conclusions from a black screenshot.

## Troubleshooting

- **No spark on the bar.** Run the restart command above, then check `launchctl print gui/$(id -u)/local.claude-touchbar | grep state`.
- **The spark never animates.** The hooks are not firing. Check that `~/.claude/settings.json` contains the `hook.sh` entries and that files appear in `~/.claude/touchbar/sessions/` while Claude works.
- **A tap opens the Claude app but not the conversation.** The session is not in the desktop app's store (a terminal session), or the desktop app changed its deep link.

## Build it yourself with Claude

[PROMPT.md](PROMPT.md) contains two prompts for Claude Code: one that installs this repository on your Mac and checks that it works, and one that describes the whole solution so Claude can build it from scratch or adapt it.

Code comments and log messages are in Polish.

## License

MIT, see [LICENSE](LICENSE).
