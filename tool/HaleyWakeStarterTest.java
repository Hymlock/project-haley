package com.local.haley.agent;

import java.io.File;
import java.io.RandomAccessFile;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashSet;
import java.util.List;
import java.util.Random;
import java.util.Set;

/**
 * Runs the starter set and first head classes on the PC with a fake extractor, Kokoro and
 * negatives (the real ones come from the PC tool). Usage: java ... HaleyWakeStarterTest <empty folder>
 */
public final class HaleyWakeStarterTest {
    private static int passed;
    private static void check(boolean ok, String what) {
        if (!ok) throw new AssertionError(what);
        passed++;
    }

    static final int DIMS = 8, VERSION = 3;
    static final String WORD = "Hey Jarvis";

    /** Features are the first DIMS samples: the fake Kokoro puts its vector there. */
    static final class FakeExtractor implements HaleyWakeExtractor {
        int version = VERSION, calls;
        public int version() { return version; }
        public int dimensions() { return DIMS; }
        public float[] features(float[] audio, int length) {
            calls++;
            if (length < DIMS) return null;
            return Arrays.copyOf(audio, DIMS);
        }
    }

    static float[] base(String text) {
        Random r = new Random(HaleyWakeWord.sha256(HaleyWakeWord.normalize(text)).hashCode());
        float[] v = new float[DIMS];
        for (int j = 0; j < DIMS; j++) v[j] = (float) (r.nextGaussian() * 1.5);
        return v;
    }

    static float[] offset(long seed, double size) {
        Random r = new Random(seed);
        float[] v = new float[DIMS];
        for (int j = 0; j < DIMS; j++) v[j] = (float) (r.nextGaussian() * size);
        return v;
    }

    /** Ten voices; voice "bad" says the word wrong (far away) but its sound-alikes normally. */
    static final class FakeKokoro implements HaleyWakeKokoro {
        final List<String> voices = new ArrayList<>();
        int renders;
        String badVoice;
        FakeKokoro(int n) { for (int i = 0; i < n; i++) voices.add("v" + i); }
        public List<String> voices() { return voices; }
        public float[] render(String text, String voice, float speed) {
            renders++;
            float[] b = base(text), o = offset(voice.hashCode(), 0.3), n = offset((text + voice + speed).hashCode(), 0.1);
            boolean wrong = voice.equals(badVoice) && HaleyWakeWord.normalize(text).equals(HaleyWakeWord.normalize(WORD));
            float[] far = offset(99, 6.0);
            float[] audio = new float[1600];
            for (int j = 0; j < DIMS; j++) audio[j] = b[j] + o[j] + n[j] + (speed - 1f) * 0.2f + (wrong ? far[j] : 0f);
            return audio;
        }
    }

    static final class FakeNegatives implements HaleyWakeNegatives {
        final float[][] rows;
        final int[] sources;
        int version = VERSION;
        FakeNegatives(int n, int groups) {
            rows = new float[n][];
            sources = new int[n];
            Random r = new Random(7);
            for (int i = 0; i < n; i++) {
                rows[i] = new float[DIMS];
                for (int j = 0; j < DIMS; j++) rows[i][j] = (float) r.nextGaussian();
                sources[i] = i % groups;
            }
        }
        public int version() { return version; }
        public int dimensions() { return DIMS; }
        public int count() { return rows.length; }
        public float[] features(int i) { return rows[i]; }
        public int source(int i) { return sources[i]; }
    }

    static List<float[]> ownerAudio(int n, double spread) {
        List<float[]> out = new ArrayList<>();
        float[] b = base(WORD), me = offset(5, 0.2);
        for (int k = 0; k < n; k++) {
            float[] noise = offset(100 + k, spread), a = new float[1600];
            for (int j = 0; j < DIMS; j++) a[j] = b[j] + me[j] + noise[j];
            out.add(a);
        }
        return out;
    }

