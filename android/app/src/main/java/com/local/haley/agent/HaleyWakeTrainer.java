package com.local.haley.agent;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/**
 * Trains the active custom word's first head from its starter set, once, on the CPU, while
 * charging and idle (WAKE-LOOP-DESIGN Part 2 items 3 and 4; the first head waits for charging,
 * HaleyWakeDowntime). Full-batch gradient descent in short slices; the weights and the step are
 * journalled after every slice in the word's store, so a stop or a kill resumes exactly where
 * it was and gives the same head as an uninterrupted run. The finished head is kept with its
 * pin and its sealed-set numbers as the word's challenger: the spotter stays the champion and
 * the head runs only in the shadow until Step C promotes it. Plain Java.
 */
final class HaleyWakeTrainer {
    static final int ITERATIONS = 600, SLICE = 25;
    static final double RATE = 0.5, L2 = 1e-3, L2_SCORED = 0.1;
    /** One owner take weighs this many Kokoro takes (the owner's voice matters most). */
    static final double OWNER_WEIGHT = 10;
    /**
     * The line is the lowest of LINES that wakes on at most this share of the training negatives:
     * none. A head is only ever used when it is no worse than the spotter on false wakes (owner,
     * Dec 13), and the spotter was measured at 0 of 336 sound-alikes; at 1% the head was refused.
     */
    static final double MAX_FALSE = 0.0;
    static final float[] LINES = {0.5f, 0.55f, 0.6f, 0.65f, 0.7f, 0.75f, 0.8f, 0.85f, 0.9f, 0.95f, 0.97f, 0.99f};
    /** The step between the lines tried on a scored detector. */
    static final float SCORED_STEP = 0.01f;
    static final String STATE = "trainer.state", CHALLENGER = "head.challenger";
    private static final int MAGIC = 0x48575431; // "HWT1"

    /** Where the training rows come from; null when there is not enough to train on yet. */
    interface Rows { HaleyWakeStarter.Split split(); }

    final HaleyWakeStarter starter;
    final HaleyWakeNegatives negatives;
    final int featureVersion, dims;
    private final Rows rows;
    /** The kind of layer the head is for and the detector's own line (for the head's line; see head()). */
    int kind = HaleyWakeLayer.DETECTOR;
    float baseLine = Float.NaN;
    private Data data;

    HaleyWakeTrainer(HaleyWakeStarter starter, HaleyWakeNegatives negatives, int featureVersion, int dims) {
        this(starter, negatives, featureVersion, dims, null);
    }

    /**
     * A head for the store's word from [rows] ("Haley" included: its rows are the bundled set and
     * the owner's own use). With no [rows] it is a custom word's first head from its starter set.
     */
    HaleyWakeTrainer(HaleyWakeStarter starter, HaleyWakeNegatives negatives, int featureVersion, int dims, Rows rows) {
        this.starter = starter; this.negatives = negatives; this.featureVersion = featureVersion; this.dims = dims;
        this.rows = rows != null ? rows : () -> starter.split(negatives, featureVersion, dims);
        this.starterOnly = rows == null;
    }

    /** Null when the first head may be trained now (downtime aside); otherwise why not. */
    String notReady() {
        if (starter.store.wordId().isEmpty()) return "no wake word";
        if (challenger(starter.store, starter.epoch) != null) return "first head already trained";
        if (!starterOnly) return rows.split() == null ? "not enough examples yet" : null;
        if (HaleyWakeWord.isHaley(starter.store.wordId())) return "not a custom word";
        if (negatives == null || negatives.version() != featureVersion || negatives.dimensions() != dims) return "negatives do not match the extractor";
        if (starter.owner(featureVersion, dims).size() < HaleyWakeStarter.MIN_TAKES) return "owner takes missing";
        if (starter.kokoro(featureVersion, dims).isEmpty()) return "Kokoro set not finished";
        return starter.split(negatives, featureVersion, dims) == null ? "starter set not usable" : null;
    }

    private final boolean starterOnly;

    /** Trains the first head once, only while charging and idle; resumable. */
    HaleyWakeDowntime.Result trainFirstHead(HaleyWakeDowntime.Gate gate) { return train(gate, true); }

    /** Trains in downtime ([first]: a word's first head waits for charging); resumable from its journal. */
    HaleyWakeDowntime.Result train(HaleyWakeDowntime.Gate gate, boolean first) {
        if (notReady() != null) return HaleyWakeDowntime.Result.FAILED;
        return HaleyWakeDowntime.run(job(), gate, first, starter.store, starter.epoch);
    }

