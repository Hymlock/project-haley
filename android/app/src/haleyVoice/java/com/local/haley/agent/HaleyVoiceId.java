package com.local.haley.agent;

import android.app.KeyguardManager;
import android.content.Context;
import android.content.SharedPreferences;
import android.os.SystemClock;
import android.util.Base64;
import com.k2fsa.sherpa.onnx.OnlineStream;
import com.k2fsa.sherpa.onnx.SpeakerEmbeddingExtractor;
import com.k2fsa.sherpa.onnx.SpeakerEmbeddingExtractorConfig;
import java.io.File;
import com.local.haley.agent.memory.AndroidKeystoreAead;
import com.local.haley.agent.memory.SealedMemoryStore;
import java.security.GeneralSecurityException;
import java.security.KeyStore;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;

/**
 * Tells the owner's voice from somebody else's, on the phone. Off until the owner turns it on; then
 * it learns from their own requests. It keeps numbers that describe the voice, never the sound, and
 * they stay in this copy of Haley. Reached by name from HaleyVoiceIdChannel.
 */
@androidx.annotation.Keep
public final class HaleyVoiceId {
    private HaleyVoiceId() {}

    static final String FOLDER = "voice-id", FILE = "3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx", PREFS = "haley_voice_id";
    static final long SIZE = 29_596_979L;
    private static final int RATE = 16000;
    private static final String SEALED = "sealed_v1", KEY_ALIAS = "haley.voice.profile.v1";
    /** Short speech ("yes") does not identify a voice. Never inherit a different turn's result. */
    private static final long ENOUGH_MS = 1300;

    private static final ThreadPoolExecutor WORK = new ThreadPoolExecutor(0, 1, 30, TimeUnit.SECONDS, new ArrayBlockingQueue<>(1), r -> {
        Thread t = new Thread(r, "haley-voice-id");
        t.setDaemon(true);
        t.setPriority(Thread.MIN_PRIORITY + 1);
        return t;
    });
    private static final Object LOCK = new Object();
    private static final HaleyVoiceSampleFence SAMPLE = new HaleyVoiceSampleFence();
    private static SpeakerEmbeddingExtractor extractor;
    private static HaleyVoicePrint print;
    private static SealedMemoryStore.Aead key;
    private static boolean storageIssue;
    private static float[] last;
    private static String verdict = "";
    private static long at;
    private static long queuedSample;

