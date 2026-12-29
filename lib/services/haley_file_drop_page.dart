/// The page the owner's computer opens (HaleyFileDrop). Everything the computer shows is here: no
/// other file is fetched, and a name is only ever written as text.
const haleyFileDropPage = r'''
<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>Send files to Haley</title>
<style>
:root{color-scheme:dark;--bg:#041018;--card:#101e2b;--line:#334155;--text:#f1f5f9;--soft:#94a3b8;--main:#a3aeff;--on:#041018;--good:#4ade80;--bad:#fca5a5}
@media (prefers-color-scheme:light){:root{color-scheme:light;--bg:#f8fafc;--card:#fff;--line:#cbd5e1;--text:#0f172a;--soft:#475569;--main:#4f46e5;--on:#fff;--good:#15803d;--bad:#b91c1c}}
*{box-sizing:border-box}body{font:16px/1.45 system-ui;background:var(--bg);color:var(--text);max-width:42rem;margin:0 auto;padding:2rem 1rem}
h1{font-size:1.5rem;margin:0 0 .25rem}p{margin:.25rem 0}.soft{color:var(--soft);font-size:.9rem}
.card{background:var(--card);border:1px solid var(--line);border-radius:16px;padding:16px;margin:16px 0}
input,button{font:inherit;min-height:48px;border-radius:12px}button{cursor:pointer;padding:0 16px;border:1px solid var(--line);background:transparent;color:var(--text)}
button.main{background:var(--main);color:var(--on);border:0;font-weight:600}button:disabled{opacity:.5;cursor:default}
:focus-visible{outline:3px solid var(--main);outline-offset:2px}
#c{width:100%;padding:0 16px;margin-top:4px;background:var(--bg);color:var(--text);border:1px solid var(--line);font-size:1.3rem;letter-spacing:.2em}
#drop{border:2px dashed var(--line);border-radius:16px;padding:24px 16px;text-align:center}#drop.over{border-color:var(--main)}
#l{list-style:none;padding:0;margin:0}#l li{padding:12px 0;border-top:1px solid var(--line)}#l li:first-child{border:0}
.top{display:flex;gap:12px;align-items:center}.name{flex:1;min-width:0;overflow-wrap:anywhere;font-weight:600}
progress{width:100%;height:8px;accent-color:var(--main)}.good{color:var(--good)}.bad{color:var(--bad)}[hidden]{display:none!important}
</style>
<h1>Send files to Haley</h1><p class="soft">They go straight to your phone over your own Wi-Fi.</p>
<div class="card" id="ask"><form id="f1"><label>The code Haley gave you<input id="c" inputmode="numeric" autocomplete="off" maxlength="7"></label>
<p><button class="main">Connect</button></p></form><p id="no" class="bad" role="alert"></p></div>
<div class="card" id="send" hidden><div id="drop"><p>Drop files here, or</p><p><button class="main" id="b">Choose files</button></p>
<input id="f" type="file" multiple hidden></div></div>
<div class="card" id="box" hidden><p id="all" aria-live="polite"></p><ul id="l"></ul></div>
<script>
const $=i=>document.getElementById(i),code=()=>$('c').value.replace(/\D/g,''),rows=[];let busy=false;
const size=n=>n<1024?n+' B':n<1048576?(n/1024).toFixed(0)+' KB':n<1073741824?(n/1048576).toFixed(1)+' MB':(n/1073741824).toFixed(2)+' GB';
const left=s=>!isFinite(s)?'':s<2?'almost done':s<60?Math.round(s)+' seconds left':s<3600?Math.round(s/60)+' min left':(s/3600).toFixed(1)+' hours left';
const ask=(p,h)=>fetch(p,{method:'POST',headers:{'x-haley-code':code(),...h}});
$('f1').onsubmit=async e=>{e.preventDefault();$('no').textContent='';
 try{const r=await ask('/code');if(!r.ok){$('no').textContent=await r.text();return}$('ask').hidden=true;$('send').hidden=false;$('b').focus()}
 catch(x){$('no').textContent='Haley is not receiving any more. Ask her to start again, then try again.'}};
$('b').onclick=()=>$('f').click();$('f').onchange=()=>{add($('f').files);$('f').value=''};
for(const t of['dragover','drop','dragleave'])window.addEventListener(t,e=>{e.preventDefault();$('drop').classList.toggle('over',t=='dragover');if(t=='drop'&&!$('send').hidden)add(e.dataTransfer.files)});
function el(tag,cls,text){const x=document.createElement(tag);if(cls)x.className=cls;if(text)x.textContent=text;return x}
function add(files){for(const f of files){const r={f,state:'wait',id:Math.random().toString(36).slice(2,14)};
 r.li=el('li');const top=el('div','top');r.act=el('button','','Cancel');r.act.onclick=()=>press(r);top.append(el('span','name',f.name),el('span','soft',size(f.size)),r.act);
 r.bar=el('progress');r.bar.max=100;r.bar.value=0;r.bar.setAttribute('aria-label',f.name);r.said=el('p','soft','Waiting');r.li.append(top,r.bar,r.said);$('l').append(r.li);rows.push(r)}
 $('box').hidden=!rows.length;next()}
function show(r,state,words,cls){r.state=state;r.said.textContent=words;r.said.className=cls||'soft';r.bar.hidden=state!='send'&&state!='wait';
 r.act.hidden=state=='done';r.act.textContent=state=='bad'?'Try again':'Cancel';r.act.setAttribute('aria-label',r.act.textContent+' '+r.f.name);sum()}
function sum(){const n=s=>rows.filter(r=>r.state==s).length,d=n('done'),b=n('bad'),go=n('send')+n('wait');
 $('all').textContent=go?'Sending. '+d+' of '+rows.length+' arrived.':b?d+' of '+rows.length+' arrived. '+b+' did not.':d==1?'It arrived on your phone.':'All '+d+' arrived on your phone.';
 document.title=go?'Sending '+(d+b+1)+' of '+rows.length:'Send files to Haley'}
function press(r){if(r.state=='bad'){r.bar.value=0;show(r,'wait','Waiting');next()}else if(r.state=='wait')show(r,'bad','Cancelled.');
 else if(r.x){r.off=true;r.x.abort()}}
function next(){if(busy)return;const r=rows.find(r=>r.state=='wait');if(!r)return;busy=true;r.off=false;show(r,'send','Starting');
 const x=r.x=new XMLHttpRequest(),t0=Date.now();let drawn=0;x.open('POST','/drop');x.setRequestHeader('x-haley-code',code());x.setRequestHeader('x-file-name',encodeURIComponent(r.f.name));x.setRequestHeader('x-file-id',r.id);
 x.upload.onprogress=e=>{const now=Date.now();if(now-drawn<250)return;drawn=now;const p=e.total?e.loaded/e.total*100:0,s=(now-t0)/1000;r.bar.value=p;
  r.said.textContent=[Math.floor(p)+'%',size(e.loaded)+' of '+size(e.total),s>1?left((e.total-e.loaded)/(e.loaded/s)):''].filter(Boolean).join(', ')};
 x.upload.onload=()=>{r.bar.value=100;r.said.textContent='Filing it on your phone'};
 const end=(state,words,cls)=>{r.x=null;busy=false;show(r,state,words,cls);next()};
 x.onload=()=>x.status==200?end('done',x.responseText,'good'):end('bad',x.responseText,'bad');
 x.onabort=()=>end('bad','Cancelled. Nothing was kept on your phone.','soft');
 x.onerror=async()=>{let why='';try{const a=await ask('/why',{'x-file-id':r.id});why=await a.text()}catch(e){why='Haley is not receiving any more, or the Wi-Fi dropped. Ask her to start again, then open this page again.'}
  end('bad',why||'It did not arrive whole, so nothing was kept.','bad')};
 x.send(r.f)}
window.onbeforeunload=e=>{if(busy)e.preventDefault()};
</script></html>''';
