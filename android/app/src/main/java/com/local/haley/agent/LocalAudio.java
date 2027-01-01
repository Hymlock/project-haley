package com.local.haley.agent;

import android.content.Context;
import android.os.StatFs;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.security.MessageDigest;
import java.util.Locale;

final class LocalAudio {
    private final String progressJobId;

    LocalAudio() { this(null); }
    LocalAudio(String progressJobId) { this.progressJobId = progressJobId; }
    static final String FOLDER="stable-audio-open-small-q4";
    static final String[] FILES={
        "stable-audio-open-small-dit-0.3B-v1.0-Q4_K_M.gguf",
        "stable-audio-open-small-oobleck-v1.0-Q4_K_M.gguf",
        "t5-base-encoder-0.1B-v1.0-Q4_K_M.gguf"
    };
    static final long[] SIZES={232533984L,94141888L,70578016L};
    private static final String[] PINS={
        "540c8c5654859f8300ffce5c60d422e3977ee7344816602bde6e2469997568d5",
        "14e7b5bd7952187da899054af5ffe56e3eb96cd543e1b99307968f5896ba333c",
        "790560686146d2a74f3deb233e2b630cdfd7ea47819f801ca39687d66ffde4b9"
    };
    private static void engine()throws IOException{HaleyEngines.need("haley_audio");}
    private static native byte[] sampleNative(byte[] dit,byte[] ae,byte[] t5,byte[] prompt,int seconds,int seed,long job);
    private static native void stopNative(long job);
    final long id=LocalChat.JOBS.incrementAndGet();
    volatile boolean stopped;
    void stop(){stopped=true;try{stopNative(id);}catch(LinkageError ignored){}}
    private void check()throws IOException{if(stopped)throw new IOException("Audio generation stopped.");}
    private File asset(Context c,int i)throws Exception{
        File outside=HaleyModelStore.find(c,FOLDER,FILES[i],SIZES[i],PINS[i]);
        if(outside!=null){if(i==FILES.length-1)HaleyModelStore.retireOldCopy(c,"stable-audio-open-small-q4");return outside;}
        try{c.getAssets().open("neural-audio/"+FILES[i]).close();}
        catch(IOException none){throw HaleyModelStore.missing("The sound model",FOLDER);}
        File dir=new File(c.getNoBackupFilesDir(),"stable-audio-open-small-q4");
        if(!dir.isDirectory()&&!dir.mkdirs())throw new IOException("Audio model storage is not available.");
        File file=new File(dir,FILES[i]),part=new File(dir,FILES[i]+".partial");
        if(file.isFile()&&file.length()==SIZES[i])return file;
        if(part.exists()&&!part.delete())throw new IOException("Cannot clear partial audio model setup.");
        if(new StatFs(dir.getAbsolutePath()).getAvailableBytes()<SIZES[i]+128L*1024*1024)throw new IOException("Not enough free space to prepare the audio weights.");
        MessageDigest digest=MessageDigest.getInstance("SHA-256");long count=0;
        try{
            try(InputStream in=c.getAssets().open("neural-audio/"+FILES[i]);FileOutputStream out=new FileOutputStream(part)){
                byte[] buf=new byte[1024*1024];
                for(int n;(n=in.read(buf))!=-1;){check();count+=n;if(count>SIZES[i])throw new IOException("Unexpected audio model size.");digest.update(buf,0,n);out.write(buf,0,n);}
                out.getFD().sync();
            }
            StringBuilder hash=new StringBuilder();for(byte b:digest.digest())hash.append(String.format(Locale.ROOT,"%02x",b&255));
            if(count!=SIZES[i]||!PINS[i].contentEquals(hash))throw new IOException("The bundled audio model did not verify.");
            check();Files.move(part.toPath(),file.toPath(),StandardCopyOption.ATOMIC_MOVE,StandardCopyOption.REPLACE_EXISTING);
            return file;
        }finally{if(part.exists())part.delete();}
    }
    File generate(Context c,String prompt,int seconds,int seed,java.util.function.Consumer<String> stage)throws Exception{
        if(prompt.trim().isEmpty()||seconds<2||seconds>11)throw new IOException("Enter a prompt and a clip length between 2 and 11 seconds.");
        HaleyFit.require(c,HaleyModelCatalog.SOUND,"stable-audio-small");
        if(!LocalChat.claim(c,"sound"))throw new IOException(HaleyModelNeed.words(c,HaleyModelCatalog.SOUND,"stable-audio-small",HaleyModelOffer.Kind.BUSY,""));
        try{
            check();engine();
            stage.accept("Preparing the audio models...");
            File dit=asset(c,0),ae=asset(c,1),t5=asset(c,2);check();
            stage.accept("Generating audio offline. This can take several minutes...");
            byte[] wav;
            try(HaleyProgress bar=HaleyProgress.start(c,"Making your sound",progressJobId)){
                bar.set(0,0,"About a minute");
                wav=sampleNative(utf(dit.getAbsolutePath()),utf(ae.getAbsolutePath()),utf(t5.getAbsolutePath()),utf(prompt),seconds,seed,id);
            }
            check();
            if(wav==null||wav.length<2)throw new IOException("No local audio was produced.");
            if(wav[0]!='+'||wav.length<45||wav.length>2_000_000){
                android.util.Log.w("HaleyAudio",new String(wav,1,Math.min(wav.length-1,500),StandardCharsets.UTF_8));
                throw new IOException("The bundled audio generator did not finish.");
            }
            File out=File.createTempFile("haley-neural-audio-",".wav",c.getCacheDir());
            try(OutputStream stream=new FileOutputStream(out)){stream.write(wav,1,wav.length-1);}
            catch(IOException error){out.delete();throw error;}
            return out;
        }finally{LocalChat.releaseSlot();}
    }
    private static byte[] utf(String s){return s.getBytes(StandardCharsets.UTF_8);}
}