    /** Training data, standardized on the training rows; the sealed set is never looked at here. */
    static final class Data {
        final HaleyWakeStarter.Split split;
        final double[][] x;
        final double[] y, weight, mean, scale;
        final String fingerprint;
        /**
         * How hard the weights are held near zero. On a scored detector the extractor's weights
         * are held hard (L2_SCORED) and the detector's own score, the last feature, is left
         * free: the head then starts as that detector and moves away only as far as the examples carry it.
         */
        double l2 = L2;
        int free = -1;
        Data(HaleyWakeStarter.Split split, int dims) {
            this.split = split;
            List<float[]> rows = new ArrayList<>();
            List<Double> ys = new ArrayList<>(), ws = new ArrayList<>();
            double pos = split.trainOwner.size() * OWNER_WEIGHT + split.trainKokoro.size();
            double neg = split.trainNegative.size();
            for (float[] r : split.trainOwner) { rows.add(r); ys.add(1.0); ws.add(OWNER_WEIGHT / pos / 2); }
            for (float[] r : split.trainKokoro) { rows.add(r); ys.add(1.0); ws.add(1 / pos / 2); }
            for (float[] r : split.trainNegative) { rows.add(r); ys.add(0.0); ws.add(1 / neg / 2); }
            int n = rows.size();
            mean = new double[dims];
            scale = new double[dims];
            for (float[] r : rows) for (int j = 0; j < dims; j++) mean[j] += r[j] / (double) n;
            for (float[] r : rows) for (int j = 0; j < dims; j++) scale[j] += (r[j] - mean[j]) * (r[j] - mean[j]) / n;
            for (int j = 0; j < dims; j++) scale[j] = Math.max(1e-4, Math.sqrt(scale[j]));
            x = new double[n][dims];
            y = new double[n];
            weight = new double[n];
            long h = 1469598103934665603L;
            for (int i = 0; i < n; i++) {
                float[] r = rows.get(i);
                for (int j = 0; j < dims; j++) {
                    x[i][j] = (r[j] - mean[j]) / scale[j];
                    h = (h ^ Float.floatToIntBits(r[j])) * 1099511628211L;
                }
                y[i] = ys.get(i);
                weight[i] = ws.get(i);
                h = (h ^ (long) (y[i] * 7 + weight[i] * 1e9)) * 1099511628211L;
            }
            fingerprint = Long.toHexString(h) + "-" + n + "-" + dims;
        }
    }

    /** Where training stands: step and weights. */
    static final class State {
        int step;
        final double[] w;
        double b;
        State(int dims) { w = new double[dims]; }
    }

    HaleyWakeDowntime.Job job() {
        return cursor -> {
            if (data == null) {
                HaleyWakeStarter.Split split = rows.split();
                if (split == null) throw new IllegalStateException("starter set not ready");
                data = new Data(split, dims);
                if (kind != HaleyWakeLayer.DETECTOR) { data.l2 = L2_SCORED; data.free = dims - 1; }
            }
            final State[] st = {null};
            boolean read = starter.store.withData(starter.epoch, false, dir -> st[0] = readState(new File(dir, STATE), data.fingerprint, dims));
            if (!read) return stopped(cursor);
            State s = st[0];
            int until = Math.min(ITERATIONS, s.step + SLICE);
            while (s.step < until) { step(data, s); s.step++; }
            if (s.step < ITERATIONS) {
                byte[] b = stateBytes(s, data.fingerprint);
                boolean saved = starter.store.withData(starter.epoch, false, dir -> HaleyWakeStarter.writeDurably(new File(dir, STATE), b));
                return saved ? s.step : stopped(cursor);
            }
            HaleyWakeHead head = head(data, s, dims, featureVersion, kind, baseLine);
            String record = record(head, starter.store.wordId(), data.split);
            byte[] hb = head.bytes();
            boolean kept = starter.store.withData(starter.epoch, false, dir -> {
                if (!starter.budget.fits(HaleyWakeBudget.used(dir.getParentFile()), hb.length + record.length())) throw new IOException("over budget");
                HaleyWakeStarter.writeDurably(new File(dir, HaleyWakeHead.FILE), hb);
                HaleyWakeFiles.writeDurably(new File(dir, CHALLENGER), record);
                File state = new File(dir, STATE);
                if (state.exists() && !state.delete()) throw new IOException("state kept");
            });
            return kept ? -1 : stopped(cursor);
        };
    }

    private long stopped(long cursor) throws IOException {
        if (starter.store.epoch() != starter.epoch || starter.store.mode() != HaleyWakeStore.Mode.ON) return Math.max(0, cursor);
        throw new IOException("trainer write failed");
    }

