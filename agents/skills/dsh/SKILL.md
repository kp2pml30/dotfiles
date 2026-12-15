---
name: dsh
description: Use when delegating a task, review or research to DeepSeek Harness (`dsh`, ChatGPT Codex models) — nearly always over ACP, together with the `acp` skill; rarely one-shot headless runs, or sending a message into a user's running dsh-tui session. Also use when the user says /dsh or asks to "ask dsh / deepseek".
---

# dsh — DeepSeek Harness

**99.9% of the time you want ACP:** load the `acp` skill for the protocol, and read *ACP Sessions* below for what is
specific to dsh. The other 2 ways in are rare exceptions:

|Way|Use for|Models|
|---|---|---|
|**ACP** (`dsh --profile acp`)|All delegation: work you own; steer, cancel, approve, run several sessions|Codex|
|**Headless** (`dsh headless`)|1 fire-and-forget task that runs until done, 1 answer|Codex|
|**Inject** into a live `dsh-tui`|A session the user already runs. Only when asked|Whatever it uses|

**Always use Codex** (`openai-codex`, covered by the ChatGPT subscription).

**Subagent models:** in `dsh tui`, `subagent` takes `provider`, `model` and `reasoning_effort`, and `list_subagent_models`
shows the routes (`standard`, `ptc`, `cordis` presets). In headless and ACP it inherits the parent's model, so use
`workflow`'s `agent(prompt, {provider, model})` there.

## Non-negotiables

- **Close stdin on headless.** Without a task argument, a non-TTY stdin *is* the task. Always `</dev/null` or pipe the
	task in
- **Never start interactive commands bare.** `dsh-tui` and `dsh tui` take over the terminal and hang the Bash tool.
	If you need a TUI, run it in tmux or herdr
- **Keep logs.** Events go to a file in your scratchpad; stderr also gets a file, not `/dev/null`
- **`read-only` is not a hard limit on ACP.** The AI agent can ask to escalate, so reject every permission request

## ACP Sessions

Served by `@openma/deepseek-harness-acp`. Follow the `acp` skill with this server command:

```bash
DSH_PERMISSION_MODE=read-only dsh --profile acp
```

### Model And Mode

Set model, effort and mode on every new session. Switching saves them as defaults in the unmanaged
`~/.dsh/profiles/acp/cordis.patch.yml`, so a fresh session otherwise inherits whatever the last one picked. That saved
row also outranks the Nix default permanently.

- **Models** (`configId:"model"`): default `openai-codex::gpt-6.3-astra`; also `gpt-6.2-astra`, `gpt-6.2-sol`, `gpt-6.1-sol`,
	`gpt-6.1-terra`, `gpt-6-astra`, `gpt-6-sol`, `gpt-6-luna`, `gpt-5.6-sol`, `gpt-5.6-terra`, `gpt-5.6-luna`, all with the
	`openai-codex::` prefix
- **Effort** (`configId:"effort"`): default `high`
- **Modes** (`session/set_mode`): `read-only`, `workspace-write`, `danger-full-access`;
	`DSH_PERMISSION_MODE` only sets the server's start value for new sessions
- **Codex:** reuses the sign-in from `/auth login openai-codex` in dsh-tui. When signed out, `session/new` still
	succeeds on the default model, then the prompt fails with `Provider is not configured: openai-codex`. Restart the
	server after signing in
- **Never use `DSH_MODEL`:** it pairs with the saved default provider, and a mismatch silently falls back to another
	model (only a stderr warning)

### Prompts

- **Overlapping prompts:** during a turn a second `session/prompt` is steered in and answers `end_turn` at once, which
	looks like completion
- **Leading `/`:** text such as `/status` or `/compact` runs as a command with no model turn
- **Web search:** native `web_search` fails here without a DeepSeek key, so tell the task to use
	`mcp__brave__brave_web_search`

To add to a turn that is already running, steer it. The message lands in that turn, and the original `session/prompt`
stays in charge of output and completion:

```bash
jq -n --arg s "$SID" --rawfile t "$L.steer" '{sessionId:$s,prompt:[{type:"text",text:$t}],_meta:{steering:{idleBehavior:"promptRequired"}}}' | call 6 _session/steering; res 6
```

Expect `{"outcome":"injected"}`. Anything else means nothing was injected: wait for the running prompt's response,
then send a normal `session/prompt`.

### Approvals And Updates

- **Options:** `allow-once`, `allow-always` (for this session), `reject-once`
- `read-only` asks when the sandbox blocks a write, and allowing it performs the write. `danger-full-access` never asks
- `session_info_update` also carries subagent lifecycle, including a finished subagent's `stopReason`

### Stop And Resume

- `session/close` leaves the session on disk. On SIGTERM the server drains and exits `0`
- `session/list` and `session/resume` work from any server process, but only 1 process may hold a session
- A resumed session keeps its own mode, which can differ from `DSH_PERMISSION_MODE`: check `modes.currentModeId`
- Its model may be reported wrongly, so set the model again before prompting

## Headless Runs

```bash
L=<scratchpad>/dsh-<topic>  # unique per run
cd <workdir> && DSH_PERMISSION_MODE=read-only dsh headless --json "<task>" </dev/null 2>"$L.err" >"$L.jsonl"
echo "exit=$?"; jq -r 'select(.type=="final").text' "$L.jsonl"
```

1. **Workdir:** the invocation cwd; it becomes the sandbox workspace root. There is no `--cd` flag
2. **Permission modes:** pinned at session creation, so `DSH_PERMISSION_MODE` only affects fresh sessions
	- `read-only` — queries, reviews, research. Writes fail, escalation is denied
	- `workspace-write` — the default; writes inside the workdir only. Network and processes are not sandboxed
	- `danger-full-access` — implementation per user preference; no sandbox, approval `never`
