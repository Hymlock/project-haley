"""Haley release gate (security plan H): run before any APK leaves this machine.

    python -I tool/release_gate.py [--no-tests]

Checks, each PASS or FAIL, exit code 1 on any FAIL:
  1. Manifest exports: every exported component is on tool/release_gate_exports.txt with the
     same guarding permission (or "-" for none). A new exported component fails until reviewed.
  2. Secret scan: tracked files hold no API keys, tokens or private keys.
  3. Dependency pins: Gradle verification metadata is on (sha256), and every hosted Dart
     package in pubspec.lock carries a sha256.
  4. Gate tests: the injection red-team suite and every *gate_test.dart (flutter test).
Stdlib only. Reads the repository; writes nothing.
"""
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
results = []


def report(name, ok, detail=''):
    results.append(ok)
    print(('PASS ' if ok else 'FAIL ') + name + (': ' + detail if detail else ''))


def read(rel):
    with open(os.path.join(ROOT, rel), encoding='utf-8') as f:
        return f.read()


def manifest_exports():
    s = read('android/app/src/main/AndroidManifest.xml')
    found = {}
    for m in re.finditer(r'<(activity|activity-alias|service|receiver|provider)\b([^>]*)>', s, re.S):
        attrs = m.group(2)
        if 'android:exported="true"' not in attrs:
            continue
        name = re.search(r'android:name="([^"]+)"', attrs).group(1)
        perm = re.search(r'android:permission="([^"]+)"', attrs)
        found[name] = perm.group(1) if perm else '-'
    allowed = {}
    for line in read('tool/release_gate_exports.txt').splitlines():
        line = line.split('#', 1)[0].strip()
        if line:
            name, perm = line.split()
            allowed[name] = perm
    bad = [f'{n} ({p})' for n, p in sorted(found.items()) if allowed.get(n) != p]
    report('manifest exports', not bad, 'not reviewed: ' + ', '.join(bad) if bad else f'{len(found)} reviewed')


SECRET = re.compile(
    r'(sk-[A-Za-z0-9_-]{20,}|sk-ant-[A-Za-z0-9_-]{20,}|AIza[0-9A-Za-z_-]{35}|ghp_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{40,}'
    r'|AKIA[0-9A-Z]{16}|xox[abpr]-[A-Za-z0-9-]{10,}|hf_[A-Za-z0-9]{30,}|-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----)')
SKIP_EXT = ('.png', '.jpg', '.jpeg', '.webp', '.gif', '.ico', '.onnx', '.gguf', '.bin', '.jar', '.so', '.ttf', '.otf', '.wav', '.mp3', '.zip')


def secret_scan():
    files = subprocess.run(['git', 'ls-files'], cwd=ROOT, capture_output=True, text=True, check=True).stdout.splitlines()
    hits = []
    for rel in files:
        if rel.lower().endswith(SKIP_EXT) or rel == 'tool/release_gate.py':
            continue
        try:
            text = read(rel)
        except (UnicodeDecodeError, OSError):
            continue
        for m in SECRET.finditer(text):
            # Placeholders in tests and docs ("sk-test-...", "sk-XXXX") are not keys.
            if re.search(r'(?i)test|example|xxxx|dummy|fake|placeholder', m.group(0)):
                continue
            hits.append(f'{rel}:{text.count(chr(10), 0, m.start()) + 1}')
    # Locations only, never the matched text (keys never go in logs).
    report('secret scan', not hits, ', '.join(hits[:20]) if hits else f'{len(files)} tracked files')


def dependency_pins():
    vm = 'android/gradle/verification-metadata.xml'
    gradle_ok = os.path.exists(os.path.join(ROOT, vm)) and '<verify-metadata>true</verify-metadata>' in read(vm) \
        and '<sha256 ' in read(vm)
    report('gradle verification metadata', gradle_ok, vm)
    lock = read('pubspec.lock')
    unhashed = []
    for block in re.split(r'\n  (?=[a-z0-9_]+:\n)', lock):
        name = block.split(':', 1)[0].strip()
        if 'source: hosted' in block and 'sha256:' not in block:
            unhashed.append(name)
    report('dart lock hashes', not unhashed, ', '.join(unhashed) if unhashed else 'every hosted package hashed')


def gate_tests():
    tests = sorted(f'test/{f}' for f in os.listdir(os.path.join(ROOT, 'test'))
                   if f == 'haley_red_team_test.dart' or f.endswith('gate_test.dart'))
    flutter = os.environ.get('HALEY_FLUTTER', 'flutter')
    r = subprocess.run([flutter, 'test', '--no-pub', *tests], cwd=ROOT, capture_output=True, text=True, shell=os.name == 'nt')
    tail = (r.stdout.strip().splitlines() or [''])[-1]
    report('gate tests', r.returncode == 0, f'{len(tests)} files; {tail[-80:]}')


if __name__ == '__main__':
    manifest_exports()
    secret_scan()
    dependency_pins()
    if '--no-tests' not in sys.argv:
        gate_tests()
    sys.exit(0 if all(results) else 1)
