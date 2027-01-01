package com.local.haley.agent;

import android.content.Context;
import android.graphics.Bitmap;
import android.os.StatFs;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.security.MessageDigest;
import java.util.Locale;

final class LocalImage {
    private final String progressJobId;

    LocalImage() { this(null); }
    LocalImage(String progressJobId) { this.progressJobId = progressJobId; }

    /** The owner's own picture settings for this job (0 = Haley's default): FLUX only. */
    int wantWidth, wantHeight, wantSteps;
    /** What was really made, for the answer: model name, size and steps. */
    volatile String usedModel = "";
    /** Said once when the small model stands in for the owner's FLUX: why, and how to have FLUX. */
    volatile String standIn = "";
    volatile int usedWidth, usedHeight, usedSteps;

    /** A side the FLUX engine takes: a multiple of 16 between 256 and 1024. */
    static int fluxSide(int want) { return Math.max(256, Math.min(1024, Math.round(want / 16f) * 16)); }
    static final String NAME="haley-sdxs-q4_0.gguf";
    static final String HASH="ff3c38e90d09fcd76b55b3205a9959887ee11fcd78d48d7678d031d5c8124947";
    static final long SIZE=576414176L;
    static final String FOLDER="sdxs";
    private static final int SIDE=384;
    /**
     * The picture engine has two builds: one that can use an Adreno graphics chip (OpenCL) and the
     * processor one. A phone without OpenCL, or with another graphics chip, loads the processor build.
     */
    private static final class Engine {
        static final boolean GPU, READY;
        static {
            boolean gpu=false;
            if(LocalChat.adreno()){
                gpu=HaleyEngines.load("haley_image_gpu"); // no OpenCL: processor build below
            }
            READY=gpu||HaleyEngines.load("haley_image");
            GPU=gpu;
        }
    }
    private static void engine()throws IOException{if(!Engine.READY)throw new IOException(HaleyEngines.MISSING);}
    private static native void backendNative(byte[] name);
    private static native int progressNative();
    /**
     * Shows the running picture job in Haley's progress bar until closed: the engine's own step
     * count while it is sampling, a moving bar before the first step and while the picture is
     * being finished.
     */
    private HaleyProgress watch(Context c,String title,int expected,java.util.function.Consumer<String> stage){
        final HaleyProgress bar=HaleyProgress.start(c,title,progressJobId);
        bar.set(0,0,"Getting the model ready");
        // The native counter is global and reset on entry into render. Until it changes
        // from this pre-render value, it might still be the previous job's last sample.
        final int priorPacked;
        try { priorPacked = progressNative(); } catch (UnsatisfiedLinkError older) { return bar; }
        Thread t=new Thread(()->{
            String said="";
            boolean sampled=false, fresh=priorPacked==0;
            while(bar.isOpen()){
                int packed;
                try{packed=progressNative();}catch(UnsatisfiedLinkError older){return;}
                fresh |= packed!=priorPacked;
                int step=fresh?packed>>>16:0,steps=fresh?packed&0xffff:0;
                // The engine reports every stage through the same counter (reading the words,
                // the picture's steps, then decoding it in many tiles). Only a count out of the
                // steps this job asked for is the picture itself.
                boolean sampling=steps==expected&&step<=steps;
                sampled|=sampling;
                String now=sampling
                    ? (step==steps?"Sampling complete; preparing image output":"Sampling "+step+" of "+steps)
                    : sampled?"Preparing image output":steps<=0?"Getting the model ready":"Reading your request";
                // Reaching the last sampling step is not a completed job. The catalog
                // receipt after encoding/commit settles the queue, never this counter.
                if(sampling)bar.set(step,steps,now);else bar.set(0,0,now);
                if(!now.equals(said)){said=now;try{stage.accept(now+"...");}catch(RuntimeException ignored){}}
                try{Thread.sleep(500);}catch(InterruptedException stop){return;}
            }
        },"haley-picture-progress");
        t.setDaemon(true);t.start();
        return bar;
    }
    /**
     * Graphics chip or processor for this job (HaleyAccel decides from what it has measured).
     * With nothing of hers on the screen it is always the processor: this phone kills a process that starts graphics
     * work while it is not in front.
     */
    private static boolean place(Context c,String engine,long model){
        // Measured on the Snapdragon 8 Elite: FLUX is three times faster on the graphics chip
        // (126 s against 385 s); the small one-step model is faster on the processor (12 s
        // against 16 s), and cheap enough to compare both ways on any phone.
        boolean small=engine.equals("picture-sdxs");
        boolean gpu=Engine.GPU&&LocalChat.chipAllowed(c)&&HaleyAccel.gpu(c,engine,model,!small,small);
        return place(c,engine,model,gpu);
    }

