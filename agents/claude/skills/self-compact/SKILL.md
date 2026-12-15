---
name: self-compact
description: Compact or clear your own Claude Code conversation and resume automatically afterwards. Use when asked to self-compact or self-clear, or when context is running out at a natural checkpoint of long autonomous work and the task must keep going without the user. Requires a Herdr pane (HERDR_ENV=1).
---

# Self-Compact and Self-Clear

Runs `/compact` or `/clear` on this conversation once the current turn ends, then submits a follow-up message so work resumes without the user.

- **Compact** (default): the next context starts from a summary. Use it to continue the same task
- **Clear**: the next context starts empty, knowing only the follow-up message. Use it when asked to, or when the next step
	stands alone and a handoff file describes it fully

1. Pick a checkpoint: no background work or subagents you are waiting on
2. Write anything that must not be lost (plan, next steps, exact commands) to a file under `.local`, not the scratchpad: `/clear`
	assigns a new one. For a clear this file is the whole handoff: include the goal, the user's constraints and decisions,
	what is done, and the paths you work in
3. Run the script as the **last tool call** of the turn:

	```bash
	~/.claude/bin/claude-self-compact.sh --continue "Continue with <next step>; plan is in .local/<file>" "Keep <what matters> in the summary"
	```

	```bash
	~/.claude/bin/claude-self-compact.sh --clear --continue "Read <absolute path>/.local/<file> and continue with <next step>"
	```

4. End the turn immediately, in 1 short line. The script waits for the turn to end; it gives up after 5 minutes

Arguments, texts are limited to about 500 characters, newlines become spaces:

- `--clear`: run `/clear` instead of `/compact`. Requires `--continue`, takes no instructions
- `--continue MESSAGE`: the message that resumes you. Must be plain text, not starting with `/` or `!`
- Remaining arguments, optional: instructions for `/compact`

Checkouts claimed with the `occupy` skill stay yours through both. After a clear, a hook lists them in the new context, so
release the ones the next step does not need before clearing.

If the script exits non-zero, it scheduled nothing new. When it reports one already pending, end the turn as in step 4. Otherwise tell the user and carry on without compacting or clearing.

The script does not type over the user. It sends a Herdr notification and stops if the input box holds a draft or a dialog is open, the agent is busy afterwards, or the command did not finish in time (15 minutes for `/compact`, 1 for `/clear`). Log: `~/.cache/claude-self-compact.log`.
