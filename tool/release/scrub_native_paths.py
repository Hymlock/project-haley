"""Overwrite build-machine folder names in native libraries with neutral paths of the same length.
Same rule as the Gradle step in android/app/build.gradle.kts (nativePathScrub); no code moves.
The folders come from this machine: the home folder plus HALEY_SCRUB_ROOTS (comma-separated).
Usage: python -I tool/release/scrub_native_paths.py <file.so or folder> ... [--check]"""
import os, sys, pathlib
roots = [os.path.expanduser("~")] + [r.strip() for r in os.environ.get("HALEY_SCRUB_ROOTS", "").split(",") if r.strip()]
forms = sorted({f for r in roots for f in (r.replace("\\", "/"), r.replace("/", "\\")) if len(f) > 3}, key=len, reverse=True)
PAIRS = [(f.encode("latin-1"), ("/b/" + "_" * (len(f) - 3)).encode("latin-1")) for f in forms]
check = "--check" in sys.argv
files = [f for a in sys.argv[1:] if a != "--check" for f in ([pathlib.Path(a)] if a.endswith(".so") else pathlib.Path(a).rglob("*.so"))]
left = 0
in_app = 0
for f in files:
    # libapp.so (Haley's compiled Dart) is never rewritten: build it from a neutral folder instead.
    if f.name == "libapp.so":
        data = f.read_bytes(); n = sum(data.count(a) for a, _ in PAIRS); in_app += n
        print(f"{f}: {n} found (never rewritten; build from a neutral folder)")
        continue
    data = f.read_bytes(); new = data
    for a, b in PAIRS: new = new.replace(a, b)
    n = sum(data.count(a) for a, _ in PAIRS); left += n if check else 0
    if not check and new != data: f.write_bytes(new)
    print(f"{f}: {n} {'found' if check else 'rewritten'}")
sys.exit(1 if in_app or (check and left) else 0)
