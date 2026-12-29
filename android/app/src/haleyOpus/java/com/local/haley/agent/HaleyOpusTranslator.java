package com.local.haley.agent;

import ai.onnxruntime.OnnxTensor;
import ai.onnxruntime.OnnxValue;
import ai.onnxruntime.OrtEnvironment;
import ai.onnxruntime.OrtSession;
import android.content.Context;
import org.json.JSONObject;
import java.io.*;
import java.nio.FloatBuffer;
import java.nio.charset.StandardCharsets;
import java.util.*;

/**
 * Offline translation for one language pair and direction with Opus-MT (Helsinki-NLP, Marian,
 * Apache-2.0), as int8 ONNX from Xenova at pinned revisions. Runs on the ONNX Runtime and the
 * sentencepiece tokenizer the app already carries on both 32 and 64 bit, so a phone without the
 * big translator (the Motorola) can translate offline. The files are a language pack: they sit in
 * the model folder (models/opus-mt-en-es and so on) and each is checked by size and SHA-256 before
 * use. One direction is loaded at a time. No network.
 */
public final class HaleyOpusTranslator {
    /** One direction's pinned files: folder, then name, bytes, SHA-256 for each. */
    record Pack(String from, String to, String folder, Map<String, Object[]> files) {}

    static final String ENCODER = "encoder_model_quantized.onnx", DECODER = "decoder_model_merged_quantized.onnx",
            SOURCE = "source.spm", TARGET = "target.spm", VOCAB = "vocab.json";

    // Xenova/opus-mt-en-es @4b002a4c7edd54a7ced58877258b87f7efd3f892 and opus-mt-es-en
    // @eadfd7c658a9d8929ac3b8e996b68a68e2c7d480, fetched and hashed Dec 18, 2026.
    static final List<Pack> PACKS = List.of(
        new Pack("en", "es", "opus-mt-en-es", Map.of(
            ENCODER, new Object[] {52_899_742L, "03434edd1147e6c49e22066e9dc5888235e99cc35a6711d1c4ea5b06455d5da9"},
            DECODER, new Object[] {60_212_804L, "58ee5ddd6e22d1693d8722b90c1486afb93700a4376cf28fd74175052ad530ae"},
            SOURCE, new Object[] {801_636L, "4dd547c24816a335e7b0b2e63376a8f1b3cbfc671eda5ab808dd44fdadaa8791"},
            TARGET, new Object[] {825_924L, "e236ee6d866b635c0142114f8647f39831f9d92534aa2aad75c942f6a78ad0e3"},
            VOCAB, new Object[] {1_720_044L, "b074b4cca0036ade5a39ea97faabd534e1015482c480fc2cb02c6481983eb163"})),
        new Pack("es", "en", "opus-mt-es-en", Map.of(
            ENCODER, new Object[] {52_899_742L, "c01e70f8455efc350831aa2af7ed187b16829241f0018ba07d1ba643a391bc18"},
            DECODER, new Object[] {60_212_804L, "4cd91ab30240d295ce907b5100826031838c672005e57e524d711122d75605fa"},
            SOURCE, new Object[] {825_924L, "e236ee6d866b635c0142114f8647f39831f9d92534aa2aad75c942f6a78ad0e3"},
            TARGET, new Object[] {801_636L, "4dd547c24816a335e7b0b2e63376a8f1b3cbfc671eda5ab808dd44fdadaa8791"},
            VOCAB, new Object[] {1_720_044L, "b074b4cca0036ade5a39ea97faabd534e1015482c480fc2cb02c6481983eb163"})));

    /** Marian's ids for these models (config.json): pad doubles as the decoder's start; eos ends. */
    static final int PAD = 65000, EOS = 0;

    private static final HaleyOpusTranslator INSTANCE = new HaleyOpusTranslator();
    private volatile boolean cancelled;
    private OrtSession enc, dec;
    private String loaded = "";
    private byte[] sourceModel, targetModel;
    private Map<String, Integer> vocab;
    private String[] reverse;

    /**
     * Why a translation did not come: STOPPED (cancelled), INVALID (input it will not take),
     * LIMIT (output cap), UNAVAILABLE (pack missing, damaged or not loadable). Only UNAVAILABLE lets
     * another offline translator try the same turn.
     */
    public static final class Failure extends IOException {
        public final String code;
        Failure(String code, String message) { super(message); this.code = code; }
    }

    private HaleyOpusTranslator() {}
    public static HaleyOpusTranslator get() { return INSTANCE; }
    public void cancel() { cancelled = true; }
    private void check() throws IOException { if (cancelled) throw new Failure("STOPPED", "Translation stopped."); }

