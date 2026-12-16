---
name: occupy
description: Claim git checkouts and ports so that concurrent Claude sessions on this machine do not collide. Use before modifying files, building or switching branches in a git checkout, when you need a free checkout or worktree of a repo others may be using, before starting a server on a port, or when asked who holds a checkout or port.
---

# Occupying Checkouts

```bash
~/.claude/skills/occupy/occupy.py <command>
```

Registry: `~/.cache/claude-occupy/db.sqlite`. A claim belongs to your Claude process: it dies with it and survives `/clear`
and compaction.

A target is `dir:<path>` or `port:<number>`; without a kind it is a path.

`<repo>` is a path to any checkout of the repo, or a name (`node`, `core/node`) looked up from the current directory
upwards: the nearest parent with a matching clone in it, or 1 level below it, wins.

1. Need some checkout of a repo: `pick dir:<repo> "<what you do>"` prints the path of a claimed free checkout.
	It prefers existing sibling worktrees named `<repo>-*` (they are pre-warmed: build caches, direnv) over the main clone,
	and skips ones that are claimed, dirty, mid-rebase or similar, hold unpushed commits, or have non-shell processes inside.
	The picked tree may sit on someone else's branch: detach or create your own branch before committing.
	The main clone is the last resort, prefer `new` over taking it
2. Nothing free: `new dir:<repo> <slug> <ref> "<what>"` adds a detached worktree `<repo>-<slug>` beside the main clone and claims
	it. Slug = topic or ticket. When its branch is pushed, remove it (`git worktree remove`) and `release` its path
3. Need a specific checkout (a PR branch already lives there, the user named it): `claim dir:<path> "<what>"`.
	If it is held, ask the user; `--force` only when they say so. `this session already held it` means that you or
	a subagent already work there
4. Launched inside a checkout: claim it at the start
5. Done with a checkout: `release dir:<path>`; bare `release` drops all claims of this session. Leave the tree clean
6. Subagents share your identity: `pick` never returns a checkout you already hold, so pick once per subagent and hand it the
	path. Subagents must not release
7. Claim even if you only `cd` in: the Bash tool's cwd resets, so nothing else reveals your presence

# Occupying Ports

1. Need any port: `pick port: "<what will listen>"` prints the number of a claimed port that nothing uses. Call it once per port
2. Need a specific port: `claim port:<number> "<what>"`. It also succeeds when an unclaimed process uses the port, and names
	that process if it is yours to see: find out whose it is before stopping it
3. Stopped the server: `release port:<number>`

# Finding the Holder

`list` shows who holds what, `list --json` adds the Claude session ID; `gc` drops claims of dead sessions, except on ports
still in use.

The holder may be gone in 2 ways:

- `stale`: its session ended. Claiming the target takes it over and tells whose it was. A server it left behind still uses the
	port
- `live` port marked `not in use`: the session is there, but its server is not running, maybe not yet. Ask before taking it

Claims made inside Herdr record its session, workspace, tab and pane as of the claim. To look at a holder:

```bash
herdr --session <herdr_session> pane get <herdr_pane>
```

# After `/clear`

A `SessionStart` hook (`occupy.py session-start`) lists the claims you still hold. Release those the new task does not need.
