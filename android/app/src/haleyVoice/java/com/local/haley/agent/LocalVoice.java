package com.local.haley.agent;

import android.content.Context;
import android.content.res.AssetManager;


import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;

import com.k2fsa.sherpa.onnx.*;

final class LocalVoice {
    private static final int RATE=16000;
    private static final String ASR="voice/asr/", TTS="voice/tts/";
    private final Context app;
    volatile boolean stopped;
    LocalVoice(Context context) { app=context.getApplicationContext(); }
    void stop(){stopped=true;}
    private OnlineModelConfig online(String path){
        OnlineModelConfig c=new OnlineModelConfig();
        c.getTransducer().setEncoder(path+"encoder.onnx");
        c.getTransducer().setDecoder(path+"decoder.onnx");
        c.getTransducer().setJoiner(path+"joiner.onnx");
        c.setTokens(path+"tokens.txt");
        c.setNumThreads(2);
        c.setProvider("cpu");
        return c;
    }
    private OnlineRecognizer recognizer(){
        OnlineRecognizerConfig c=new OnlineRecognizerConfig();
        File outside=HaleyVoiceFiles.asrDir(app);
        HaleyVoiceFiles.need(app,outside,ASR+"encoder.onnx","The speech model",HaleyVoiceFiles.ASR_FOLDER);
        c.setModelConfig(online(HaleyVoiceFiles.prefix(outside,ASR))); c.setEnableEndpoint(false);
        return new OnlineRecognizer(HaleyVoiceFiles.assets(app,outside),c);
    }
    private String finish(OnlineRecognizer r, OnlineStream stream){
        stream.acceptWaveform(new float[RATE/2],RATE);
        stream.inputFinished();
        while(!stopped && r.isReady(stream))r.decode(stream);
        return r.getResult(stream).getText().trim();
    }
    private File voiceFiles() throws IOException{
        File outside=HaleyVoiceFiles.amyDir(app);
        if(outside!=null)return outside;
        File dir=new File(app.getNoBackupFilesDir(),"amy-medium-v1");
        File marker=new File(dir,".complete");
        if(marker.isFile())return dir;
        AssetManager assets=app.getAssets();
        try{assets.open(TTS+"manifest.txt").close();}
        catch(IOException none){throw HaleyModelStore.missing("The Amy voice",HaleyVoiceFiles.AMY_FOLDER);}
        try(BufferedReader reader=new BufferedReader(new InputStreamReader(assets.open(TTS+"manifest.txt"),StandardCharsets.UTF_8))){
            for(String path;(path=reader.readLine())!=null;){
                if(stopped)throw new IOException("Stopped");
                if(path.isEmpty() || path.contains("..") || path.startsWith("/"))throw new IOException("Invalid voice asset");
                File out=new File(dir,path);
                if(!out.getParentFile().isDirectory() && !out.getParentFile().mkdirs())throw new IOException("No voice storage");
                try(InputStream in=assets.open(TTS+path);FileOutputStream sink=new FileOutputStream(out)){
                    byte[] b=new byte[128*1024];
                    for(int n;(n=in.read(b))!=-1;)sink.write(b,0,n);
                }
            }
        }
        Files.createFile(marker.toPath());
        return dir;
    }
    private static final Object KOKORO_LOCK=new Object();
    private static int kokoroCores;

    /** Her voice's share of the processor: half the cores, two to four (how many it always had). */
    static int kokoroThreads(){
        int cores=Runtime.getRuntime().availableProcessors();
        return Math.max(2,Math.min(4,cores/2));
    }

    interface Work<T>{T run() throws IOException;}

