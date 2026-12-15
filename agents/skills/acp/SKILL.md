---
name: acp
description: Drive another AI agent over ACP (Agent Client Protocol) from a shell — start a stdio server, open long-lived multi-turn sessions, pick model and mode, prompt, watch progress, answer approvals, cancel, resume and shut down. Use when delegating to an agent that serves ACP, such as `dsh`, or when the user says /acp.
---

# ACP — Agent Client Protocol

[ACP](https://agentclientprotocol.com) v1 over stdio is newline-delimited JSON-RPC: stdin in, stdout out. 1 server holds
several sessions.

This skill covers the client side, for any server. The server command, model names and quirks come from that server's
own skill, e.g. `dsh`; read it first.

## Non-negotiables

- **Keep logs.** Stdout and stderr each go to a file in your scratchpad, never `/dev/null`
- **Wait with `res` after every request except `session/prompt`.** Servers may run handlers concurrently, so a request
	sent during a model switch can hit an agent that is being replaced
- **1 prompt at a time per session.** Wait for the previous `session/prompt` response before sending the next
- **You own the server.** It runs until told otherwise, so stop it when finished

## Start

Shell tool calls can't hold stdin open, so use a FIFO opened read-write: it never reaches EOF, and needs no helper
process. Run this as a background task of your harness:

```bash
L=<scratchpad>/acp-<topic>; rm -f "$L.in"; mkfifo "$L.in"  # unique per run
<server command> <>"$L.in" >"$L.jsonl" 2>"$L.err"
```

Then define the helpers and open a session. Shell state usually doesn't survive between calls, so repeat the helpers and
the values of `L`, `SID` and `N` (see *Send A Message*) in each:

```bash
L=<same path>
# bounded: opening a FIFO with no reader blocks forever, e.g. after a server crash
send() { [ -p "$L.in" ] && timeout 5 tee "$L.in" >/dev/null; }
call() { jq -c --argjson id "$1" --arg m "$2" '{jsonrpc:"2.0",id:$id,method:$m,params:.}' | send; } # params on stdin
res() { # <id> [seconds]; prints the response to request <id>, fails on timeout
	local i r
	for ((i = 0; i < 2 * ${2:-60}; i++)); do
		r=$(jq -c "select(.id==$1 and (has(\"method\")|not))" "$L.jsonl" 2>/dev/null)
		[ -n "$r" ] && { printf '%s\n' "$r"; return; }
		sleep 0.5
	done
	return 1
}

until [ -p "$L.in" ]; do sleep 0.2; done
jq -n '{protocolVersion:1,clientCapabilities:{}}' | call 1 initialize; res 1
jq -n --arg c <absolute workdir> '{cwd:$c,mcpServers:[]}' | call 2 session/new
SID=$(res 2 | jq -er .result.sessionId)
```

- Use your own increasing ids. Server requests have their own id sequence, so always tell them apart by `method`
- `res` prints errors too: check for `.error` before going on
- The `initialize` response lists the server's capabilities

## Choose Model And Mode

Set them on every new session, before the first prompt, along with any other option you care about, such as effort. The
`session/new` result lists what the server offers: `configOptions` and the older `modes`. It may lack either.

```bash
jq -n --arg s "$SID" '{sessionId:$s,configId:"<option id>",value:"<value>"}' | call 3 session/set_config_option; res 3
jq -n --arg s "$SID" '{sessionId:$s,modeId:"<mode>"}' | call 4 session/set_mode; res 4
```

- Option ids are the server's choice; `category` (`model`, `mode`, …) tells what an option is for
- Use `session/set_mode` only when there is no mode option, or the server's skill says so

## Send A Message

Write the task to a file, which avoids shell quoting and argument size limits. `N` marks where this turn starts in the
log:

```bash
N=$(wc -l <"$L.jsonl")
jq -n --arg s "$SID" --rawfile t "$L.task" '{sessionId:$s,prompt:[{type:"text",text:$t}]}' | call 5 session/prompt
```

## Get Notified

Nothing pings you by itself, so watch the log with whatever wakes you on output (`Monitor` in Claude Code), or poll it.
Use `N` and the id from *Send A Message*: starting at `N` means it can't miss events that land before it is armed. It
must cover 3 things:

1. **Completion:** the response to that `session/prompt`, carrying `stopReason` or `error`
2. **Approval:** a `session/request_permission` request. The turn stalls until you answer it
3. **Crash:** the background server task exiting. No response will follow and the log doesn't show it, so rely on your
	harness reporting the exit, or check that the process is alive

```bash
tail -n +$((N+1)) -F "$L.jsonl" | jq --unbuffered -c 'select(.method=="session/request_permission" or (.id==5 and (has("method")|not))) | {id, method, stop:.result.stopReason, error:.error.message}'
```

Match the response shape, never a bare `grep stopReason`: session updates may carry a `stopReason` too, mid-turn.
`stopReason` values include `end_turn` and `cancelled`; a failed prompt has `error` instead.

## Read The Reply

The reply arrives as `agent_message_chunk` updates, and the log holds every turn, so start at `N`. With several
sessions on 1 server, also filter on `.params.sessionId`.

```bash
tail -n +$((N+1)) "$L.jsonl" | jq -j 'select(.method=="session/update" and .params.update.sessionUpdate=="agent_message_chunk") | .params.update.content.text'
```

## Read Progress

Every `session/update` is in `$L.jsonl` as it happens. Main `.params.update.sessionUpdate` values:

|Value|Meaning|
|---|---|
|`agent_message_chunk`, `agent_thought_chunk`|Reply and reasoning text|
|`tool_call`, `tool_call_update`|`title`, `kind`, `status`: `pending`, `in_progress`, `completed`, `failed`|
|`plan`|The AI agent's todo list|
|`usage_update`|Token accounting|
|`session_info_update`|Session metadata|

```bash
jq -c 'select(.params.update.sessionUpdate=="tool_call") | .params.update | {title, kind}' "$L.jsonl"
```

## Answer Approvals

Reply with the request's own id and an `optionId` from its `.params.options`:

```bash
echo '{"jsonrpc":"2.0","id":<request id>,"result":{"outcome":{"outcome":"selected","optionId":"<option>"}}}' | send
```

A read-only mode may be enforced only by these requests, so allowing one can perform the write.

## Cancel A Turn

A notification, so no id. The pending `session/prompt` then answers with `stopReason: "cancelled"`, and the session
stays usable:

```bash
jq -nc --arg s "$SID" '{jsonrpc:"2.0",method:"session/cancel",params:{sessionId:$s}}' | send
```

Then answer every pending `session/request_permission` with `"result":{"outcome":{"outcome":"cancelled"}}`, else the
turn may never finish.

## Shut Down

1. **1 session:** `session/close` with `{sessionId}`, if supported; the server keeps running
2. **The server:** stop the background task, or send SIGTERM to the process

## Resume

`session/list` shows saved sessions; resume with `session/resume` and `{sessionId, cwd, mcpServers:[]}`. Each is
optional: check `agentCapabilities.sessionCapabilities` in the `initialize` response first.

- History is restored for the AI agent, but old updates aren't replayed
- Check the mode and set the model again before prompting: neither is guaranteed to match a fresh session
