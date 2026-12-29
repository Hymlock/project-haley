package com.local.haley.agent;

import android.content.Context;
import android.content.res.AssetManager;
import android.os.Looper;
import android.util.AtomicFile;

import ai.onnxruntime.OnnxJavaType;
import ai.onnxruntime.OnnxTensor;
import ai.onnxruntime.OnnxValue;
import ai.onnxruntime.OrtEnvironment;
import ai.onnxruntime.OrtException;
import ai.onnxruntime.OrtSession;
import ai.onnxruntime.TensorInfo;

import java.io.BufferedInputStream;
import java.io.BufferedReader;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileNotFoundException;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.nio.FloatBuffer;
import java.nio.LongBuffer;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.text.Normalizer;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;

/**
 * Offline sentence encoding for the pinned English all-MiniLM-L6-v2 model.
 * Model files and vocabulary are authenticated before use. No network path,
 * background observer, history storage, or action execution is part of this class.
 * Construct and call encode on a worker thread; re-use the instance, then close it.
 */
public final class HaleySemanticEncoder implements AutoCloseable {
    public static final int DIMENSION = 384;
    public static final int MAX_SEQUENCE = 256;
    public static final String MODEL_VERSION = "all-MiniLM-L6-v2@1110a243fdf4706b3f48f1d95db1a4f5529b4d41+qint8-arm64-unpadded256-v1";
    public static final String ASSET_MODEL = "semantic-minilm-l6-v2/model_qint8_arm64.onnx";
    public static final String ASSET_VOCAB = "semantic-minilm-l6-v2/vocab.txt";

    private static final String FALLBACK_MODEL_ASSET = "semantic-minilm-l6-v2/model.onnx";
    private static final String OUTPUT = "last_hidden_state";
    private static final int MODEL_BYTES = 23026053;
    private static final int VOCAB_BYTES = 231508;
    private static final String MODEL_SHA = "4278337fd0ff3c68bfb6291042cad8ab363e1d9fbc43dcb499fe91c871902474";
    private static final String VOCAB_SHA = "07eced375cec144d27c900241f3e339478dec958f92fddbc551f295c992038a3";
    private static final Object CACHE_LOCK = new Object();

    private final OrtEnvironment environment;
    private final OrtSession session;
    private final WordPiece tokenizer;
    private boolean closed;

    public HaleySemanticEncoder(Context context) throws IOException, OrtException {
        this(context, ASSET_MODEL, ASSET_VOCAB);
    }

    /** Alternative internal APK asset paths; the pinned bytes are still mandatory. */
    public HaleySemanticEncoder(Context context, String modelAsset, String vocabAsset)
            throws IOException, OrtException {
        requireWorker();
        Objects.requireNonNull(context, "context");
        tokenizer = new WordPiece(readVocab(context.getAssets().open(vocabAsset)));
        File model = materialize(context, modelAsset);
        environment = OrtEnvironment.getEnvironment();
        session = openSession(environment, model);
    }

    /** For a trusted app-private extraction or a local fixture; never pass a model-proposed path. */
    public HaleySemanticEncoder(File model, File vocab) throws IOException, OrtException {
        requireWorker();
        tokenizer = new WordPiece(readVocab(new FileInputStream(vocab)));
        if (!validModel(model)) throw new IOException("The semantic model did not match its pinned digest.");
        environment = OrtEnvironment.getEnvironment();
        session = openSession(environment, model);
    }

    public static int dimension() { return DIMENSION; }

