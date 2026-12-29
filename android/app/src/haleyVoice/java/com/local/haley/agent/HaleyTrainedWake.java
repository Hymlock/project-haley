package com.local.haley.agent;

import ai.onnxruntime.OnnxTensor;
import ai.onnxruntime.OrtEnvironment;
import ai.onnxruntime.OrtException;
import ai.onnxruntime.OrtSession;
import android.content.Context;
import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.nio.FloatBuffer;
import java.nio.LongBuffer;
import java.util.HashMap;
import java.util.Map;

/**
 * A wake word detector trained for one phrase ("Haley" or "Hey Haley"): a streaming
 * livekit-wakeword model (Apache-2.0) run with onnxruntime. Every 80 ms of audio is one step; the
 * model keeps its own memory between steps in state tensors that go out and come back in.
 * A score above [line] for one step is a wake. Audio is never kept.
 */
final class HaleyTrainedWake implements AutoCloseable {
    static final int STEP = 1280;
    private static final int WARMUP_STEPS = 25; // 2 s of silence first, as in training
    private final OrtEnvironment env = OrtEnvironment.getEnvironment();
    private final OrtSession session;
    private final String[] stateNames;
    private Map<String, OnnxTensor> state, warm;
    private OrtSession.Result stateOwner, warmOwner;
    private final float[] pending = new float[STEP];
    private int filled;
    private final float line;
    static final int INVALID_LIMIT = 5;
    record Decision(String session, long seq, String detector, String modelHash,
                    String featureVersion, Float score, boolean heard) {}
    private String decisionSession = java.util.UUID.randomUUID().toString();
    private long decisionSeq;
    private int invalidFrames;
    private Decision lastDecision;
    // An optional future consumer sees each completed frame, not a per-chunk maximum.
    // No production consumer is registered by this change.
    private java.util.function.Consumer<Decision> observer;
    void observe(java.util.function.Consumer<Decision> sink) { observer = sink; }
    boolean needsFallback() { return invalidFrames >= INVALID_LIMIT; }

    /**
     * Wake learning's say on each completed frame: given the model's score and its own yes or
     * no, it returns whether this frame is a wake (a learned layer may hold one back or take one
     * just under the line). With none, or once it fails, the model's own line decides.
     */
    interface Judge { boolean wake(float score, boolean heard); }
    private Judge judge;
    void judge(Judge j) { judge = j; }
    float line() { return line; }

    /** Numbers per feature vector: the mean and the highest value of each of the 96 context embedding values. */
    static final int FEATURES = 192;

    /**
     * The frozen front end's features at the last completed frame: the mean and the highest
     * value of the model's context embeddings (its last 1.2 s). Null when it has none.
     */
    float[] features() {
        try {
            OnnxTensor ctx = state == null ? null : state.get("ctx");
            if (ctx == null) return null;
            FloatBuffer b = ctx.getFloatBuffer();
            int width = FEATURES / 2, rows = b.remaining() / width;
            if (rows <= 0 || rows * width != b.remaining()) return null;
            float[] x = new float[FEATURES];
            java.util.Arrays.fill(x, width, FEATURES, Float.NEGATIVE_INFINITY);
            for (int r = 0; r < rows; r++) {
                for (int j = 0; j < width; j++) {
                    float v = b.get(r * width + j);
                    if (!Float.isFinite(v)) return null;
                    x[j] += v / rows;
                    if (v > x[width + j]) x[width + j] = v;
                }
            }
            return x;
        } catch (RuntimeException | LinkageError failed) {
            return null;
        }
    }

    private void publish(Float score, boolean heard) {
        Decision d = new Decision(decisionSession, ++decisionSeq, identity.source(),
                identity.modelHash(), identity.featureVersion(), score, heard);
        lastDecision = score == null ? null : d;
        // Ordinary app diagnostics remain score-free. This separate Android tag must
        // be explicitly set to DEBUG; no phrase, raw audio, or scores are persisted.
        if (heard && android.util.Log.isLoggable("HaleyWakeScores", android.util.Log.DEBUG)) {
            android.util.Log.d("HaleyWakeScores", "wake match trained score=" + score);
        }
        if (observer != null) {
            try { observer.accept(d); }
            catch (RuntimeException rejected) { observer = null; }
        }
    }

    static final String FOLDER = "wake-trained";
    static final String PIN_FILE = "pin.txt";
    static final String BUNDLED_ASSET = "voice/kws/haley-trained.wake"; // not .onnx: the build leaves every .onnx out of the APK
    static final String BUNDLED_PHRASE = "haley";
    static final float BUNDLED_LINE = 0.50f; // round 5: 95% caught (bare "Haley" 16/18), 0.7 false wakes/h (1 in 1.36 h), 4.5% near-name wakes on held-out sets
    static final String BUNDLED_FEATURE_VERSION = "livekit-wakeword-v2";
    private static final int MAX_MODEL_BYTES = 64 * 1024 * 1024;
    record Pin(String phrase, String file, String sha256, float line, String featureVersion) {}
    record Identity(String source, String modelHash, String featureVersion) {}
    final Identity identity;

