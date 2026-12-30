"""Fails when a shipped prebuilt native library is older than its source.

In December the chat engine's source got a memory fix (one mapped model copy) but the
prebuilt library in jniLibs was never rebuilt, so the published app shipped without it.
Run from the repository root: python tool/check_native_fresh.py  (exit 1 = stale).
"""
import fnmatch, pathlib, subprocess, sys

# library (glob under android/app/src/main/jniLibs) -> source paths it is built from
PAIRS = {
    'arm64-v8a/libhaley_chat*.so': ['android/native-chat'],
    'arm64-v8a/libhaley_image*.so': ['android/native-image'],
    'arm64-v8a/libhaley_apm.so': ['android/app/src/main/cpp/apm'],
    'armeabi-v7a/libhaley_apm.so': ['android/app/src/main/cpp/apm'],
}
# Prebuilt with no source in this repository (built from the wake bundle's tokenizer outside it).
# Listed so a new library cannot slip past unchecked: any other .so in jniLibs fails the check.
NO_SOURCE = {'arm64-v8a/libhaley_tokenizer.so', 'armeabi-v7a/libhaley_tokenizer.so'}
# Commits that only rewrote folder names inside libraries, or only changed comments or
# build-path flags in the source, are listed here with the reason; nothing else is ignored.
IGNORE = {
    '026cfd32': 'library bytes: build-machine folder names rewritten, same length',
    '2f4ec823': 'chat.cpp comments only',
    '1a6ff000': 'CMake -ffile-prefix-map flags only (folder names in strings)',
    'd92d1333': 'haley_apm.cc header comment only',
}

def last(paths):
    out = subprocess.run(['git', 'log', '--format=%H %ct'] + ['--'] + paths,
                         capture_output=True, text=True, check=True).stdout.split('\n')
    for line in out:
        if not line: continue
        sha, t = line.split()
        if sha[:8] not in IGNORE: return sha[:8], int(t)
    return None, 0

bad = 0
for lib, src in PAIRS.items():
    lsha, lt = last(['android/app/src/main/jniLibs/' + lib])
    ssha, st = last(src)
    stale = st > lt
    print(('STALE ' if stale else 'ok    ') + lib + ': library ' + str(lsha) + ', source ' + str(ssha))
    bad += stale
root = pathlib.Path('android/app/src/main/jniLibs')
for so in sorted(root.rglob('*.so')):
    rel = so.relative_to(root).as_posix()
    if rel in NO_SOURCE:
        print('note  ' + rel + ': no source in this repository, not checked')
    elif not any(fnmatch.fnmatch(rel, pat) for pat in PAIRS):
        print('UNLISTED ' + rel + ': add it to PAIRS or NO_SOURCE')
        bad += 1
sys.exit(1 if bad else 0)
