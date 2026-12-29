package com.local.haley.agent;

import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.EOFException;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.RandomAccessFile;
import java.io.BufferedInputStream;
import java.nio.file.AtomicMoveNotSupportedException;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Comparator;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

/**
 * The starter set of a new custom wake word (WAKE-LOOP-DESIGN Part 2 item 3):
 * the owner's 3 to 5 takes, Kokoro saying the word a few hundred times in its voices and speeds
 * plus a few sound-alikes, and the bundled negative features. Only features are kept (no audio,
 * no words; the phrase is passed in at run time and only its ID is stored). Kokoro renders
 * silently in small resumable batches that stop at once for a wake or a reply. Everything lives
 * in the word's own store under its erase epoch, so Off, Reset or a word change removes it and
 * nothing comes back. Starter sets are for custom words only: "Haley" keeps its full model.
 * Plain Java, so it is tested on the PC.
 */
final class HaleyWakeStarter {
    static final int MIN_TAKES = 3, MAX_TAKES = 5;
    /** Kokoro takes of the word, spread over its voices and speeds. */
    static final int POSITIVES = 300, PER_VOICE_MAX = 40;
    /** Kokoro sound-alikes she should ignore, at most. */
    static final int ALIKES = 160;
    /** Clips rendered per slice before the runner checks downtime again. */
    static final int BATCH = 8;
    static final float SLOW = 0.8f, FAST = 1.25f;
    static final int PLAN_VERSION = 1;
    static final String STARTER = "starter.bin", OWNER = "owner.bin";
    /** Record kinds. */
    static final int OWNER_TAKE = 0, KOKORO = 1, ALIKE = 2, SKIPPED = 3;
    /** A held-out Kokoro voice for every this many voices (at least one when there are two or more). */
    static final int SEAL_EVERY = 5;
    /** Owner takes that disagree with each other more than this times Kokoro's spread are "odd". */
    static final double ODD = 2.0;
    /** A Kokoro take this many Kokoro spreads beyond the median distance from the owner is dropped. */
    static final double LIMIT = 3.0;
    private static final int MAGIC = 0x48575331; // "HWS1"

    /** One clip to render. */
    static final class Item {
        final int index, kind, voice;
        final String text;
        final float speed;
        Item(int index, int kind, int voice, String text, float speed) {
            this.index = index; this.kind = kind; this.voice = voice; this.text = text; this.speed = speed;
        }
    }

    /** One stored clip's features. */
    static final class Clip {
        final int kind, voice, item;
        /** What the checker (the frozen spotter copy) said of this clip when it was made: 0 not asked, else HaleyWakeWatcher.CHECKER_*. */
        final int check;
        final float[] x;
        Clip(int kind, int voice, int item, float[] x) {
            this.kind = kind & 0x0f; this.check = (kind >> 4) & 0x03; this.voice = voice; this.item = item; this.x = x;
        }
    }

    /**
     * When set, every clip is also put to the checker before its audio is dropped, so the word's
     * first head can be compared with the spotter on the same held-out clips.
     */
    HaleyWakeChecker checker;

    private int checked(float[] audio) {
        HaleyWakeChecker c = checker;
        if (c == null || audio == null) return 0;
        try {
            int r = c.check(audio, audio.length);
            return r == HaleyWakeWatcher.CHECKER_AGREE || r == HaleyWakeWatcher.CHECKER_NO ? r << 4 : 0;
        } catch (RuntimeException failed) {
            return 0;
        }
    }

    final HaleyWakeStore store;
    final long epoch;
    final HaleyWakeBudget budget;

    HaleyWakeStarter(HaleyWakeStore store, long epoch, HaleyWakeBudget budget) {
        this.store = store; this.epoch = epoch; this.budget = budget;
    }

    /** True when [phrase] is the store's custom word (never "Haley"). */
    boolean isWord(String phrase) {
        String id = HaleyWakeWord.id(phrase);
        return !id.isEmpty() && !HaleyWakeWord.isHaley(id) && id.equals(store.wordId());
    }