3. **Approvals:** there is no channel; anything needing approval is denied, never auto-approved
4. **Model:** default `openai-codex` / `gpt-6.3-astra`, effort `high` (`codexPatch` in `nix/personal/agent/dsh.nix`).
	Override for a quick task, with `--patch` before any other option:

	```bash
	dsh headless --patch <(printf -- '- id: agent-default-model\n  config: {provider: openai-codex, model: gpt-6-luna, reasoningEffort: low}\n') --json ...
	```

	- Codex efforts: `minimal`, `low`, `medium`, `high`, `xhigh`, `max`
	- Signed out of Codex: exit `1` with `Provider is not configured: openai-codex` on stderr and an empty `final`
5. **Long tasks:** run with `run_in_background`; its exit notifies you. There is no heartbeat before the first step
	commits. dsh's own bash calls default to a 60 s timeout; overruns move to background jobs
6. **Without `--json`:** stdout is the final answer only; stderr carries the full reasoning (`dsh: reasoning:`)
7. **Stopping:** it exits by itself at turn end. To abort, stop the background task

### `--json` Events

1 JSON object per line, committed per step, not streamed per token:

|Type|Fields|
|---|---|
|`session`|`sessionId` (`session-<uuid>`), `cwd` — first, unless a usage error emits a lone `error`|
|`status`|`phase`: `turn_start`, `step_start`, `step_end` (+`usage`), `turn_end` (+`reason.kind`)|
|`thinking`, `text`|`text`|
|`tool_call`|`callId`, `tool`, `input`|
|`tool_result`|`callId`, `status` (`completed` / `error`), `result`|
|`final`|`text`, never truncated — the last assistant message only|
|`error`|`message`; runner failure, no `final` follows|

Other strings are capped at 8 KiB. Exit `0` iff `turn_end.reason.kind == "completed"`; an in-turn failure still
emits `final`, so check the exit code.

A long answer split over several messages loses its start in `final`, and the earlier `text` events are capped. Read
the whole reply from the session log (see *Sessions*):

```bash
zstdcat ~/.dsh/sessions/*/"$(jq -r 'select(.type=="session").sessionId' "$L.jsonl")"/session.v4.jsonl.zstd |
	jq -r 'select(.type=="assistant/message") | .data.message.content[]? | select(.type=="text") | .text'
```

Useful filters:

```bash
jq -r 'select(.type=="session").sessionId' "$L.jsonl"
jq -c 'select(.type=="tool_call") | {tool, input}' "$L.jsonl"
jq -c 'select(.type=="tool_result" and .status=="error")' "$L.jsonl"
```

### Follow-ups

```bash
cd <same workdir> && dsh headless --json --session-id session-<uuid> "<follow-up>" </dev/null ...
```

- Must run from the session's original cwd, else it is refused
- Only 1 process may hold a session (`flock` on `session.lock`); don't resume a session a TUI has open
- A resumed session keeps its original permission mode
- TUI and ACP sessions (bare UUID ids) are refused headless: their agent preset doesn't exist there

## Live dsh-tui Sessions

Each open chat listens on a Unix socket. One-way: you send, then read the reply from the session log.

1. **Find it:** `~/.dsh-tui/inject/servers.json` lists `pid`, `sessionId`, `cwd`, `socketPath`. Check the `pid`
	is alive (`kill -0`); stale entries and `.sock` files linger. An entry may exist even when listening failed
2. **Send:**

	```bash
	jq -nc --arg t "<message>" '{type:"prompt.append",text:$t}, {type:"command.execute",command:"prompt.submit"}' \
		| socat - UNIX-CONNECT:<socketPath>
	```

	- Submits the **whole input box**, including anything the user half-typed — never inject into the user's session
		without their consent
	- Queued after the current turn if one is running. Slash commands are not interpreted
	- Needs the chat screen: a fresh dsh-tui on its home screen accepts the connection but drops the prompt.
		Start the chat with a first message typed via tmux / herdr
	- Socket paths over 108 bytes cannot bind (`AF_UNIX` limit), e.g. under a long `HOME`
3. **Read the reply:** the session log is zstd JSONL, readable while live:

	```bash
	F=$(echo ~/.dsh/sessions/*/<sessionId>/session.v4.jsonl.zstd)
	zstdcat "$F" | jq -r 'select(.type=="assistant/message") | .data.message.content[] | select(.type=="text") | .text' | tail
	zstdcat "$F" | jq -c 'select(.type=="turn/end") | .data' | tail -1   # done when the turn count matches
	```

4. **Completion:** nothing notifies you. Poll for `turn/end` in `Monitor`, and also `kill -0` the `pid`: a crashed TUI
	never writes it
5. **Shutdown:** the socket has no quit command, so a TUI you started needs `tmux kill-session`. Leave the user's alone

## Sessions

- Logs: `~/.dsh/sessions/<mangled cwd>/<id>/session.v4.jsonl.zstd`, e.g. `--home-kp2pml30-dotfiles--`
- Ids: headless `session-<uuid>`, dsh-tui and ACP bare UUID; titles for TUI sessions in
	`~/.dsh-tui/session-index.json`
- `ls ~/.dsh/sessions/*/`, or `session/list` on ACP
- Reopen in the TUI: `dsh-tui --resume <id>` (interactive — tmux / herdr only)

## Cost

About 9-11k input tokens of base prompt per session, even for a 1-word answer. Batch related questions into 1 run, or
keep 1 ACP session so later turns hit the cache.

**Weekly usage:** `codex-usage.sh` in this skill's directory prints `codex week N% resets in Hh`, read from the ChatGPT
backend with the dsh Codex credentials. Needs `curl` and `jq`. Check it before delegating when the user set a Codex cap
