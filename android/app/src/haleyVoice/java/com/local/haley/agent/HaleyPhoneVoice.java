package com.local.haley.agent;

import android.content.Context;
import android.os.Looper;
import android.os.SystemClock;
import android.speech.tts.TextToSpeech;
import android.speech.tts.UtteranceProgressListener;
import android.speech.tts.Voice;
import com.k2fsa.sherpa.onnx.GeneratedAudio;
import java.io.File;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.file.Files;
import java.util.Locale;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

/**
 * The phone's own voice (Android text to speech), used on phones too small for Haley's. It writes
 * the words to a sound file that is played like any other of her lines. Only a voice that works
 * without the internet is used; the words never leave the phone.
 */
final class HaleyPhoneVoice {
    private HaleyPhoneVoice() {}

    static final String NONE = "This phone has no offline voice of its own. Add one in Android's text-to-speech settings.";
    private static final Object LOCK = new Object();
    private static TextToSpeech engine;
    private static int serial;

    private static TextToSpeech open(Context app) throws IOException {
        if (engine != null) return engine;
        CountDownLatch ready = new CountDownLatch(1);
        int[] status = {TextToSpeech.ERROR};
        TextToSpeech t = new TextToSpeech(app, s -> { status[0] = s; ready.countDown(); });
        boolean ok = await(ready, 15) && status[0] == TextToSpeech.SUCCESS;
        if (ok) ok = offlineVoice(t);
        if (!ok) {
            t.shutdown();
            throw new IOException(NONE);
        }
        return engine = t;
    }

    /** Keeps the owner's own voice when it works offline, otherwise the best installed one for the language. */
    private static boolean offlineVoice(TextToSpeech t) {
        try {
            if (offline(t.getVoice())) return true;
            java.util.Set<Voice> all = t.getVoices();
            if (all == null) return false;
            String own = Locale.getDefault().getLanguage();
            Voice best = null;
            for (String language : new String[] {own, "en"}) {
                for (Voice v : all) {
                    if (!offline(v) || !new Locale(language).getLanguage().equals(v.getLocale().getLanguage())) continue;
                    if (best == null || v.getQuality() > best.getQuality()) best = v;
                }
                if (best != null) break;
            }
            return best != null && t.setVoice(best) == TextToSpeech.SUCCESS;
        } catch (RuntimeException brokenEngine) {
            return false;
        }
    }

    private static boolean offline(Voice v) {
        return v != null && !v.isNetworkConnectionRequired()
            && (v.getFeatures() == null || !v.getFeatures().contains(TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED));
    }

    private static boolean await(CountDownLatch latch, long seconds) throws IOException {
        try {
            return latch.await(seconds, TimeUnit.SECONDS);
        } catch (InterruptedException stop) {
            Thread.currentThread().interrupt();
            throw new IOException("Stopped");
        }
    }

    static GeneratedAudio speak(Context app, String text, float speed) throws IOException {
        // The phone's voice answers on the main thread, so waiting for it there would never end.
        if (Looper.myLooper() == Looper.getMainLooper()) throw new IOException("The phone's voice was asked on the wrong thread.");
        synchronized (LOCK) {
            TextToSpeech t = open(app);
            String id = "haley-" + (++serial);
            File out = File.createTempFile("haley-phone-voice-", ".wav", app.getCacheDir());
            try {
                CountDownLatch done = new CountDownLatch(1);
                boolean[] ok = {false};
                t.setOnUtteranceProgressListener(new UtteranceProgressListener() {
                    @Override public void onStart(String u) {}
                    @Override public void onDone(String u) { if (id.equals(u)) { ok[0] = true; done.countDown(); } }
                    @Override public void onError(String u) { if (id.equals(u)) done.countDown(); }
                    @Override public void onError(String u, int code) { onError(u); }
                });
                t.setSpeechRate(Math.max(0.5f, Math.min(2.5f, speed)));
                long began = SystemClock.elapsedRealtime();
                boolean made = t.synthesizeToFile(text, null, out, id) == TextToSpeech.SUCCESS
                    && await(done, 30 + text.length() / 10) && ok[0];
                GeneratedAudio audio = made ? wav(Files.readAllBytes(out.toPath())) : null;
                if (audio == null) {
                    t.shutdown();
                    engine = null; // the voice app may have been updated or closed: start it afresh next time
                    throw new IOException("The phone's voice did not answer.");
                }
                HaleyDiagnostics.line("phone voice ms=" + (SystemClock.elapsedRealtime() - began) + " chars=" + text.length());
                return audio;
            } finally {
                out.delete();
            }
        }
    }

    /** 16-bit PCM WAV, one channel kept; null when it is anything else. */
    static GeneratedAudio wav(byte[] b) {
        if (b.length < 44 || b[0] != 'R' || b[1] != 'I' || b[8] != 'W') return null;
        ByteBuffer in = ByteBuffer.wrap(b).order(ByteOrder.LITTLE_ENDIAN);
        int channels = 0, rate = 0, bits = 0;
        for (long at = 12; at + 8 <= b.length; ) {
            int p = (int) at;
            String name = new String(b, p, 4, java.nio.charset.StandardCharsets.US_ASCII);
            long size = in.getInt(p + 4) & 0xffffffffL;
            if (name.equals("fmt ") && p + 24 <= b.length) {
                channels = in.getShort(p + 10); rate = in.getInt(p + 12); bits = in.getShort(p + 22);
            } else if (name.equals("data")) {
                if (channels < 1 || rate < 8000 || bits != 16) return null;
                int frames = (int) (Math.min(size, b.length - p - 8L) / (2L * channels));
                if (frames < 1) return null;
                float[] samples = new float[frames];
                for (int i = 0; i < frames; i++) samples[i] = in.getShort(p + 8 + i * 2 * channels) / 32768f;
                return new GeneratedAudio(samples, rate);
            }
            at += 8 + size + (size & 1);
        }
        return null;
    }
}