    /** What Kokoro renders for [phrase] with [voices] voices: the word first, then sound-alikes. Deterministic. */
    static List<Item> plan(String phrase, int voices) {
        List<Item> out = new ArrayList<>();
        String word = HaleyWakeWord.normalize(phrase);
        if (word.isEmpty() || voices <= 0) return out;
        int perVoice = Math.max(1, Math.min(PER_VOICE_MAX, (POSITIVES + voices - 1) / voices));
        for (int v = 0; v < voices; v++) {
            for (int k = 0; k < perVoice; k++) {
                float speed = perVoice == 1 ? 1f : SLOW + (FAST - SLOW) * k / (perVoice - 1);
                out.add(new Item(out.size(), KOKORO, v, word, speed));
            }
        }
        List<String> alikes = HaleyWakeSoundAlikes.of(word);
        int perVoiceAlikes = Math.max(1, ALIKES / voices);
        for (int v = 0; v < voices; v++) {
            for (int a = 0; a < alikes.size() && a < perVoiceAlikes; a++) {
                out.add(new Item(out.size(), ALIKE, v, alikes.get(a), 1f));
            }
        }
        return out;
    }

    /** Identifies a plan without holding the phrase: a new word, voice list or extractor starts afresh. */
    static String fingerprint(String phrase, List<String> voices, int featureVersion) {
        return HaleyWakeWord.sha256(PLAN_VERSION + "|" + HaleyWakeWord.normalize(phrase) + "|" + String.join(",", voices)
                + "|" + featureVersion).substring(0, 16);
    }

    // ---- The owner's takes ----

    /**
     * Keeps the owner's 3 to 5 takes of the word (features only; the audio is dropped here),
     * replacing any earlier takes. False when the word, the count or any take is not usable.
     */
    boolean ownerTakes(String phrase, List<float[]> takes, HaleyWakeExtractor extractor) {
        if (!isWord(phrase) || takes == null || takes.size() < MIN_TAKES || takes.size() > MAX_TAKES) return false;
        int dims = extractor.dimensions();
        List<float[]> xs = new ArrayList<>();
        List<Integer> checks = new ArrayList<>();
        for (float[] audio : takes) {
            float[] x = audio == null ? null : extractor.features(audio, audio.length);
            if (!valid(x, dims)) return false;
            xs.add(x.clone());
            checks.add(checked(audio));
        }
        try {
            ByteArrayOutputStream bytes = new ByteArrayOutputStream();
            DataOutputStream out = new DataOutputStream(bytes);
            header(out, extractor.version(), dims, xs.size(), 0, "owner");
            for (int i = 0; i < xs.size(); i++) record(out, OWNER_TAKE | checks.get(i), -1, i, xs.get(i));
            out.flush();
            byte[] b = bytes.toByteArray();
            return store.withData(epoch, false, data -> {
                if (!budget.fits(HaleyWakeBudget.used(data.getParentFile()), b.length)) throw new IOException("over budget");
                writeDurably(new File(data, OWNER), b);
            });
        } catch (IOException impossible) {
            return false;
        }
    }

    // ---- Kokoro, silently, in resumable batches ----