    /** One full-batch step of class-balanced, L2-regularized logistic regression. */
    static void step(Data d, State s) {
        int dims = s.w.length;
        double[] g = new double[dims];
        double gb = 0;
        for (int i = 0; i < d.x.length; i++) {
            double z = s.b;
            for (int j = 0; j < dims; j++) z += s.w[j] * d.x[i][j];
            double p = 1 / (1 + Math.exp(-z));
            double e = d.weight[i] * (p - d.y[i]);
            for (int j = 0; j < dims; j++) g[j] += e * d.x[i][j];
            gb += e;
        }
        for (int j = 0; j < dims; j++) s.w[j] -= RATE * (g[j] + (j == d.free ? 0 : d.l2) * s.w[j]);
        s.b -= RATE * gb;
    }

    /** The finished head for a custom word: its line the lowest of LINES that keeps training false wakes at or under MAX_FALSE. */
    static HaleyWakeHead head(Data d, State s, int dims, int featureVersion) { return head(d, s, dims, featureVersion, HaleyWakeLayer.DETECTOR, Float.NaN); }

    /**
     * The finished head and its line. A custom word's head: the lowest line that keeps training
     * false wakes at or under MAX_FALSE. On a scored detector (whose score is the last feature,
     * HaleyWakeLayer.with) the layer is one-sided and its line is set so that it does no harm
     * on the training rows: a rescue layer takes the lowest line at which it adds no wake on
     * any training row that was not the word; a layer that holds back takes the highest line
     * at which it still lets every training wake of the word through. Whether the result is
     * really better is not decided here: the held-out check and the shadow decide that.
     */
    static HaleyWakeHead head(Data d, State s, int dims, int featureVersion, int kind, float baseLine) {
        float[] mean = new float[dims], scale = new float[dims], w = new float[dims];
        for (int j = 0; j < dims; j++) { mean[j] = (float) d.mean[j]; scale[j] = (float) d.scale[j]; w[j] = (float) s.w[j]; }
        if (kind == HaleyWakeLayer.DETECTOR) {
            float line = LINES[LINES.length - 1];
            for (float candidate : LINES) {
                HaleyWakeHead trial = new HaleyWakeHead(featureVersion, mean, scale, w, (float) s.b, candidate);
                if (caught(trial, d.split.trainNegative) <= MAX_FALSE * d.split.trainNegative.size()) { line = candidate; break; }
            }
            return new HaleyWakeHead(featureVersion, mean, scale, w, (float) s.b, line);
        }
        List<float[]> positives = new ArrayList<>(d.split.trainOwner);
        positives.addAll(d.split.trainKokoro);
        float cut = HaleyWakeLayer.logit(baseLine);
        if (kind == HaleyWakeLayer.RESCUE) {
            // The lowest line at which it takes no training row that was not the word.
            float line = 1f;
            for (float candidate = 1 - SCORED_STEP; candidate > SCORED_STEP / 2; candidate -= SCORED_STEP) {
                candidate = Math.round(candidate * 100) / 100f;
                HaleyWakeHead trial = new HaleyWakeHead(featureVersion, mean, scale, w, (float) s.b, candidate);
                boolean clean = true;
                for (float[] r : d.split.trainNegative) if (r[dims - 1] <= cut && trial.wakes(r)) { clean = false; break; }
                if (!clean) break;
                line = candidate;
            }
            return new HaleyWakeHead(featureVersion, mean, scale, w, (float) s.b, line);
        }
        // Holding back: the highest line at which it still lets every training wake of the word through.
        float line = 1e-6f;
        for (float candidate = SCORED_STEP; candidate < 1 - SCORED_STEP / 2; candidate += SCORED_STEP) {
            candidate = Math.round(candidate * 100) / 100f;
            HaleyWakeHead trial = new HaleyWakeHead(featureVersion, mean, scale, w, (float) s.b, candidate);
            boolean whole = true;
            for (float[] r : positives) if (r[dims - 1] > cut && !trial.wakes(r)) { whole = false; break; }
            if (!whole) break;
            line = candidate;
        }
        return new HaleyWakeHead(featureVersion, mean, scale, w, (float) s.b, line);
    }