    static HaleyWakeDowntime.Conditions idle(boolean charging, int battery) {
        return new HaleyWakeDowntime.Conditions(false, false, false, false, false, charging, battery);
    }

    static HaleyWakeStore store(File root, String phrase) {
        return new HaleyWakeStore(root, "custom", HaleyWakeWord.id(phrase), new Object());
    }

    public static void main(String[] args) throws Exception {
        File work = new File(args[0]);
        alikes();
        plan();
        outliers();
        owner(new File(work, "owner"));
        render(new File(work, "render"));
        split(new File(work, "split"));
        train(new File(work, "train"));
        System.out.println("PASS " + passed + " checks");
    }

    static void alikes() {
        List<String> a = HaleyWakeSoundAlikes.of("Hey Jarvis");
        check(!a.isEmpty() && a.size() <= HaleyWakeSoundAlikes.CAP, "a few sound-alikes");
        check(!a.contains("hey jarvis"), "never the word itself");
        check(a.equals(HaleyWakeSoundAlikes.of("hey  JARVIS!")), "deterministic on the normalized word");
        for (String s : a) check(s.matches("[a-z ]+") && s.startsWith("hey "), "letters only, one sound changed in the last word: " + s);
        List<String> h = HaleyWakeSoundAlikes.of("Haley");
        check(h.contains("kaylee") || h.contains("bailey") || h.contains("dailey") || h.contains("paley"), "rhymes or onset changes of Haley: " + h);
        check(!h.contains("haley"), "Haley is not its own sound-alike");
        check(HaleyWakeSoundAlikes.of("!!").isEmpty(), "no letters, none");
    }

    static void plan() {
        List<HaleyWakeStarter.Item> p = HaleyWakeStarter.plan(WORD, 10);
        int pos = 0, neg = 0;
        Set<Integer> voices = new HashSet<>();
        for (int i = 0; i < p.size(); i++) {
            HaleyWakeStarter.Item it = p.get(i);
            check(it.index == i, "indexes in order");
            if (it.kind == HaleyWakeStarter.KOKORO) { pos++; check(it.text.equals("hey jarvis"), "the word"); }
            else { neg++; check(!it.text.equals("hey jarvis"), "alikes are not the word"); }
            check(it.speed >= HaleyWakeStarter.SLOW && it.speed <= HaleyWakeStarter.FAST, "speed in range");
            voices.add(it.voice);
        }
        check(pos == HaleyWakeStarter.POSITIVES, "a few hundred Kokoro takes: " + pos);
        check(neg > 0 && neg <= HaleyWakeStarter.ALIKES, "some sound-alikes: " + neg);
        check(voices.size() == 10, "every voice used");
        check(HaleyWakeStarter.plan(WORD, 1).size() > 0 && HaleyWakeStarter.plan(WORD, 1).stream().filter(x -> x.kind == HaleyWakeStarter.KOKORO).count() == HaleyWakeStarter.PER_VOICE_MAX,
                "one voice: capped takes");
        check(HaleyWakeStarter.plan(WORD, 10).size() == p.size(), "deterministic");
    }

    static List<float[]> around(float[] c, int n, double spread, long seed) {
        List<float[]> out = new ArrayList<>();
        for (int i = 0; i < n; i++) {
            float[] o = offset(seed + i, spread), x = new float[DIMS];
            for (int j = 0; j < DIMS; j++) x[j] = c[j] + o[j];
            out.add(x);
        }
        return out;
    }