    private static boolean place(Context c,String engine,long model,boolean gpu){
        try{backendNative((gpu?"":"cpu").getBytes(StandardCharsets.UTF_8));}
        catch(UnsatisfiedLinkError olderEngine){return false;}
        if(gpu)HaleyAccel.starting(c,engine,model);
        return gpu;
    }
    private static native byte[] renderNative(byte[] filename,byte[] prompt,int seed,long id);
    private static native void stopNative(long id);
    private static native byte[] fluxNative(byte[] picture,byte[] words,byte[] vae,byte[] prompt,byte[] ref,int refW,int refH,
        int width,int height,int steps,int threads,int seed,long id);

    /** FLUX.2 klein 4B: the stronger picture model, and the one that can change a picture the owner has. */
    static final String FLUX="flux2-klein", FLUX_FOLDER="flux2-klein-4b";
    static final String[] FLUX_FILES={"flux-2-klein-4b-Q4_0.gguf","Qwen3-4B-Q4_K_M.gguf","flux2-vae.safetensors"};
    static final long[] FLUX_SIZES={2_460_378_560L,2_497_281_312L,336_213_556L};
    /** Longest side of a FLUX picture. Kept modest: every step is worked out on the phone's processor. */
    static final int FLUX_SIDE=512, FLUX_STEPS=4;

    static boolean fluxPresent(Context c){
        for(int i=0;i<FLUX_FILES.length;i++)if(!HaleyModelStore.has(c,FLUX_FOLDER,FLUX_FILES[i],FLUX_SIZES[i]))return false;
        return true;
    }
    /** True when the owner's picture model (model selection) is FLUX and its files are on the phone. */
    static boolean fluxChosen(Context c){return FLUX.equals(HaleyModelCatalog.firstHere(c,HaleyModelCatalog.PICTURE));}