    /**
     * The rendering job for HaleyWakeDowntime.run (not the first-head charging rule). Each slice
     * renders up to BATCH clips not yet kept, asking [yield] before each one; the cursor is the
     * count kept, and the file itself says what is done, so a kill or a stop loses at most the
     * clip in hand. Returns -1 when every planned clip is kept.
     */
    HaleyWakeDowntime.Job renderJob(String phrase, HaleyWakeKokoro kokoro, HaleyWakeExtractor extractor, HaleyWakeKokoro.Yield yield) {
        return cursor -> {
            if (!isWord(phrase)) throw new IllegalStateException("not the active custom word");
            List<String> voices = kokoro.voices();
            if (voices == null || voices.isEmpty()) throw new IllegalStateException("no Kokoro voices");
            List<Item> plan = plan(phrase, voices.size());
            int dims = extractor.dimensions(), version = extractor.version();
            String fp = fingerprint(phrase, voices, version);
            Set<Integer> done = new HashSet<>();
            boolean opened = store.withData(epoch, false, data -> {
                File f = new File(data, STARTER);
                Header h = readHeader(f);
                if (h == null || h.version != version || h.dims != dims || h.total != plan.size()
                        || h.voices != voices.size() || !h.fingerprint.equals(fp)) {
                    ByteArrayOutputStream bytes = new ByteArrayOutputStream();
                    DataOutputStream out = new DataOutputStream(bytes);
                    header(out, version, dims, plan.size(), voices.size(), fp);
                    out.flush();
                    writeDurably(f, bytes.toByteArray());
                }
                List<Clip> clips = readClips(f, dims);
                for (Clip c : clips) done.add(c.item);
                // A record a kill cut short is cut off, so the next one lands on a record boundary.
                long whole = headerBytes(fp) + (long) clips.size() * recordBytes(dims);
                if (f.length() != whole) {
                    try (RandomAccessFile r = new RandomAccessFile(f, "rw")) {
                        r.setLength(whole);
                        r.getFD().sync();
                    }
                }
            });
            if (!opened) return stopped(done.size());
            int rendered = 0;
            for (Item it : plan) {
                if (done.contains(it.index)) continue;
                if (rendered == BATCH || yield.now()) return done.size();
                float[] audio = kokoro.render(it.text, voices.get(it.voice), it.speed);
                float[] x = audio == null ? null : extractor.features(audio, audio.length);
                boolean good = valid(x, dims);
                ByteArrayOutputStream bytes = new ByteArrayOutputStream();
                DataOutputStream out = new DataOutputStream(bytes);
                record(out, good ? it.kind | checked(audio) : SKIPPED, it.voice, it.index, good ? x : new float[dims]);
                out.flush();
                byte[] b = bytes.toByteArray();
                boolean kept = store.withData(epoch, false, data -> {
                    if (!budget.fits(HaleyWakeBudget.used(data.getParentFile()), b.length)) throw new IOException("over budget");
                    append(new File(data, STARTER), b);
                });
                if (!kept) return stopped(done.size());
                done.add(it.index);
                rendered++;
            }
            return done.size() == plan.size() ? -1 : done.size();
        };
    }

    /** The store stopped the write (paused, erased): hand back to the runner, which sees why. A failed write is an error. */
    private long stopped(int count) throws IOException {
        if (store.epoch() != epoch || store.mode() != HaleyWakeStore.Mode.ON) return count;
        throw new IOException("starter write failed");
    }

    /** [gate] with a wake or a reply counted as the wake panel being open, so the runner stops at once. */
    static HaleyWakeDowntime.Gate yielding(HaleyWakeDowntime.Gate gate, HaleyWakeKokoro.Yield yield) {
        return () -> {
            HaleyWakeDowntime.Conditions c = gate.now();
            if (c == null || !yield.now()) return c;
            return new HaleyWakeDowntime.Conditions(c.screenOn, c.inUse, true, c.longJob, c.slotBusy, c.charging, c.battery);
        };
    }

    // ---- Reading back ----

    /** The owner's kept takes for [featureVersion], or an empty list. */
    List<Clip> owner(int featureVersion, int dims) { return read(OWNER, featureVersion, dims, false); }

    /** Kokoro's kept clips (takes and sound-alikes, skipped ones left out), only once all are rendered. */
    List<Clip> kokoro(int featureVersion, int dims) { return read(STARTER, featureVersion, dims, true); }

    /** Kokoro voices in the kept plan, or 0. */
    int voices(int featureVersion, int dims) {
        final int[] v = {0};
        store.withData(epoch, true, data -> {
            Header h = readHeader(new File(data, STARTER));
            if (h != null && h.version == featureVersion && h.dims == dims) v[0] = h.voices;
        });
        return v[0];
    }

    private List<Clip> read(String name, int featureVersion, int dims, boolean complete) {
        List<Clip> out = new ArrayList<>();
        store.withData(epoch, true, data -> {
            File f = new File(data, name);
            Header h = readHeader(f);
            if (h == null || h.version != featureVersion || h.dims != dims) return;
            List<Clip> clips = readClips(f, dims);
            Set<Integer> items = new HashSet<>();
            List<Clip> kept = new ArrayList<>();
            for (Clip c : clips) if (items.add(c.item) && c.kind != SKIPPED) kept.add(c);
            if (complete && items.size() != h.total) return;
            if (!complete && kept.size() != h.total) return;
            out.addAll(kept);
        });
        return out;
    }