    static void outliers() {
        float[] w = base(WORD), far = base("something else entirely");
        for (int j = 0; j < DIMS; j++) far[j] += 8;
        List<float[]> owner = around(w, 2, 0.1, 1);
        List<float[]> kokoro = around(w, 27, 0.3, 50);
        kokoro.addAll(around(far, 3, 0.3, 80));
        HaleyWakeStarter.Kept k = HaleyWakeStarter.dropOutliers(owner, kokoro);
        check(!k.ownerOdd && k.dropped == 3 && k.kept.size() == 27, "the mispronouncing takes are dropped: " + k.dropped);
        // Never below half: most Kokoro takes far from the owner keeps the nearest half.
        List<float[]> mostlyFar = around(w, 4, 0.3, 200);
        mostlyFar.addAll(around(far, 6, 0.3, 300));
        List<float[]> spread = new ArrayList<>();
        for (int i = 0; i < 10; i++) spread.addAll(around(base("v" + i), 1, 0.1, 400 + i));
        HaleyWakeStarter.Kept half = HaleyWakeStarter.dropOutliers(owner, spread);
        check(half.kept.size() >= 5, "never fewer than half: " + half.kept.size());
        HaleyWakeStarter.Kept mf = HaleyWakeStarter.dropOutliers(owner, mostlyFar);
        check(mf.kept.size() >= 5 && mf.kept.size() <= 10, "half floor holds: " + mf.kept.size());
        check(!HaleyWakeStarter.dropOutliers(owner, new ArrayList<>()).kept.iterator().hasNext(), "empty stays empty");
        // Odd owner takes: the Kokoro set is kept as it is.
        List<float[]> oddOwner = new ArrayList<>(around(w, 1, 0.1, 9));
        oddOwner.add(far);
        HaleyWakeStarter.Kept odd = HaleyWakeStarter.dropOutliers(oddOwner, kokoro);
        check(odd.ownerOdd && odd.dropped == 0 && odd.kept.size() == kokoro.size(), "odd owner takes: Kokoro kept as is");
        HaleyWakeStarter.Kept one = HaleyWakeStarter.dropOutliers(around(w, 1, 0.1, 9), kokoro);
        check(one.ownerOdd && one.dropped == 0, "one owner take is too few to judge: all kept");
    }

    static void owner(File root) throws Exception {
        HaleyWakeStore store = store(root, WORD);
        HaleyWakeStarter s = new HaleyWakeStarter(store, store.epoch(), new HaleyWakeBudget());
        FakeExtractor ex = new FakeExtractor();
        check(!s.ownerTakes(WORD, ownerAudio(2, 0.1), ex), "fewer than 3 takes refused");
        check(!s.ownerTakes(WORD, ownerAudio(6, 0.1), ex), "more than 5 takes refused");
        check(!s.ownerTakes("Computer", ownerAudio(3, 0.1), ex), "another word refused");
        List<float[]> bad = ownerAudio(3, 0.1);
        bad.set(1, new float[2]);
        check(!s.ownerTakes(WORD, bad, ex), "a take the extractor cannot read refuses all");
        check(s.ownerTakes(WORD, ownerAudio(4, 0.1), ex) && s.owner(VERSION, DIMS).size() == 4, "4 takes kept");
        check(s.ownerTakes(WORD, ownerAudio(3, 0.1), ex) && s.owner(VERSION, DIMS).size() == 3, "takes again replace the old ones");
        check(s.owner(VERSION + 1, DIMS).isEmpty(), "another feature version reads nothing");
        byte[] file = Files.readAllBytes(new File(store.data, HaleyWakeStarter.OWNER).toPath());
        check(file.length < 200, "features only, no audio: " + file.length + " bytes");
        HaleyWakeStore haley = new HaleyWakeStore(new File(root, "h"), "haley", "haley", new Object());
        check(!new HaleyWakeStarter(haley, haley.epoch(), new HaleyWakeBudget()).ownerTakes("Haley", ownerAudio(3, 0.1), ex),
                "Haley has no starter set");
        check(store.erase(HaleyWakeStore.Mode.ON, null) && s.owner(VERSION, DIMS).isEmpty(), "erased with the store");
        check(!s.ownerTakes(WORD, ownerAudio(3, 0.1), ex) && !new File(store.data, HaleyWakeStarter.OWNER).exists(),
                "an old epoch writes nothing after an erase");
    }

