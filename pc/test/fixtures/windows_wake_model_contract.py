import hashlib, json, pathlib, sys
import numpy as np
import onnxruntime as ort

path = pathlib.Path(sys.argv[1])
raw = path.read_bytes()
assert len(raw) == 7405243
assert hashlib.sha256(raw).hexdigest() == "59051cc19459ea9716f783f765f3e57995923189021c226feb2c5b573b2fcec7"
options = ort.SessionOptions()
options.intra_op_num_threads = 1
sess = ort.InferenceSession(raw, options, providers=["CPUExecutionProvider"])
inputs = {v.name: v for v in sess.get_inputs()}
outputs = {v.name: v for v in sess.get_outputs()}
assert inputs.pop("chunk").shape == [1, 1280]
assert "score" in outputs
state = {}
for name, node in inputs.items():
    assert node.type in ("tensor(float)", "tensor(int64)")
    assert all(isinstance(x, int) and x > 0 for x in node.shape)
    assert outputs[name + "_out"].shape == node.shape
    state[name] = np.zeros(node.shape, dtype=np.float32 if node.type == "tensor(float)" else np.int64)
keys = list(inputs)
def run(frame, states):
    score, *next_values = sess.run(["score", *(key + "_out" for key in keys)],
                                   {"chunk": frame, **states})
    score = float(score.reshape(-1)[0])
    assert np.isfinite(score)
    return score, dict(zip(keys, next_values))
quiet = np.zeros((1,1280), dtype=np.float32)
for _ in range(25):
    _, state = run(quiet, state)
warm = state
from_pcm = np.frombuffer(pathlib.Path(sys.argv[2]).read_bytes(), dtype="<i2").astype(np.float32)/32768
signals = {"silence": np.zeros(25*1280, dtype=np.float32), "synthetic_non_wake": from_pcm}
maxima = {}
for label, signal in signals.items():
    signal = np.pad(signal, (0, 2560 + (-len(signal) % 1280)))
    state = warm
    peak = 0.0
    for frame in signal.reshape((-1, 1, 1280)):
        score, state = run(frame, state)
        peak = max(peak, score)
    assert peak <= .50, label
    maxima[label] = round(peak, 6)
print(json.dumps({"runtime": ort.__version__, "state_inputs": len(keys),
                  "warmup_frames": 25, "scores_under_threshold": maxima}))
import wave
for filename in sys.argv[3:]:
    with wave.open(filename, "rb") as wav:
        assert (wav.getnchannels(), wav.getsampwidth(), wav.getframerate()) == (1, 2, 16000)
        audio = np.frombuffer(wav.readframes(wav.getnframes()), dtype="<i2").astype(np.float32)/32768
    audio = np.pad(audio, (12800, 12800 + (-len(audio) % 1280)))
    scores = []
    state = warm
    for frame in audio.reshape((-1, 1, 1280)):
        score, state = run(frame, state)
        scores.append(score)
    label = pathlib.Path(filename).stem
    assert label in {"positive", "near", "other"}, label
    assert (max(scores) > .50) == (label == "positive"), label
    print(json.dumps({"fixture": label, "peak": round(max(scores), 6), "hit": max(scores) > .50}))


if len(sys.argv) > 3:
    positive = pathlib.Path(sys.argv[3])
    assert positive.stem == "positive"
    with wave.open(str(positive), "rb") as wav:
        phrase = np.frombuffer(wav.readframes(wav.getnframes()),
                               dtype="<i2").astype(np.float32) / 32768
    def consume(signal, spans):
        pos = 0
        state = warm
        pending = np.empty(0, dtype=np.float32)
        scores = []
        for span in spans:
            if pos >= len(signal):
                break
            end = min(len(signal), pos + span)
            pending = np.concatenate((pending, signal[pos:end]))
            pos = end
            while len(pending) >= 1280:
                score, state = run(pending[:1280].reshape(1, 1280), state)
                scores.append(score)
                pending = pending[1280:]
        assert pos == len(signal)
        return scores, len(pending)
    from itertools import cycle
    signal = np.pad(phrase, (16000*30, 12800 + (-len(phrase) % 1280)))
    aligned, tail = consume(signal, cycle([1280]))
    split, split_tail = consume(signal, cycle([17, 511, 2048, 73, 1279]))
    assert tail == split_tail == 0
    assert np.allclose(aligned, split, atol=1e-6, rtol=0)
    quiet_frames = 16000*30//1280
    assert max(aligned[:quiet_frames]) < .50
    matches = [i for i,s in enumerate(aligned[quiet_frames:]) if s > .50]
    assert matches
    padded = np.pad(phrase, (12800, 12800 + (-len(phrase) % 1280)))
    first, _ = consume(padded, cycle([199, 701, 1009]))
    after_rearm, _ = consume(padded, cycle([2447, 81, 615]))
    assert np.allclose(first, after_rearm, atol=1e-6, rtol=0)
    print(json.dumps({"partition_frames":len(split), "silence_seconds":30,
                      "post_idle_model_first_hit_ms": (matches[0]+1)*80,
                      "same_warm_rearm": True}))


    # Here we test detector thresholds, not a one-shot wake event dispatcher.
    # Split the audio itself, not merely trailing silence after a full keyword.
    raw = np.pad(phrase, (0, (-len(phrase)) % 1280))
    uncut, _ = consume(np.pad(raw, (12800, 12800)), cycle([1280]))
    assert max(uncut) > .50
    reset_checks = []
    for split_at in (2560, 3840, 5120):
        before, _ = consume(np.pad(raw[:split_at], (12800, 0)), cycle([1280]))
        after, _ = consume(np.pad(raw[split_at:], (0, 12800)), cycle([1280]))
        reset_checks.append((split_at, round(max(before),6), round(max(after),6)))
    print(json.dumps({"fresh_stream_split_controls":reset_checks}))
    assert all(max(x[1:]) <= .50 for x in reset_checks)
    fresh, _ = consume(np.pad(raw, (12800, 12800)), cycle([319, 901, 1024]))
    assert max(fresh) > .50
