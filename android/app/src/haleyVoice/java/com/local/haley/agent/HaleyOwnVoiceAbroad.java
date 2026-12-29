package com.local.haley.agent;

import android.app.ActivityManager;
import android.content.Context;
import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioTrack;

import com.k2fsa.sherpa.onnx.GeneratedAudio;
import com.k2fsa.sherpa.onnx.OfflineTts;
import com.k2fsa.sherpa.onnx.OfflineTtsConfig;
import com.k2fsa.sherpa.onnx.OfflineTtsKokoroModelConfig;

import java.io.File;

/**
 * Haley's own voice (the owner's Kokoro voice) speaking another language for the interpreter, so a
 * conversation has one voice, not hers and the phone's (owner, Dec 14). The phone's speech engine
 * (2.0) has no pronunciation rules of its own: a language is spoken only with its pronunciation list
 * beside her voice (lexicon-es.txt and so on). Missing lists, Amy or low memory keep the phone fallback.
 */
public final class HaleyOwnVoiceAbroad {
    private HaleyOwnVoiceAbroad() {}

    private static final Object LOCK = new Object();
    private static OfflineTts tts;
    private static HaleyPronunciation pronunciation;
    private static String loaded = "";
    private static volatile AudioTrack playing;
    private static volatile boolean stop;

    /** Kokoro's language for an interpreter language, or "" when hers would not sound right. */
    static String lang(String language) {
        switch (language) {
            case "Spanish": return "es";
            case "French": return "fr";
            case "Italian": return "it";
            case "Portuguese": return "pt-br";
            case "German": return "de";
            default: return "";
        }
    }

    /** The interpreter languages her own voice can say on this phone now, without loading anything. */
    public static java.util.List<String> speaks(Context context) {
        Context c = context.getApplicationContext();
        java.util.List<String> out = new java.util.ArrayList<>();
        if (HaleyVoiceChoice.speaker(HaleyVoiceChoice.current(c)) < 0) return out;
        File dir = HaleyVoiceChoice.kokoroDir(c);
        if (dir == null) return out;
        ActivityManager am = (ActivityManager) c.getSystemService(Context.ACTIVITY_SERVICE);
        ActivityManager.MemoryInfo m = new ActivityManager.MemoryInfo();
        if (am == null) return out;
        am.getMemoryInfo(m);
        if (am.isLowRamDevice() || m.totalMem < 5L << 30) return out;
        for (String language : new String[] {"Spanish", "French", "Italian", "Portuguese", "German"}) {
            File words = new File(dir, "lexicon-" + lang(language) + ".txt");
            if (words.isFile() && words.length() > 0) out.add(language);
        }
        return out;
    }

    /** Loads the voice for [language] ahead of the first sentence; false when hers cannot say it. */
    public static boolean ready(Context context, String language) {
        try { return voice(context.getApplicationContext(), lang(language)) != null; }
        catch (RuntimeException | LinkageError | OutOfMemoryError failed) { close(); return false; }
    }

    /** Says [text] and returns when it has been heard; false when the phone's voice has to say it. */
    public static boolean say(Context context, String text, String language) {
        Context c = context.getApplicationContext();
        String voice = HaleyVoiceChoice.current(c);
        int speaker = HaleyVoiceChoice.speaker(voice);
        if (speaker < 0) return false;
        GeneratedAudio audio;
        try {
            synchronized (LOCK) {
                OfflineTts t = voice(c, lang(language));
                if (t == null) return false;
                String prepared = pronunciation.prepare(text);
                if (prepared == null) return false;
                audio = t.generate(prepared, speaker, 1.0f);
            }
        } catch (RuntimeException | LinkageError | OutOfMemoryError failed) {
            close();
            HaleyDiagnostics.init(c);
            HaleyDiagnostics.line("interpreter voice failed " + failed.getClass().getSimpleName());
            return false;
        }
        float[] samples = audio == null ? null : audio.getSamples();
        if (samples == null || samples.length == 0) return false;
        if (stop) return true;
        play(samples, audio.getSampleRate());
        return true;
    }

    /** A new sentence was asked for: a stop that came before it no longer applies (cleared when asked, not when its turn comes). */
    public static void begin() { stop = false; }

    public static void stop() {
        stop = true;
        AudioTrack t = playing;
        if (t != null) try { t.pause(); t.flush(); } catch (RuntimeException ignored) { }
    }

    public static void close() {
        stop();
        synchronized (LOCK) {
            if (tts != null) tts.release();
            tts = null;
            pronunciation = null;
            loaded = "";
        }
    }

    private static OfflineTts voice(Context c, String lang) {
        if (lang.isEmpty()) return null;
        synchronized (LOCK) {
            if (tts != null && loaded.equals(lang)) return tts;
            HaleyKokoroBundle.ensure(c);
            File dir = HaleyVoiceChoice.kokoroDir(c);
            File words = dir == null ? null : new File(dir, "lexicon-" + lang + ".txt");
            if (words == null || !words.isFile()) return null;
            // A second copy of the voice beside the one that speaks English: only where there is room.
            ActivityManager am = (ActivityManager) c.getSystemService(Context.ACTIVITY_SERVICE);
            ActivityManager.MemoryInfo m = new ActivityManager.MemoryInfo();
            if (am != null) am.getMemoryInfo(m);
            if (am == null || am.isLowRamDevice() || m.totalMem < 5L << 30) return null;
            if (tts != null) tts.release();
            tts = null;
            pronunciation = null;
            try { pronunciation = new HaleyPronunciation(words, lang); }
            catch (java.io.IOException unreadable) { return null; }
            OfflineTtsConfig cfg = new OfflineTtsConfig();
            cfg.getModel().setNumThreads(Math.max(2, Math.min(4, Runtime.getRuntime().availableProcessors() / 2)));
            cfg.getModel().setProvider("cpu");
            OfflineTtsKokoroModelConfig k = cfg.getModel().getKokoro();
            k.setModel(new File(dir, "model.onnx").getPath());
            k.setVoices(new File(dir, "voices.bin").getPath());
            k.setTokens(new File(dir, "tokens.txt").getPath());
            k.setDataDir(new File(dir, "espeak-ng-data").getPath());
            k.setLexicon(words.getPath());
            tts = new OfflineTts(null, cfg);
            loaded = lang;
            return tts;
        }
    }

    /** At the same steady loudness as her replies, as media like the phone's voice. */
    private static void play(float[] samples, int rate) {
        float peak = 0f;
        for (float s : samples) peak = Math.max(peak, Math.abs(s));
        float gain = peak > 0.02f ? Math.min(4f, 0.89f / peak) : 1f;
        short[] pcm = new short[samples.length];
        for (int i = 0; i < pcm.length; i++) pcm[i] = (short) (Math.max(-1f, Math.min(1f, samples[i] * gain)) * 32767);
        AudioTrack t = new AudioTrack.Builder()
                .setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
                .setAudioFormat(new AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setSampleRate(rate).setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
                .setBufferSizeInBytes(pcm.length * 2).setTransferMode(AudioTrack.MODE_STATIC).build();
        try {
            t.write(pcm, 0, pcm.length);
            playing = t;
            t.play();
            long end = android.os.SystemClock.elapsedRealtime() + pcm.length * 1000L / rate + 400;
            while (!stop && t.getPlaybackHeadPosition() < pcm.length && android.os.SystemClock.elapsedRealtime() < end)
                android.os.SystemClock.sleep(40);
        } finally {
            playing = null;
            try { t.stop(); } catch (RuntimeException ignored) { }
            t.release();
        }
    }
}
