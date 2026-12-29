"""Host check of Haley's open text reader (PP-OCRv5 + HaleyOcr's Java post-processing).

Runs the pinned ONNX models with onnxruntime (Python), hands the raw outputs to HaleyOcrHostCheck
(the Java code that ships), and scores what Java read against each picture's true text.
Usage: python -I ocr_host_check.py <bundle> <cases dir> <java classpath>
"""
import json, math, subprocess, sys, difflib
import numpy as np, onnxruntime as ort
from PIL import Image

BUNDLE, CASES, CP = sys.argv[1], sys.argv[2], sys.argv[3]
M = BUNDLE + '/assets/ocr/'
J = ['java', '-cp', CP, 'com.local.haley.agent.ocr.HaleyOcrHostCheck']
recs = {n: ort.InferenceSession(M + n + '.onnx') for n in ['main', 'korean', 'devanagari']}
worst = 1.0
for c in json.load(open(CASES + '/index.json', encoding='utf-8')):
    n = c['name']
    subprocess.run(J + ['boxes', CASES, n, str(c['nw']), str(c['nh']), str(c['w']), str(c['h'])], check=True)
    img = Image.open(f'{CASES}/{n}.png').convert('RGB')
    boxes = [list(map(float, l.split())) for l in open(f'{CASES}/{n}.boxes.txt') if l.strip()]
    best = None
    for r, ses in recs.items():
        for i, (l, t, rt, b) in enumerate(boxes):
            x0, y0 = max(0, int(l)), max(0, int(t)); x1, y1 = min(img.width, math.ceil(rt)), min(img.height, math.ceil(b))
            tw = max(8, min(3200, math.ceil(48 * (x1 - x0) / (y1 - y0))))
            a = np.asarray(img.crop((x0, y0, x1, y1)).resize((tw, 48), Image.BILINEAR)).astype(np.float32)[:, :, ::-1] / 255.
            width = max(320, tw)
            x = np.zeros((3, 48, width), np.float32); x[:, :, :tw] = ((a - 0.5) / 0.5).transpose(2, 0, 1)
            o = ses.run(None, {'x': x[None]})[0][0].astype(np.float32)
            o.tofile(f'{CASES}/{n}.{r}.{i}.f32')
            open(f'{CASES}/{n}.{r}.{i}.shape', 'w').write(f'{o.shape[0]} {o.shape[1]} {width / tw}')
        subprocess.run(J + ['read', CASES, n, M + r + '.txt', r], check=True)
        got = [l.split('\t') for l in open(f'{CASES}/{n}.{r}.txt', encoding='utf-8').read().splitlines()]
        text = ' '.join(g[0] for g in got if g[0])
        truth = ' '.join(' '.join(x.split()) for x in c['truth'])
        score = difflib.SequenceMatcher(None, text.replace(' ', ''), truth.replace(' ', '')).ratio()
        if best is None or score > best[1]: best = (r, score, text, [g[2] for g in got])
    worst = min(worst, best[1])
    print(f'{n}: {len(boxes)} lines, best reader {best[0]}, match {best[1]:.3f}, words per line {",".join(best[3])}')
    print('   ', ascii(best[2])[:160])
print(f'worst match {worst:.3f}')
sys.exit(0 if worst >= 0.9 else 1)