    /** phrase TAB filename TAB sha256 TAB explicit threshold TAB feature version. */
    static java.util.List<Pin> pins(File dir) {
        java.util.List<Pin> out = new java.util.ArrayList<>();
        File f = dir == null ? null : new File(dir, PIN_FILE);
        if (f == null || !f.isFile()) return out;
        try (InputStream in = new FileInputStream(f)) {
            for (String row : new String(readBounded(in, 4096), StandardCharsets.UTF_8).split("\\R")) {
                String[] p = row.trim().split("\\t", -1);
                if (p.length != 5 || p[0].isBlank() || p[0].startsWith("#")) continue;
                if (!p[1].matches("[A-Za-z0-9_-][A-Za-z0-9_.-]{0,124}\\.onnx")
                        || !p[2].matches("[0-9a-f]{64}")
                        || !p[4].matches("[A-Za-z0-9][A-Za-z0-9_.-]{0,63}")) continue;
                try {
                    float v = Float.parseFloat(p[3]);
                    if (!(v > 0f && v < 1f)) continue;
                    out.add(new Pin(p[0].trim().toLowerCase(java.util.Locale.ROOT), p[1], p[2], v, p[4]));
                } catch (NumberFormatException bad) { /* No implicit threshold. */ }
            }
        } catch (IOException | RuntimeException unreadable) {
            HaleyDiagnostics.line("wake pin file not read: " + unreadable.getClass().getSimpleName());
        }
        return out;
    }

    static HaleyTrainedWake forLabel(Context c, String label) {
        String key = label.trim().toLowerCase(java.util.Locale.ROOT);
        File dir = HaleyModelStore.dir(c, FOLDER);
        Pin pick = null;
        for (Pin p : pins(dir)) if (p.phrase().equals(key)) pick = p;
        HaleyTrainedWake placed = pick == null ? null : fromFolder(dir, pick);
        if (placed != null || !BUNDLED_PHRASE.equals(key)) return placed;
        return bundled(c);
    }

    /** The model built into the app, whatever the wake word: also the frozen feature extractor. */
    static HaleyTrainedWake bundled(Context c) {
        try (InputStream in = c.getAssets().open(BUNDLED_ASSET)) {
            byte[] bytes = readBounded(in, MAX_MODEL_BYTES);
            return open(bytes, BUNDLED_LINE, new Identity("builtin", sha256(bytes), BUNDLED_FEATURE_VERSION));
        } catch (IOException | OrtException | RuntimeException | LinkageError failed) {
            HaleyDiagnostics.line("wake built-in model not loaded: " + failed.getClass().getSimpleName());
            return null;
        }
    }

    private static HaleyTrainedWake fromFolder(File dir, Pin pin) {
        try {
            File f = new File(dir, pin.file()).getCanonicalFile();
            if (!dir.getCanonicalFile().equals(f.getParentFile()) || !f.isFile()) return null;
            try (InputStream in = new FileInputStream(f)) {
                byte[] bytes = readBounded(in, MAX_MODEL_BYTES);
                String sha = sha256(bytes);
                if (!sha.equals(pin.sha256())) return null;
                // Load the exact bytes verified above; no timestamp shortcut or second path lookup.
                return open(bytes, pin.line(), new Identity("folder", sha, pin.featureVersion()));
            }
        } catch (IOException | OrtException | RuntimeException | LinkageError failed) {
            HaleyDiagnostics.line("wake folder model not loaded: " + failed.getClass().getSimpleName());
            return null;
        }
    }

    private static byte[] readBounded(InputStream in, int limit) throws IOException {
        java.io.ByteArrayOutputStream out = new java.io.ByteArrayOutputStream();
        byte[] b = new byte[Math.min(limit, 65536)];
        for (int n; (n = in.read(b)) != -1;) {
            if (n > limit - out.size()) throw new IOException("Wake input exceeds size limit");
            out.write(b, 0, n);
        }
        return out.toByteArray();
    }

    private static String sha256(byte[] bytes) {
        try {
            byte[] hash = MessageDigest.getInstance("SHA-256").digest(bytes);
            StringBuilder hex = new StringBuilder(64);
            for (byte b : hash) hex.append(String.format(java.util.Locale.ROOT, "%02x", b));
            return hex.toString();
        } catch (java.security.NoSuchAlgorithmException impossible) {
            throw new IllegalStateException(impossible);
        }
    }