    static void render(File root) throws Exception {
        HaleyWakeStore store = store(root, WORD);
        HaleyWakeStarter s = new HaleyWakeStarter(store, store.epoch(), new HaleyWakeBudget());
        FakeExtractor ex = new FakeExtractor();
        FakeKokoro tts = new FakeKokoro(10);
        int total = HaleyWakeStarter.plan(WORD, 10).size();
        // Downtime ends after three slices: stopped, cursor saved, resumable.
        int[] polls = {0};
        HaleyWakeDowntime.Gate ending = () -> ++polls[0] > 3 ? new HaleyWakeDowntime.Conditions(true, true, false, false, false, true, 90) : idle(false, 80);
        HaleyWakeDowntime.Result r = HaleyWakeDowntime.run(s.renderJob(WORD, tts, ex, () -> false), ending, false, store, store.epoch());
        check(r == HaleyWakeDowntime.Result.STOPPED, "stops when downtime ends: " + r);
        check(tts.renders == 3 * HaleyWakeStarter.BATCH, "small batches: " + tts.renders);
        check(s.kokoro(VERSION, DIMS).isEmpty(), "not usable until every clip is rendered");
        // A wake or a reply: stops before the next clip.
        int[] asked = {0};
        HaleyWakeKokoro.Yield wakeAfterTwo = () -> ++asked[0] > 2;
        int before = tts.renders;
        r = HaleyWakeDowntime.run(s.renderJob(WORD, tts, ex, wakeAfterTwo), HaleyWakeStarter.yielding(() -> idle(false, 80), wakeAfterTwo),
                false, store, store.epoch());
        check(r == HaleyWakeDowntime.Result.STOPPED && tts.renders - before <= 2, "yields at once to a wake: " + (tts.renders - before));
        // A kill tears the last record: it is cut off and rendered again.
        File f = new File(store.data, HaleyWakeStarter.STARTER);
        try (RandomAccessFile raf = new RandomAccessFile(f, "rw")) { raf.setLength(raf.length() - 5); }
        // Runs to the end on battery above half (rendering is not the first-head rule).
        r = HaleyWakeDowntime.run(s.renderJob(WORD, tts, ex, () -> false), () -> idle(false, 60), false, store, store.epoch());
        check(r == HaleyWakeDowntime.Result.DONE, "finishes: " + r);
        List<HaleyWakeStarter.Clip> clips = s.kokoro(VERSION, DIMS);
        Set<Integer> items = new HashSet<>();
        for (HaleyWakeStarter.Clip c : clips) check(items.add(c.item), "each clip kept once");
        check(items.size() == total, "every planned clip kept: " + items.size() + "/" + total);
        check(tts.renders <= total + 3, "nothing rendered twice but the torn one: " + tts.renders);
        long expected = HaleyWakeStarter.headerBytes(HaleyWakeStarter.fingerprint(WORD, tts.voices, VERSION))
                + (long) total * HaleyWakeStarter.recordBytes(DIMS);
        check(f.length() == expected, "features only, fixed records, no audio: " + f.length());
        // Done is done.
        int done = tts.renders;
        r = HaleyWakeDowntime.run(s.renderJob(WORD, tts, ex, () -> false), () -> idle(false, 60), false, store, store.epoch());
        check(r == HaleyWakeDowntime.Result.DONE && tts.renders == done, "a finished set renders nothing more");
        // A new extractor version starts afresh (old features are never mixed in).
        ex.version = VERSION + 1;
        check(s.kokoro(VERSION + 1, DIMS).isEmpty(), "other version: nothing");
        r = HaleyWakeDowntime.run(s.renderJob(WORD, tts, ex, () -> false), () -> idle(true, 10), false, store, store.epoch());
        check(r == HaleyWakeDowntime.Result.DONE && s.kokoro(VERSION + 1, DIMS).size() == total && s.kokoro(VERSION, DIMS).isEmpty(),
                "re-rendered for the new extractor");
        // Not the active word, or Haley: refused.
        r = HaleyWakeDowntime.run(s.renderJob("Computer", tts, ex, () -> false), () -> idle(true, 90), false, store, store.epoch());
        check(r == HaleyWakeDowntime.Result.FAILED, "another word's phrase fails");
        // Paused: nothing is written; erased: nothing comes back.
        HaleyWakeStore other = store(new File(root, "b"), WORD);
        HaleyWakeStarter so = new HaleyWakeStarter(other, other.epoch(), new HaleyWakeBudget());
        int[] n = {0};
        HaleyWakeDowntime.Job eraseMidway = cursor -> {
            if (++n[0] == 2) other.erase(HaleyWakeStore.Mode.ON, null);
            return so.renderJob(WORD, tts, ex, () -> false).slice(cursor);
        };
        r = HaleyWakeDowntime.run(eraseMidway, () -> idle(true, 90), false, other, other.epoch());
        check(r == HaleyWakeDowntime.Result.ERASED && !other.data.exists(), "an erase mid-render leaves nothing: " + r);
    }

