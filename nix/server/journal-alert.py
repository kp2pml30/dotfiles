import argparse
import base64
import hashlib
import http.client
import ipaddress
import json
import re
import subprocess
import sys
import time
import urllib.request
from datetime import UTC, datetime

THROTTLE_SECONDS = 3600
RETRY_DELAYS = (5, 30, 120)

SSHD_CONNECTION = re.compile(r'^Connection from (\S+) port \d+ ')
SSHD_PASSWORD = re.compile(r'^Accepted password for \S+ from (\S+) port \d+ ')
SSHD_KEY = re.compile(
	r'^Accepted publickey for \S+ from (\S+) port \d+ ssh2: \S+ (SHA256:[A-Za-z0-9+/]+)$'
)
# CoreDNS `log`: [INFO] 1.2.3.4:5353 - 4242 "AAAA IN name. udp 62 false 1232" NOERROR ...
DNS_QUERY = re.compile(r'^\[INFO\] \[?([0-9A-Fa-f:.]+?)\]?:\d+ - \d+ "\S+ IN (\S+) ')
# Audit SYSCALL record; quoted strings turn into bare hex when they hold anything unusual
AUDIT_KEY = re.compile(r' key="([^"]+)"')
AUDIT_UID = re.compile(r' uid=(\d+) ')
AUDIT_AUID = re.compile(r' auid=(\d+) ')
AUDIT_COMM = re.compile(r' comm=("[^"]*"|[0-9A-F]+) ')
AUDIT_EXE = re.compile(r' exe=("[^"]*"|[0-9A-F]+) ')
SAFE_NAME = re.compile(r'[A-Za-z0-9._+-]{1,40}')


def fingerprint(public_key):
	blob = base64.b64decode(public_key.split()[1])
	digest = base64.b64encode(hashlib.sha256(blob).digest()).decode()
	return 'SHA256:' + digest.rstrip('=')


def address(text):
	try:
		return str(ipaddress.ip_address(text))
	except ValueError:
		return 'unparsed'


def parse_sshd(message, keys):
	"""Returns (event, trigger, source); log text never passes through verbatim"""
	if m := SSHD_CONNECTION.match(message):
		return 'ssh connection', 'any', address(m[1])
	if m := SSHD_PASSWORD.match(message):
		return 'ssh login', 'password', address(m[1])
	if m := SSHD_KEY.match(message):
		return 'ssh login', keys.get(m[2], 'unknown key'), address(m[1])
	return None


def parse_dns(message, zone, names):
	m = DNS_QUERY.match(message)
	if m is None:
		return None
	name = m[2].lower().rstrip('.')
	# QNAME minimisation and zone probes ask the apex before the name itself
	if name == zone:
		return None
	return 'dns lookup', names.get(name, f'other name under {zone}'), address(m[1])


def audit_name(field):
	"""A reader picks its own comm and exe path, so only short plain names pass"""
	if field is None:
		return 'unknown'
	# Bare hex is audit's encoding of anything unusual, still the reader's own text
	if not field[1].startswith('"'):
		return 'unprintable'
	name = field[1].strip('"').rsplit('/', 1)[-1]
	return name if SAFE_NAME.fullmatch(name) else 'unprintable'


def audit_id(pattern, message):
	m = pattern.search(message)
	return m[1] if m else 'unknown'


def parse_audit(message, keys):
	if not (m := AUDIT_KEY.search(message)) or (owner := keys.get(m[1])) is None:
		return None
	auid = audit_id(AUDIT_AUID, message)
	# Moving or renaming the file or its directory drops or retargets the watch; unloading
	# rules logs no path=
	if message.startswith('CONFIG_CHANGE '):
		if ' path=' not in message:
			return None
		return 'watch moved away', owner, f'login uid {auid}'
	if not message.startswith('SYSCALL '):
		return None
	# -p r also covers xattr reads, which `ls -l` of the directory does
	uid = audit_id(AUDIT_UID, message)
	comm = audit_name(AUDIT_COMM.search(message))
	exe = audit_name(AUDIT_EXE.search(message))
	opened = 'opened' if ' success=yes ' in message else 'failed'
	return 'file access', owner, f'{opened}, uid {uid}, login uid {auid}, {comm} ({exe})'


class Throttle:
	def __init__(self):
		self.last = {}
		self.suppressed = {}

	def admit(self, key, now):
		"""Returns how many were suppressed since the last admitted one, or None to suppress"""
		if now - self.last.get(key, float('-inf')) < THROTTLE_SECONDS:
			self.suppressed[key] = self.suppressed.get(key, 0) + 1
			return None
		self.last[key] = now
		return self.suppressed.pop(key, 0)


def post(url, token, subject, body):
	request = urllib.request.Request(
		url,
		data=json.dumps({'subject': subject, 'body': body}).encode(),
		headers={'Authorization': f'Bearer {token}', 'Content-Type': 'application/json'},
		method='POST',
	)
	for delay in (*RETRY_DELAYS, None):
		try:
			with urllib.request.urlopen(request, timeout=30):
				return
		except (OSError, http.client.HTTPException) as e:
			# <3> is journald's err priority, for `journalctl -p err`
			print(f'<3>{url}: {e}', file=sys.stderr, flush=True)
			if delay is None:
				return
			time.sleep(delay)


def logged_at(entry):
	micros = int(entry.get('__REALTIME_TIMESTAMP', time.time() * 1_000_000))
	return datetime.fromtimestamp(micros / 1_000_000, UTC).isoformat(timespec='seconds')


def message_of(entry):
	message = entry.get('MESSAGE')
	if isinstance(message, list):
		return bytes(message).decode('utf-8', 'replace')
	return message


def main():
	parser = argparse.ArgumentParser(description='Post alerts for matching journal lines')
	parser.add_argument('--token-file', required=True)
	parser.add_argument('config')
	args = parser.parse_args()
	with open(args.config) as f:
		config = json.load(f)
	with open(args.token_file) as f:
		token = f.read().strip()

	if config['kind'] == 'sshd':
		keys = {fingerprint(k): label for k, label in config['keys'].items()}

		def parse(message):
			return parse_sshd(message, keys)
	elif config['kind'] == 'audit':

		def parse(message):
			return parse_audit(message, config['keys'])
	else:
		names = {n.lower(): label for n, label in config['names'].items()}

		zone = config['zone'].lower()

		def parse(message):
			return parse_dns(message, zone, names)

	throttle = Throttle()
	journal = subprocess.Popen(
		# --follow alone means this boot, and a container's journal has its own boots
		[
			'journalctl',
			'--follow',
			'--boot=all',
			'--lines=0',
			'--output=json',
			*config['journal'],
		],
		stdout=subprocess.PIPE,
	)
	for line in journal.stdout:
		entry = json.loads(line)
		message = message_of(entry)
		hit = message and parse(message)
		if not hit:
			continue
		event, trigger, source = hit
		suppressed = throttle.admit((event, trigger), time.monotonic())
		if suppressed is None:
			continue
		subject = f'{event}: {trigger} on {config["host"]}'
		body = '\n'.join(
			[
				f'event: {event}',
				f'trigger: {trigger}',
				f'source: {source}',
				f'host: {config["host"]}',
				f'time: {logged_at(entry)}',
				f'held back since the previous alert: {suppressed}',
			]
		)
		print(subject, flush=True)
		for url in config['urls']:
			post(url, token, subject, body)
	sys.exit(journal.wait() or 1)


if __name__ == '__main__':
	main()