    private static HaleyTrainedWake open(byte[] bytes, float line, Identity id) throws OrtException {
        try (OrtSession.SessionOptions opts = options()) {
            return new HaleyTrainedWake(OrtEnvironment.getEnvironment().createSession(bytes, opts), line, id);
        }
    }

    private static OrtSession.SessionOptions options() throws OrtException {
        OrtSession.SessionOptions o = new OrtSession.SessionOptions();
        o.setIntraOpNumThreads(1);
        return o;
    }

    private HaleyTrainedWake(OrtSession session, float line, Identity identity) throws OrtException {
        this.identity = identity;
        this.line = line;
        this.session = session;
        stateNames = session.getInputNames().stream().filter(n -> !n.equals("chunk")).toArray(String[]::new);
        Map<String, OnnxTensor> zero = new HashMap<>();
        try {
            for (String n : stateNames) {
                long[] shape = ((ai.onnxruntime.TensorInfo) session.getInputInfo().get(n).getInfo()).getShape();
                long size = 1;
                for (long d : shape) size *= d;
                boolean isLong = ((ai.onnxruntime.TensorInfo) session.getInputInfo().get(n).getInfo()).type
                        == ai.onnxruntime.OnnxJavaType.INT64;
                zero.put(n, isLong ? OnnxTensor.createTensor(env, LongBuffer.allocate((int) size), shape)
                        : OnnxTensor.createTensor(env, FloatBuffer.allocate((int) size), shape));
            }
            state = zero;
            float[] quiet = new float[STEP];
            for (int i = 0; i < WARMUP_STEPS; i++) {
                if (!Float.isFinite(step(quiet))) throw new IllegalStateException("Invalid wake warmup");
            }
            warm = state;
            warmOwner = stateOwner;
        } catch (OrtException | RuntimeException failed) {
            if (state == null) state = zero;
            close();
            throw failed;
        }
    }

    /** Mono 16 kHz audio in [-1, 1]. Exactly one decision for each completed frame. */
    boolean accept(float[] audio) {
        boolean hit = false;
        for (int at = 0; at < audio.length && !needsFallback();) {
            int n = Math.min(STEP - filled, audio.length - at);
            System.arraycopy(audio, at, pending, filled, n);
            filled += n; at += n;
            if (filled != STEP) continue;
            filled = 0;
            float score;
            try {
                score = step(pending);
            } catch (OrtException | RuntimeException | LinkageError failed) {
                score = Float.NaN;
            } finally {
                java.util.Arrays.fill(pending, 0f);
            }
            if (!Float.isFinite(score)) {
                invalidFrames++;
                publish(null, false);
                restoreWarm();
                continue;
            }
            invalidFrames = 0;
            boolean heard = score > line;
            Judge j = judge;
            if (j != null) {
                // Learning can spoil its own decision, never wake itself: a failure hands the say back to the line.
                try { heard = j.wake(score, heard); }
                catch (RuntimeException | LinkageError failed) { judge = null; heard = score > line; }
            }
            publish(score, heard);
            hit |= heard;
        }
        return hit;
    }

    private float step(float[] chunk) throws OrtException {
        Map<String, OnnxTensor> input = new HashMap<>(state);
        try (OnnxTensor frame = OnnxTensor.createTensor(env, FloatBuffer.wrap(chunk), new long[]{1, STEP})) {
            input.put("chunk", frame);
            OrtSession.Result out = session.run(input);
            boolean adopted = false;
            try {
                float score = ((OnnxTensor) out.get("score").orElseThrow()).getFloatBuffer().get(0);
                if (!Float.isFinite(score)) return Float.NaN;
                Map<String, OnnxTensor> next = new HashMap<>();
                for (String n : stateNames) next.put(n, (OnnxTensor) out.get(n + "_out").orElseThrow());
                releaseRollingState();
                stateOwner = out;
                state = next;
                adopted = true;
                return score;
            } finally {
                if (!adopted) out.close();
            }
        }
    }

    private void releaseRollingState() {
        if (state != null && (state != warm || warm == null)) {
            if (stateOwner != null) stateOwner.close();
            else for (OnnxTensor t : state.values()) t.close();
        }
    }

    private void restoreWarm() {
        releaseRollingState();
        state = warm;
        stateOwner = warmOwner;
    }

    void rearm() {
        restoreWarm();
        filled = 0;
        java.util.Arrays.fill(pending, 0f);
        lastDecision = null;
        decisionSession = java.util.UUID.randomUUID().toString();
        decisionSeq = 0;
    }

    @Override public void close() {
        lastDecision = null;
        observer = null;
        java.util.Arrays.fill(pending, 0f);
        releaseRollingState();
        if (warmOwner != null) warmOwner.close();
        state = warm = null;
        stateOwner = warmOwner = null;
        try { session.close(); } catch (OrtException ignored) { }
    }
}