    public synchronized float[] encode(String text) throws OrtException, IOException {
        requireWorker();
        if (closed) throw new IllegalStateException("The semantic encoder is closed.");
        // A single sentence needs no trailing padding on a dynamic graph. This also
        // avoids changing qint8 activation ranges by adding unused padded tokens.
        Sequence prepared = tokenizer.sequence(Objects.requireNonNull(text, "text"), false);
        long[] shape = {1L, prepared.ids.length};
        try (OnnxTensor ids = OnnxTensor.createTensor(environment, LongBuffer.wrap(prepared.ids), shape);
             OnnxTensor mask = OnnxTensor.createTensor(environment, LongBuffer.wrap(prepared.mask), shape);
             OnnxTensor types = OnnxTensor.createTensor(environment,
                     LongBuffer.wrap(new long[prepared.ids.length]), shape)) {
            Map<String, OnnxTensor> input = new HashMap<>();
            input.put("input_ids", ids);
            input.put("attention_mask", mask);
            input.put("token_type_ids", types);
            try (OrtSession.Result result = session.run(input, Collections.singleton(OUTPUT))) {
                OnnxValue raw = result.get(OUTPUT).orElse(null);
                if (!(raw instanceof OnnxTensor)) throw new IOException("Semantic model did not return an output tensor.");
                OnnxTensor output = (OnnxTensor) raw;
                TensorInfo info = output.getInfo();
                long[] actual = info.getShape();
                if (info.type != OnnxJavaType.FLOAT
                        || !Arrays.equals(actual, new long[] {1, prepared.ids.length, DIMENSION})) {
                    throw new IOException("Unexpected semantic model output shape or type.");
                }
                FloatBuffer tokens = output.getFloatBuffer();
                return pool(tokens, prepared.mask);
            }
        }
    }

    /** Cosine for stored 384-dimensional vectors. Rejects missing, non-finite or zero vectors. */
    public static double cosine(float[] a, float[] b) {
        if (a == null || b == null || a.length != DIMENSION || b.length != DIMENSION) {
            throw new IllegalArgumentException("Expected two MiniLM embeddings.");
        }
        double dot = 0d, a2 = 0d, b2 = 0d;
        for (int i = 0; i < DIMENSION; i++) {
            double x = a[i], y = b[i];
            if (!Double.isFinite(x) || !Double.isFinite(y)) {
                throw new IllegalArgumentException("Invalid semantic vector.");
            }
            dot += x * y;
            a2 += x * x;
            b2 += y * y;
        }
        if (a2 <= 0d || b2 <= 0d) throw new IllegalArgumentException("Empty semantic vector.");
        return Math.max(-1d, Math.min(1d, dot / (Math.sqrt(a2) * Math.sqrt(b2))));
    }

    @Override public synchronized void close() throws OrtException {
        requireWorker();
        if (!closed) {
            closed = true;
            session.close();
        }
        // OrtEnvironment is process-global and shared with other Haley models.
    }

    private static void requireWorker() {
        if (Looper.getMainLooper() != null && Looper.myLooper() == Looper.getMainLooper()) {
            throw new IllegalStateException("Run semantic encoding on a worker thread.");
        }
    }

    private static OrtSession openSession(OrtEnvironment environment, File model)
            throws IOException, OrtException {
        OrtSession loaded;
        try (OrtSession.SessionOptions options = new OrtSession.SessionOptions()) {
            options.setIntraOpNumThreads(2);
            options.setInterOpNumThreads(1);
            // Default CPU provider only; do not request telemetry, NNAPI or external execution.
            loaded = environment.createSession(model.getAbsolutePath(), options);
        }
        if (loaded.getInputNames().size() != 3 || !loaded.getInputNames().contains("input_ids")
                || !loaded.getInputNames().contains("attention_mask")
                || !loaded.getInputNames().contains("token_type_ids")
                || !loaded.getOutputNames().contains(OUTPUT)) {
            try { loaded.close(); } catch (OrtException ignored) { /* reject model */ }
            throw new IOException("Unexpected semantic model operator interface.");
        }
        return loaded;
    }

    static float[] pool(FloatBuffer tokens, long[] mask) throws IOException {
        if (tokens == null || mask == null || tokens.remaining() != mask.length * DIMENSION) {
            throw new IOException("Incomplete semantic token output.");
        }
        FloatBuffer values = tokens.duplicate();
        double[] sum = new double[DIMENSION];
        int used = 0;
        for (long include : mask) {
            if (include == 0) {
                values.position(values.position() + DIMENSION);
                continue;
            }
            if (include != 1) throw new IOException("Invalid semantic attention mask.");
            used++;
            for (int dim = 0; dim < DIMENSION; dim++) {
                float item = values.get();
                if (!Float.isFinite(item)) throw new IOException("Invalid semantic token output.");
                sum[dim] += item;
            }
        }
        if (used == 0) throw new IOException("No semantic tokens to pool.");
        double squared = 0d;
        for (int dim = 0; dim < DIMENSION; dim++) {
            sum[dim] /= used;
            squared += sum[dim] * sum[dim];
        }
        if (!Double.isFinite(squared) || squared <= 0d) throw new IOException("Invalid pooled semantic vector.");
        double length = Math.max(Math.sqrt(squared), 1e-12);
        float[] unit = new float[DIMENSION];
        for (int dim = 0; dim < DIMENSION; dim++) unit[dim] = (float) (sum[dim] / length);
        return unit;
    }

