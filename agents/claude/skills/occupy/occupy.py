#!/usr/bin/env python3
"""
Claim registry for git checkouts, shared by concurrent Claude sessions.
"""

import argparse
import json
import os
import sqlite3
import subprocess
import sys
import time
from pathlib import Path

CACHE = Path(os.environ.get('XDG_CACHE_HOME') or Path.home() / '.cache')
DB = CACHE / 'claude-occupy' / 'db.sqlite'
SHELLS = {'fish', 'bash', 'zsh', 'sh', 'dash'}
IN_PROGRESS = (
	'rebase-merge',
	'rebase-apply',
	'BISECT_LOG',
	'MERGE_HEAD',
	'CHERRY_PICK_HEAD',
	'REVERT_HEAD',
)


def proc_start(pid: int) -> int | None:
	try:
		stat = Path(f'/proc/{pid}/stat').read_text()
	except OSError:
		return None
	return int(stat.rsplit(')', 1)[1].split()[19])


def find_claude() -> tuple[int, int]:
	pid = os.getppid()
	while pid > 1:
		try:
			comm = Path(f'/proc/{pid}/comm').read_text().strip()
			ppid = int(Path(f'/proc/{pid}/stat').read_text().rsplit(')', 1)[1].split()[1])
		except OSError:
			break
		start = proc_start(pid)
		if 'claude' in comm and start is not None:
			return pid, start
		pid = ppid
	sys.exit('occupy: no claude ancestor process found; run it from a Claude session')


def alive(pid: int, start: int) -> bool:
	return proc_start(pid) == start


def connect() -> sqlite3.Connection:
	DB.parent.mkdir(parents=True, exist_ok=True)
	db = sqlite3.connect(DB, timeout=30, isolation_level=None)
	db.row_factory = sqlite3.Row
	db.execute("""
		create table if not exists claims (
			dir text primary key,
			pid integer not null,
			pid_start integer not null,
			claude_session text,
			herdr_session text,
			herdr_workspace text,
			herdr_tab text,
			herdr_pane text,
			note text,
			since real not null
		)
	""")
	return db


def git(d: Path | str, *args: str) -> str | None:
	r = subprocess.run(
		['git', '-C', str(d), *args], check=False, capture_output=True, text=True
	)
	return r.stdout.strip() if r.returncode == 0 else None


def norm(d: str) -> str:
	p = Path(d).expanduser().resolve()
	return git(p, 'rev-parse', '--show-toplevel') or str(p)


def short(d: str) -> str:
	home = str(Path.home())
	return '~' + d.removeprefix(home) if d.startswith(home + '/') else d


def live_claim(db: sqlite3.Connection, d: str) -> sqlite3.Row | None:
	row = db.execute('select * from claims where dir = ?', (d,)).fetchone()
	if row is None:
		return None
	if not alive(row['pid'], row['pid_start']):
		db.execute(
			'delete from claims where dir = ? and pid = ? and pid_start = ?',
			(d, row['pid'], row['pid_start']),
		)
		return None
	return row


def busy_procs(d: str, me: int) -> list[str]:
	"""Non-shell processes (other than our own claude) whose cwd is inside `d`."""
	found = []
	for p in Path('/proc').iterdir():
		if not p.name.isdigit() or int(p.name) in (me, os.getpid()):
			continue
		try:
			cwd = os.readlink(p / 'cwd')
			comm = (p / 'comm').read_text().strip()
		except OSError:
			continue
		if comm in SHELLS:
			continue
		if cwd == d or cwd.startswith(d + '/'):
			found.append(f'{comm}:{p.name}')
	return found


def unsafe_state(d: str) -> str | None:
	"""Why switching this checkout could lose someone's work, or None."""
	status = git(d, 'status', '--porcelain', '--untracked-files=normal')
	unpushed = git(d, 'rev-list', '-n1', 'HEAD', '--not', '--remotes')
	if status is None or unpushed is None:
		return 'git cannot read its state'
	if status:
		return 'dirty'
	if unpushed:
		return 'HEAD has commits on no remote branch'
	for name in IN_PROGRESS:
		path = git(d, 'rev-parse', '--git-path', name)
		if path is None or (Path(d) / path).exists():
			return f'git operation in progress ({name})'
	return None


def herdr_location() -> dict:
	env = os.environ
	if env.get('HERDR_ENV') != '1':
		return dict.fromkeys(
			('herdr_session', 'herdr_workspace', 'herdr_tab', 'herdr_pane')
		)
	# The inherited IDs go stale once the pane is moved to another tab
	try:
		r = subprocess.run(
			[env.get('HERDR_BIN_PATH') or 'herdr', 'pane', 'current', '--current'],
			check=False,
			capture_output=True,
			text=True,
			timeout=5,
		)
		pane = json.loads(r.stdout)['result']['pane']
	except (OSError, subprocess.TimeoutExpired, ValueError, KeyError):
		pane = {}
	return {
		'herdr_session': env.get('HERDR_SESSION') or 'default',
		'herdr_workspace': pane.get('workspace_id') or env.get('HERDR_WORKSPACE_ID'),
		'herdr_tab': pane.get('tab_id') or env.get('HERDR_TAB_ID'),
		'herdr_pane': pane.get('pane_id') or env.get('HERDR_PANE_ID'),
	}


