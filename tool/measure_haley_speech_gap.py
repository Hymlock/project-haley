"""Measure speech gaps in explicitly supplied PCM WAV files; never opens a mic."""
import argparse
import array
import json
import math
import sys
import wave


def pcm(path):
    with wave.open(path, "rb") as src:
        if src.getsampwidth() != 2 or src.getcomptype() != "NONE":
            raise ValueError("Need an uncompressed 16-bit PCM WAV")
        rate, channels = src.getframerate(), src.getnchannels()
        if not 8000 <= rate <= 192000 or channels not in (1, 2):
            raise ValueError("Unsupported sample rate or channel count")
        if src.getnframes() > rate * 120:
            raise ValueError("Use only the short, explicit test recording")
        data = array.array("h", src.readframes(src.getnframes()))
        if sys.byteorder == "big":
            data.byteswap()
    return rate, channels, data


def active_run(data, rate, channels, a, b, threshold):
    # Time boundaries have a 10 ms window uncertainty; single clicks are excluded.
    block = max(1, rate // 100)
    frames = len(data) // channels
    start, end = round(rate * a / 1000), round(rate * b / 1000)
    if not 0 <= start < end <= frames:
        raise ValueError("Search window is outside the WAV")
    hit = []
    run = 0
    for i in range(start, end - block + 1, block):
        sample = data[i*channels:(i+block)*channels]
        rms_sq = sum(v*v for v in sample) / len(sample)
        if rms_sq >= (32768 * 10 ** (threshold / 20)) ** 2:
            run += 1
            if run == 3:
                hit.append((i - 2 * block, i + block))
            elif run > 3:
                hit[-1] = (hit[-1][0], i + block)
        else:
            run = 0
    if not hit:
        raise ValueError("No sustained audio in this window; don't treat silence as a fast response")
    return tuple(round(1000 * x / rate, 1) for x in (hit[0][0], hit[-1][1]))


def self_test():
    rate = 16000
    data = array.array("h", [0]*(rate//10) + [2000]*(rate//10) +
                       [0]*(rate//10) + [2000]*(rate//10) + [0]*(rate//10))
    assert active_run(data, rate, 1, 0, 240, -45) == (100, 200)
    assert active_run(data, rate, 1, 260, 500, -45) == (300, 400)
    click = array.array("h", [0]*rate)
    click[2000] = 32767
    try:
        active_run(click, rate, 1, 0, 1000, -45)
    except ValueError:
        pass
    else:
        raise AssertionError("An isolated click is not speech onset")
    print("Synthetic 100 ms gap recovered; sole click and silence rejected.")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("wav", nargs="?")
    p.add_argument("--self-test", action="store_true")
    p.add_argument("--input-window", nargs=2, type=float, metavar=("START_MS", "END_MS"))
    p.add_argument("--reply-window", nargs=2, type=float, metavar=("START_MS", "END_MS"))
    p.add_argument("--threshold", default=-45., type=float)
    opt = p.parse_args()
    if opt.self_test:
        self_test()
        return
    if not opt.wav or not -80 <= opt.threshold <= -15:
        p.error("Provide a WAV and an explicit threshold from -80 to -15 dBFS")
    if bool(opt.input_window) != bool(opt.reply_window):
        p.error("Supply both distinct windows for a gap, or neither for file onset")
    rate, channels, data = pcm(opt.wav)
    if opt.input_window:
        if opt.input_window[1] > opt.reply_window[0]:
            p.error("Prompt and reply windows must not overlap")
        first = active_run(data, rate, channels, *opt.input_window, opt.threshold)
        last = active_run(data, rate, channels, *opt.reply_window, opt.threshold)
        print(json.dumps(dict(prompt_end_ms=first[1], reply_onset_ms=last[0],
                              estimated_gap_ms=round(last[0]-first[1], 1),
                              frame_ms=10, threshold_dbfs=opt.threshold)))
    else:
        duration = 1000 * len(data) / (rate * channels)
        start = active_run(data, rate, channels, 0, duration, opt.threshold)[0]
        print(json.dumps(dict(leading_pcm_silence_ms=start, frame_ms=10,
                              threshold_dbfs=opt.threshold)))


if __name__ == "__main__":
    main()
