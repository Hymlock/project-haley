"""One line in RELEASES.md for a signed Haley APK, or a clear reason why it is no release.

    python -I tool/release_record.py <app-release.apk> [--site HOST] [--write]

Checks the APK itself, not what the build said about it: signed with Haley's own key (and not
the debug key), the permanent app id, not debuggable, under the 4 GiB the APK format can hold,
built from a clean commit, and a higher version code than the last release. Without --write it only prints the line.
Stdlib only, plus apksigner and aapt2 from ANDROID_HOME/build-tools.
"""
import datetime
import glob
import hashlib
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = 'com.hymlockgroves.haley'
# Public, and the same value the website's app-link file holds.
SIGNER = 'a523da433783b5e41801db3ffe64530a970a006a4eed816a41a4b79a0891ad5e'
ROOM = 2**32 - 8 * 2**20
HEAD = '| Date | Version | Code | Commit | APK SHA-256 | Size | Signer SHA-256 | Site |\n|---|---|---|---|---|---|---|---|\n'


def tool(name):
    home = os.environ.get('ANDROID_HOME') or sys.exit('FAIL ANDROID_HOME is not set')
    for d in sorted(glob.glob(os.path.join(home, 'build-tools', '*')), reverse=True):
        for ext in ('.bat', '.exe', ''):
            if os.path.isfile(os.path.join(d, name + ext)):
                return os.path.join(d, name + ext)
    sys.exit(f'FAIL no {name} under {home}')


def run(*a):
    r = subprocess.run(a, capture_output=True, text=True, cwd=ROOT)
    return r.returncode, r.stdout + r.stderr


def check(size, certs, badging, dirty, last):
    """Every reason this is no release, from what the tools printed."""
    bad = []
    if size >= ROOM:
        bad.append(f'{size} bytes is within 8 MB of the 4 GiB an APK can hold: a model has to move to a download')
    signers = re.findall(r'certificate SHA-256 digest: ([0-9a-f]{64})', certs)
    if set(signers) != {SIGNER}:
        bad.append('not signed with Haley\'s own key: ' + (', '.join(sorted(set(signers))) or 'no signer'))
    m = re.search(r"package: name='([^']+)' versionCode='(\d+)' versionName='([^']+)'", badging)
    if not m or m[1] != APP:
        bad.append(f'the app id is {m[1] if m else "unreadable"}, not {APP}')
    elif int(m[2]) <= last:
        bad.append(f'version code {m[2]} is not above {last}, the last release: phones would refuse it')
    if 'application-debuggable' in badging:
        bad.append('it is a debug build')
    if dirty:
        bad.append('the source has changes that are not committed')
    return bad, (m[2], m[3]) if m else ('?', '?')


def main(args):
    write = '--write' in args
    site = args[args.index('--site') + 1] if '--site' in args else ''
    apk = args[0]
    code, certs = run(tool('apksigner'), 'verify', '--print-certs', apk)
    if code:
        sys.exit('FAIL apksigner does not accept it:\n' + certs[:800])
    _, badging = run(tool('aapt2'), 'dump', 'badging', apk)
    path = os.path.join(ROOT, 'RELEASES.md')
    text = open(path, encoding='utf-8').read() if os.path.exists(path) else '# Releases\n\n' + HEAD
    last = max([int(n) for n in re.findall(r'^\|[^|]*\|[^|]*\| (\d+) \|', text, re.M)] or [0])
    # The record itself is the one file that may be waiting to be committed.
    _, status = run('git', 'status', '--porcelain')
    dirty = [x for x in status.splitlines() if not x.endswith('RELEASES.md')]
    size = os.path.getsize(apk)
    bad, (number, name) = check(size, certs, badging, dirty, last)
    if bad:
        sys.exit('\n'.join('FAIL ' + b for b in bad))
    h = hashlib.sha256()
    with open(apk, 'rb') as f:
        for block in iter(lambda: f.read(1 << 20), b''):
            h.update(block)
    commit = run('git', 'rev-parse', '--short=12', 'HEAD')[1].strip()
    line = f'| {datetime.date.today()} | {name} | {number} | {commit} | {h.hexdigest()} | {size} | {SIGNER} | {site} |\n'
    print('PASS\n' + line, end='')
    if write:
        with open(path, 'w', encoding='utf-8', newline='\n') as f:
            f.write(text.rstrip('\n') + '\n' + line)


if __name__ == '__main__':
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    main(sys.argv[1:])