    // ---- The split: sealed test set apart before anything is mixed ----

    /** What the first head trains on and the word's sealed test set. Sources never cross. */
    static final class Split {
        final List<float[]> trainOwner = new ArrayList<>(), trainKokoro = new ArrayList<>(), trainNegative = new ArrayList<>();
        final List<float[]> sealedOwner = new ArrayList<>(), sealedKokoro = new ArrayList<>();
        final List<float[]> sealedAlike = new ArrayList<>(), sealedBundled = new ArrayList<>();
        final Set<Integer> sealedVoices = new HashSet<>(), sealedSources = new HashSet<>();
        /** Sealed rows the checker was asked about when they were made: true when it took them as the word. */
        final java.util.Map<float[], Boolean> spotted = new java.util.IdentityHashMap<>();
        int kokoroDropped;
        boolean ownerOdd;
    }

    /**
     * Splits by voice and source before mixing: one owner take and whole held-out Kokoro voices
     * (with their sound-alikes) and whole held-out bundled sources form the sealed set; the rest
     * trains. Kokoro takes far from the owner's are dropped (never below half, and
     * none when the owner's takes are odd themselves). Null when the starter set is not ready or
     * the negatives do not match the extractor.
     */
    Split split(HaleyWakeNegatives negatives, int featureVersion, int dims) {
        if (negatives == null || negatives.version() != featureVersion || negatives.dimensions() != dims || negatives.count() == 0) return null;
        List<Clip> owner = owner(featureVersion, dims), kokoro = kokoro(featureVersion, dims);
        int voices = voices(featureVersion, dims);
        if (owner.size() < MIN_TAKES || kokoro.isEmpty() || voices == 0) return null;
        Split s = new Split();
        s.sealedVoices.addAll(sealedVoices(store.wordId(), voices));
        for (int i = 0; i < owner.size(); i++) (i == owner.size() - 1 ? s.sealedOwner : s.trainOwner).add(owner.get(i).x);
        for (Clip c : owner) if (c.check != 0) s.spotted.put(c.x, c.check == HaleyWakeWatcher.CHECKER_AGREE);
        for (Clip c : kokoro) if (c.check != 0) s.spotted.put(c.x, c.check == HaleyWakeWatcher.CHECKER_AGREE);
        List<float[]> trainK = new ArrayList<>(), sealedK = new ArrayList<>();
        for (Clip c : kokoro) {
            boolean sealed = s.sealedVoices.contains(c.voice);
            if (c.kind == KOKORO) (sealed ? sealedK : trainK).add(c.x);
            else if (c.kind == ALIKE) (sealed ? s.sealedAlike : s.trainNegative).add(c.x);
        }
        Kept kt = dropOutliers(s.trainOwner, trainK), ks = dropOutliers(s.trainOwner, sealedK);
        s.trainKokoro.addAll(kt.kept);
        s.sealedKokoro.addAll(ks.kept);
        s.kokoroDropped = kt.dropped + ks.dropped;
        s.ownerOdd = kt.ownerOdd;
        Set<Integer> sources = new HashSet<>();
        for (int i = 0; i < negatives.count(); i++) sources.add(negatives.source(i));
        s.sealedSources.addAll(sealedSources(sources));
        for (int i = 0; i < negatives.count(); i++) {
            float[] x = negatives.features(i);
            if (!valid(x, dims)) continue;
            (s.sealedSources.contains(negatives.source(i)) ? s.sealedBundled : s.trainNegative).add(x.clone());
        }
        if (s.trainNegative.isEmpty() || s.trainOwner.size() + s.trainKokoro.size() == 0) return null;
        return s;
    }