def me_row() -> dict:
	pid, start = find_claude()
	return {
		'pid': pid,
		'pid_start': start,
		'claude_session': os.environ.get('CLAUDE_CODE_SESSION_ID'),
		**herdr_location(),
	}


def do_claim(
	db: sqlite3.Connection,
	d: str,
	note: str,
	me: dict,
	*,
	force: bool = False,
	fresh: bool = False,
) -> sqlite3.Row | None:
	"""
	Claim atomically; returns the live holder instead when there is one.

	Our own earlier claim is renewed, or with `fresh` counts as held: parallel subagents share our identity.
	"""
	db.execute('begin immediate')
	try:
		row = live_claim(db, d)
		if row and not force and (fresh or row['pid'] != me['pid']):
			db.execute('commit')
			return row
		db.execute(
			"""
			insert or replace into claims values (
				:dir, :pid, :pid_start, :claude_session,
				:herdr_session, :herdr_workspace, :herdr_tab, :herdr_pane, :note, :since
			)
			""",
			{**me, 'dir': d, 'note': note, 'since': time.time()},
		)
		db.execute('commit')
		return None
	except BaseException:
		if db.in_transaction:
			db.execute('rollback')
		raise


def drop_claims(db: sqlite3.Connection, me: dict, d: str | None = None) -> int:
	return db.execute(
		'delete from claims where pid = :pid and pid_start = :pid_start and dir = coalesce(:dir, dir)',
		{**me, 'dir': d},
	).rowcount


def location(row: sqlite3.Row | dict) -> str:
	if not row['herdr_session']:
		return 'herdr=-'
	return f'herdr={row["herdr_session"]}/{row["herdr_tab"]}/{row["herdr_pane"]}'


def held(d: str, row: sqlite3.Row) -> str:
	return f'{d} is held by pid {row["pid"]} {location(row)}: {row["note"]}'


def worktrees(d: Path) -> list[Path]:
	"""Checkouts of the repo `d` belongs to, the main one first."""
	out = git(d, 'worktree', 'list', '--porcelain') or ''
	return [
		Path(ln.removeprefix('worktree ')).resolve()
		for ln in out.splitlines()
		if ln.startswith('worktree ')
	]


def resolve_repo(repo: str) -> Path:
	if repo.startswith(('/', '~', '.')):
		found = worktrees(Path(repo).expanduser())
		# For a submodule git lists its git dir, for a bare repo there is no main checkout
		if found and (top := git(found[0], 'rev-parse', '--show-toplevel')):
			return Path(top)
		sys.exit(f'occupy: {repo} has no main checkout')
	cwd = Path.cwd()
	for base in (cwd, *cwd.parents):
		found = {
			p.resolve()
			for p in (base / repo, *base.glob(f'*/{repo}'))
			if os.path.isdir(p / '.git')
		}
		if len(found) > 1:
			sys.exit(
				f'occupy: {repo} is ambiguous: {", ".join(map(str, sorted(found)))}; pass a path'
			)
		if found:
			return found.pop()
	sys.exit(f'occupy: no clone named {repo} in {cwd} or above; pass a path')


def candidates(main: Path) -> list[str]:
	ok = [
		str(p)
		for p in worktrees(main)
		if p != main
		and p.parent == main.parent
		and p.name.startswith(main.name + '-')
		and p.is_dir()
	]
	return sorted(ok) + [str(main)]


def cmd_claim(a) -> None:
	d = git(Path(a.dir).expanduser(), 'rev-parse', '--show-toplevel')
	if d is None:
		sys.exit(f'occupy: {a.dir} is not a git checkout')
	db = connect()
	me = me_row()
	row = do_claim(db, d, a.note, me, force=a.force, fresh=True)
	if row and row['pid'] == me['pid']:
		print(f'occupy: this session already held it: {row["note"]}', file=sys.stderr)
		row = do_claim(db, d, a.note, me)
	if row:
		sys.exit('occupy: ' + held(d, row))
	print(d)


def cmd_pick(a) -> None:
	main = resolve_repo(a.repo)
	db = connect()
	me = me_row()
	skipped = []
	for d in candidates(main):
		if row := live_claim(db, d):
			skipped.append(held(d, row))
			continue
		if why := unsafe_state(d):
			skipped.append(f'{d}: {why}')
			continue
		if procs := busy_procs(d, me['pid']):
			skipped.append(f'{d}: in use by {", ".join(procs[:3])}')
			continue
		if row := do_claim(db, d, a.note, me, fresh=True):
			skipped.append(held(d, row))
			continue
		print(d)
		return
	print('\n'.join(skipped), file=sys.stderr)
	sys.exit(
		f'occupy: no free checkout of {a.repo}; create one with `new {a.repo} <slug> <ref> <note>`'
	)