    /**
     * A picture from words, or with [source] a changed copy of that picture, made by FLUX.2 klein.
     * The result is a PNG in the cache folder, as from render.
     */
    File flux(Context c,String prompt,int seed,Bitmap source,java.util.function.Consumer<String> stage)throws Exception{
        if(prompt.trim().isEmpty())throw new IOException("Say what the picture should show.");
        HaleyFit.require(c,HaleyModelCatalog.PICTURE,FLUX);
        final String busy=HaleyModelNeed.words(c,HaleyModelCatalog.PICTURE,"flux2-klein",HaleyModelOffer.Kind.BUSY,"");
        if(!fluxPresent(c))throw HaleyModelStore.missing("The FLUX picture model",FLUX_FOLDER);
        if(!LocalChat.claim(c,"picture"))throw new IOException(busy);
        Bitmap scaled=null,bm=null;File out=null;
        try{
            check();engine();
            int w=FLUX_SIDE,h=FLUX_SIDE;byte[] ref=null;
            final int steps=wantSteps>0?Math.max(1,Math.min(12,wantSteps)):FLUX_STEPS;
            if(source==null){
                if(wantWidth>0)w=fluxSide(wantWidth);
                if(wantHeight>0)h=fluxSide(wantHeight);
            }
            if(source!=null){
                // The changed picture keeps the shape of the one it came from.
                float scale=(float)FLUX_SIDE/Math.max(source.getWidth(),source.getHeight());
                w=Math.max(256,Math.round(source.getWidth()*scale/16f)*16);
                h=Math.max(256,Math.round(source.getHeight()*scale/16f)*16);
                scaled=Bitmap.createScaledBitmap(source,w,h,true);
                int[] row=new int[w];ref=new byte[w*h*3];
                for(int y=0;y<h;y++){
                    scaled.getPixels(row,0,w,0,y,w,1);
                    for(int x=0;x<w;x++){int at=(y*w+x)*3,p=row[x];ref[at]=(byte)(p>>16);ref[at+1]=(byte)(p>>8);ref[at+2]=(byte)p;}
                }
            }
            stage.accept(source==null?"Making your picture with FLUX. This takes a few minutes...":"Changing the picture with FLUX. This takes a few minutes...");
            File dir=HaleyModelStore.dir(c,FLUX_FOLDER);
            long began=android.os.SystemClock.elapsedRealtime();
            byte[] rgb=null;
            boolean gpu=place(c,"picture-flux",FLUX_SIZES[0]);
            for(int attempt=0;attempt<3;attempt++){
                began=android.os.SystemClock.elapsedRealtime();
                try(HaleyProgress bar=watch(c,source==null?"Making your picture":"Changing your picture",steps,stage)){
                    rgb=fluxNative(path(dir,0),path(dir,1),path(dir,2),prompt.getBytes(StandardCharsets.UTF_8),ref,w,h,w,h,steps,
                        Math.min(6,Math.max(2,Runtime.getRuntime().availableProcessors()-2)),seed,id);
                }catch(UnsatisfiedLinkError olderEngine){throw new IOException("This build of Haley's picture engine has no FLUX yet.");}
                boolean ok=rgb!=null&&rgb.length>5&&rgb[0]=='+';
                if(ok){if(gpu)HaleyAccel.untell(c,"picture-small");usedModel="FLUX";usedWidth=w;usedHeight=h;usedSteps=steps;}
                long ms=android.os.SystemClock.elapsedRealtime()-began;
                boolean resourceFailure=HaleyPictureRetry.onGpu(attempt,gpu,stopped,rgb);
                boolean retry=resourceFailure&&LocalChat.chipAllowed(c);
                if(stopped||resourceFailure)HaleyAccel.stopped(c,"picture-flux",gpu);
                else HaleyAccel.ran(c,"picture-flux",FLUX_SIZES[0],gpu,ms*(512.0*512.0)/(w*(double)h),ok);
                HaleyDiagnostics.init(c);
                HaleyDiagnostics.line("picture by=flux2-klein-4b "+(source==null?"new":"change")+" "+w+"x"+h+" steps="+steps
                    +" on="+(gpu?"gpu":"cpu")+" ms="+ms+" ok="+ok);
                // Recover classified resource failures once on GPU before using CPU.
                if(ok||!gpu||stopped)break;
                stage.accept(retry ? "Retrying on the graphics chip..." : "Switching to the processor after a graphics error...");
                gpu=place(c,"picture-flux",FLUX_SIZES[0],retry);

            }
            check();
            if(rgb==null||rgb.length<6)throw new IOException("No picture was produced.");
            if(rgb[0]!='+')throw new IOException(new String(rgb,1,rgb.length-1,StandardCharsets.UTF_8));
            int ow=((rgb[1]&255)<<8)|(rgb[2]&255),oh=((rgb[3]&255)<<8)|(rgb[4]&255);
            if(ow<1||oh<1||rgb.length!=5+ow*oh*3)throw new IOException("The picture engine returned an unreadable picture.");
            bm=Bitmap.createBitmap(ow,oh,Bitmap.Config.ARGB_8888);
            int[] row=new int[ow];
            for(int y=0;y<oh;y++){
                for(int x=0;x<ow;x++){int at=5+(y*ow+x)*3;row[x]=0xff000000|((rgb[at]&255)<<16)|((rgb[at+1]&255)<<8)|(rgb[at+2]&255);}
                bm.setPixels(row,0,ow,0,y,ow,1);
            }
            out=File.createTempFile("haley-image-",".png",c.getCacheDir());
            try(OutputStream target=new FileOutputStream(out)){
                if(!bm.compress(Bitmap.CompressFormat.PNG,100,target))throw new IOException("Could not encode a local PNG.");
            }
            check();File done=out;out=null;return done;
        }finally{
            try {
                if(out!=null)out.delete();
                if(bm!=null)bm.recycle();
                if(scaled!=null&&scaled!=source)scaled.recycle();
            } finally { LocalChat.releaseSlot(); }
        }
    }
    private static byte[] path(File dir,int i){return new File(dir,FLUX_FILES[i]).getAbsolutePath().getBytes(StandardCharsets.UTF_8);}
    final long id=LocalChat.JOBS.incrementAndGet();
    volatile boolean stopped;
    void stop(){stopped=true;try{stopNative(id);}catch(LinkageError ignored){}}
    private void check()throws IOException{if(stopped)throw new IOException("Image generation stopped.");}
    private File prepare(Context c)throws Exception{
        File outside=HaleyModelStore.find(c,FOLDER,NAME,SIZE,HASH);
        if(outside!=null){HaleyModelStore.retireOldCopy(c,"image-sdxs");return outside;}
        try{c.getAssets().open("image/"+NAME).close();}
        catch(IOException none){throw HaleyModelStore.missing("The picture model",FOLDER);}
        File dir=new File(c.getNoBackupFilesDir(),"image-sdxs");
        if(!dir.isDirectory()&&!dir.mkdirs())throw new IOException("Image model storage is not available.");
        File target=new File(dir,NAME),part=new File(dir,NAME+".partial");
        if(target.isFile()&&target.length()==SIZE)return target;
        if(part.exists()&&!part.delete())throw new IOException("Cannot remove incomplete image model setup.");
        if(new StatFs(dir.getAbsolutePath()).getAvailableBytes()<SIZE+180L*1024*1024)
            throw new IOException("Free at least 760 MB to prepare local image generation.");
        MessageDigest digest=MessageDigest.getInstance("SHA-256");long count=0;
        try{
            try(InputStream in=c.getAssets().open("image/"+NAME);FileOutputStream out=new FileOutputStream(part)){
                byte[] buf=new byte[1024*1024];
                for(int n;(n=in.read(buf))!=-1;){check();count+=n;if(count>SIZE)throw new IOException("Unexpected image model size.");digest.update(buf,0,n);out.write(buf,0,n);}
                out.getFD().sync();
            }
            StringBuilder hex=new StringBuilder();for(byte b:digest.digest())hex.append(String.format(Locale.ROOT,"%02x",b&255));
            if(count!=SIZE||!HASH.contentEquals(hex))throw new IOException("Image model verification failed.");
            check();Files.move(part.toPath(),target.toPath(),StandardCopyOption.ATOMIC_MOVE,StandardCopyOption.REPLACE_EXISTING);
            return target;
        }finally{if(part.exists())part.delete();}
    }
    File render(Context c,String prompt,int seed,java.util.function.Consumer<String> stage)throws Exception{
        if(prompt.trim().isEmpty())throw new IOException("Enter an image prompt.");
        // The owner's picture model (model selection): FLUX when chosen and on the phone, else the small one.
        // Picked by hand as Primary: always FLUX. First only by default: FLUX when it can use the
        // graphics chip now, else the small model, which is quicker than FLUX on the processor.
        if(fluxChosen(c)){
            boolean byHand=FLUX.equals(HaleyModelCatalog.pick(c,HaleyModelCatalog.PICTURE,"primary"));
            boolean quick=false;
            try{engine();quick=Engine.GPU&&LocalChat.chipAllowed(c)&&HaleyAccel.gpu(c,"picture-flux",FLUX_SIZES[0]);}
            catch(LinkageError noEngine){/* the small model's path reports it */}
            // A size or step count the owner asked for is FLUX's: the small model makes one square size.
            boolean asked=HaleyImageResultProof.explicitOptions(wantWidth,wantHeight,wantSteps);
            if(byHand||quick||asked||!HaleyModelStore.has(c,FOLDER,NAME,SIZE))return flux(c,prompt,seed,null,stage);
            HaleyDiagnostics.init(c);
            HaleyDiagnostics.line("picture by=sdxs because FLUX would run on the processor here");
            if(HaleyAccel.tell(c,"picture-small"))standIn=Engine.GPU&&!LocalChat.chipAllowed(c)
                ?"I used the small picture model, because FLUX can only use the graphics chip while I am on the screen."
                :"I used the small picture model, because FLUX is not running on the graphics chip right now. I will try it again within a day. To have it back now, say: use FLUX for pictures.";
        }
        HaleyFit.require(c,HaleyModelCatalog.PICTURE,"sdxs");
        final String busy=HaleyModelNeed.words(c,HaleyModelCatalog.PICTURE,"sdxs",HaleyModelOffer.Kind.BUSY,"");
        if(!LocalChat.claim(c,"picture"))throw new IOException(busy);
        try{
            check();engine();
            stage.accept("Preparing the image model...");
            File model=prepare(c);check();
            stage.accept("Generating a 384 × 384 image offline...");
            byte[] rgb=null;
            boolean gpu=place(c,"picture-sdxs",SIZE);
            for(int attempt=0;attempt<3;attempt++){
                long began=android.os.SystemClock.elapsedRealtime();
                try(HaleyProgress bar=watch(c,"Making your picture",1,ignored->{})){
                    rgb=renderNative(model.getAbsolutePath().getBytes(StandardCharsets.UTF_8),prompt.getBytes(StandardCharsets.UTF_8),seed,id);
                }
                boolean ok=rgb!=null&&rgb.length==SIDE*SIDE*3+1&&rgb[0]=='+';
                if(ok){usedModel="SDXS";usedWidth=SIDE;usedHeight=SIDE;usedSteps=1;}
                long ms=android.os.SystemClock.elapsedRealtime()-began;
                boolean resourceFailure=HaleyPictureRetry.onGpu(attempt,gpu,stopped,rgb);
                boolean retry=resourceFailure&&LocalChat.chipAllowed(c);
                if(stopped||resourceFailure)HaleyAccel.stopped(c,"picture-sdxs",gpu);
                else HaleyAccel.ran(c,"picture-sdxs",SIZE,gpu,ms,ok);
                HaleyDiagnostics.init(c);
                HaleyDiagnostics.line("picture by=sdxs on="+(gpu?"gpu":"cpu")+" ms="+ms+" ok="+ok);
                if(ok||!gpu||stopped)break;
                stage.accept(retry ? "Retrying on the graphics chip..." : "Switching to the processor after a graphics error...");
                gpu=place(c,"picture-sdxs",SIZE,retry);

            }
            check();
            if(rgb==null||rgb.length<2)throw new IOException("No offline image was produced.");
            if(rgb[0]!='+'||rgb.length!=SIDE*SIDE*3+1){
                throw new IOException("The bundled image renderer did not finish.");
            }
            Bitmap bm=Bitmap.createBitmap(SIDE,SIDE,Bitmap.Config.ARGB_8888);
            File out=null;
            try{
                int[] row=new int[SIDE];
                for(int y=0;y<SIDE;y++){
                    check();
                    for(int x=0;x<SIDE;x++){
                        int at=1+(y*SIDE+x)*3;
                        row[x]=0xff000000|((rgb[at]&255)<<16)|((rgb[at+1]&255)<<8)|(rgb[at+2]&255);
                    }
                    bm.setPixels(row,0,SIDE,0,y,SIDE,1);
                }
                out=File.createTempFile("haley-image-",".png",c.getCacheDir());
                try(OutputStream target=new FileOutputStream(out)){
                    if(!bm.compress(Bitmap.CompressFormat.PNG,100,target))throw new IOException("Could not encode a local PNG.");
                }
                check();return out;
            }catch(Exception error){if(out!=null)out.delete();throw error;}
            finally{bm.recycle();}
        }finally{LocalChat.releaseSlot();}
    }
}