    /** Held-out Kokoro voices for [wordId]: about one in SEAL_EVERY, at least one when there are two or more. */
    static Set<Integer> sealedVoices(String wordId, int voices) {
        Set<Integer> out = new HashSet<>();
        if (voices < 2) return out;
        int k = Math.max(1, Math.round(voices / (float) SEAL_EVERY));
        Integer[] order = new Integer[voices];
        for (int i = 0; i < voices; i++) order[i] = i;
        Arrays.sort(order, Comparator.comparing((Integer i) -> HaleyWakeWord.sha256(wordId + "|voice|" + i)));
        for (int i = 0; i < k; i++) out.add(order[i]);
        return out;
    }

    /** Held-out bundled sources: about one in SEAL_EVERY, at least one when there are two or more. */
    static Set<Integer> sealedSources(Set<Integer> sources) {
        Set<Integer> out = new HashSet<>();
        if (sources.size() < 2) return out;
        List<Integer> sorted = new ArrayList<>(sources);
        sorted.sort(Comparator.comparing((Integer i) -> HaleyWakeWord.sha256("source|" + i)));
        int k = Math.max(1, Math.round(sources.size() / (float) SEAL_EVERY));
        for (int i = 0; i < k; i++) out.add(sorted.get(i));
        return out;
    }

    // ---- The Kokoro outlier rule ----

    static final class Kept {
        final List<float[]> kept;
        final int dropped;
        final boolean ownerOdd;
        Kept(List<float[]> kept, int dropped, boolean ownerOdd) { this.kept = kept; this.dropped = dropped; this.ownerOdd = ownerOdd; }
    }

    /**
     * Drops Kokoro takes whose features sit far from the owner's takes (a mispronounced custom
     * spelling): farther than the median distance plus LIMIT times Kokoro's own spread. Never
     * keeps fewer than half (the nearest half then), and keeps all when the owner's takes are
     * odd themselves (fewer than two, or spread more than ODD times Kokoro's spread).
     */
    static Kept dropOutliers(List<float[]> owner, List<float[]> kokoro) {
        int n = kokoro.size();
        if (n == 0) return new Kept(new ArrayList<>(), 0, owner.size() < 2);
        if (owner.size() < 2) return new Kept(new ArrayList<>(kokoro), 0, true);
        int dims = kokoro.get(0).length;
        double[] mean = new double[dims], scale = new double[dims];
        List<float[]> all = new ArrayList<>(owner);
        all.addAll(kokoro);
        for (float[] x : all) for (int j = 0; j < dims; j++) mean[j] += x[j] / (double) all.size();
        for (float[] x : all) for (int j = 0; j < dims; j++) scale[j] += (x[j] - mean[j]) * (x[j] - mean[j]) / all.size();
        for (int j = 0; j < dims; j++) scale[j] = Math.max(1e-6, Math.sqrt(scale[j]));
        double[] oc = centroid(owner, mean, scale), kc = centroid(kokoro, mean, scale);
        double ownerRadius = 0;
        for (float[] x : owner) ownerRadius = Math.max(ownerRadius, distance(x, oc, mean, scale));
        double[] own = new double[n], spread = new double[n];
        for (int i = 0; i < n; i++) {
            own[i] = distance(kokoro.get(i), oc, mean, scale);
            spread[i] = distance(kokoro.get(i), kc, mean, scale);
        }
        double kokoroSpread = Math.max(1e-6, median(spread));
        if (ownerRadius > ODD * kokoroSpread) return new Kept(new ArrayList<>(kokoro), 0, true);
        double limit = median(own) + LIMIT * kokoroSpread;
        boolean[] keep = new boolean[n];
        int kept = 0;
        for (int i = 0; i < n; i++) if (own[i] <= limit) { keep[i] = true; kept++; }
        int floor = (n + 1) / 2;
        if (kept < floor) {
            Integer[] order = new Integer[n];
            for (int i = 0; i < n; i++) order[i] = i;
            Arrays.sort(order, Comparator.comparingDouble((Integer i) -> own[i]).thenComparingInt(i -> i));
            Arrays.fill(keep, false);
            for (int i = 0; i < floor; i++) keep[order[i]] = true;
            kept = floor;
        }
        List<float[]> out = new ArrayList<>();
        for (int i = 0; i < n; i++) if (keep[i]) out.add(kokoro.get(i));
        return new Kept(out, n - kept, false);
    }

