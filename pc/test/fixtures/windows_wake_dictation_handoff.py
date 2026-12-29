import hashlib, json, os, pathlib, runpy, subprocess, sys, wave

base, wake, calibration_pcm, wavfile, runtime, model = map(pathlib.Path, sys.argv[1:])
sys.argv = [str(base), str(wake), str(calibration_pcm)]
probe = runpy.run_path(str(base))
np = probe["np"]
pins = {
    runtime/"haley-local-recognizer.exe":"3e2a12e724cd3163f46ece500351f70e813b65284e292b85b5f26c78914ed904",
    runtime/"sherpa-onnx-c-api.dll":"230b03bead5ffc3502710a0d2f6bb15aefa4e7ed086a212992ce3ccc7c229ac1",
    runtime/"onnxruntime.dll":"756c938b0f2d14c45c7ad469c6429041d7e905ee6c6ad6049aa67ce937567e97",
    model/"encoder.onnx":"5022b2eca5b19d1bc104fcf33e26bc32604b7df553cd2e1f62e31dc7b05e9c87",
    model/"decoder.onnx":"780c63ee94c7cfa314211172e5d09b406c0da2beab5c40ea2f54cc95670b76a5",
    model/"joiner.onnx":"abd5e30f3f16fc510605c6029dba33f10e4386bd75c5bdc30cf94076864db10d",
    model/"tokens.txt":"49e3c2646595fd907228b3c6787069658f67b17377c60aeb8619c4551b2316fb",
}
for path, digest in pins.items():
    with path.open("rb") as stream:
        assert hashlib.file_digest(stream,"sha256").hexdigest() == digest
with wave.open(str(wavfile), "rb") as stream:
    assert (stream.getnchannels(),stream.getsampwidth(),stream.getframerate()) == (1,2,16000)
    pcm = np.frombuffer(stream.readframes(stream.getnframes()), dtype="<i2")
audio = np.pad(pcm, (25600, 6400+(-len(pcm)%1280)))
state = probe["warm"]
hit = None
for i, frame in enumerate(audio.reshape((-1,1,1280))):
    score, state = probe["run"](frame.astype(np.float32)/32768, state)
    if score > .50:
        hit = (i+1)*1280
        break
assert hit is not None
def transcribe(pcm):
    response = subprocess.run(
        [str(runtime/"haley-local-recognizer.exe"), str(model)],
        cwd=runtime, env={"SystemRoot":os.environ["SystemRoot"]},
        input=pcm.astype("<i2").tobytes(), capture_output=True, timeout=20,
        creationflags=subprocess.CREATE_NO_WINDOW,
    )
    assert response.returncode == 0 and not response.stderr
    return response.stdout.decode("utf-8").strip()
print(json.dumps({"hit_after_fixture_audio_start_ms":(hit-25600)//16,
                  "complete":transcribe(audio),
                  "after_detection":transcribe(audio[hit:]),
                  "with_400ms_preceding_detection":transcribe(audio[max(0,hit-6400):]),
                  "with_800ms_preceding_detection":transcribe(audio[max(0,hit-12800):])}))