    private static File materialize(Context context, String asset) throws IOException {
        if (asset == null || asset.isEmpty()) throw new IOException("Missing semantic model asset.");
        synchronized (CACHE_LOCK) {
            // The model's own folder on the phone comes first; the same pinned bytes are required.
            File base = context.getExternalFilesDir(null);
            File outside = base == null ? null : new File(base, "models/minilm-l6-v2/model_qint8_arm64.onnx");
            if (outside != null && validModel(outside)) return outside;
            File directory = new File(context.getNoBackupFilesDir(), "haley-semantic");
            if (!directory.isDirectory() && !directory.mkdirs()) throw new IOException("Private model directory unavailable.");
            File cached = new File(directory, "minilm-" + MODEL_SHA.substring(0, 16) + ".onnx");
            if (validModel(cached)) return cached;
            AtomicFile atomic = new AtomicFile(cached);
            try (InputStream model = openModelAsset(context.getAssets(), asset)) {
                FileOutputStream stage = atomic.startWrite();
                boolean done = false;
                try {
                    checkedCopy(model, stage, MODEL_BYTES, MODEL_SHA);
                    atomic.finishWrite(stage);
                    done = true;
                } finally {
                    if (!done) atomic.failWrite(stage);
                }
            }
            if (!validModel(cached)) throw new IOException("Private semantic model copy did not verify.");
            return cached;
        }
    }

    private static InputStream openModelAsset(AssetManager manager, String asset) throws IOException {
        try {
            return manager.open(asset, AssetManager.ACCESS_STREAMING);
        } catch (FileNotFoundException absent) {
            if (ASSET_MODEL.equals(asset)) return manager.open(FALLBACK_MODEL_ASSET, AssetManager.ACCESS_STREAMING);
            throw absent;
        }
    }

    private static boolean validModel(File file) throws IOException {
        if (!file.isFile() || file.length() != MODEL_BYTES) return false;
        try (InputStream in = new FileInputStream(file)) {
            try {
                checkedCopy(in, null, MODEL_BYTES, MODEL_SHA);
                return true;
            } catch (Mismatch wrongDigest) {
                return false;
            }
        }
    }

    private static Map<String, Integer> readVocab(InputStream stream) throws IOException {
        byte[] raw;
        try (InputStream source = stream; ByteArrayOutputStream copy = new ByteArrayOutputStream(VOCAB_BYTES)) {
            checkedCopy(source, copy, VOCAB_BYTES, VOCAB_SHA);
            raw = copy.toByteArray();
        }
        Map<String, Integer> vocab = new HashMap<>();
        try (BufferedReader lines = new BufferedReader(
                new InputStreamReader(new ByteArrayInputStream(raw), StandardCharsets.UTF_8))) {
            int id = 0;
            for (String line; (line = lines.readLine()) != null; id++) {
                if (line.isEmpty() || vocab.put(line, id) != null) throw new IOException("Invalid MiniLM vocabulary.");
            }
        }
        if (vocab.size() != 30522 || !Integer.valueOf(0).equals(vocab.get("[PAD]"))
                || !Integer.valueOf(100).equals(vocab.get("[UNK]"))
                || !Integer.valueOf(101).equals(vocab.get("[CLS]"))
                || !Integer.valueOf(102).equals(vocab.get("[SEP]"))
                || !Integer.valueOf(103).equals(vocab.get("[MASK]"))) {
            throw new IOException("MiniLM vocabulary layout does not match the model.");
        }
        return Collections.unmodifiableMap(vocab);
    }

