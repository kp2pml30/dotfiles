---
name: github-merge-third-party-pr-to-train
description: Bring a third-party GitHub PR (contributor, dependabot, renovate, …) into a train branch so GitHub shows it as Merged, keeping the original commits and authorship. Use when asked to land / take / absorb someone else's PR into a train or big integration branch instead of its original base.
---

# Merge a Third-Party PR Into a Train

## Goal

1. The PR's commits land in the train branch with their original **author** (and, where possible, original SHAs)
2. The PR ends **Merged** (purple), never left open or plainly closed — the contributor, even a bot, sees the work was taken
3. No force push to the train, no squash, no "re-authored" copies

GitHub marks a PR merged when its current head SHA becomes reachable from its **current base** branch on a push.
Everything below is about making that true in the right order

## Inputs

1. PR number (and repo, if not the current one)
2. Train branch name — ask if not given and not obvious from context

## Preflight

```bash
gh pr view N --json number,state,author,baseRefName,headRefName,headRefOid,headRepository,headRepositoryOwner,isCrossRepository,maintainerCanModify,commits
```

1. `state` must be `OPEN`; a closed PR cannot be retargeted — reopen it first (`gh pr reopen N`)
2. Fork PR (`isCrossRepository`): pushing to its head needs `maintainerCanModify: true`, else only method B or C works
3. Fetch: `git fetch origin TRAIN OLD_BASE "pull/N/head"`, record `OLD_HEAD_SHA` from `headRefOid`
4. Check whether the train tip is already an ancestor of the PR head (`git merge-base --is-ancestor origin/TRAIN OLD_HEAD_SHA`) — if yes, skip the rewrite (step A.2) entirely

## Workspace Rules

1. **Never create a worktree** and never touch the current one: no checkout, switch, rebase, merge, stash or reset in it. The user started this session in a worktree; that's the only one
2. All history work is plumbing that needs no working tree: `git replay`, `git merge-tree`, `git commit-tree`, `git push SHA:ref`
3. `git replay` only rewrites `refs/heads/*`, so this skill may create **exactly 1** temporary local branch `pr-train-tmp/N` and must delete it at the end, even on failure

## Method A: Rebase + Fast-Forward (Default, Linear History)

1. **Retarget first**: `gh pr edit N --base TRAIN`. Order matters: if the train already contains the head while the PR still targets the old base, GitHub will not mark it merged
2. **Rebase onto the train** without a working tree, if the preflight check said so:
	```bash
	git branch pr-train-tmp/N OLD_HEAD_SHA
	git replay --onto origin/TRAIN "$(git merge-base origin/OLD_BASE OLD_HEAD_SHA)..pr-train-tmp/N"
	NEW_SHA=$(git rev-parse pr-train-tmp/N)
	```
	Replay keeps the author, changes only the committer. Check `git log origin/TRAIN..$NEW_SHA` lists exactly the PR's commits.
	On conflicts replay exits non-zero and changes nothing: stop and ask the user where and how to resolve — never resolve silently, never spawn a worktree for it
3. **Force push the PR head** to its own repo/branch, guarded by lease on the old head:
	```bash
	git push --force-with-lease=HEAD_REF:OLD_HEAD_SHA HEAD_REPO_URL "$NEW_SHA:refs/heads/HEAD_REF"
	```
4. **Wait for GitHub to register the new head**: poll instead of sleeping blindly, ~15s typical
	```bash
	until [ "$(gh pr view N --json headRefOid -q .headRefOid)" = "$NEW_SHA" ]; do sleep 5; done; sleep 10
	```
	The extra sleep lets GitHub finish recomputing the PR against the new base
5. **Fast-forward the train** to exactly that SHA, without `--force` so a moved train is rejected instead of clobbered:
	```bash
	git push origin "$NEW_SHA:refs/heads/TRAIN"
	```
	If rejected because the train moved: rebase again from step 2
6. **Verify**: `gh pr view N --json state,mergedAt,mergeCommit` → `MERGED`

## Method B: Merge Commit (No Rewrite)

Use when the train must not rebase foreign commits, when commits are signed (rebase drops GitHub's *Verified*
badge), or when the head is not pushable (fork without maintainer edits)

1. `gh pr edit N --base TRAIN`
2. Build the merge commit without a working tree, message per `/commit-style`:
	```bash
	TREE=$(git merge-tree --write-tree origin/TRAIN OLD_HEAD_SHA)   # non-zero exit = conflicts: stop and ask
	MERGE=$(git commit-tree "$TREE" -p origin/TRAIN -p OLD_HEAD_SHA -m "MESSAGE")
	```
3. `git push origin "$MERGE:refs/heads/TRAIN"` — the original head SHA is now reachable, PR becomes merged
4. Verify as in A.6

## Method C: GitHub Merge Button

If the train allows it (no App-owned landing, no bypass needed): `gh pr edit N --base TRAIN` then
`gh pr merge N --rebase` (or `--merge`). Never `--squash` — it collapses authorship into a co-author trailer

## Last Resort: Closed With Credit

Only if none of the above can make it merged (e.g. the PR was rewritten beyond recognition):
replay the wanted commits onto the train as in A.2 (author kept), push to the train, close the PR with a comment linking the landed commits

## Bot Specifics

1. Dependabot / Renovate stop updating a PR once someone else pushes to it — fine, it is about to merge
2. Do not `@dependabot rebase`: it rebases onto the base and may race the force push

## After

1. Human contributor: leave a short thank-you comment naming the train and when it reaches the main branch
2. Delete the temporary branch: `git branch -D pr-train-tmp/N`; `git worktree list` must be unchanged from the start
3. Report: PR state, landed SHAs, method used