    /** A fully rendered starter set with owner takes, for the split and training tests. */
    static HaleyWakeStarter ready(File root, String badVoice, double ownerSpread) {
        HaleyWakeStore store = store(root, WORD);
        HaleyWakeStarter s = new HaleyWakeStarter(store, store.epoch(), new HaleyWakeBudget());
        FakeExtractor ex = new FakeExtractor();
        FakeKokoro tts = new FakeKokoro(10);
        tts.badVoice = badVoice;
        check(s.ownerTakes(WORD, ownerAudio(4, ownerSpread), ex), "owner takes");
        check(HaleyWakeDowntime.run(s.renderJob(WORD, tts, ex, () -> false), () -> idle(true, 90), false, store, store.epoch())
                == HaleyWakeDowntime.Result.DONE, "rendered");
        return s;
    }

    /** A training voice (not held out) to mispronounce the word, so the drop is seen in training. */
    static int badVoice() {
        Set<Integer> sealed = HaleyWakeStarter.sealedVoices(HaleyWakeWord.id(WORD), 10);
        for (int v = 0; v < 10; v++) if (!sealed.contains(v)) return v;
        throw new AssertionError("no training voice");
    }

    static void split(File root) throws Exception {
        int bad = badVoice();
        HaleyWakeStarter s = ready(new File(root, "a"), "v" + bad, 0.1);
        FakeNegatives neg = new FakeNegatives(500, 10);
        HaleyWakeStarter.Split sp = s.split(neg, VERSION, DIMS);
        check(sp != null, "split ready");
        check(sp.sealedOwner.size() == 1 && sp.trainOwner.size() == 3, "one owner take sealed");
        check(sp.sealedVoices.size() == 2, "whole voices held out (2 of 10): " + sp.sealedVoices);
        check(sp.sealedSources.size() == 2, "whole bundled sources held out (2 of 10)");
        check(!sp.sealedKokoro.isEmpty() && !sp.sealedAlike.isEmpty() && !sp.sealedBundled.isEmpty(), "sealed set has every kind");
        // Disjoint by voice and source: no sealed row appears in training.
        Set<String> train = new HashSet<>();
        for (float[] x : sp.trainKokoro) train.add(Arrays.toString(x));
        for (float[] x : sp.trainNegative) train.add(Arrays.toString(x));
        for (float[] x : sp.trainOwner) train.add(Arrays.toString(x));
        for (List<float[]> l : List.of(sp.sealedKokoro, sp.sealedAlike, sp.sealedBundled, sp.sealedOwner))
            for (float[] x : l) check(!train.contains(Arrays.toString(x)), "sealed never trains");
        check(sp.kokoroDropped == 30, "the mispronouncing voice's 30 takes are dropped: " + sp.kokoroDropped);
        check(sp.trainKokoro.size() + sp.sealedKokoro.size() == 270, "the rest kept");
        check(!sp.ownerOdd, "owner takes agree");
        check(!sp.sealedVoices.contains(bad) && sp.trainKokoro.size() == 210 && sp.sealedKokoro.size() == 60,
                "training keeps its 7 good voices, the sealed voices all of theirs");
        check(HaleyWakeStarter.sealedVoices("w-1", 10).equals(HaleyWakeStarter.sealedVoices("w-1", 10)), "same held-out voices every time");
        check(HaleyWakeStarter.sealedVoices("w-1", 1).isEmpty(), "one voice: none held out (owner take still sealed)");
        // Odd owner takes: nothing dropped.
        HaleyWakeStarter odd = ready(new File(root, "odd"), "v" + bad, 4.0);
        HaleyWakeStarter.Split os = odd.split(neg, VERSION, DIMS);
        check(os != null && os.ownerOdd && os.kokoroDropped == 0, "odd owner takes keep Kokoro as is");
        // Negatives from another extractor version are never mixed in.
        neg.version = VERSION + 1;
        check(s.split(neg, VERSION, DIMS) == null, "mismatched negatives refused");
    }