    /**
     * Her voice is worked out at audio priority, above the chat model writing the next part: on a
     * phone whose every core is busy with the model, the voice still gets the processor it needs
     * and she does not fall silent between sentences (RedMagic, Dec 30: a 50 s gap in a story).
     */
    static <T> T audible(Work<T> work) throws IOException {
        final int tid=android.os.Process.myTid();
        int before=android.os.Process.THREAD_PRIORITY_DEFAULT;
        boolean raised=false;
        try{
            before=android.os.Process.getThreadPriority(tid);
            if(before>android.os.Process.THREAD_PRIORITY_AUDIO){
                android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_AUDIO);
                raised=true;
            }
        }catch(RuntimeException refused){ }
        try{return work.run();}
        finally{
            if(raised)try{android.os.Process.setThreadPriority(before);}catch(RuntimeException ignored){ }
        }
    }
    private static OfflineTts kokoro;
    private static String kokoroLexicon;

    /** Kokoro stays loaded between sentences: reloading its 300 MB model per sentence is slow. */
    private OfflineTts kokoro(File dir,String lexicon){
        synchronized(KOKORO_LOCK){
            final int threads=kokoroThreads();
            if(kokoro!=null && lexicon.equals(kokoroLexicon) && threads==kokoroCores)return kokoro;
            if(kokoro!=null){kokoro.release();kokoro=null;}
            OfflineTtsConfig cfg=new OfflineTtsConfig();
            cfg.getModel().setNumThreads(threads);
            cfg.getModel().setProvider("cpu");
            OfflineTtsKokoroModelConfig k=cfg.getModel().getKokoro();
            k.setModel(new File(dir,"model.onnx").getPath());
            k.setVoices(new File(dir,"voices.bin").getPath());
            k.setTokens(new File(dir,"tokens.txt").getPath());
            k.setDataDir(new File(dir,"espeak-ng-data").getPath());
            k.setLexicon(new File(dir,lexicon).getPath());
            // Its worker threads take the priority of the thread that makes them: always her voice's.
            try{kokoro=audible(()->new OfflineTts(null,cfg));}
            catch(IOException never){throw new IllegalStateException(never);}
            kokoroLexicon=lexicon;
            kokoroCores=threads;
            return kokoro;
        }
    }

    GeneratedAudio synth(String text) throws IOException { return synth(text,1.0f); }

    /** [speed] 1 is normal; reading aloud lets the owner choose faster or slower. */
    GeneratedAudio synth(String text,float speed) throws IOException {
        // A short line she has said before in this voice plays at once: nothing to work out.
        final String key=text.length()<=SAID_MAX_CHARS ? HaleyVoiceChoice.current(app)+"|"+speed+"|"+text : null;
        if(key!=null){
            GeneratedAudio had;
            synchronized(SAID){had=SAID.get(key);}
            if(had!=null)return had;
        }
        GeneratedAudio made=audible(()->synthNow(text,speed));
        if(key!=null && made!=null && made.getSamples()!=null && made.getSamples().length<=made.getSampleRate()*8){
            synchronized(SAID){SAID.put(key,made);}
        }
        return made;
    }

    /** Short lines already worked out, by voice, speed and words; the oldest go first. */
    private static final int SAID_MAX_CHARS=90, SAID_KEPT=48;
    private static final java.util.LinkedHashMap<String,GeneratedAudio> SAID=new java.util.LinkedHashMap<String,GeneratedAudio>(64,0.75f,true){
        @Override protected boolean removeEldestEntry(java.util.Map.Entry<String,GeneratedAudio> eldest){return size()>SAID_KEPT;}
    };
    /** The lines that tell the owner at once that they were heard. Worked out ahead, off the main thread. */
    static final String[] READY_LINES={"Goodbye.","Good night.","Okay.","You're welcome.","One moment.","On it.","Working on it.","Done.","Yes?"};
    private static volatile String warmedFor="";
    static void warm(Context context){
        final Context app=context.getApplicationContext();
        final float pace = HaleyVoicePace.factor(app);
        final String voice=HaleyVoiceChoice.current(app)+"|"+pace;
        if(voice.equals(warmedFor))return;
        warmedFor=voice;
        Thread t=new Thread(()->{
            LocalVoice v=new LocalVoice(app);
            for(String line:READY_LINES){
                try{v.synth(line, pace);}catch(IOException|RuntimeException|LinkageError failed){warmedFor="";return;}
            }
            HaleyDiagnostics.init(app);HaleyDiagnostics.line("voice ready lines worked out ahead: "+READY_LINES.length);
        },"haley-voice-warm");
        t.setPriority(Thread.MIN_PRIORITY);
        t.start();
    }

    private GeneratedAudio synthNow(String text,float speed) throws IOException {
        String choice=HaleyVoiceChoice.current(app);
        if(choice.equals(HaleyModelCatalog.PHONE))return HaleyPhoneVoice.speak(app,text,speed);
        File dir=HaleyVoiceChoice.kokoroDir(app);
        if(!choice.equals(HaleyVoiceChoice.AMY) && dir!=null){
            GeneratedAudio audio=kokoroSpeak(dir,choice,text,speed);
            if(audio==null && !choice.equals(HaleyVoiceChoice.FALLBACK))audio=kokoroSpeak(dir,HaleyVoiceChoice.FALLBACK,text,speed);
            if(audio!=null)return audio;
        }
        if(HaleyFit.weak(app))return HaleyPhoneVoice.speak(app,text,speed);
        if(!HaleyVoiceChoice.amyBundled(app))throw HaleyModelStore.missing("The Kokoro voice","kokoro-multi-lang-v1_0");
        return amy(text,speed);
    }

    /**
     * Kokoro only, for the wake starter set (HaleyWakeKokoroVoice): into memory, never played,
     * never in the reply cache, no Amy fallback. Null when the files or the voice are missing.
     */
    GeneratedAudio renderQuiet(String voice,String text,float speed){
        File dir=HaleyVoiceChoice.kokoroDir(app);
        if(dir==null || HaleyVoiceChoice.speaker(voice)<0 || text==null || text.isEmpty())return null;
        return kokoroSpeak(dir,voice,text,speed);
    }

    private static final java.util.concurrent.ScheduledExecutorService KOKORO_IDLE=
        java.util.concurrent.Executors.newSingleThreadScheduledExecutor(r->{Thread t=new Thread(r,"haley-voice-idle");t.setDaemon(true);return t;});
    private static java.util.concurrent.ScheduledFuture<?> kokoroRelease;
    /** The voice model (about 300 MB) goes 10 minutes after Haley last spoke. */
    private static void releaseKokoroLater(){
        synchronized(KOKORO_LOCK){
            if(kokoroRelease!=null)kokoroRelease.cancel(false);
            kokoroRelease=KOKORO_IDLE.schedule(()->{synchronized(KOKORO_LOCK){if(kokoro!=null){kokoro.release();kokoro=null;}}},
                10,java.util.concurrent.TimeUnit.MINUTES);
        }
    }

    private GeneratedAudio kokoroSpeak(File dir,String voice,String text,float speed){
        releaseKokoroLater();
        try{
            synchronized(KOKORO_LOCK){
                String lexicon=HaleyVoiceChoice.lexicon(voice);
                OfflineTts tts=kokoro(dir,lexicon);
                int speaker=HaleyVoiceChoice.speaker(voice);
                // The voice skips, in silence, every word its pronunciation list lacks (her own
                // name, most plurals and -ed/-ing forms). A reply with such a word is given as
                // sounds instead, so no word is dropped (HaleyPronounce).
                String[][] sounds=null;
                try{sounds=HaleyPronounce.tokens(new File(dir,lexicon),text);}
                catch(IOException|RuntimeException unreadable){sounds=null;}
                GeneratedAudio audio=null;
                if(sounds!=null){
                    try{
                        // Clauses shorter than about five words are said together, as with plain text.
                        java.util.Map<String,String> extra=new java.util.HashMap<>();
                        extra.put("min_words_in_sentence","30");
                        audio=tts.generateWithConfig(text,new com.k2fsa.sherpa.onnx.GenerationConfig(
                            0.2f,speed,speaker,null,0,null,5,extra,null,sounds));
                    }catch(RuntimeException|LinkageError failed){
                        audio=null;
                        HaleyDiagnostics.init(app);HaleyDiagnostics.line("voice sounds path failed: "+failed.getClass().getSimpleName());
                    }
                }
                if(audio==null || audio.getSamples()==null || audio.getSamples().length==0)audio=tts.generate(text,speaker,speed);
                if(audio!=null && audio.getSamples().length>0)return audio;
            }
        }catch(RuntimeException|LinkageError|OutOfMemoryError failed){
            synchronized(KOKORO_LOCK){if(kokoro!=null){kokoro.release();kokoro=null;}}
            HaleyDiagnostics.init(app);HaleyDiagnostics.line("voice "+voice+" failed: "+failed.getClass().getSimpleName());
        }
        return null;
    }

    private GeneratedAudio amy(String text,float speed) throws IOException {
        File root=voiceFiles();
        OfflineTtsConfig cfg=new OfflineTtsConfig();
        cfg.getModel().setNumThreads(2);
        cfg.getModel().setProvider("cpu");
        OfflineTtsVitsModelConfig v=cfg.getModel().getVits();
        v.setModel(new File(root,"en_US-amy-medium.onnx").getPath());
        v.setTokens(new File(root,"tokens.txt").getPath());
        v.setDataDir(new File(root,"espeak-ng-data").getPath());
        OfflineTts tts=audible(()->new OfflineTts(null,cfg));
        try{return audible(()->tts.generate(text,0,speed));}
        finally{tts.release();}
    }
}