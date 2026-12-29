package com.local.haley.agent;

import ai.onnxruntime.OnnxTensor;
import ai.onnxruntime.OnnxValue;
import ai.onnxruntime.OrtEnvironment;
import ai.onnxruntime.OrtSession;
import android.content.Context;
import android.os.StatFs;
import org.json.JSONArray;
import org.json.JSONObject;
import java.io.*;
import java.nio.FloatBuffer;
import java.nio.charset.StandardCharsets;
import java.util.*;

/**
 * Offline translation, ported from Studio LocalTranslation (M2M100 418M, ONNX).
 * The pinned model files ship inside this APK (assets/translate/m2m100-418m/,
 * stored uncompressed). On first use each is copied once into app-private
 * no-backup storage with a running SHA-256 check and an atomic move; the
 * check is remembered for that exact size and timestamp. No external folder,
 * download or separate transfer. Tokens use the wake bundle's
 * libhaley_tokenizer (LocalTranslation natives). No network.
 */
public final class HaleyTranslator {
    static final String[] LANGS=("en,es,af,am,ar,ast,az,ba,be,bg,bn,br,bs,ca,ceb,cs,cy,da,de,el,et,fa,ff,fi,fr,fy,ga,gd,gl,gu,ha,he,hi,hr,ht,hu,hy,id,ig,ilo,is,it,ja,jv,ka,kk,km,kn,ko,lb,lg,ln,lo,lt,lv,mg,mk,ml,mn,mr,ms,my,ne,nl,no,ns,oc,or,pa,pl,ps,pt,ro,ru,sd,si,sk,sl,so,sq,sr,ss,su,sv,sw,ta,th,tl,tn,tr,uk,ur,uz,vi,wo,xh,yi,yo,zh,zu").split(",");
    static final String FOLDER="m2m100-418m";
    static final String ENCODER="encoder_model_quantized.onnx", DECODER="decoder_model_merged_quantized.onnx";
    static final String TOKENIZER="tokenizer.json", SPM="sentencepiece.bpe.model";
    static final long ENC_SIZE=287856370L, DEC_SIZE=344128178L, SPM_SIZE=2423393L, TOK_SIZE=7988527L;
    static final String ENC_SHA="13a94e354a9140764eb81102d77d3ec6952d796e6f113c651eeb3c3443da0386";
    static final String DEC_SHA="007654bcabb6cea6fd3bde34ce933137b431330b3755781145d7b6906270b45a";
    static final String SPM_SHA="d8f7c76ed2a5e0822be39f0a4f95a55eb19c78f4593ce609e2edbc2aea4d380a";
    static final String TOK_SHA="03d9e111731c2d71f39a2c2a88499743e4c251385d07f0384b4349a23ba54363";
    private static final HaleyTranslator INSTANCE=new HaleyTranslator();
    private volatile boolean cancelled;

    private HaleyTranslator(){}
    public static HaleyTranslator get(){return INSTANCE;}
    public void cancel(){cancelled=true;}
    public static List<String> languages(){return Arrays.asList(LANGS);}
    private void check() throws IOException {if(cancelled)throw new IOException("Translation stopped.");}

    static final String ASSET_DIR="translate/"+FOLDER+"/";
    /** Raw .onnx never enters the package (ignoreAssetsPattern), so the build stages each model as name.onnx.pack. */
    static String asset(String n){return ASSET_DIR+(n.endsWith(".onnx")?n+".pack":n);}

    /** App-private, not backed up, never an external or shared folder. */
    public static File modelDir(Context c) throws IOException {
        File d=new File(c.getNoBackupFilesDir(),FOLDER);
        if(!d.isDirectory()&&!d.mkdirs())throw new IOException("Haley's private model storage is not available.");
        return d;
    }

    /** True when this APK carries every pinned translator file (prepared privately on first use). */
    public static boolean installed(Context c) {
        for(String n:new String[]{ENCODER,DECODER,SPM,TOKENIZER}){
            if(HaleyModelStore.has(c,FOLDER,n,0))continue;
            try{
                c.getAssets().open(asset(n)).close();
            }catch(IOException e){return false;}
        }
        return true;
    }

    private static byte[] read(File f,int max)throws IOException {
        if(f.length()>max)throw new IOException("Tokenizer exceeds its size limit.");
        try(InputStream in=new FileInputStream(f)){
            ByteArrayOutputStream out=new ByteArrayOutputStream();
            byte[] buffer=new byte[16*1024];
            for(int n;(n=in.read(buffer))!=-1;){
                if(out.size()+n>max)throw new IOException("Tokenizer exceeds its size limit.");
                out.write(buffer,0,n);
            }
            return out.toByteArray();
        }
    }

    private File verified(Context c,File dir,String name,long size,String sha)throws Exception {
        File outside=HaleyModelStore.find(c,FOLDER,name,size,sha);
        if(outside!=null){
            // The private copy an older build unpacked from the app is no longer needed.
            new File(dir,name).delete();new File(dir,"."+name+".ok").delete();
            return outside;
        }
        return TranslatorAssetPrep.prepare(n->c.getAssets().open(asset(n)),dir,name,size,sha,
            new StatFs(dir.getAbsolutePath()).getAvailableBytes(),()->cancelled);
    }

