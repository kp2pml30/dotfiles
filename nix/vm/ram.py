"""Balloon of a MicroVM. `apply` sets the saved target while the VM starts; `serve` lists and changes
it over HTTP on a systemd socket, in the protocol of ya-coder's external executor controls"""

import argparse
import fcntl
import http.server
import json
import os
import pathlib
import socket
import socketserver
import sys
import time

MIB = 1024 * 1024
STEP = 512
# the guest keeps at least this much available when it shrinks
RESERVE = 512
BALLOON = '/machine/peripheral/balloon0'
# the harness gives up after 2
REQUEST_SECONDS = 1.5
START_SECONDS = 30
MAX_BODY = 64 * 1024


class Refused(Exception):
	pass


class Qmp:
	def __init__(self, path, deadline):
		self.socket = socket.socket(socket.AF_UNIX)
		self.deadline = deadline
		try:
			self.limit()
			self.socket.connect(str(path))
			self.lines = self.socket.makefile('rb')
			self.read()
			self.execute('qmp_capabilities')
		except BaseException:
			self.socket.close()
			raise

	def __enter__(self):
		return self

	def __exit__(self, *_):
		self.lines.close()
		self.socket.close()

	def limit(self):
		left = self.deadline - time.monotonic()
		if left <= 0:
			raise TimeoutError('qemu is too slow')
		self.socket.settimeout(left)

	def read(self):
		self.limit()
		line = self.lines.readline()
		if not line:
			raise ConnectionError('qemu closed the connection')
		return json.loads(line)

	def execute(self, command, **arguments):
		request = {'execute': command, 'arguments': arguments}
		self.limit()
		self.socket.sendall(json.dumps(request).encode() + b'\n')
		while True:
			reply = self.read()
			if 'error' in reply:
				raise Refused(f'{command}: {reply["error"]["desc"]}')
			if 'return' in reply:
				return reply['return']

	def stats(self):
		return self.execute('qom-get', path=BALLOON, property='guest-stats')

	def poll_stats(self, seconds):
		self.execute(
			'qom-set', path=BALLOON, property='guest-stats-polling-interval', value=seconds
		)

	def available(self):
		"""Bytes the guest can still hand out as of now, page cache included"""
		old = new = self.stats()
		while new == old:
			# switching the polling on asks the guest at once
			self.poll_stats(0)
			self.poll_stats(1)
			time.sleep(0.05)
			new = self.stats()
		self.poll_stats(0)
		return new['stats']['stat-available-memory']

	def resize(self, mib):
		self.execute('balloon', value=mib * MIB)


class Vm:
	def __init__(self, args):
		self.args = args
		self.state = args.dir / 'ram-mib'

	def accepts(self, mib):
		return (
			type(mib) is int
			and self.args.min <= mib <= self.args.max
			and (mib - self.args.min) % STEP == 0
		)

	def target(self):
		try:
			mib = int(self.state.read_text())
		except (FileNotFoundError, ValueError):
			return self.args.start
		return mib if self.accepts(mib) else self.args.start

	def save(self, mib):
		new = self.state.with_suffix('.new')
		with new.open('w') as file:
			file.write(f'{mib}\n')
			file.flush()
			os.fsync(file.fileno())
		new.rename(self.state)

	def lock(self, flags=0):
		"""Keeps a change from slipping in between `apply` reading the target and setting it"""
		file = self.state.with_suffix('.lock').open('w')
		fcntl.flock(file, fcntl.LOCK_EX | flags)
		return file

	def qmp(self, deadline):
		return Qmp(self.args.dir / self.args.qmp, deadline)

	def apply(self):
		deadline = time.monotonic() + START_SECONDS
		with self.lock():
			while True:
				try:
					with self.qmp(deadline) as qmp:
						# sticks even before the guest loads its driver
						return qmp.resize(self.target())
				except OSError:
					# qemu may not listen yet
					if time.monotonic() > deadline:
						raise
					time.sleep(0.5)

	def set(self, mib):
		if not self.accepts(mib):
			raise Refused(f'invalid target {mib!r}')
		with self.lock(fcntl.LOCK_NB):
			try:
				qmp = self.qmp(time.monotonic() + REQUEST_SECONDS)
			except (FileNotFoundError, ConnectionRefusedError):
				# the VM is down and starts with the saved target
				pass
			else:
				with qmp:
					# read before `available`: an inflation under way then only adds to the cut
					cut = qmp.execute('query-balloon')['actual'] - mib * MIB
					if cut > 0 and qmp.available() - cut < RESERVE * MIB:
						raise Refused(
							f'{mib} MiB would leave the guest less than {RESERVE} MiB available'
						)
					qmp.resize(mib)
			self.save(mib)

	def answer(self, request):
		match request:
			case {'v': 1, 'op': 'list'}:
				pass
			case {'v': 1, 'op': 'set', 'id': 'ram_mib', 'value': mib}:
				self.set(mib)
			case _:
				raise Refused('unknown request')
		control = {
			'id': 'ram_mib',
			'label': 'RAM',
			'kind': 'range',
			'unit': 'MiB',
			'min': self.args.min,
			'max': self.args.max,
			'step': STEP,
			'value': self.target(),
		}
		return {'v': 1, 'controls': [control]}


def handler(vm):
	class Handler(http.server.BaseHTTPRequestHandler):
		timeout = 2

		def do_POST(self):
			# browsers need a preflight for this type, so web pages can't post it
			if self.headers.get('Content-Type') != 'application/json':
				return self.send_error(415)
			length = self.headers.get('Content-Length', '')
			if not length.isdecimal() or int(length) > MAX_BODY:
				return self.send_error(413)
			try:
				reply = vm.answer(json.loads(self.rfile.read(int(length))))
			except (Refused, OSError, ValueError, KeyError) as error:
				# the harness shows its user no reasons
				print(f'refused: {error!r}', file=sys.stderr, flush=True)
				reply = {'v': 1, 'error': 'unavailable'}
			body = json.dumps(reply).encode() + b'\n'
			self.send_response(200)
			self.send_header('Content-Type', 'application/json')
			self.send_header('Content-Length', str(len(body)))
			self.end_headers()
			self.wfile.write(body)

		def log_message(self, *_):
			pass

	return Handler


class Server(socketserver.BaseServer):
	"""On the listening socket systemd passes"""

	def __init__(self, handler):
		super().__init__(None, handler)
		self.socket = socket.socket(fileno=3)

	def fileno(self):
		return self.socket.fileno()

	def get_request(self):
		return self.socket.accept()

	def close_request(self, request):
		request.close()


def main():
	parser = argparse.ArgumentParser()
	parser.add_argument('command', choices=['apply', 'serve'])
	parser.add_argument('--dir', type=pathlib.Path, required=True)
	parser.add_argument('--qmp', required=True)
	for name in ['min', 'start', 'max']:
		parser.add_argument(f'--{name}', type=int, required=True)
	args = parser.parse_args()
	vm = Vm(args)
	if args.command == 'serve':
		Server(handler(vm)).serve_forever()
		return
	try:
		vm.apply()
	except (Refused, OSError) as error:
		sys.exit(f'balloon not set, the guest keeps all its RAM: {error}')


main()