    static Pack pack(String from, String to) {
        for (Pack p : PACKS) if (p.from().equals(from) && p.to().equals(to)) return p;
        return null;
    }

    /** True when this direction's files are all in place with the right sizes (cheap, no hashing). */
    public static boolean has(Context c, String from, String to) {
        Pack p = pack(from, to);
        if (p == null) return false;
        for (Map.Entry<String, Object[]> f : p.files().entrySet()) {
            if (!HaleyModelStore.has(c, p.folder(), f.getKey(), (Long) f.getValue()[0])) return false;
        }
        return true;
    }

    /** "ok", "missing" or "damaged" for one direction, read only: nothing is moved, deleted or stamped. */
    public static String state(Context c, String from, String to) {
        Pack p = pack(from, to);
        if (p == null) return "missing";
        String out = "ok";
        for (Map.Entry<String, Object[]> f : p.files().entrySet()) {
            String one = HaleyModelStore.look(c, p.folder(), f.getKey(), (Long) f.getValue()[0], (String) f.getValue()[1]);
            if (one.equals("missing")) return "missing";
            if (one.equals("damaged")) out = "damaged";
        }
        return out;
    }

    /** The directions whose files are all present and verified, as "en>es". May hash: not on the UI thread. */
    public static List<String> directions(Context c) {
        List<String> out = new ArrayList<>();
        for (Pack p : PACKS) if (state(c, p.from(), p.to()).equals("ok")) out.add(p.from() + ">" + p.to());
        return out;
    }

    private static File file(Context c, Pack p, String name) throws IOException {
        Object[] pin = p.files().get(name);
        File f;
        try {
            f = HaleyModelStore.find(c, p.folder(), name, (Long) pin[0], (String) pin[1]);
        } catch (IOException damaged) {
            throw new Failure("UNAVAILABLE", "The " + p.from() + " to " + p.to() + " translation pack has a damaged file. Download it again.");
        }
        if (f == null) throw new Failure("UNAVAILABLE", "The " + p.from() + " to " + p.to() + " translation pack is not complete or is damaged.");
        return f;
    }

    private static byte[] read(File f, int max) throws IOException {
        if (f.length() > max) throw new IOException("Translation file exceeds its size limit.");
        try (InputStream in = new FileInputStream(f)) {
            return in.readAllBytes();
        }
    }

