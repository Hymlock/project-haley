package com.local.haley.agent;

import android.Manifest;
import android.app.KeyguardManager;
import android.content.Context;
import android.content.pm.PackageManager;
import android.media.AudioFormat;
import android.media.AudioRecord;
import android.media.MediaRecorder;
import android.os.SystemClock;
import com.k2fsa.sherpa.onnx.OfflineModelConfig;
import com.k2fsa.sherpa.onnx.OfflineRecognizer;
import com.k2fsa.sherpa.onnx.OfflineRecognizerConfig;
import com.k2fsa.sherpa.onnx.OfflineRecognizerResult;
import com.k2fsa.sherpa.onnx.OfflineStream;
import com.k2fsa.sherpa.onnx.Vad;
import com.k2fsa.sherpa.onnx.VadModelConfig;
import java.io.File;
import java.util.Arrays;
import java.util.HashMap;
import java.util.Locale;
import java.util.Map;
import java.util.function.BooleanSupplier;

/**
 * The interpreter's ear: one spoken turn in either of two languages, written down on the phone by
 * Whisper, with which of the two it was. Haley's own recognisers know only English. The sound is
 * wiped as soon as it is written down. Reached by name from HaleyInterpreterChannel.
 */
public final class HaleyInterpreterEar {
    private HaleyInterpreterEar() {}

    private static final int RATE = 16000, FRAME = 512, LONGEST = 25 * RATE, BEFORE = RATE / 2;
    private static OfflineRecognizer recognizer;
    private static String loaded = "", language = "?";

    private static volatile String state = "";

    /** The model in use: the owner's pick, else the best one that is on the phone; "" for none. */
    public static String model(Context c) { return HaleyModelCatalog.firstHere(c, HaleyModelCatalog.LANGUAGES); }

    /** "opening", "listening", "hearing" while somebody talks, "writing", or "". */
    public static String state() { return state; }

    /** Frees the model's memory. Waits for a turn that is being written. */
    public static synchronized void close() {
        if (recognizer != null) recognizer.release();
        recognizer = null;
        loaded = "";
        language = "?";
    }

    /** {text, lang} of the next turn; {} when nobody spoke for [quietMs]; {problem} when it could not listen. */
    public static Map<String, Object> listen(
            Context context, String one, String two, int quietMs, BooleanSupplier current) {
        Context c = context.getApplicationContext();
        Map<String, Object> out = new HashMap<>();
        float[] said = null;
        try {
            checkListening(c, current);
            String id = model(c);
            if (id.isEmpty()) {
                out.put("problem", "model");
                return out;
            }
            checkListening(c, current);
            state = "opening";
            open(c, id);
            checkListening(c, current);
            said = turn(c, quietMs, current);
            if (said == null) return out;
            checkListening(c, current);
            state = "writing";
            long at = SystemClock.elapsedRealtime();
            OfflineRecognizerResult r = write(said, "");
            checkListening(c, current);
            String heard = r.getLang() == null ? "" : r.getLang().replaceAll("[^A-Za-z]", "").toLowerCase(Locale.ROOT);
            HaleyDiagnostics.line("interpreter " + id + " soundMs=" + said.length / 16 + " writeMs=" + (SystemClock.elapsedRealtime() - at) + " lang=" + heard);
            String text = r.getText() == null ? "" : HaleySaidOnce.of(r.getText());
            if (!text.isEmpty() && !invented(text)) {
                // A third or unidentified language is not either partner's speech. Do not
                // force Whisper to rewrite it in one of the two languages and invent a turn.
                if (!heard.equals(one) && !heard.equals(two)) {
                    out.put("unrecognizedLanguage", true);
                    return out;
                }
                // Whisper can name the wrong one of the two (English for Spanish, RedMagic Dec 17)
                // while writing the speaker's own words; those words then decide, on clear evidence only.
                String settled = HaleyPairLanguage.settle(text, heard, one, two);
                if (!settled.equals(heard)) HaleyDiagnostics.line("interpreter words say " + settled + " not " + heard);
                out.put("text", text);
                out.put("lang", settled);
            }
        } catch (IllegalStateException busy) {
            out.put("problem", busy.getMessage());
        } catch (RuntimeException | UnsatisfiedLinkError failed) {
            HaleyDiagnostics.line("interpreter failed " + failed.getClass().getSimpleName());
            out.put("problem", "failed");
        } finally {
            if (said != null) Arrays.fill(said, 0f);
            state = "";
        }
        return out;
    }

    /** Whisper writes these over silence and noise; nobody says them to an interpreter. */
    private static boolean invented(String t) {
        String s = t.toLowerCase(Locale.ROOT);
        return !s.codePoints().anyMatch(Character::isLetterOrDigit) || s.startsWith("[") || s.startsWith("(")
                || s.contains("thanks for watching") || s.contains("subtitles by") || s.contains("amara.org") || s.contains("subtítulos");
    }

    private static synchronized void open(Context c, String id) {
        if (recognizer != null && loaded.equals(id)) return;
        close();
        File d = HaleyModelStore.dir(c, id);
        if (d == null) throw new IllegalStateException("model");
        String size = id.endsWith("turbo") ? "turbo" : "base";
        OfflineModelConfig m = new OfflineModelConfig();
        m.getWhisper().setEncoder(new File(d, size + "-encoder.int8.onnx").getPath());
        m.getWhisper().setDecoder(new File(d, size + "-decoder.int8.onnx").getPath());
        m.getWhisper().setLanguage("");
        m.getWhisper().setTask("transcribe");
        // Ten seconds of silence after the words. With three it did not see where a short sentence
        // ended and wrote it over and over (RedMagic and PC, Dec 14).
        m.getWhisper().setTailPaddings(1000);
        m.setTokens(new File(d, size + "-tokens.txt").getPath());
        m.setNumThreads(Math.max(2, Math.min(6, Runtime.getRuntime().availableProcessors() - 2)));
        m.setProvider("cpu");
        m.setModelType("whisper");
        OfflineRecognizerConfig cfg = new OfflineRecognizerConfig();
        cfg.setModelConfig(m);
        cfg.setDecodingMethod("greedy_search");
        recognizer = new OfflineRecognizer(null, cfg);
        loaded = id;
        language = "";
    }