    private static class Mismatch extends IOException {
        Mismatch() { super("Semantic model assets do not match their pinned bytes."); }
    }

    private static void checkedCopy(InputStream source, java.io.OutputStream copy, int length, String expected)
            throws IOException {
        MessageDigest hash;
        try {
            hash = MessageDigest.getInstance("SHA-256");
        } catch (NoSuchAlgorithmException impossible) {
            throw new IllegalStateException("No SHA-256 implementation.", impossible);
        }
        BufferedInputStream stream = new BufferedInputStream(source);
        byte[] buffer = new byte[64 * 1024];
        long count = 0;
        for (int n; (n = stream.read(buffer)) != -1;) {
            count += n;
            if (count > length) throw new Mismatch();
            hash.update(buffer, 0, n);
            if (copy != null) copy.write(buffer, 0, n);
        }
        StringBuilder hex = new StringBuilder(64);
        for (byte b : hash.digest()) hex.append(Character.forDigit((b >>> 4) & 15, 16))
                .append(Character.forDigit(b & 15, 16));
        if (count != length || !expected.contentEquals(hex)) throw new Mismatch();
    }

    // Package-private fixture path keeps the host tokenizer test independent of Android/ORT.
    static Sequence tokenizeFixture(File vocabulary, String text) throws IOException {
        return tokenizeFixture(vocabulary, text, true);
    }

    static Sequence tokenizeFixture(File vocabulary, String text, boolean padToEight) throws IOException {
        return new WordPiece(readVocab(new FileInputStream(vocabulary))).sequence(text, padToEight);
    }

    static final class Sequence {
        final long[] ids;
        final long[] mask;
        Sequence(long[] ids, long[] mask) { this.ids = ids; this.mask = mask; }
    }

    /** English uncased BERT pre-tokenization, followed by greedy longest-match WordPiece. */
    private static final class WordPiece {
        private static final String[] SPECIAL = {"[PAD]", "[UNK]", "[CLS]", "[SEP]", "[MASK]"};
        private static final int MAX_INPUT_CHARS = 8192;
        private static final int MAX_WORD_CODEPOINTS = 100;
        private final Map<String, Integer> vocab;
        private final int pad, unk, cls, sep;

        WordPiece(Map<String, Integer> vocab) {
            this.vocab = vocab;
            pad = vocab.get("[PAD]");
            unk = vocab.get("[UNK]");
            cls = vocab.get("[CLS]");
            sep = vocab.get("[SEP]");
        }

        Sequence sequence(String src, boolean padToEight) {
            int bound = Math.min(src.length(), MAX_INPUT_CHARS);
            if (bound < src.length() && Character.isHighSurrogate(src.charAt(bound - 1))) bound--;
            String text = src.substring(0, bound);
            List<Integer> tokens = new ArrayList<>();
            int head = 0;
            while (head < text.length() && tokens.size() < MAX_SEQUENCE - 2) {
                int start = text.length();
                String found = null;
                for (String special : SPECIAL) {
                    int i = text.indexOf(special, head);
                    if (i >= 0 && i < start) { start = i; found = special; }
                }
                segment(text.substring(head, start), tokens);
                if (found == null || tokens.size() >= MAX_SEQUENCE - 2) break;
                tokens.add(vocab.get(found)); // A literal special token in the original input is not trailing padding.
                head = start + found.length();
            }
            int real = tokens.size() + 2;
            int padded = padToEight ? Math.min(MAX_SEQUENCE, (real + 7) / 8 * 8) : real;
            long[] ids = new long[padded];
            long[] mask = new long[padded];
            Arrays.fill(ids, pad);
            Arrays.fill(mask, 0, real, 1L);
            ids[0] = cls;
            for (int i = 0; i < tokens.size(); i++) ids[i + 1] = tokens.get(i);
            ids[real - 1] = sep;
            return new Sequence(ids, mask);
        }