    public synchronized String translate(Context context,String text,String from,String to)throws Exception {
        cancelled=false;
        if(text.trim().isEmpty()||text.length()>500)throw new IOException("Enter up to 500 characters for translation.");
        if(!Arrays.asList(LANGS).contains(from)||!Arrays.asList(LANGS).contains(to)||from.equals(to))
            throw new IOException("Choose two different supported languages.");
        HaleyFit.require(context,HaleyModelCatalog.TRANSLATE,"m2m100");
        check();
        File dir=modelDir(context);
        File encFile=verified(context,dir,ENCODER,ENC_SIZE,ENC_SHA), decFile=verified(context,dir,DECODER,DEC_SIZE,DEC_SHA);
        byte[] sp=read(verified(context,dir,SPM,SPM_SIZE,SPM_SHA),3_000_000);
        JSONObject tokens=new JSONObject(new String(read(verified(context,dir,TOKENIZER,TOK_SIZE,TOK_SHA),9_000_000),StandardCharsets.UTF_8));
        JSONObject vocab=tokens.getJSONObject("model").getJSONObject("vocab");
        JSONArray extra=tokens.getJSONArray("added_tokens");
        for(int i=0;i<extra.length();i++){
            JSONObject token=extra.getJSONObject(i);vocab.put(token.getString("content"),token.getInt("id"));
        }
        String[] reverse=new String[128112];
        for(Iterator<String> keys=vocab.keys();keys.hasNext();){
            String key=keys.next();int id=vocab.getInt(key);
            if(id>=0&&id<reverse.length)reverse[id]=key;
        }
        int src=vocab.getInt("__"+from+"__"), target=vocab.getInt("__"+to+"__");
        byte[][] pieces=LocalTranslation.encodePieces(sp,text.getBytes(StandardCharsets.UTF_8));
        if(pieces.length>128)throw new IOException("This text is too long after tokenization. Split it into smaller sections.");
        long[][] inIds=new long[1][pieces.length+2], inMask=new long[1][pieces.length+2];
        inIds[0][0]=src;inIds[0][pieces.length+1]=2;Arrays.fill(inMask[0],1);
        for(int i=0;i<pieces.length;i++)inIds[0][i+1]=vocab.optInt(new String(pieces[i],StandardCharsets.UTF_8),3);
        OrtEnvironment env=OrtEnvironment.getEnvironment();
        try(OrtSession.SessionOptions opt=new OrtSession.SessionOptions()){
            opt.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.NO_OPT);
            opt.setIntraOpNumThreads(3);
            try(OrtSession enc=env.createSession(encFile.getAbsolutePath(),opt);
                OrtSession dec=env.createSession(decFile.getAbsolutePath(),opt);
                OnnxTensor ids=OnnxTensor.createTensor(env,inIds);
                OnnxTensor mask=OnnxTensor.createTensor(env,inMask);
                OrtSession.Result encoded=enc.run(encoderInputs(ids,mask));
                OnnxTensor empty=OnnxTensor.createTensor(env,FloatBuffer.allocate(0),new long[]{1,16,0,64})){
                if(!dec.getInputNames().contains("use_cache_branch"))throw new IOException("Unsupported bundled decoder.");
                List<String> cache=new ArrayList<>();
                for(String key:dec.getInputNames())if(key.startsWith("past_key_values."))cache.add(key);
                List<byte[]> answer=new ArrayList<>();
                OrtSession.Result first=null, prev=null;
                long token=2;
                try{
                    boolean ended=false;
                    for(int turn=0;turn<96;turn++){
                        check();
                        try(OnnxTensor one=OnnxTensor.createTensor(env,new long[][]{{token}});
                            OnnxTensor flag=OnnxTensor.createTensor(env,new boolean[]{turn>0})){
                            Map<String,OnnxTensor> input=new HashMap<>();
                            input.put("input_ids",one);input.put("encoder_attention_mask",mask);
                            input.put("encoder_hidden_states",tensor(encoded,"last_hidden_state"));input.put("use_cache_branch",flag);
                            for(String key:cache){
                                String name="present."+key.substring("past_key_values.".length());
                                input.put(key,turn==0?empty:tensor(key.contains(".encoder.")?first:prev,name));
                            }
                            OrtSession.Result out=dec.run(input);
                            if(turn==0)first=out;
                            if(prev!=null&&prev!=first)prev.close();
                            prev=out;
                            float[] logits=((float[][][])tensor(out,"logits").getValue())[0][0];
                            token=target;
                            if(turn>0){
                                token=0;
                                for(int i=1;i<logits.length;i++)if(logits[i]>logits[(int)token])token=i;
                            }
                            if(token==2){ended=true;break;}
                            if(turn>0){
                                if(token>=reverse.length||reverse[(int)token]==null)throw new IOException("Invalid translation token.");
                                answer.add(reverse[(int)token].getBytes(StandardCharsets.UTF_8));
                            }
                        }
                    }
                    if(!ended)throw new IOException("This translation exceeded its output limit. Split the passage and try again.");
                }finally{if(prev!=null&&prev!=first)prev.close();if(first!=null)first.close();}
                check();
                String result=new String(LocalTranslation.decodePieces(sp,answer.toArray(new byte[0][])),StandardCharsets.UTF_8).trim();
                if(result.isEmpty())throw new IOException("No translation was produced.");
                return result;
            }
        }
    }

    private static Map<String,OnnxTensor> encoderInputs(OnnxTensor ids,OnnxTensor mask){
        Map<String,OnnxTensor> map=new HashMap<>();map.put("input_ids",ids);map.put("attention_mask",mask);return map;
    }
    private static OnnxTensor tensor(OrtSession.Result r,String name)throws IOException {
        OnnxValue value=r.get(name).orElseThrow(()->new IOException("Missing offline translation tensor."));
        if(!(value instanceof OnnxTensor))throw new IOException("Invalid translation tensor.");
        return (OnnxTensor)value;
    }
}
