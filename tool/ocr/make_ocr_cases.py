"""Makes the host check's pictures (documents, a photo-like copy, Korean, Hindi, Japanese) and their detector maps.
Usage: python -I make_ocr_cases.py <out dir> [<bundle>] (default bundle: $HALEY_INPUTS/ocr-ppocrv5/bundle). Windows fonts. Then ocr_host_check.py."""
import numpy as np, onnxruntime as ort, json, os, io, random, sys
from PIL import Image, ImageDraw, ImageFont, ImageFilter
B=(sys.argv[2] if len(sys.argv) > 2 else os.path.join(os.environ['HALEY_INPUTS'], 'ocr-ppocrv5', 'bundle')) + '/assets/ocr/'
OUT=sys.argv[1] if len(sys.argv) > 1 else 'cases'; os.makedirs(OUT,exist_ok=True)
det=ort.InferenceSession(B+'det.onnx'); recs={n:ort.InferenceSession(B+n+'.onnx') for n in ['main','korean','devanagari']}
random.seed(7)
def doc(lines, fonts, size=(1000,700), photo=False):
  img=Image.new('RGB',size,(250,248,240)); d=ImageDraw.Draw(img); y=40
  for t,f in zip(lines,fonts): d.text((50,y),t,fill=(20,20,30),font=f); y+=f.size+28
  if photo:
    img=img.rotate(1.2,expand=False,fillcolor=(200,195,185),resample=Image.BICUBIC).filter(ImageFilter.GaussianBlur(0.8))
    a=np.asarray(img).astype(np.float32); a+=np.random.default_rng(3).normal(0,6,a.shape); a=np.clip(a,0,255).astype(np.uint8)
    g=np.linspace(0.85,1.05,a.shape[1])[None,:,None]; a=np.clip(a*g,0,255).astype(np.uint8)
    buf=io.BytesIO(); Image.fromarray(a).save(buf,'JPEG',quality=70); img=Image.open(io.BytesIO(buf.getvalue())).convert('RGB')
  return img
F=lambda n,s:ImageFont.truetype('C:/Windows/Fonts/'+n,s)
cases={
 'invoice':(['INVOICE  No. 20261227','Date: 27 Dec 2026','Item        Qty   Price','Coffee beans   2   18.50','Milk           1    2.99','Total              39.99'],[F('arialbd.ttf',38)]+[F('arial.ttf',30)]*5),
 'invoice_photo':None,
 'letter_serif':(['Dear Sam,','Thank you for your order of the','assistant handbook. It ships on Monday.','Kind regards, Hymlock Groves'],[F('times.ttf',34)]*4),
 'korean':(['영수증 합계 12,000원','감사합니다'],[F('malgun.ttf',36)]*2),
 'hindi':(['नमस्ते दुनिया','धन्यवाद'],[F('Nirmala.ttc',40)]*2),
 'japanese':(['東京駅まで徒歩5分','ありがとうございます'],[F('msgothic.ttc',36)]*2),
}
cases['invoice_photo']=cases['invoice']
idx=[]
for name,(lines,fonts) in cases.items():
  img=doc(lines,fonts,photo=name.endswith('photo'))
  img.save(f'{OUT}/{name}.png')
  a=np.asarray(img); H,W=a.shape[:2]; s=min(1.0,960/max(H,W)); nh=max(32,int(round(H*s/32))*32); nw=max(32,int(round(W*s/32))*32)
  r=np.asarray(img.resize((nw,nh),Image.BILINEAR)).astype(np.float32)[:,:,::-1]/255.
  r=(r-[0.485,0.456,0.406])/[0.229,0.224,0.225]
  p=det.run(None,{'x':r.transpose(2,0,1)[None].astype(np.float32)})[0][0,0].astype(np.float32)
  p.tofile(f'{OUT}/{name}.det.f32')
  idx.append({'name':name,'w':W,'h':H,'nw':nw,'nh':nh,'truth':lines})
json.dump(idx,open(f'{OUT}/index.json','w',encoding='utf-8'),ensure_ascii=False,indent=1)
print('ok',len(idx))