    static boolean on(Context c) {
        return c.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE).getBoolean("flutter.haley_voice_id", false);
    }

    /** A request that was just heard. Returns at once; nothing in here can hold up or stop the request. */
    static void heard(Context c, List<float[]> audio, long voicedMs) {
        try {
            if (!on(c)) return;
            final long captured;
            synchronized (LOCK) {
                captured = SAMPLE.begin();
                clearCandidate();
                LOCK.notifyAll();
            }
            if (voicedMs < ENOUGH_MS || audio.isEmpty()) return;
            Context app = c.getApplicationContext();
            final boolean canTeach = unlocked(app);
            int n = 0;
            for (float[] a : audio) n += a.length;
            n = Math.min(n, 12 * RATE);
            float[] sound = new float[n];
            int to = 0;
            for (float[] a : audio) {
                int k = Math.min(a.length, n - to);
                System.arraycopy(a, 0, sound, to, k);
                to += k;
                if (to >= n) break;
            }
            synchronized (LOCK) {
                if (!SAMPLE.current(captured)) { Arrays.fill(sound, 0f); return; }
                queuedSample = captured;
            }
            try {
                WORK.execute(() -> {
                    try { judge(app, sound, captured, canTeach); }
                    catch (Throwable failed) { HaleyDiagnostics.line("voice id failed " + failed.getClass().getSimpleName()); }
                    finally { done(sound, captured); }
                });
            } catch (RejectedExecutionException busy) {
                done(sound, captured);
            }
        } catch (RuntimeException ignored) {
            // The request goes on without it.
        }
    }

    private static void done(float[] sound, long captured) {
        Arrays.fill(sound, 0f);
        synchronized (LOCK) {
            if (queuedSample == captured) queuedSample = 0;
            LOCK.notifyAll();
        }
    }

    private static boolean unlocked(Context c) {
        KeyguardManager guard = c.getSystemService(KeyguardManager.class);
        return guard != null && !guard.isDeviceLocked() && !guard.isKeyguardLocked();
    }

    private static void clearCandidate() {
        if (last != null) Arrays.fill(last, 0f);
        last = null;
        verdict = "";
        at = 0;
        queuedSample = 0;
    }

    private static void judge(Context c, float[] sound, long captured, boolean canTeach) {
        synchronized (LOCK) {
            if (!SAMPLE.current(captured) || !on(c) || !unlocked(c)) return;
        }

        if (extractor == null) {
            File d = HaleyModelStore.dir(c, FOLDER);
            if (d == null || new File(d, FILE).length() != SIZE) return;
            extractor = new SpeakerEmbeddingExtractor(null, new SpeakerEmbeddingExtractorConfig(new File(d, FILE).getPath(), 2, false, "cpu"));
        }
        OnlineStream s = extractor.createStream();
        float[] v;
        try {
            s.acceptWaveform(sound, RATE);
            s.inputFinished();
            if (!extractor.isReady(s)) return;
            v = extractor.compute(s);
        } finally {
            s.release();
        }
        if (v == null || v.length == 0) return;
        double energy = 0;
        for (float x : v) energy += (double) x * x;
        if (!Double.isFinite(energy) || energy <= 0) { Arrays.fill(v, 0f); return; }
        synchronized (LOCK) {
            if (!on(c) || !unlocked(c) || !SAMPLE.current(captured)) {
                Arrays.fill(v, 0f);
                return;
            }
            HaleyVoicePrint p = load(c);
            if (p == null || !SAMPLE.publish(captured)) {
                Arrays.fill(v, 0f);
                return;
            }
            verdict = p.hear(v, canTeach);
            last = v;
            at = SystemClock.elapsedRealtime();
            if (canTeach && !save(c, p)) loseProfile();
        }
    }

    /** A coarse verdict and an opaque sample number, not a voice measurement. */
    public static Map<String, Object> who(Context c, int waitMs) {
        long until = SystemClock.elapsedRealtime() + waitMs;
        synchronized (LOCK) {
            if (!on(c) || !unlocked(c)) return Map.of();
            final long asked = SAMPLE.generation();
            while (asked != 0 && queuedSample == asked && SAMPLE.current(asked)) {
                long left = until - SystemClock.elapsedRealtime();
                if (left <= 0) return Map.of();
                try { LOCK.wait(left); }
                catch (InterruptedException stop) { Thread.currentThread().interrupt(); return Map.of(); }
            }
            return on(c) && unlocked(c) && !verdict.isEmpty() && SAMPLE.current(asked) &&
                    SAMPLE.receipt() == asked && SystemClock.elapsedRealtime() - at < 60_000
                    ? Map.of("verdict", verdict, "sample", asked) : Map.of();
        }
    }

    /** A normal Android owner check approved this exact request, not the next speaker. */
    public static boolean confirm(Context c, long sample) {
        synchronized (LOCK) {
            if (last == null || !on(c) || !unlocked(c)
                    || SystemClock.elapsedRealtime() - at > 180_000 || !SAMPLE.confirm(sample)) return false;
            HaleyVoicePrint p = load(c);
            if (p == null) return false;
            p.confirm(last);
            if (!save(c, p)) {
                loseProfile();
                return false;
            }
            verdict = "owner";
            return true;
        }
    }

    public static Map<String, Object> status(Context c) {
        Map<String, Object> m = new HashMap<>();
        synchronized (LOCK) {
            boolean enabled = on(c), ready = unlocked(c);
            HaleyVoicePrint p = enabled && ready ? load(c) : null;
            SharedPreferences saved = prefs(c);
            boolean missedErase = !enabled && ready &&
                    (saved.contains(SEALED) || saved.contains("voice") || saved.contains("learned"));
            m.put("learned", p != null && p.learned);
            m.put("known", p == null ? 0 : p.known.size());
            m.put("storageIssue", storageIssue || missedErase);
        }
        m.put("need", HaleyVoicePrint.NEED);
        m.put("model", HaleyModelStore.has(c, FOLDER, FILE, SIZE));
        return m;
    }

    /** Forgets the owner's voice; with the switch still on it learns again from nothing. */
    public static boolean forget(Context c) {
        synchronized (LOCK) {
            SAMPLE.begin();
            clearCandidate();
            LOCK.notifyAll();
            if (!unlocked(c)) return false;
            HaleyVoicePrintStore.wipe(print);
            print = null;
            key = null;
            final boolean cleared = prefs(c).edit().clear().commit();
            boolean keyRemoved = false;
            try {
                KeyStore ks = KeyStore.getInstance("AndroidKeyStore");
                ks.load(null);
                ks.deleteEntry(KEY_ALIAS);
                keyRemoved = !ks.containsAlias(KEY_ALIAS);
            } catch (Exception unavailable) {
                // Erasure is not acknowledged without checking both storage effects.
            }
            storageIssue = !cleared || !keyRemoved;
            return !storageIssue;
        }
    }

    private static SharedPreferences prefs(Context c) { return c.getSharedPreferences(PREFS, Context.MODE_PRIVATE); }

    private static SealedMemoryStore.Aead cipher() throws GeneralSecurityException {
        if (key == null) key = AndroidKeystoreAead.getOrCreate(KEY_ALIAS, true);
        return key;
    }

    private static void loseProfile() {
        storageIssue = true;
        HaleyVoicePrintStore.wipe(print);
        print = null;
        SAMPLE.begin();
        clearCandidate();
        LOCK.notifyAll();
    }

    private static HaleyVoicePrint load(Context c) {
        if (print != null) return print;
        final SharedPreferences s = prefs(c);
        HaleyVoicePrint migrated = null;
        try {
            if (s.contains(SEALED)) {
                String wrapped = s.getString(SEALED, "");
                if (wrapped.length() > HaleyVoicePrintStore.MAX_SEALED_CHARS)
                    throw new GeneralSecurityException("Voice profile too large");
                // A damaged sealed version is never replaced with old unsealed data.
                print = HaleyVoicePrintStore.open(cipher(), Base64.decode(wrapped, Base64.NO_WRAP));
            } else if (s.contains("voice") || s.contains("learned")) {
                migrated = HaleyVoicePrintStore.legacy(s.getString("voice", ""), s.getBoolean("learned", false));
                if (!save(c, migrated)) throw new GeneralSecurityException("Voice profile migration did not commit");
                print = migrated;
            } else {
                print = new HaleyVoicePrint();
            }
            storageIssue = false;
            return print;
        } catch (RuntimeException | GeneralSecurityException damaged) {
            HaleyVoicePrintStore.wipe(migrated);
            loseProfile();
            return null;
        }
    }

    private static boolean save(Context c, HaleyVoicePrint voice) {
        try {
            byte[] sealed = HaleyVoicePrintStore.seal(cipher(), voice);
            return prefs(c).edit().putString(SEALED, Base64.encodeToString(sealed, Base64.NO_WRAP))
                    .remove("voice").remove("learned").commit();
        } catch (RuntimeException | GeneralSecurityException failed) {
            return false;
        }
    }
}