    static void train(File root) throws Exception {
        FakeNegatives neg = new FakeNegatives(500, 10);
        HaleyWakeStarter s = ready(new File(root, "a"), "v" + badVoice(), 0.1);
        HaleyWakeTrainer t = new HaleyWakeTrainer(s, neg, VERSION, DIMS);
        check(t.notReady() == null, "ready: " + t.notReady());
        // The first head waits for charging.
        check(t.trainFirstHead(() -> idle(false, 95)) == HaleyWakeDowntime.Result.STOPPED, "battery only: waits");
        check(!new File(s.store.data, HaleyWakeTrainer.STATE).exists() && HaleyWakeTrainer.challenger(s.store, s.epoch) == null, "nothing trained");
        // Interrupted twice (phone picked up), then finished.
        int[] polls = {0};
        HaleyWakeDowntime.Gate flaky = () -> {
            int p = ++polls[0];
            return p == 4 || p == 9 ? new HaleyWakeDowntime.Conditions(true, true, false, false, false, true, 90) : idle(true, 90);
        };
        HaleyWakeDowntime.Result r1 = new HaleyWakeTrainer(s, neg, VERSION, DIMS).trainFirstHead(flaky);
        check(r1 == HaleyWakeDowntime.Result.STOPPED && new File(s.store.data, HaleyWakeTrainer.STATE).isFile(), "stopped, step journalled");
        HaleyWakeDowntime.Result r2 = new HaleyWakeTrainer(s, neg, VERSION, DIMS).trainFirstHead(flaky);
        check(r2 == HaleyWakeDowntime.Result.STOPPED, "stopped again");
        HaleyWakeDowntime.Result r3 = new HaleyWakeTrainer(s, neg, VERSION, DIMS).trainFirstHead(() -> idle(true, 90));
        check(r3 == HaleyWakeDowntime.Result.DONE, "finished: " + r3);
        check(!new File(s.store.data, HaleyWakeTrainer.STATE).exists(), "state removed when done");
        HaleyWakeTrainer.Challenger c = HaleyWakeTrainer.challenger(s.store, s.epoch);
        check(c != null && c.pin.valid() && c.pin.detector.equals(HaleyWakePin.HEAD) && c.pin.wordId.equals(HaleyWakeWord.id(WORD)), "head pinned");
        check(c.champion.equals(HaleyWakePin.spotter(HaleyWakeWord.id(WORD))), "the spotter stays champion; the head is the challenger");
        check(c.record.contains("stage=challenger"), "shadow only");
        System.out.println("first head: " + c.record.replace('\n', ' '));
        check(new HaleyWakeTrainer(s, neg, VERSION, DIMS).notReady().equals("first head already trained"), "trained once");
        // Same head as an uninterrupted run.
        HaleyWakeStarter u = ready(new File(root, "b"), "v" + badVoice(), 0.1);
        check(new HaleyWakeTrainer(u, neg, VERSION, DIMS).trainFirstHead(() -> idle(true, 90)) == HaleyWakeDowntime.Result.DONE, "uninterrupted");
        HaleyWakeTrainer.Challenger cu = HaleyWakeTrainer.challenger(u.store, u.epoch);
        check(cu != null && cu.pin.modelHash.equals(c.pin.modelHash), "resumed training gives the identical head");
        // It learned the word: sealed numbers.
        int[] owner = c.sealed("sealedOwner"), kokoro = c.sealed("sealedKokoro"), alike = c.sealed("sealedAlike"), bundled = c.sealed("sealedBundled");
        check(owner != null && owner[0] == 1 && owner[1] == 1, "the sealed owner take wakes it: " + c.record);
        // The line allows no false wake on the training negatives (only improvements, owner Dec 13), so it sits high on these made-up rows.
        check(kokoro != null && kokoro[0] >= kokoro[1] * 0.5, "held-out voices wake it: " + c.record);
        check(alike != null && alike[0] <= alike[1] * 0.2, "sound-alikes mostly do not: " + c.record);
        check(bundled != null && bundled[0] <= Math.max(1, bundled[1] * 0.02), "bundled speech and noise do not: " + c.record);
        check(c.head.threshold >= 0.5f && c.head.threshold <= 0.99f, "line from the fixed list");
        // No pin, no use.
        File head = new File(s.store.data, HaleyWakeHead.FILE);
        byte[] good = Files.readAllBytes(head.toPath());
        check(HaleyWakeHead.load(s.store.data, new HaleyWakePin(HaleyWakePin.HEAD, c.pin.wordId, c.pin.modelHash, c.pin.threshold, VERSION + 1)) == null,
                "feature version mismatch refused");
        check(HaleyWakeHead.load(s.store.data, new HaleyWakePin(HaleyWakePin.HEAD, c.pin.wordId, c.pin.modelHash, 0.42f, VERSION)) == null,
                "threshold mismatch refused");
        byte[] tampered = good.clone();
        tampered[tampered.length - 9] ^= 1;
        Files.write(head.toPath(), tampered);
        check(HaleyWakeTrainer.challenger(s.store, s.epoch) == null, "a changed head file is never used");
        Files.write(head.toPath(), good);
        check(HaleyWakeTrainer.challenger(s.store, s.epoch) != null, "the pinned file is");
        check(HaleyWakeHead.parse(good) != null && Float.isNaN(c.head.score(new float[DIMS - 1])), "wrong size scores nothing");
        // Erase: the head goes with the store and training cannot bring it back.
        HaleyWakeStarter e = ready(new File(root, "c"), null, 0.1);
        int[] n = {0};
        HaleyWakeTrainer te = new HaleyWakeTrainer(e, neg, VERSION, DIMS);
        HaleyWakeDowntime.Gate eraseOnThird = () -> {
            if (++n[0] == 3) e.store.erase(HaleyWakeStore.Mode.ON, null);
            return idle(true, 90);
        };
        HaleyWakeDowntime.Result re = te.trainFirstHead(eraseOnThird);
        check(re == HaleyWakeDowntime.Result.ERASED && !e.store.data.exists(), "an erase mid-training leaves nothing: " + re);
        check(HaleyWakeTrainer.challenger(e.store, e.store.epoch()) == null, "no head after the erase");
        // Haley never gets a head.
        HaleyWakeStore haley = new HaleyWakeStore(new File(root, "h"), "haley", "haley", new Object());
        check(new HaleyWakeTrainer(new HaleyWakeStarter(haley, haley.epoch(), new HaleyWakeBudget()), neg, VERSION, DIMS).notReady()
                .equals("not a custom word"), "Haley keeps its full model");
    }
}
