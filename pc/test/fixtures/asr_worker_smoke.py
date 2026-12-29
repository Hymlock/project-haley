# Opt-in Windows host test. Pass the locally built worker, a verified ASR
# directory, and the Amy QA fixture for 'Yes, I saved the picture. You can
# find it in your Pictures folder.' Never pass owner audio.
import array, hashlib, pathlib, struct, subprocess, sys, wave

helper, root, fixture = map(pathlib.Path, sys.argv[1:])
assert helper.is_absolute() and root.is_absolute() and fixture.is_absolute()
pins = {
    "encoder.onnx": "5022b2eca5b19d1bc104fcf33e26bc32604b7df553cd2e1f62e31dc7b05e9c87",
    "decoder.onnx": "780c63ee94c7cfa314211172e5d09b406c0da2beab5c40ea2f54cc95670b76a5",
    "joiner.onnx": "abd5e30f3f16fc510605c6029dba33f10e4386bd75c5bdc30cf94076864db10d",
    "tokens.txt": "49e3c2646595fd907228b3c6787069658f67b17377c60aeb8619c4551b2316fb",
}
for name, pin in pins.items():
    with (root / name).open("rb") as file:
        assert hashlib.file_digest(file, "sha256").hexdigest() == pin, name

def run(data, model=root):
    import os
    return subprocess.run([str(helper), str(model)], input=data, capture_output=True,
                          cwd=helper.parent, env={"SystemRoot": os.environ["SystemRoot"]}, timeout=20)

for name, data in [("empty", b""), ("too short", bytes(3198)),
                   ("odd", bytes(3201)), ("over cap", bytes(384002))]:
    result = run(data, root / "missing")
    assert result.returncode == 2 and not result.stdout, (name, result.returncode)
assert run(bytes(3200), root / "missing").returncode == 3
quiet = run(bytes(32000))
assert quiet.returncode == 0 and quiet.stdout == b"\n", (quiet.returncode, quiet.stdout)

with wave.open(str(fixture), "rb") as src:
    assert src.getnchannels() == 1 and src.getsampwidth() == 2 and src.getframerate() == 22050
    original = array.array("h", src.readframes(src.getnframes()))
assert 22050 <= len(original) < 22050 * 10
pcm = bytearray()
for i in range((len(original) - 1) * 16000 // 22050):
    x = i * 22050 / 16000
    left = int(x)
    pcm += struct.pack("<h", round(original[left] + (x - left) * (original[left+1] - original[left])))
spoken = run(pcm)
if spoken.returncode != 0:
    print("Synthetic voice failed with exit", spoken.returncode)
    raise SystemExit(9)
line = spoken.stdout.decode("utf-8").strip().lower()
assert "saved the picture" in line and "pictures folder" in line, line
assert spoken.stdout.count(b"\n") == 1
assert run(bytes(32000)).stdout == b"\n"
print("PASS: pinned Android inputs, malformed/oversized rejection, missing model, silence, synthetic speech and fresh silence.")