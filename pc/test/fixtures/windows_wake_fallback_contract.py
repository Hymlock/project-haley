import hashlib, json, pathlib, sys, wave
import numpy as np
import sherpa_onnx

root = pathlib.Path(sys.argv[1])
pins = {
    "encoder.onnx":"1e721676515bcd42a186979733981213c66c80db680e1cc582dfedf3be76e678",
    "decoder.onnx":"e40ff43297abe815e8898494c17e71bba2152d9d40fa3eb803f75d0f7533329a",
    "joiner.onnx":"eae9da0c7e1e6c6a3f4cc42d167899c388f6c6701b94cb96320e4f55df79624c",
    "tokens.txt":"fd2ded4050a55d2b1578870ba8697d02371980217806b7558bd0a5cc60f3ba53",
    "keywords_custom_base.txt":"512318bad335a57e43b1a9569815f4ef350ffa704621e3512917140bf92f117e",
}
assert sherpa_onnx.__version__ == "1.12.39"
for name, digest in pins.items():
    assert hashlib.sha256((root / name).read_bytes()).hexdigest() == digest
spotter = sherpa_onnx.KeywordSpotter(
    tokens=str(root/"tokens.txt"), encoder=str(root/"encoder.onnx"),
    decoder=str(root/"decoder.onnx"), joiner=str(root/"joiner.onnx"),
    keywords_file=str(root/"keywords_custom_base.txt"), num_threads=2,
    keywords_threshold=.30, keywords_score=1.0, provider="cpu")
words = "\u2581HA LE Y @HALEY/\u2581HA IL E Y @HAILEY/\u2581HA Y LE Y @HAYLEY"
aliases = {"HALEY", "HAILEY", "HAYLEY"}
def detect(audio):
    stream = spotter.create_stream(words)
    stream.accept_waveform(16000, audio)
    while spotter.is_ready(stream):
        spotter.decode_stream(stream)
        if spotter.get_result(stream) in aliases:
            return True
    return False

results = {"silence": detect(np.zeros(32000, dtype=np.float32))}
for filename in sys.argv[2:]:
    with wave.open(filename, "rb") as w:
        assert (w.getnchannels(), w.getsampwidth(), w.getframerate()) == (1,2,16000)
        raw = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").astype(np.float32)/32768
    clip = np.pad(raw, (8000, 8000))
    primary = detect(clip)
    # A fresh-stream replay on this short synthetic clip, not a timed Android ring-buffer port.
    confirm = detect(clip) if primary else False
    results[pathlib.Path(filename).stem] = {"first": primary, "fresh": confirm}
assert results == {
    "silence": False,
    "positive": {"first": True, "fresh": True},
    "near": {"first": False, "fresh": False},
    "other": {"first": False, "fresh": False},
}
print(json.dumps(results))