    private static synchronized OfflineRecognizerResult write(float[] pcm, String lang) {
        if (recognizer == null) throw new IllegalStateException("closed");
        if (!lang.equals(language)) {
            OfflineRecognizerConfig cfg = recognizer.getConfig();
            cfg.getModelConfig().getWhisper().setLanguage(lang);
            recognizer.setConfig(cfg);
            language = lang;
        }
        OfflineStream s = recognizer.createStream();
        try {
            s.acceptWaveform(pcm, RATE);
            recognizer.decode(s);
            return recognizer.getResult(s);
        } finally {
            s.release();
        }
    }

    private static void checkListening(Context c, BooleanSupplier current) {
        if (!current.getAsBoolean()) throw new IllegalStateException("cancelled");
        KeyguardManager keyguard = c.getSystemService(KeyguardManager.class);
        if (keyguard == null || keyguard.isDeviceLocked() || keyguard.isKeyguardLocked()) {
            throw new IllegalStateException("locked");
        }
        if (c.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            throw new IllegalStateException("permission");
        }
    }

    /** One turn of speech from the microphone, or null when nobody spoke. */
    private static float[] turn(Context c, int quietMs, BooleanSupplier current) {
        final Object lease = new Object();
        checkListening(c, current);
        boolean got = HaleyMicLease.acquire(lease);
        for (int i = 0; !got && i < 25; i++) { // the wake listener lets go when Haley is in front
            SystemClock.sleep(80);
            checkListening(c, current);
            got = HaleyMicLease.acquire(lease);
        }
        if (!got) throw new IllegalStateException("busy");
        AudioRecord mic = null;
        Vad vad = null;
        float[] all = new float[LONGEST];
        short[] in = new short[FRAME];
        float[] frame = new float[FRAME];
        int n = 0;
        boolean opened = false;
        try {
            checkListening(c, current);
            File outside = HaleyVoiceFiles.asrDir(c);
            VadModelConfig v = new VadModelConfig();
            v.getSileroVadModelConfig().setModel(HaleyVoiceFiles.prefix(outside, "voice/asr/") + "silero_vad.onnx");
            v.getSileroVadModelConfig().setWindowSize(FRAME);
            v.getSileroVadModelConfig().setThreshold(0.5f);
            v.getSileroVadModelConfig().setMinSpeechDuration(0.2f);
            v.getSileroVadModelConfig().setMinSilenceDuration(0.3f);
            v.setSampleRate(RATE);
            vad = new Vad(HaleyVoiceFiles.assets(c, outside), v);
            HaleyMicLease.awaitClosed(1500);
            checkListening(c, current);
            HaleyMicLease.recorderOpening();
            opened = true;
            int min = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT);
            mic = new AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION, RATE, AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT, Math.max(RATE * 2, min));
            if (mic.getState() != AudioRecord.STATE_INITIALIZED) throw new IllegalStateException("microphone");
            HaleyOtherListener.ours(mic.getAudioSessionId());
            checkListening(c, current);
            mic.startRecording();
            checkListening(c, current);
            if (mic.getRecordingState() != AudioRecord.RECORDSTATE_RECORDING) throw new IllegalStateException("microphone");
            state = "listening";
            long since = SystemClock.elapsedRealtime(), last = 0, checked = since;
            boolean talking = false;
            while (current.getAsBoolean()) {
                int r = mic.read(in, 0, FRAME);
                if (!current.getAsBoolean()) throw new IllegalStateException("cancelled");
                long now = SystemClock.elapsedRealtime();
                if (now - checked >= 160) {
                    checkListening(c, current);
                    checked = now;
                }
                if (r < 0) throw new IllegalStateException("microphone");
                if (r < FRAME) {
                    if (!talking && now - since > quietMs) return null;
                    continue;
                }
                for (int i = 0; i < FRAME; i++) frame[i] = in[i] / 32768f;
                vad.acceptWaveform(frame);
                if (!talking && n >= BEFORE + FRAME) { // before the first word only the last half second is kept
                    System.arraycopy(all, FRAME, all, 0, n - FRAME);
                    n -= FRAME;
                }
                System.arraycopy(frame, 0, all, n, FRAME);
                n += FRAME;
                if (vad.isSpeechDetected()) {
                    if (!talking) {
                        talking = true;
                        state = "hearing";
                    }
                    last = now;
                }
                while (!vad.empty()) vad.pop();
                // Nine tenths of a second of quiet ends the turn: people pause between sentences.
                if (talking && now - last > 900) break;
                if (!talking && now - since > quietMs) return null;
                if (n + FRAME > all.length) break;
            }
            checkListening(c, current);
            return !talking ? null : Arrays.copyOf(all, n);
        } finally {
            Arrays.fill(all, 0f);
            Arrays.fill(in, (short) 0);
            Arrays.fill(frame, 0f);
            if (mic != null) {
                try { if (mic.getRecordingState() == AudioRecord.RECORDSTATE_RECORDING) mic.stop(); } catch (RuntimeException ignored) { }
                mic.release();
            }
            if (opened) HaleyMicLease.recorderClosed();
            if (vad != null) vad.release();
            HaleyMicLease.release(lease);
        }
    }
}
