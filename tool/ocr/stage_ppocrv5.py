"""Stage the PP-OCRv5 text reader for a Haley build (PaddlePaddle, Apache-2.0).

Input: the four official Hugging Face repos, each with inference.onnx and inference.yml:
  PaddlePaddle/PP-OCRv5_mobile_det_onnx, PP-OCRv5_mobile_rec_onnx,
  korean_PP-OCRv5_mobile_rec_onnx, devanagari_PP-OCRv5_mobile_rec_onnx
Output (passed to Gradle as -PhaleyOcrBundle=<out>): <out>/assets/ocr/
  det.onnx, main.onnx + main.txt, korean.onnx + korean.txt, devanagari.onnx + devanagari.txt
Each .txt is the model's character list, one per line, in model order (index 1..n; 0 is blank).
Usage: python -I stage_ppocrv5.py <src> <out>
"""
import hashlib, os, shutil, sys
import yaml

SRC, OUT = sys.argv[1], sys.argv[2]
PINS = {
    "PP-OCRv5_mobile_det_onnx": "a431985659dc921974177a95adcfbb90fd9e51989a5e04d70d0b75f597b6e61d",
    "PP-OCRv5_mobile_rec_onnx": "da72dc72ca4dc220df0dfde68c1dedc31c58d3e76a25871122e5056227d50092",
    "korean_PP-OCRv5_mobile_rec_onnx": "92f0b7785e64fc9090106a241cf4c1eb97472824558272751b88a2a4476d3a08",
    "devanagari_PP-OCRv5_mobile_rec_onnx": "cb789212ce96c69d3e74728ae4309d179281d68cb3945d0616b67cafab41c986",
}
NAMES = {"PP-OCRv5_mobile_det_onnx": "det", "PP-OCRv5_mobile_rec_onnx": "main",
         "korean_PP-OCRv5_mobile_rec_onnx": "korean", "devanagari_PP-OCRv5_mobile_rec_onnx": "devanagari"}
dest = os.path.join(OUT, "assets", "ocr")
os.makedirs(dest, exist_ok=True)
for repo, sha in PINS.items():
    model = os.path.join(SRC, repo, "inference.onnx")
    got = hashlib.sha256(open(model, "rb").read()).hexdigest()
    if got != sha:
        sys.exit(f"{repo}: SHA-256 {got} is not the pinned {sha}")
    name = NAMES[repo]
    shutil.copyfile(model, os.path.join(dest, name + ".onnx"))
    if name == "det":
        continue
    conf = yaml.safe_load(open(os.path.join(SRC, repo, "inference.yml"), encoding="utf-8"))
    chars = [str(c) for c in conf["PostProcess"]["character_dict"]]
    if any("\n" in c or c == "" for c in chars):
        sys.exit(f"{repo}: a character entry is empty or holds a line break")
    with open(os.path.join(dest, name + ".txt"), "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(chars) + "\n")
for f in sorted(os.listdir(dest)):
    p = os.path.join(dest, f)
    print(hashlib.sha256(open(p, "rb").read()).hexdigest(), f, os.path.getsize(p))
