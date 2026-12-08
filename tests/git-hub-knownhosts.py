"""Verify check-mode StrictHostKeyChecking argv precedence and host-key warnings."""
import json
import os
from pathlib import Path
import subprocess
import sys

report = Path(sys.argv[1])
home = Path(os.environ['HOME'])
tmp = Path(os.environ['TMP']) / 'knownhosts-argv'
tmp.mkdir()
phase = Path(__file__).resolve().parents[1] / 'profiles/workstation/07-components.sh'
env = dict(os.environ)
env['GIT_SSH_COMMAND'] = 'ssh -o StrictHostKeyChecking=accept-new -o UpdateHostKeys=yes'
env.pop('GIT_SSH', None)

setup = subprocess.run(['bash', str(phase), 'install'], env=env, capture_output=True, text=True, timeout=30)
if setup.returncode:
    raise RuntimeError('profile setup failed: ' + setup.stdout + setup.stderr)

stub_dir = tmp / 'bin'
stub_dir.mkdir()
argv_log = tmp / 'ssh.argv'
stub = stub_dir / 'ssh'
stub.write_text(f'''#!/bin/bash
for arg in "$@"; do
  if [[ "$arg" == -G ]]; then exec /usr/bin/ssh -F "$HOME/.ssh/config" "$@"; fi
done
printf '%s\\n' "$*" >> {str(argv_log)!r}
if [[ "$STUB_MODE" == unknown ]]; then
  echo "No ED25519 host key is known for 127.0.0.1 and you have requested strict checking." >&2
else
  echo "@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@" >&2
  echo "@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @" >&2
  echo "Host key verification failed." >&2
fi
exit 255
''')
stub.chmod(0o755)
known = home / '.ssh' / 'known_hosts'
known.unlink(missing_ok=True)
probe_env = dict(env, PATH=f"{stub_dir}:{env['PATH']}")

unknown = subprocess.run(['bash', str(phase), 'check'], env=dict(probe_env, STUB_MODE='unknown'),
                         capture_output=True, text=True, timeout=30)
argv_lines = argv_log.read_text().splitlines()
expected_prefix = ('-o StrictHostKeyChecking=yes -o UpdateHostKeys=no '
                   '-o ControlPath=none -o ControlMaster=no -o PermitLocalCommand=no '
                   '-o StrictHostKeyChecking=accept-new -o UpdateHostKeys=yes')
changed = subprocess.run(['bash', str(phase), 'check'], env=dict(probe_env, STUB_MODE='changed'),
                         capture_output=True, text=True, timeout=30)
result = dict(
    argv_precedence=bool(argv_lines) and all(expected_prefix in line for line in argv_lines),
    check_readonly=unknown.returncode == 0 and not known.exists(),
    unknown_warning='host key not yet trusted; install accepts it' in unknown.stdout,
    changed_key_not_unknown=(changed.returncode == 0
                             and 'host key not yet trusted; install accepts it' not in changed.stdout
                             and 'the hub does not answer' in changed.stdout),
)
report.write_text(json.dumps(result))
print('git hub ssh argv: ' + json.dumps(result))