    private static double[] centroid(List<float[]> xs, double[] mean, double[] scale) {
        double[] c = new double[mean.length];
        for (float[] x : xs) for (int j = 0; j < c.length; j++) c[j] += (x[j] - mean[j]) / scale[j] / xs.size();
        return c;
    }

    private static double distance(float[] x, double[] c, double[] mean, double[] scale) {
        double sum = 0;
        for (int j = 0; j < c.length; j++) {
            double d = (x[j] - mean[j]) / scale[j] - c[j];
            sum += d * d;
        }
        return Math.sqrt(sum);
    }

    private static double median(double[] v) {
        double[] s = v.clone();
        Arrays.sort(s);
        int n = s.length;
        return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2;
    }

    // ---- Files: a header, then fixed-size records; a torn last record is ignored ----

    static final class Header {
        final int version, dims, total, voices;
        final String fingerprint;
        Header(int version, int dims, int total, int voices, String fingerprint) {
            this.version = version; this.dims = dims; this.total = total; this.voices = voices; this.fingerprint = fingerprint;
        }
    }

    static long headerBytes(String fp) { return 5 * 4 + 2 + fp.getBytes(java.nio.charset.StandardCharsets.UTF_8).length; }

    static int recordBytes(int dims) { return 1 + 2 + 4 + 4 * dims; }

    static boolean valid(float[] x, int dims) {
        if (x == null || x.length != dims) return false;
        for (float v : x) if (!Float.isFinite(v)) return false;
        return true;
    }

    static void header(DataOutputStream out, int version, int dims, int total, int voices, String fp) throws IOException {
        out.writeInt(MAGIC); out.writeInt(version); out.writeInt(dims); out.writeInt(total); out.writeInt(voices); out.writeUTF(fp);
    }

    static void record(DataOutputStream out, int kind, int voice, int item, float[] x) throws IOException {
        out.writeByte(kind); out.writeShort(voice); out.writeInt(item);
        for (float v : x) out.writeFloat(v);
    }

    static Header readHeader(File f) {
        if (!f.isFile()) return null;
        try (DataInputStream in = new DataInputStream(new BufferedInputStream(new FileInputStream(f)))) {
            if (in.readInt() != MAGIC) return null;
            return new Header(in.readInt(), in.readInt(), in.readInt(), in.readInt(), in.readUTF());
        } catch (IOException unreadable) {
            return null;
        }
    }

    static List<Clip> readClips(File f, int dims) {
        List<Clip> out = new ArrayList<>();
        if (!f.isFile()) return out;
        try (DataInputStream in = new DataInputStream(new BufferedInputStream(new FileInputStream(f)))) {
            if (in.readInt() != MAGIC) return out;
            for (int i = 0; i < 4; i++) in.readInt();
            in.readUTF();
            while (true) {
                int kind;
                try { kind = in.readByte(); } catch (EOFException end) { break; }
                int voice = in.readShort(), item = in.readInt();
                float[] x = new float[dims];
                for (int j = 0; j < dims; j++) x[j] = in.readFloat();
                out.add(new Clip(kind, voice, item, x));
            }
        } catch (EOFException torn) {
            // The last record was cut by a kill: it was never counted as done, so it is rendered again.
        } catch (IOException unreadable) {
            return out;
        }
        return out;
    }

    static void append(File f, byte[] b) throws IOException {
        try (FileOutputStream out = new FileOutputStream(f, true)) {
            out.write(b);
            out.getFD().sync();
        }
    }

    static void writeDurably(File file, byte[] b) throws IOException {
        File dir = file.getAbsoluteFile().getParentFile();
        if (dir != null && !dir.isDirectory() && !dir.mkdirs()) throw new IOException("no folder");
        File tmp = new File(dir, file.getName() + ".tmp");
        try (FileOutputStream out = new FileOutputStream(tmp)) {
            out.write(b);
            out.getFD().sync();
        }
        try {
            Files.move(tmp.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
        } catch (AtomicMoveNotSupportedException noAtomic) {
            Files.move(tmp.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING);
        }
    }
}