    /** The challenger record: the pin, then the sealed-set numbers (counts only). */
    static String record(HaleyWakeHead head, String wordId, HaleyWakeStarter.Split split) {
        HaleyWakePin pin = head.pin(wordId);
        return "detector=" + pin.detector + "\nword=" + pin.wordId + "\nhash=" + pin.modelHash
                + "\nthreshold=" + Integer.toHexString(Float.floatToIntBits(pin.threshold)) + "\nfeature=" + pin.featureVersion
                + "\nstage=challenger\nsealedOwner=" + caught(head, split.sealedOwner) + "/" + split.sealedOwner.size()
                + "\nsealedKokoro=" + caught(head, split.sealedKokoro) + "/" + split.sealedKokoro.size()
                + "\nsealedAlike=" + caught(head, split.sealedAlike) + "/" + split.sealedAlike.size()
                + "\nsealedBundled=" + caught(head, split.sealedBundled) + "/" + split.sealedBundled.size()
                + "\nkokoroDropped=" + split.kokoroDropped + "\nownerOdd=" + split.ownerOdd + "\n";
    }

    static int caught(HaleyWakeHead head, List<float[]> rows) {
        int n = 0;
        for (float[] r : rows) if (head.wakes(r)) n++;
        return n;
    }

    /** The word's head as challenger to its spotter champion, with its sealed numbers. */
    static final class Challenger {
        final HaleyWakePin pin, champion;
        final HaleyWakeHead head;
        final String record;
        Challenger(HaleyWakePin pin, HaleyWakeHead head, String record) {
            this.pin = pin; this.head = head; this.record = record; this.champion = HaleyWakePin.spotter(pin.wordId);
        }
        /** One sealed number, e.g. "sealedOwner" -> {caught, total}; null when absent. */
        int[] sealed(String key) {
            for (String line : record.split("\n")) {
                if (!line.startsWith(key + "=")) continue;
                String[] p = line.substring(key.length() + 1).split("/");
                try { return new int[] {Integer.parseInt(p[0]), Integer.parseInt(p[1])}; }
                catch (RuntimeException bad) { return null; }
            }
            return null;
        }
    }

    /** The trained head kept for [store]'s word in [epoch] when it matches its pin; null otherwise. */
    static Challenger challenger(HaleyWakeStore store, long epoch) {
        final Challenger[] out = {null};
        store.withData(epoch, true, dir -> {
            String text = HaleyWakeFiles.read(new File(dir, CHALLENGER));
            if (text == null) return;
            String detector = null, word = null, hash = null, threshold = null, feature = null;
            for (String line : text.split("\n")) {
                int eq = line.indexOf('=');
                if (eq < 0) continue;
                String k = line.substring(0, eq), v = line.substring(eq + 1);
                switch (k) {
                    case "detector": detector = v; break;
                    case "word": word = v; break;
                    case "hash": hash = v; break;
                    case "threshold": threshold = v; break;
                    case "feature": feature = v; break;
                    default: break;
                }
            }
            if (word == null || !word.equals(store.wordId()) || threshold == null || feature == null) return;
            HaleyWakePin pin;
            try {
                pin = new HaleyWakePin(detector, word, hash, Float.intBitsToFloat((int) Long.parseLong(threshold, 16)),
                        Integer.parseInt(feature));
            } catch (NumberFormatException bad) {
                return;
            }
            HaleyWakeHead head = HaleyWakeHead.load(dir, pin);
            if (head != null) out[0] = new Challenger(pin, head, text);
        });
        return out[0];
    }

    static State readState(File f, String fingerprint, int dims) {
        State fresh = new State(dims);
        if (!f.isFile()) return fresh;
        try (DataInputStream in = new DataInputStream(new ByteArrayInputStream(Files.readAllBytes(f.toPath())))) {
            if (in.readInt() != MAGIC || !in.readUTF().equals(fingerprint) || in.readInt() != dims) return fresh;
            State s = new State(dims);
            s.step = in.readInt();
            for (int j = 0; j < dims; j++) s.w[j] = in.readDouble();
            s.b = in.readDouble();
            if (s.step < 0 || s.step > ITERATIONS) return fresh;
            return s;
        } catch (IOException unreadable) {
            return fresh;
        }
    }

    static byte[] stateBytes(State s, String fingerprint) throws IOException {
        ByteArrayOutputStream b = new ByteArrayOutputStream();
        DataOutputStream out = new DataOutputStream(b);
        out.writeInt(MAGIC); out.writeUTF(fingerprint); out.writeInt(s.w.length); out.writeInt(s.step);
        for (double v : s.w) out.writeDouble(v);
        out.writeDouble(s.b);
        out.flush();
        return b.toByteArray();
    }

    /** For the record: "a/b" as a share, e.g. 0.75. */
    static String share(int[] caughtTotal) {
        return caughtTotal == null || caughtTotal[1] == 0 ? "none" : String.format(Locale.ROOT, "%.2f", caughtTotal[0] / (double) caughtTotal[1]);
    }
}