    private synchronized void open(Context c, Pack p) throws Exception {
        String key = p.from() + ">" + p.to();
        if (key.equals(loaded) && enc != null) return;
        close();
        File e = file(c, p, ENCODER), d = file(c, p, DECODER);
        sourceModel = read(file(c, p, SOURCE), 2_000_000);
        targetModel = read(file(c, p, TARGET), 2_000_000);
        JSONObject v = new JSONObject(new String(read(file(c, p, VOCAB), 3_000_000), StandardCharsets.UTF_8));
        Map<String, Integer> ids = new HashMap<>();
        String[] back = new String[PAD + 1];
        for (Iterator<String> keys = v.keys(); keys.hasNext(); ) {
            String k = keys.next();
            int id = v.getInt(k);
            ids.put(k, id);
            if (id >= 0 && id < back.length) back[id] = k;
        }
        OrtEnvironment env = OrtEnvironment.getEnvironment();
        try (OrtSession.SessionOptions opt = new OrtSession.SessionOptions()) {
            opt.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.NO_OPT);
            opt.setIntraOpNumThreads(Math.max(1, Math.min(3, Runtime.getRuntime().availableProcessors() - 1)));
            enc = env.createSession(e.getAbsolutePath(), opt);
            dec = env.createSession(d.getAbsolutePath(), opt);
        } catch (Exception | LinkageError failed) {
            close(); // nothing half-loaded stays in memory
            throw new Failure("UNAVAILABLE", "The " + p.from() + " to " + p.to() + " translation pack could not be loaded.");
        }
        if (!dec.getInputNames().contains("use_cache_branch")) { close(); throw new Failure("UNAVAILABLE", "Unsupported translation decoder."); }
        vocab = ids;
        reverse = back;
        loaded = key;
    }

    /** Frees the loaded direction. */
    public synchronized void close() {
        try { if (enc != null) enc.close(); } catch (Exception ignored) {}
        try { if (dec != null) dec.close(); } catch (Exception ignored) {}
        enc = dec = null;
        loaded = "";
        vocab = null;
        reverse = null;
        sourceModel = targetModel = null;
    }

    /** Clears a stop from an earlier turn; the caller does this only for a turn that is still wanted. */
    public void begin() { cancelled = false; }

    public synchronized String translate(Context context, String text, String from, String to) throws Exception {
        try {
            return run(context, text, from, to);
        } catch (OutOfMemoryError full) {
            close();
            throw new Failure("LIMIT", "There was not enough memory to translate that. Try a shorter phrase.");
        }
    }

    private String run(Context context, String text, String from, String to) throws Exception {
        if (text.trim().isEmpty() || text.length() > 500) throw new Failure("INVALID", "Enter up to 500 characters for translation.");
        Pack p = pack(from, to);
        if (p == null) throw new Failure("UNAVAILABLE", "No offline translation pack for " + from + " to " + to + ".");
        if (!has(context, from, to)) throw new Failure("UNAVAILABLE", "The " + from + " to " + to + " translation pack is not on this phone.");
        check();
        open(context, p);
        check();
        int unk = vocab.getOrDefault("<unk>", 1);
        byte[][] pieces = LocalTranslation.encodePieces(sourceModel, text.getBytes(StandardCharsets.UTF_8));
        if (pieces.length > 256) throw new Failure("INVALID", "This text is too long after tokenization. Split it into smaller sections.");
        long[][] inIds = new long[1][pieces.length + 1], inMask = new long[1][pieces.length + 1];
        for (int i = 0; i < pieces.length; i++) inIds[0][i] = vocab.getOrDefault(new String(pieces[i], StandardCharsets.UTF_8), unk);
        inIds[0][pieces.length] = EOS;
        Arrays.fill(inMask[0], 1);
        OrtEnvironment env = OrtEnvironment.getEnvironment();
        try (OnnxTensor ids = OnnxTensor.createTensor(env, inIds);
             OnnxTensor mask = OnnxTensor.createTensor(env, inMask);
             OrtSession.Result encoded = enc.run(Map.of("input_ids", ids, "attention_mask", mask));
             OnnxTensor empty = OnnxTensor.createTensor(env, FloatBuffer.allocate(0), new long[] {1, 8, 0, 64})) {
            List<String> cache = new ArrayList<>();
            for (String key : dec.getInputNames()) if (key.startsWith("past_key_values.")) cache.add(key);
            List<byte[]> answer = new ArrayList<>();
            OrtSession.Result first = null, prev = null;
            long token = PAD;
            boolean ended = false;
            try {
                for (int turn = 0; turn < Math.min(512, 2 * pieces.length + 32); turn++) {
                    check();
                    try (OnnxTensor one = OnnxTensor.createTensor(env, new long[][] {{token}});
                         OnnxTensor flag = OnnxTensor.createTensor(env, new boolean[] {turn > 0})) {
                        Map<String, OnnxTensor> input = new HashMap<>();
                        input.put("input_ids", one);
                        input.put("encoder_attention_mask", mask);
                        input.put("encoder_hidden_states", tensor(encoded, "last_hidden_state"));
                        input.put("use_cache_branch", flag);
                        for (String key : cache) {
                            String name = "present." + key.substring("past_key_values.".length());
                            input.put(key, turn == 0 ? empty : tensor(key.contains(".encoder.") ? first : prev, name));
                        }
                        OrtSession.Result out = dec.run(input);
                        if (turn == 0) first = out;
                        if (prev != null && prev != first) prev.close();
                        prev = out;
                        float[] logits = ((float[][][]) tensor(out, "logits").getValue())[0][0];
                        token = best(logits);
                        if (token == EOS) { ended = true; break; }
                        if (token >= reverse.length || reverse[(int) token] == null) throw new IOException("Invalid translation token.");
                        answer.add(reverse[(int) token].getBytes(StandardCharsets.UTF_8));
                    }
                }
            } finally {
                if (prev != null && prev != first) prev.close();
                if (first != null) first.close();
            }
            if (!ended) throw new Failure("LIMIT", "This translation exceeded its output limit. Split the passage and try again.");
            check();
            String result = new String(LocalTranslation.decodePieces(targetModel, answer.toArray(new byte[0][])), StandardCharsets.UTF_8).trim();
            if (result.isEmpty()) throw new IOException("No translation was produced.");
            return result;
        }
    }

    /** Greedy choice; the pad id is never written (config bad_words_ids). */
    static int best(float[] logits) {
        int best = -1;
        for (int i = 0; i < logits.length; i++) {
            if (i == PAD) continue;
            if (best < 0 || logits[i] > logits[best]) best = i;
        }
        return best;
    }

    private static OnnxTensor tensor(OrtSession.Result r, String name) throws IOException {
        OnnxValue value = r.get(name).orElseThrow(() -> new IOException("Missing offline translation tensor."));
        if (!(value instanceof OnnxTensor)) throw new IOException("Invalid translation tensor.");
        return (OnnxTensor) value;
    }
}