        private void segment(String text, List<Integer> tokens) {
            StringBuilder clean = new StringBuilder(text.length());
            for (int i = 0; i < text.length();) {
                int cp = text.codePointAt(i);
                i += Character.charCount(cp);
                if (cp == 0 || cp == 0xFFFD || control(cp)) continue;
                if (space(cp)) {
                    clean.append(' ');
                } else if (cjk(cp)) {
                    clean.append(' ').appendCodePoint(cp).append(' ');
                } else {
                    clean.appendCodePoint(cp);
                }
            }
            String nfc = Normalizer.normalize(clean, Normalizer.Form.NFC);
            for (String word : nfc.split(" +")) {
                if (tokens.size() >= MAX_SEQUENCE - 2) return;
                if (word.isEmpty()) continue;
                String decomposed = Normalizer.normalize(word.toLowerCase(Locale.ROOT), Normalizer.Form.NFD);
                StringBuilder section = new StringBuilder(decomposed.length());
                for (int i = 0; i < decomposed.length();) {
                    int cp = decomposed.codePointAt(i);
                    i += Character.charCount(cp);
                    if (Character.getType(cp) == Character.NON_SPACING_MARK) continue;
                    if (punctuation(cp)) {
                        appendWord(section.toString(), tokens);
                        section.setLength(0);
                        appendWord(new String(Character.toChars(cp)), tokens);
                    } else {
                        section.appendCodePoint(cp);
                    }
                    if (tokens.size() >= MAX_SEQUENCE - 2) return;
                }
                appendWord(section.toString(), tokens);
            }
        }

        private void appendWord(String word, List<Integer> tokens) {
            if (word.isEmpty() || tokens.size() >= MAX_SEQUENCE - 2) return;
            int codepoints = word.codePointCount(0, word.length());
            if (codepoints > MAX_WORD_CODEPOINTS) {
                tokens.add(unk);
                return;
            }
            List<Integer> parts = new ArrayList<>();
            for (int first = 0; first < word.length();) {
                int last = word.length();
                Integer found = null;
                while (last > first) {
                    String piece = word.substring(first, last);
                    if (first != 0) piece = "##" + piece;
                    found = vocab.get(piece);
                    if (found != null) break;
                    last = word.offsetByCodePoints(last, -1);
                }
                if (found == null) {
                    tokens.add(unk);
                    return;
                }
                parts.add(found);
                first = last;
            }
            int room = MAX_SEQUENCE - 2 - tokens.size();
            tokens.addAll(parts.subList(0, Math.min(room, parts.size())));
        }

        private static boolean space(int cp) {
            return cp == ' ' || cp == '\t' || cp == '\n' || cp == '\r'
                    || Character.isSpaceChar(cp);
        }

        private static boolean control(int cp) {
            if (cp == '\t' || cp == '\n' || cp == '\r') return false;
            int t = Character.getType(cp);
            return t == Character.CONTROL || t == Character.FORMAT || t == Character.SURROGATE
                    || t == Character.PRIVATE_USE || t == Character.UNASSIGNED;
        }

        private static boolean punctuation(int cp) {
            if ((cp >= 33 && cp <= 47) || (cp >= 58 && cp <= 64)
                    || (cp >= 91 && cp <= 96) || (cp >= 123 && cp <= 126)) return true;
            switch (Character.getType(cp)) {
                case Character.CONNECTOR_PUNCTUATION:
                case Character.DASH_PUNCTUATION:
                case Character.START_PUNCTUATION:
                case Character.END_PUNCTUATION:
                case Character.INITIAL_QUOTE_PUNCTUATION:
                case Character.FINAL_QUOTE_PUNCTUATION:
                case Character.OTHER_PUNCTUATION:
                    return true;
                default:
                    return false;
            }
        }

        private static boolean cjk(int cp) {
            return (cp >= 0x4E00 && cp <= 0x9FFF) || (cp >= 0x3400 && cp <= 0x4DBF)
                    || (cp >= 0x20000 && cp <= 0x2A6DF) || (cp >= 0x2A700 && cp <= 0x2B73F)
                    || (cp >= 0x2B740 && cp <= 0x2B81F) || (cp >= 0x2B820 && cp <= 0x2CEAF)
                    || (cp >= 0xF900 && cp <= 0xFAFF) || (cp >= 0x2F800 && cp <= 0x2FA1F);
        }
    }
}
