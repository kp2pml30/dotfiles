---
name: claude-usage
description: Read this Claude account's current session and weekly usage limits (percent used and reset time). Use when asked how much Claude usage or quota is left, before starting long or parallel work that could hit the limit, or when deciding whether to delegate to another harness instead.
---

# Claude Usage

```bash
~/.claude/skills/claude-usage/claude-usage.sh
```

Prints 2 lines:

```text
session N% resets <when>
week N% resets <when>
```

It starts a throwaway Claude TUI in a private tmux server, runs `/usage` and parses the screen, so expect 5-45 seconds.
It counts as a short session of its own.

- `CLAUDE_USAGE_TIMEOUT`: seconds to wait for each screen, default 45
- `CLAUDE_USAGE_DIR`: folder the TUI starts in, default `~/dotfiles`. Must already be trusted by Claude: the trust
	dialog is never answered

On failure it exits non-zero and prints the last 30 lines of the screen to stderr. A changed `/usage` layout shows up
as `could not parse /usage`.