def cmd_new(a) -> None:
	main = resolve_repo(a.repo)
	dest = main.parent / f'{main.name}-{a.slug}'
	if dest.exists():
		sys.exit(f'occupy: {dest} already exists')
	db = connect()
	me = me_row()
	if row := do_claim(db, str(dest), a.note, me, fresh=True):
		sys.exit('occupy: ' + held(str(dest), row))
	r = subprocess.run(
		['git', '-C', str(main), 'worktree', 'add', '--detach', str(dest), a.ref],
		check=False,
		stdout=sys.stderr,
	)
	if r.returncode != 0:
		drop_claims(db, me, str(dest))
		sys.exit(r.returncode)
	print(dest)


def cmd_release(a) -> None:
	db = connect()
	me = me_row()
	if not a.dir:
		drop_claims(db, me)
		return
	d = norm(a.dir)
	if drop_claims(db, me, d) == 0:
		sys.exit(f'occupy: {d} is not held by this session')


def cmd_list(a) -> None:
	rows = connect().execute('select * from claims order by dir').fetchall()
	out = [
		{**dict(r), 'state': 'live' if alive(r['pid'], r['pid_start']) else 'stale'}
		for r in rows
	]
	if a.json:
		print(json.dumps(out, indent=2))
		return
	for r in out:
		age = int((time.time() - r['since']) / 60)
		print(
			f'{r["state"]:5} {short(r["dir"]):50} pid={r["pid"]:<8} {location(r):28} {age}m  {r["note"]}'
		)


def cmd_gc(a) -> None:
	db = connect()
	for r in db.execute('select * from claims').fetchall():
		if not alive(r['pid'], r['pid_start']) and live_claim(db, r['dir']) is None:
			print(f'released stale {r["dir"]}')


def cmd_session_start(a) -> None:
	"""SessionStart hook: /clear keeps the process, so its claims outlive the context that made them."""
	db = connect()
	me = me_row()
	me['claude_session'] = json.load(sys.stdin)['session_id']
	db.execute(
		"""
		update claims set
			claude_session = :claude_session, herdr_session = :herdr_session,
			herdr_workspace = :herdr_workspace, herdr_tab = :herdr_tab, herdr_pane = :herdr_pane
		where pid = :pid and pid_start = :pid_start
		""",
		me,
	)
	rows = db.execute(
		'select * from claims where pid = :pid and pid_start = :pid_start order by dir', me
	).fetchall()
	if not rows:
		return
	print(
		'This session still holds checkouts claimed before the context was cleared (see the occupy skill):'
	)
	for r in rows:
		print(f'- {r["dir"]}: {r["note"]}')
	print(
		'Keep the ones your task needs and release the rest: ~/.claude/skills/occupy/occupy.py release <dir>'
	)


def main() -> None:
	p = argparse.ArgumentParser(
		prog='occupy',
		description='Claim checkouts so concurrent Claude sessions do not collide',
	)
	sub = p.add_subparsers(required=True)

	s = sub.add_parser(
		'pick',
		help='claim a free clean checkout of REPO (worktrees first, main checkout last)',
	)
	s.add_argument(
		'repo',
		help='path to a checkout, or a clone name looked up from the current directory upwards',
	)
	s.add_argument('note', help='what you are doing there')
	s.set_defaults(fn=cmd_pick)

	s = sub.add_parser(
		'new',
		help='add worktree REPO-SLUG beside the main checkout at REF (detached) and claim it',
	)
	s.add_argument('repo')
	s.add_argument('slug')
	s.add_argument('ref')
	s.add_argument('note')
	s.set_defaults(fn=cmd_new)

	s = sub.add_parser('claim', help='claim a specific checkout')
	s.add_argument('dir')
	s.add_argument('note')
	s.add_argument(
		'--force',
		action='store_true',
		help='steal a live claim; only when the user says so',
	)
	s.set_defaults(fn=cmd_claim)

	s = sub.add_parser('release', help='release DIR, or every claim of this session')
	s.add_argument('dir', nargs='?')
	s.set_defaults(fn=cmd_release)

	s = sub.add_parser('list', help='show claims')
	s.add_argument('--json', action='store_true')
	s.set_defaults(fn=cmd_list)

	s = sub.add_parser('gc', help='drop claims of dead sessions')
	s.set_defaults(fn=cmd_gc)

	s = sub.add_parser('session-start', help='hook: report claims that survived /clear')
	s.set_defaults(fn=cmd_session_start)

	a = p.parse_args()
	a.fn(a)


if __name__ == '__main__':
	main()
