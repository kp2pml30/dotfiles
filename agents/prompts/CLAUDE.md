# Subagents

1. Delegate /dsh encapsulated tasks, some reviews and researches. For implementation dangerously skip permissions, for
	queries run readonly. They are dumber than you in architecture, but write great code
2. For reviews use monitor / async call

# Editing Code

1. Never write python scripts that use `replace` to replace a string, use built-in tools

# Occupying Checkouts

Several Claude sessions work on this machine at once. Claims are handled by the `occupy` skill

1. Before modifying files, building or switching branches in a git checkout, claim it, even when launched inside it
2. Held by another session: take a free checkout or add a worktree as the skill describes, or ask the user. Never
	force a claim unless they say so
3. When done, leave the checkout clean, with work committed, and release it
4. Never remove worktrees you did not create
5. Subagents share your claims: hand each its checkout, they must not release
