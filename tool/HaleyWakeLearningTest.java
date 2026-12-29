package com.local.haley.agent;

import java.io.File;
import java.io.FileInputStream;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/**
 * The whole wake learning loop on the PC: wake, label, saved example, training, the held-out
 * check, the silent trial, adoption, the detector using it, undo and demotion, for "Haley" and
 * for a custom word, and a check that every input of the loop still has its production caller.
 *
 * REAL in these checks: every feature vector and every detector score comes from the pinned
 * "Haley" model run on the PC over Kokoro clips (tool/wake-learning), the bundled learning set
 * is the one the app ships, and for the custom word the spotter's verdict on each clip is the
 * real spotter's. SIMULATED: which clips the owner "said" and when, the hours of listening, and
 * the checker's verdict on the moments of the silent trial (the clip's true identity is used).
 *
 * Usage: java ... HaleyWakeLearningTest <empty folder> <wake-learning.bin> <tool/wake-learning> <repo root>
 */
public final class HaleyWakeLearningTest {
    private static int passed;
    private static void check(boolean ok, String what) {
        if (!ok) throw new AssertionError(what);
        passed++;
    }
    private static void say(String s) { System.out.println(s); }
    /** The verdict in "trained: N (...)"; -1 for anything else. */
    private static int code(String did) { return did.startsWith("trained: ") ? did.charAt(9) - '0' : -1; }

    static HaleyWakeBundle bundle, haleyClips, wordClips;
    static final String HASH = "59051cc19459ea9716f783f765f3e57995923189021c226feb2c5b573b2fcec7";
    static final float LINE = 0.5f;
    static final String WORD = "Juniper";
    static final int AGREE = HaleyWakeWatcher.CHECKER_AGREE, NO = HaleyWakeWatcher.CHECKER_NO;
    static final HaleyWakeDowntime.Gate IDLE = () -> new HaleyWakeDowntime.Conditions(false, false, false, false, false, true, 90);
    static String committed = "Haley";

    static HaleyWakeBundle read(File f) throws Exception {
        try (InputStream in = new FileInputStream(f)) { return HaleyWakeBundle.read(in); }
    }

    /** The extractor as learning sees it; a clip's "audio" here only names its row in the fixture. */
    static final class Ext implements HaleyWakeExtractor {
        public int version() { return bundle.version; }
        public int dimensions() { return bundle.dims; }
        public String modelHash() { return bundle.modelHash; }
        public float[] features(float[] audio, int length) { return wordClips.x[(int) audio[0]]; }
    }

    /** The real spotter's verdict on that clip, as measured on the PC. */
    static final HaleyWakeChecker SPOTTER = (audio, length) -> wordClips.base[(int) audio[0]] > 0.5f ? AGREE : NO;

    /** Kokoro: each render is the next real clip of that voice from the fixture. */
    static final class Voices implements HaleyWakeKokoro {
        final List<String> names = new ArrayList<>();
        final int[][] next = new int[2][28];
        Voices() { for (int i = 0; i < 28; i++) names.add("v" + i); }
        public List<String> voices() { return names; }
        public float[] render(String text, String voice, float speed) {
            int v = Integer.parseInt(voice.substring(1));
            int kind = HaleyWakeWord.normalize(text).equals(HaleyWakeWord.normalize(WORD)) ? 1 : 0;
            List<Integer> rows = new ArrayList<>();
            for (int i = 0; i < wordClips.count(); i++) if (wordClips.kind[i] == kind && wordClips.source[i] == v) rows.add(i);
            float[] audio = new float[1600];
            audio[0] = rows.get(next[kind][v]++ % rows.size());
            return audio;
        }
    }

    static HaleyWakeWiring.Parts parts() {
        HaleyWakeWiring.Parts p = new HaleyWakeWiring.Parts();
        p.extractor = new Ext(); p.bundle = bundle; p.kokoro = new Voices(); p.checker = SPOTTER;
        return p;
    }

    static HaleyWakePin trained() { return new HaleyWakePin(HaleyWakePin.TRAINED, "haley", HASH, LINE, 1); }

    static long now = 1_000_000, hour = 480_000;

    /** The key the test's clips are sealed with (the phone's is in its keystore), and another one that must not open them. */
    static final HaleyWakeClips.Seal SEAL = HaleyWakeClips.aes(HaleyWakeClips.testKey()), OTHER = HaleyWakeClips.aes(HaleyWakeClips.testKey());
    static final int RING = HaleyWakeChecker.RING_MS * 16;
    static final java.util.IdentityHashMap<float[], Integer> ROW = new java.util.IdentityHashMap<>();

    /** The 2.5 s "heard" up to a wake: a made-up sound whose first sample names the fixture row its numbers came from. */
    static float[] ring(float[] x) {
        float[] ring = new float[RING];
        Integer row = ROW.get(x);
        ring[0] = (row == null ? 30000 : row) / 32768f;
        java.util.Random r = new java.util.Random(row == null ? 1 : row);
        for (int i = 1; i < RING; i++) ring[i] = Math.round((Math.sin(i * 0.05) * 3000 + r.nextGaussian() * 300)) / 32768f;
        return ring;
    }

    /** The detector an update brings: the same clips give other numbers (here: the fixture's own, as the row named). */
    static final class ClipExt implements HaleyWakeExtractor {
        float last = Float.NaN;
        public int version() { return bundle.version; }
        public int dimensions() { return bundle.dims; }
        public String modelHash() { return bundle.modelHash; }
        public float[] features(float[] audio, int length) {
            int row = Math.round(audio[0] * 32768f);
            last = row >= haleyClips.count() ? Float.NaN : haleyClips.base[row];
            return row >= haleyClips.count() ? null : haleyClips.x[row];
        }
        public float score() { return last; }
    }

    /** One wake as production sends it: the ring's verdict, its numbers and its sealed clip, then the words (or none), then the end. */
    static void wake(HaleyWakeLoop l, float base, float[] x, int checker, String words) {
        long a = open(l, base, x, checker);
        if (words == null) l.dismissed(a, HaleyWakeWatcher.PROXY_SILENCE);
        else { l.heard(a, words, 1000); l.carriedOut(a); }
        l.ended(a);
        // Listening goes on afterwards (a wake nobody answered becomes final only when she is not woken again at once).
        l.listened(HaleyWakeWatcher.AGAIN_MS + 1000, 0, false, hour, true);
    }

    static long open(HaleyWakeLoop l, float base, float[] x, int checker) {
        now += 60_000;
        long a = l.woke(now, 0, null, hour);
        check(a > 0, "wake taken");
        l.checker(a, checker);
        float[] heard = ring(x);
        l.example(a, base, x, bundle.version, HaleyWakeClips.make(SEAL, heard, heard.length));
        return a;
    }

    static List<Integer> rows(HaleyWakeBundle b, int kind, float over, float upTo) {
        List<Integer> out = new ArrayList<>();
        for (int i = 0; i < b.count(); i++) if (b.kind[i] == kind && b.base[i] > over && b.base[i] <= upTo) out.add(i);
        return out;
    }

    /** The owner's use of "Haley": 60 wakes that were real and 6 that were not and were denied. */
    static HaleyWakeLoop seed(File root) {
        committed = "Haley";
        HaleyWakeLoop l = new HaleyWakeLoop(root, new HaleyWakeBudget());
        l.setPin(trained());
        List<Integer> real = rows(haleyClips, 1, LINE, 2f), wrong = rows(haleyClips, 0, LINE, 2f);
        check(real.size() >= 90 && wrong.size() >= 6, "fixture has enough woken clips: " + real.size() + " " + wrong.size());
        for (int i = 0; i < 60; i++) wake(l, haleyClips.base[real.get(i)], haleyClips.x[real.get(i)], AGREE, "what time is it");
        for (int i = 0; i < 6; i++) wake(l, haleyClips.base[wrong.get(i)], haleyClips.x[wrong.get(i)], NO, "not you");
        return l;
    }

    static int[] sealed(HaleyWakeLayer layer) {
        int caught = 0, rejected = 0, positives = 0, negatives = 0;
        for (int i = 0; i < bundle.count(); i++) {
            if (bundle.kind[i] < HaleyWakeBundle.SEALED_HALEY) continue;
            boolean word = bundle.kind[i] == HaleyWakeBundle.SEALED_HALEY;
            boolean wakes = layer == null ? bundle.base[i] > LINE : layer.wakes(bundle.base[i], bundle.x[i]);
            if (word) { positives++; if (wakes) caught++; } else { negatives++; if (!wakes) rejected++; }
        }
        return new int[] {caught, rejected, positives, negatives};
    }

    static String digest(File dir) throws Exception {
        MessageDigest d = MessageDigest.getInstance("SHA-256");
        File[] files = dir.listFiles();
        if (files == null) return "none";
        Arrays.sort(files);
        for (File f : files) {
            if (!f.isFile()) continue;
            d.update((f.getName() + ":" + f.lastModified() + ":").getBytes(StandardCharsets.UTF_8));
            d.update(Files.readAllBytes(f.toPath()));
        }
        StringBuilder s = new StringBuilder();
        for (byte b : d.digest()) s.append(String.format("%02x", b));
        return s.toString();
    }

    static boolean change(HaleyWakeLoop l, String phrase, boolean confirmed) {
        if (!l.beginChange(phrase, confirmed)) return false;
        committed = phrase;
        return l.commitChange(phrase);
    }

    static void listen(HaleyWakeLoop l, int hours) {
        for (int i = 0; i < hours; i++) { hour++; l.listened(3_600_000, 0, false, hour, true); l.flush(); }
    }

    /** Dec 27: a request the owner stopped within seconds is not learned as a real wake, unless the checker agreed. */
    static void cutOffLabels() {
        HaleyWakeWatcher.Episode e = new HaleyWakeWatcher.Episode();
        e.eligible = true;
        e.proxy = HaleyWakeWatcher.PROXY_CARRIED_OUT;
        e.checker = HaleyWakeWatcher.CHECKER_NO;
        check(e.label() == HaleyWakeWatcher.LABEL_POSITIVE, "a request makes a wake real");
        e.cutOff = true;
        check(e.label() == HaleyWakeWatcher.LABEL_UNKNOWN, "a request stopped at once is not known");
        e.checker = HaleyWakeWatcher.CHECKER_AGREE;
        check(e.label() == HaleyWakeWatcher.LABEL_POSITIVE, "the checker hearing her name keeps it real");
        // Her own wait ran out: silence and no technical failure is false; a technical end is not known.
        HaleyWakeWatcher.Episode q = new HaleyWakeWatcher.Episode();
        q.eligible = true;
        q.checker = HaleyWakeWatcher.CHECKER_NO;
        q.proxy = HaleyWakeWatcher.PROXY_SILENCE;
        check(q.label() == HaleyWakeWatcher.LABEL_FALSE, "her own wait running out is a false wake");
        q.technical = true;
        check(q.label() == HaleyWakeWatcher.LABEL_UNKNOWN, "a technical end is not known");
        q.technical = false;
        q.proxy = HaleyWakeWatcher.PROXY_SWIPE;
        check(q.label() == HaleyWakeWatcher.LABEL_UNKNOWN, "closed by lock, screen or system is not known");
        // During media: never a real example, but a clean false one when nobody wanted her.
        HaleyWakeWatcher.Episode m = new HaleyWakeWatcher.Episode();
        m.focus = HaleyWakeWatcher.FOCUS_MEDIA;
        m.checker = HaleyWakeWatcher.CHECKER_NO;
        m.proxy = HaleyWakeWatcher.PROXY_CARRIED_OUT;
        check(m.label() == HaleyWakeWatcher.LABEL_UNKNOWN, "a request during media is not a real example");
        m.proxy = HaleyWakeWatcher.PROXY_SILENCE;
        check(m.label() == HaleyWakeWatcher.LABEL_FALSE, "silence during media is a false wake");
        m.checker = HaleyWakeWatcher.CHECKER_AGREE;
        check(m.label() == HaleyWakeWatcher.LABEL_UNKNOWN, "unless the checker heard her name");
        m.checker = HaleyWakeWatcher.CHECKER_NO;
        m.burst = true;
        check(m.label() == HaleyWakeWatcher.LABEL_UNKNOWN, "a burst is not counted");
        m.burst = false;
        m.base = 0.6123f;
        check(HaleyWakeWatcher.row("t", m).endsWith(",0,0.6123"), "the score goes into the ledger row");
    }

    public static void main(String[] args) throws Exception {
        File work = new File(args[0]), tool = new File(args[2]);
        bundle = read(new File(args[1]));
        haleyClips = read(new File(tool, "haley-use-fixture.bin"));
        wordClips = read(new File(tool, "custom-word-fixture.bin"));
        check(bundle != null && haleyClips != null && wordClips != null, "bundle and fixtures read");
        check(bundle.modelHash.equals(HASH) && bundle.dims == 192, "the bundled set names the pinned model");
        for (int i = 0; i < haleyClips.count(); i++) ROW.put(haleyClips.x[i], i);
        gates();
        codec();
        cutOffLabels();
        String challenger = haley(new File(work, "one"));
        refusals(new File(work, "two"));
        killed(new File(work, "three"), challenger);
        suppress(new File(work, "four"));
        clips(new File(work, "five"));
        steps(new File(work, "six"));
        callers(new File(args[3]));
        System.out.println("PASS " + passed + " checks");
    }

    /** The owner's rule of Dec 13 as numbers: only improvements. */
    static void gates() {
        int[] now = {93, 1118};
        check(HaleyWakeAdoption.heldOut(now, new int[] {96, 1118}) == HaleyWakeAdoption.SHADOW, "better on wakes, same on false wakes: tried");
        check(HaleyWakeAdoption.heldOut(now, new int[] {93, 1120}) == HaleyWakeAdoption.SHADOW, "better on false wakes, same on wakes: tried");
        check(HaleyWakeAdoption.heldOut(now, new int[] {97, 1116}) == HaleyWakeAdoption.REFUSED_FALSE, "better on wakes but worse on false wakes: refused");
        check(HaleyWakeAdoption.heldOut(now, new int[] {92, 1125}) == HaleyWakeAdoption.REFUSED_SUCCESS, "better on false wakes but worse on wakes: refused");
        check(HaleyWakeAdoption.heldOut(now, new int[] {93, 1118}) == HaleyWakeAdoption.REFUSED_SAME, "no better: refused");
        HaleyWakeAdoption.Pair p = new HaleyWakeAdoption.Pair();
        HaleyWakeAdoption.pair(p, true, false, NO, HaleyWakeWatcher.LABEL_UNKNOWN);
        check(p.risked == 1 && p.gained == 0, "a wake only the new one makes, unconfirmed, counts against it");
        HaleyWakeAdoption.pair(p, false, true, AGREE, HaleyWakeWatcher.LABEL_POSITIVE);
        check(p.lost == 1, "a real wake only the old one makes is a loss");
        check(!new HaleyWakeStats(0, 0, 0, 0).successKnown() && Double.isNaN(new HaleyWakeStats(3, 0, 0, 0.2).success()), "no score on no data");
    }

    /** The clip format gives back exactly what the microphone gave, and a sealed clip opens with its own key only. */
    static void codec() throws Exception {
        java.util.Random r = new java.util.Random(3);
        float[] pcm = new float[40_000];
        for (int i = 0; i < pcm.length; i++) {
            double v = Math.sin(i * 0.031) * 9000 + Math.sin(i * 0.4) * 2500 + r.nextGaussian() * 500 + (i % 9000 == 0 ? 30000 : 0);
            pcm[i] = Math.max(-32768, Math.min(32767, Math.round(v))) / 32768f;
        }
        byte[] packed = HaleyWakeClipCodec.pack(pcm, pcm.length);
        check(Arrays.equals(HaleyWakeClipCodec.unpack(packed), pcm), "a packed clip unpacks to the very same samples");
        check(packed.length < pcm.length * 2, "and is smaller than plain 16-bit sound: " + packed.length);
        float[] edge = {32767 / 32768f, -1f, 0f, 32767 / 32768f, -1f, 32767 / 32768f};
        float[] back = HaleyWakeClipCodec.unpack(HaleyWakeClipCodec.pack(edge, edge.length));
        check(Arrays.equals(back, edge), "the loudest samples survive");
        check(HaleyWakeClipCodec.unpack(new byte[] {1, 2, 3}) == null && HaleyWakeClipCodec.unpack(Arrays.copyOf(packed, packed.length / 2)) == null, "damage is noticed, never played back as sound");
        byte[] sealed = HaleyWakeClips.make(SEAL, pcm, pcm.length);
        check(sealed != null && !Arrays.equals(sealed, HaleyWakeClips.make(SEAL, pcm, pcm.length)), "sealed with a fresh nonce each time");
        File f = File.createTempFile("clip", ".clip");
        Files.write(f.toPath(), sealed);
        check(Arrays.equals(HaleyWakeClips.sound(SEAL, f), pcm) && HaleyWakeClips.sound(OTHER, f) == null, "opens with its own key only");
        sealed[sealed.length / 2] ^= 1;
        Files.write(f.toPath(), sealed);
        check(HaleyWakeClips.sound(SEAL, f) == null, "a changed clip does not open");
        check(f.delete(), "temp file removed");
    }

    /**
     * Recorded clips end to end (owner, Dec 13): kept only for wakes that got a label, sealed,
     * a rolling pool, shown with their size, deleted by the clear button alone or with their
     * learning, and what they are for: carrying learning over to a new detector.
     */
    static void clips(File root) throws Exception {
        HaleyWakeLoop l = seed(root);
        File data = l.haley.data, dir = new File(data, HaleyWakeClips.DIR);
        HaleyWakeLoop.Status st = l.status(true, committed);
        check(st.clipsReal == 60 && st.clipsFalse == 6 && st.clipBytes > 66 * 1000 && st.clipBytes == HaleyWakeClips.bytes(data), "a clip for each labelled wake: " + st.clipsReal + " " + st.clipsFalse + " " + st.clipBytes);
        say("Recorded clips (made-up sound, so not the real size): 66 clips take " + st.clipBytes / 1024 + " KB");
        byte[] plain = HaleyWakeClipCodec.pack(ring(haleyClips.x[rows(haleyClips, 1, LINE, 2f).get(0)]), RING);
        for (File f : dir.listFiles()) {
            byte[] b = Files.readAllBytes(f.toPath());
            check(f.getName().endsWith(".clip") && HaleyWakeClips.sound(OTHER, f) == null && HaleyWakeClips.sound(SEAL, f).length == RING, "every clip is sealed: " + f.getName());
            check(new String(b, StandardCharsets.ISO_8859_1).indexOf(new String(plain, 6, 64, StandardCharsets.ISO_8859_1)) < 0, "and is not the plain sound");
        }
        for (File f : data.listFiles()) check(!f.getName().endsWith(".wav") && !f.getName().endsWith(".pcm"), "no plain audio on disk: " + f.getName());

        // The pool rolls: never more than CAP of each kind, the oldest replaced.
        List<Integer> real = rows(haleyClips, 1, LINE, 2f), wrong = rows(haleyClips, 0, LINE, 2f);
        for (int i = 0; i < HaleyWakeClips.CAP - 60 + 5; i++) wake(l, haleyClips.base[real.get(i % real.size())], haleyClips.x[real.get(i % real.size())], AGREE, "what time is it");
        st = l.status(true, committed);
        check(st.clipsReal == HaleyWakeClips.CAP && st.clipsFalse == 6, "at most " + HaleyWakeClips.CAP + " real wakes kept: " + st.clipsReal);
        check(HaleyWakeClips.list(data).get(0).attempt > 1, "the oldest was the one replaced");
        byte[] wav = HaleyWakeClips.wav(HaleyWakeClips.sound(SEAL, HaleyWakeClips.list(data).get(0).file));
        check(wav.length == 44 + RING * 2 && com.local.haley.agent.export.WavFormat.isWav(wav), "a kept clip is exported as an ordinary WAV");
        int reals = 0, falses = 0;
        for (HaleyWakeUse.Sample u : HaleyWakeUse.read(data, trained().tag(), bundle.version, bundle.dims)) { if (u.positive) reals++; else falses++; }
        check(reals == HaleyWakeClips.CAP && falses == 6, "the numbers roll with them, and false wakes are not pushed out by real ones: " + reals + " " + falses);

        // What the clips are for: an update brings another detector. Its numbers are worked out again from the clips.
        HaleyWakePin updated = new HaleyWakePin(HaleyWakePin.TRAINED, "haley", HASH.replace('5', '6'), LINE, 1);
        l.setPin(updated);
        check(HaleyWakeUse.read(data, updated.tag(), bundle.version, bundle.dims).isEmpty(), "numbers from the old detector are never used with the new one");
        final int[] asked = {0};
        int some = HaleyWakeWiring.relearn(l.haley, l.haley.epoch(), l.budget, updated, new ClipExt(), SEAL, () -> ++asked[0] > 3);
        check(some > 0 && some < HaleyWakeClips.CAP, "worked out in steps, stopping when the phone is needed: " + some);
        HaleyWakeWiring.Parts parts = parts();
        parts.extractor = new ClipExt();
        parts.seal = SEAL;
        String did = HaleyWakeWiring.learnOnce("Haley", l, parts, IDLE, () -> false, hour);
        check(did.startsWith("clips worked out again: "), "the nightly pass carries on with it: " + did);
        List<HaleyWakeUse.Sample> again = HaleyWakeUse.read(data, updated.tag(), bundle.version, bundle.dims);
        reals = 0; falses = 0;
        for (HaleyWakeUse.Sample u : again) { if (u.positive) reals++; else falses++; }
        check(reals == HaleyWakeClips.CAP && falses == 6, "every kept clip has its numbers under the new detector: " + reals + " " + falses);
        check(again.get(0).base > LINE && again.get(0).x.length == bundle.dims, "with the new detector's own score");
        did = HaleyWakeWiring.learnOnce("Haley", l, parts, IDLE, () -> false, hour);
        check(code(did) >= HaleyWakeAdoption.SHADOW, "and learning goes on from them instead of starting again: " + did);
        HaleyWakePin third = new HaleyWakePin(HaleyWakePin.TRAINED, "haley", HASH.replace('5', '7'), LINE, 1);
        l.setPin(third);
        check(HaleyWakeWiring.relearn(l.haley, l.haley.epoch(), l.budget, third, new ClipExt(), OTHER, () -> false) == 0
                && HaleyWakeClips.list(data).isEmpty(), "clips that can no longer be opened are deleted, not kept as dead weight");

        // The clear button: only the clips go. Haley's and the custom word's are separate.
        HaleyWakeLoop m = seed(new File(root, "clear"));
        HaleyWakeAdoption before = HaleyWakeAdoption.load(m.haley.data, trained().tag());
        int samples = m.status(true, committed).samples;
        check(m.clearClips(false) && m.status(true, committed).clipsReal == 60, "clearing the custom word's clips leaves Haley's");
        check(m.clearClips(true), "clear");
        st = m.status(true, committed);
        check(st.clipsReal == 0 && st.clipsFalse == 0 && st.clipBytes == 0 && !new File(m.haley.data, HaleyWakeClips.DIR).exists(), "Haley's clips are gone");
        check(st.samples == samples && HaleyWakeAdoption.load(m.haley.data, trained().tag()).current.equals(before.current) && st.mode.equals("on"), "what she learned and the switch are untouched");
        int r = real.get(70);
        wake(m, haleyClips.base[r], haleyClips.x[r], AGREE, "set a timer");
        check(m.status(true, committed).clipsReal == 1, "and new clips are kept from the next wake on");

        // A custom word's clips go with the word; Haley's stay through it all. Reset erases them with the learning.
        check(change(m, WORD, false), "to a custom word");
        m.setPin(HaleyWakePin.spotter(HaleyWakeWord.id(WORD)));
        for (int k = 0; k < 5; k++) wake(m, Float.NaN, wordClips.x[k], AGREE, "play some music");
        wake(m, Float.NaN, wordClips.x[9], NO, null);
        HaleyWakeLoop.Status w = m.status(false, committed);
        check(w.clipsReal == 5 && w.clipsFalse == 1 && m.status(true, committed).clipsReal == 1, "each word has its own clips: " + w.clipsReal + " " + w.clipsFalse);
        check(m.clearClips(false) && m.status(false, committed).clipsReal == 0 && m.status(true, committed).clipsReal == 1, "the custom word's clear button leaves Haley's clips");
        for (int k = 0; k < 3; k++) wake(m, Float.NaN, wordClips.x[20 + k], AGREE, "play some music");
        check(m.status(false, committed).clipsReal == 3, "the custom word keeps clips again");
        check(change(m, "Computer", true), "the word is changed (after the warning)");
        m.setPin(HaleyWakePin.spotter(HaleyWakeWord.id("Computer")));
        check(m.status(false, committed).clipsReal == 0 && !new File(m.custom.data, HaleyWakeClips.DIR).exists(), "the old word's clips are deleted with its learning");
        check(m.status(true, committed).clipsReal == 1, "Haley's clips are untouched by a custom word change");
        check(change(m, "Haley", true), "back to Haley");
        m.setPin(trained());
        check(m.status(true, committed).clipsReal == 1, "and are still there when she is Haley again");
        check(m.reset() && m.status(true, committed).clipsReal == 0 && HaleyWakeClips.bytes(m.haley.data) == 0, "Reset erases the clips with the learning");
    }

    /**
     * Short steps end to end (owner, Dec 13): the first step at START_AT labelled wakes, a
     * trial that ends after a day's listening or TRIAL_DIFFERENT differing moments, adopted
     * only when worse at neither, refused otherwise, and taken back by itself when it does worse.
     */
    static void steps(File root) throws Exception {
        committed = "Haley";
        HaleyWakeLoop l = new HaleyWakeLoop(new File(root, "a"), new HaleyWakeBudget());
        l.setPin(trained());
        List<Integer> real = rows(haleyClips, 1, LINE, 2f), wrong = rows(haleyClips, 0, LINE, 2f);
        for (int i = 0; i < HaleyWakeWiring.START_AT - 1; i++) wake(l, haleyClips.base[real.get(i)], haleyClips.x[real.get(i)], AGREE, "what time is it");
        check(HaleyWakeWiring.learnOnce("Haley", l, parts(), IDLE, () -> false, hour).equals("waiting for more examples"), "23 labelled wakes: not yet");
        wake(l, haleyClips.base[wrong.get(0)], haleyClips.x[wrong.get(0)], NO, null);
        String did = HaleyWakeWiring.learnOnce("Haley", l, parts(), IDLE, () -> false, hour);
        say("Haley, first step from " + HaleyWakeWiring.START_AT + " labelled wakes (real clips): " + did);
        check(code(did) >= HaleyWakeAdoption.SHADOW, "the first step runs at " + HaleyWakeWiring.START_AT + " labelled wakes: " + did);
        if (code(did) != HaleyWakeAdoption.SHADOW) {
            // Refused on the saved wakes: the next step waits for new ones.
            for (int i = 0; i < HaleyWakeWiring.RETRAIN_EVERY - 1; i++) wake(l, haleyClips.base[real.get(30 + i)], haleyClips.x[real.get(30 + i)], AGREE, "what time is it");
            check(HaleyWakeWiring.learnOnce("Haley", l, parts(), IDLE, () -> false, hour).equals("waiting for more examples"), "19 new wakes: not yet");
            wake(l, haleyClips.base[real.get(60)], haleyClips.x[real.get(60)], AGREE, "what time is it");
            did = HaleyWakeWiring.learnOnce("Haley", l, parts(), IDLE, () -> false, hour);
            check(code(did) >= HaleyWakeAdoption.SHADOW, "the next step runs after " + HaleyWakeWiring.RETRAIN_EVERY + " new wakes: " + did);
        }

        // The trial by time: a day with at least an hour of listening, and nothing against it.
        HaleyWakeLoop m = seed(new File(root, "b"));
        check(code(HaleyWakeWiring.learnOnce("Haley", m, parts(), IDLE, () -> false, hour)) == HaleyWakeAdoption.SHADOW, "a layer in the trial");
        String id = m.live().challenger.id();
        listen(m, 2);
        check(m.live().current == null, "two hours in: still in the trial");
        hour += HaleyWakeAdoption.TRIAL_DAY_HOURS;
        listen(m, 1);
        check(m.live().current != null && m.live().current.id().equals(id) && m.status(true, committed).lastCode == HaleyWakeAdoption.ADOPTED, "a day gone by with some listening and nothing against it: adopted");

        // The trial by count: 50 moments where the two differ end it at once.
        HaleyWakeLoop n = seed(new File(root, "c"));
        check(code(HaleyWakeWiring.learnOnce("Haley", n, parts(), IDLE, () -> false, hour)) == HaleyWakeAdoption.SHADOW, "a layer in the trial");
        HaleyWakeLayer ch = n.live().challenger;
        List<Integer> taken = new ArrayList<>();
        for (int i : rows(haleyClips, 1, LINE * HaleyWakeLayer.RESCUE_FLOOR, LINE)) if (ch.wakes(haleyClips.base[i], haleyClips.x[i])) taken.add(i);
        for (int k = 0; k < HaleyWakeAdoption.TRIAL_DIFFERENT - 1; k++) { int i = taken.get(k % taken.size()); n.shadowed(haleyClips.base[i], haleyClips.x[i], AGREE, hour); }
        check(n.live().current == null, "49 differing moments: still in the trial");
        int i0 = taken.get(0);
        n.shadowed(haleyClips.base[i0], haleyClips.x[i0], AGREE, hour);
        check(n.live().current != null && n.status(true, committed).lastCode == HaleyWakeAdoption.ADOPTED, "the 50th ends the trial: adopted, with no waiting for hours");

        // The owner saying it again: a moment only the new layer would take becomes a real wake it gains.
        HaleyWakeLoop o = seed(new File(root, "d"));
        check(code(HaleyWakeWiring.learnOnce("Haley", o, parts(), IDLE, () -> false, hour)) == HaleyWakeAdoption.SHADOW, "a layer in the trial");
        now += 60_000;
        o.shadowed(haleyClips.base[i0], haleyClips.x[i0], NO, hour, now);
        final HaleyWakeAdoption.Pair[] pair = {null};
        o.haley.withData(o.haley.epoch(), false, d -> pair[0] = HaleyWakeAdoption.load(d, trained().tag()).shadow);
        check(pair[0].gained == 0 && pair[0].risked == 0, "not counted until it is known what it was");
        now += 2500 - 60_000;
        wake(o, haleyClips.base[real.get(5)], haleyClips.x[real.get(5)], AGREE, "what time is it");
        o.haley.withData(o.haley.epoch(), false, d -> pair[0] = HaleyWakeAdoption.load(d, trained().tag()).shadow);
        check(pair[0].gained == 1 && pair[0].risked == 0, "said again and answered: a real wake the new layer would have caught the first time");
        now += 60_000;
        o.shadowed(haleyClips.base[i0], haleyClips.x[i0], NO, hour, now);
        o.listened(HaleyWakeWatcher.REPEAT_MS + 2000, 0, false, hour, true);
        o.haley.withData(o.haley.epoch(), false, d -> pair[0] = HaleyWakeAdoption.load(d, trained().tag()).shadow);
        check(pair[0].gained == 1 && pair[0].risked == 1, "nothing followed: it counts against the new layer as a possible false wake");
        // A possible false wake of its own and none avoided: at the end of the trial it is refused.
        listen(o, (int) HaleyWakeAdoption.TRIAL_HOURS + 1);
        check(o.live().current == null && o.live().challenger == null && o.status(true, committed).lastCode == HaleyWakeAdoption.REFUSED_LIVE_FALSE,
                "the trial ends with one possible false wake of its own and none avoided: refused, the base stays");

        // Taken back by itself: in use, it lets in false wakes the base would not have (no input at all, three times).
        for (int k = 0; k < 3; k++) {
            check(m.live().current != null, "still in use before the third");
            int i = taken.get(k);
            check(m.live().current.wakes(haleyClips.base[i], haleyClips.x[i]) && haleyClips.base[i] <= LINE, "a moment only the learned layer wakes on");
            wake(m, haleyClips.base[i], haleyClips.x[i], NO, null);
        }
        check(m.live().current == null && m.status(true, committed).lastCode == HaleyWakeAdoption.DEMOTED, "three false wakes of its own: taken back by itself");
    }

    /** What the owner's words of Dec 13 mean for one wake, through the loop: which wakes are saved as real, as false, or not at all. */
    static void labels(HaleyWakeLoop l) {
        List<Integer> real = rows(haleyClips, 1, LINE, 2f);
        HaleyWakeLoop.Status st = l.status(true, committed);
        int samples = st.samples, falses = st.stats.falseWakes, known = st.stats.real, clipsFalse = st.clipsFalse, clipsReal = st.clipsReal;
        int r = real.get(70);
        // Put away by hand at once: nothing is known, nothing is kept.
        long a = open(l, haleyClips.base[r], haleyClips.x[r], NO);
        l.dismissed(a, HaleyWakeWatcher.PROXY_SWIPE);
        l.ended(a);
        // A technical failure (the microphone never opened, the recogniser failed): nothing is known.
        a = open(l, haleyClips.base[r], haleyClips.x[r], NO);
        l.technical(a);
        l.dismissed(a, HaleyWakeWatcher.PROXY_SILENCE);
        l.ended(a);
        l.listened(HaleyWakeWatcher.AGAIN_MS + 1000, 0, false, hour, true);
        st = l.status(true, committed);
        check(st.samples == samples && st.stats.falseWakes == falses && st.clipsFalse == clipsFalse && st.clipsReal == clipsReal && st.stats.unknown >= 2,
                "a wake put away by hand and one that failed technically teach nothing and keep no clip");
        // No input at all, and the second detector did not hear her name either: a false wake.
        wake(l, haleyClips.base[r], haleyClips.x[r], NO, null);
        st = l.status(true, committed);
        check(st.samples == samples + 1 && st.stats.falseWakes == falses + 1 && st.clipsFalse == clipsFalse + 1, "no input at all is a false wake, saved with its clip");
        // No input, but the second detector was confident: real.
        wake(l, haleyClips.base[r], haleyClips.x[r], AGREE, null);
        st = l.status(true, committed);
        check(st.samples == samples + 2 && st.stats.real == known + 1 && st.stats.falseWakes == falses + 1, "no input but the second detector was confident: a real wake");
        // No input, then woken again within a few seconds with a request: the first wake was real too.
        a = open(l, haleyClips.base[r], haleyClips.x[r], NO);
        l.dismissed(a, HaleyWakeWatcher.PROXY_SILENCE);
        l.ended(a);
        l.listened(3000, 0, false, hour, true);
        check(l.status(true, committed).samples == samples + 2, "not decided while she may still be woken again");
        wake(l, haleyClips.base[r], haleyClips.x[r], NO, "what time is it");
        st = l.status(true, committed);
        check(st.samples == samples + 4 && st.stats.real == known + 3 && st.stats.falseWakes == falses + 1, "woken again at once and asked: both wakes were real: " + st.stats.real);
        // The same, but nothing is asked the second time either: both were false.
        a = open(l, haleyClips.base[r], haleyClips.x[r], NO);
        l.dismissed(a, HaleyWakeWatcher.PROXY_SILENCE);
        l.ended(a);
        wake(l, haleyClips.base[r], haleyClips.x[r], NO, null);
        st = l.status(true, committed);
        check(st.stats.falseWakes == falses + 3 && st.stats.real == known + 3, "woken again and still nothing asked: two false wakes: " + st.stats.falseWakes);
        // "Not you" is a false wake whatever the second detector heard.
        wake(l, haleyClips.base[r], haleyClips.x[r], AGREE, "not you");
        check(l.status(true, committed).stats.falseWakes == falses + 4, "\"not you\" is a false wake even when the second detector agreed");
    }

    static String haley(File root) throws Exception {
        HaleyWakeLoop l = seed(root);
        File data = l.haley.data;
        HaleyWakeLoop.Status st = l.status(true, committed);
        check(st.active && st.samples == 66 && st.stats.all == 66 && st.stats.real == 60 && st.stats.falseWakes == 6 && st.stats.unknown == 0,
                "66 wakes labelled and saved: " + st.samples + " " + st.stats.real + " " + st.stats.falseWakes);
        check(st.trainedCount < 0 && l.live().current == null && l.live().challenger == null, "nothing learned yet");
        for (File f : data.listFiles()) {
            String n = f.getName();
            check(!n.endsWith(".wav") && !n.endsWith(".pcm"), "no audio on disk: " + n);
            if (n.endsWith(".csv")) check(!new String(Files.readAllBytes(f.toPath()), StandardCharsets.UTF_8).contains("time"), "no words on disk: " + n);
        }

        // Training in downtime, then the held-out check.
        HaleyWakeDowntime.Gate busy = () -> new HaleyWakeDowntime.Conditions(true, false, false, false, false, true, 100);
        String held = HaleyWakeWiring.learnOnce("Haley", l, parts(), busy, () -> false, hour);
        check(held.equals("train stopped") && l.live().challenger == null, "screen on: no training: " + held);
        String did = HaleyWakeWiring.learnOnce("Haley", l, parts(), IDLE, () -> false, hour);
        HaleyWakeLoop.Live live = l.live();
        int[] base = sealed(null);
        say("Haley, first training: " + did + "; base on the sealed set (real): caught " + base[0] + "/" + base[2] + ", rejected " + base[1] + "/" + base[3]);
        check(code(did) == HaleyWakeAdoption.SHADOW, "the first layer passes the held-out check: " + did);
        check(live.current == null && live.challenger != null && live.challenger.kind == HaleyWakeLayer.RESCUE, "it is only tried silently; she still wakes by the base");
        int[] with = sealed(live.challenger);
        say("Haley, trained layer on the sealed set (real): caught " + with[0] + "/" + with[2] + ", rejected " + with[1] + "/" + with[3]);
        check(with[0] > base[0] && with[1] >= base[1], "better on real wakes, not lower on false wakes");
        st = l.status(true, committed);
        check(st.trainedCode == HaleyWakeAdoption.SHADOW && st.trainedCount == 66 && st.state.equals("waiting for evidence"), "the statistics say so: " + st.state);
        check(HaleyWakeWiring.learnOnce("Haley", l, parts(), IDLE, () -> false, hour).equals("challenger in the shadow"), "one challenger at a time");
        String id = live.challenger.id();
        labels(l);

        // The silent trial: real "Haley" clips just under the line that the layer would take.
        List<Integer> under = rows(haleyClips, 1, LINE * HaleyWakeLayer.RESCUE_FLOOR, LINE);
        List<Integer> taken = new ArrayList<>();
        for (int i : under) if (live.challenger.wakes(haleyClips.base[i], haleyClips.x[i])) taken.add(i);
        say("Haley, clips under the line in the fixture (real): " + under.size() + ", of which the layer takes " + taken.size());
        check(taken.size() >= 12, "enough rescued clips for the trial");
        for (int k = 0; k < 6; k++) l.shadowed(haleyClips.base[taken.get(k)], haleyClips.x[taken.get(k)], AGREE, hour);
        check(l.live().current == null, "six gains alone do not end the trial");
        listen(l, (int) HaleyWakeAdoption.TRIAL_HOURS - 2);
        check(l.live().current == null && l.status(true, committed).state.equals("waiting for evidence"), "under a day's listening: still in the trial");
        listen(l, 3);
        live = l.live();
        st = l.status(true, committed);
        check(live.current != null && live.current.id().equals(id) && live.challenger == null && st.lastCode == HaleyWakeAdoption.ADOPTED, "adopted after a day's listening with gains and nothing against it");
        check(live.scored && live.line == LINE, "the detector is told the line it layers on");
        int i0 = taken.get(7);
        check(haleyClips.base[i0] <= LINE && live.current.wakes(haleyClips.base[i0], haleyClips.x[i0]), "a real wake the base missed now wakes her");
        check(st.canUndo && st.stage.contains("learned"), "shown as learned, with Undo");

        // A restart keeps it.
        HaleyWakeLoop again = new HaleyWakeLoop(root, new HaleyWakeBudget());
        again.setPin(trained());
        check(again.live().current != null && again.live().current.id().equals(id), "survives a restart");
        l = again;

        // Pause: still used, nothing new tried. Another detector: never used.
        check(l.pause() && l.live().current != null, "paused: what she learned is still used");
        check(l.resume(), "resume");
        l.setPin(HaleyWakePin.spotter("haley"));
        check(l.live().current == null, "learned on another detector: not used");
        l.setPin(trained());
        check(l.live().current != null, "back on its own detector: used again");

        custom(l, id);

        // Undo, and undo of the undo.
        check(l.undo(hour) && l.live().current == null && l.status(true, committed).lastCode == HaleyWakeAdoption.UNDONE, "Undo: the base again");
        check(l.undo(hour) && l.live().current != null, "Undo again: back");

        // Demotion: three wakes only the layer made that the owner denied (simulated denials on real clips).
        for (int k = 8; k < 11; k++) wake(l, haleyClips.base[taken.get(k)], haleyClips.x[taken.get(k)], NO, "not you");
        st = l.status(true, committed);
        check(l.live().current == null && st.lastCode == HaleyWakeAdoption.DEMOTED, "three false wakes of its own: back to the base");
        check(st.canUndo, "the owner can still bring it back");
        return id;
    }

    /** A custom word beside Haley's learning: its own store, erased with the word; Haley's rests untouched. */
    static void custom(HaleyWakeLoop l, String haleyLayer) throws Exception {
        File haleyData = l.haley.data;
        l.flush();
        int haleySamples = l.status(true, committed).samples;
        check(!l.changeErases(WORD), "leaving Haley erases nothing, so there is no warning");
        check(change(l, WORD, false), "Haley to a custom word needs no confirmation");
        l.setPin(HaleyWakePin.spotter(HaleyWakeWord.id(WORD)));
        String before = digest(haleyData);
        HaleyWakeLoop.Status h = l.status(true, committed), w = l.status(false, committed);
        check(!h.active && h.state.equals("resting") && h.samples == haleySamples && h.stats.all >= 66 && h.lastCode == HaleyWakeAdoption.ADOPTED,
                "Haley's numbers stay visible while it rests: " + h.state + " " + h.samples + " " + h.stats.all + " " + h.lastCode);
        check(w.active && !w.haley && w.samples == 0 && w.stats.all == 0 && !w.stats.successKnown(), "the custom word starts with nothing");
        check(l.live().current == null && l.live().challenger == null && !l.live().scored, "nothing of Haley's is used for the custom word");

        HaleyWakeWiring.Parts parts = parts();
        String did = "";
        for (int i = 0; i < 50 && (i == 0 || did.startsWith("render")); i++) did = HaleyWakeWiring.learnOnce(WORD, l, parts, IDLE, () -> false, hour);
        check(did.equals("waiting for the owner's takes"), "starter clips rendered, then the takes: " + did);
        List<Integer> said = rows(wordClips, 1, 0.5f, 2f), missed = rows(wordClips, 1, -1f, 0.5f), alikes = rows(wordClips, 0, -1f, 2f);
        say("Custom word, real spotter on the word's clips: agrees with " + said.size() + "/" + (said.size() + missed.size()));
        HaleyWakeStarter starter = new HaleyWakeStarter(l.custom, l.custom.epoch(), l.budget);
        starter.checker = SPOTTER;
        List<float[]> takes = new ArrayList<>();
        for (int k = 0; k < 4; k++) { float[] a = new float[1600]; a[0] = said.get(k * 7); takes.add(a); }
        check(starter.ownerTakes(WORD, takes, new Ext()), "the takes are kept as numbers");
        // Use: wakes by the spotter that were real.
        for (int k = 0; k < 15; k++) wake(l, Float.NaN, wordClips.x[said.get(30 + k)], AGREE, "play some music");
        check(l.status(false, committed).samples == 15, "the custom word's own examples are saved");
        did = HaleyWakeWiring.learnOnce(WORD, l, parts, IDLE, () -> false, hour);
        HaleyWakeLoop.Status st = l.status(false, committed);
        HaleyWakeLoop.Live live = l.live();
        say("Custom word, first head against the spotter on held-out clips (real features and spotter verdicts): " + did);
        check(st.trainedCode == code(did), "the outcome is recorded for the statistics");
        if (st.trainedCode == HaleyWakeAdoption.SHADOW) {
            check(live.current == null && live.challenger != null && live.challenger.kind == HaleyWakeLayer.DETECTOR, "the head is tried silently; the spotter still wakes her");
            int gains = 0, wrong = 0;
            for (int i : missed) if (live.challenger.wakes(Float.NaN, wordClips.x[i])) gains++;
            for (int i : alikes) if (live.challenger.wakes(Float.NaN, wordClips.x[i])) wrong++;
            say("Custom word, head on all fixture clips (real, includes training voices): takes " + gains + "/" + missed.size()
                    + " of the word clips the spotter missed, wakes on " + wrong + "/" + alikes.size() + " sound-alikes");
            // The silent trial: moments only the head would take; the checker's agreement is simulated.
            int k = 0;
            for (int i : missed) if (k < 6 && live.challenger.wakes(Float.NaN, wordClips.x[i])) { l.shadowed(Float.NaN, wordClips.x[i], AGREE, hour); k++; }
            listen(l, 31);
            live = l.live();
            if (k == 6) {
                check(live.current != null && live.current.kind == HaleyWakeLayer.DETECTOR && !live.scored, "adopted: the word's own head is the detector");
                check(l.status(false, committed).lastCode == HaleyWakeAdoption.ADOPTED, "and the statistics say kept");
                // It goes back to the spotter when it wakes wrongly three times.
                for (int n = 0; n < 3; n++) wake(l, Float.NaN, wordClips.x[alikes.get(n)], NO, "not you");
                check(l.live().current == null && l.status(false, committed).lastCode == HaleyWakeAdoption.DEMOTED, "three denied wakes the spotter would not have made: the spotter again");
            } else say("Custom word: the head takes too few of the spotter's misses for a trial (" + k + ")");
        } else {
            check(live.current == null && live.challenger == null, "refused: the spotter stays, nothing is used");
        }
        check(digest(haleyData).equals(before), "nothing touched Haley's store while the custom word learned");
        HaleyWakeStore.Mode rest = l.haley.mode();
        for (int i = 0; i < 3; i++) { l.status(true, committed); l.status(false, committed); }
        check(digest(haleyData).equals(before) && l.haley.mode() == rest, "reading the resting store neither writes to it nor resumes it");

        // Another custom word: warned first; Cancel changes nothing; confirmed erases this word's learning only.
        int kept = l.status(false, committed).samples;
        check(l.changeErases("Computer") && l.changeErases("Haley"), "leaving a custom word always warns");
        check(!l.beginChange("Computer", false), "refused without the owner's confirmation, whoever asks");
        check(l.status(false, committed).samples == kept && kept > 0 && l.activeWord().equals(HaleyWakeWord.id(WORD)), "Cancel changes nothing");
        check(change(l, "Computer", true), "confirmed");
        l.setPin(HaleyWakePin.spotter(HaleyWakeWord.id("Computer")));
        w = l.status(false, committed);
        check(w.samples == 0 && w.stats.all == 0 && w.trainedCount < 0 && l.live().current == null, "the new word starts fresh: nothing of the old word is left");
        check(digest(haleyData).equals(before), "Haley's store untouched by a custom word change");

        // Back to Haley: carries on exactly where it was.
        check(!l.beginChange("Haley", false), "back to Haley also needs the confirmation (the custom word's learning is lost)");
        check(change(l, "Haley", true), "back to Haley");
        l.setPin(trained());
        h = l.status(true, committed);
        check(h.active && h.samples == haleySamples && l.live().current != null && l.live().current.id().equals(haleyLayer),
                "Haley's learning and the layer she had adopted are in use again");
        check(!l.status(false, committed).active && l.status(false, committed).samples == 0, "and no custom learning remains");
        int r = rows(haleyClips, 1, LINE, 2f).get(80);
        wake(l, haleyClips.base[r], haleyClips.x[r], AGREE, "set a timer");
        check(l.status(true, committed).samples == haleySamples + 1, "and it goes on learning from there");
    }

    /** Changes that are not better are refused, recorded and never used. */
    static void refusals(File root) throws Exception {
        HaleyWakeLoop l = seed(root);
        File data = l.haley.data;
        // A layer that holds wakes back, trained on the same real examples.
        Files.write(new File(data, HaleyWakeWiring.PLAN).toPath(), ("0,66,66\n").getBytes(StandardCharsets.UTF_8));
        String did = HaleyWakeWiring.learnOnce("Haley", l, parts(), IDLE, () -> false, hour);
        HaleyWakeLoop.Status st = l.status(true, committed);
        say("Haley, a layer that only holds back, held-out check (real): " + did);
        check(st.trainedCode == code(did) && st.trainedCount == 66, "recorded: " + did);
        if (st.trainedCode != HaleyWakeAdoption.SHADOW) {
            check(st.trainedCode >= HaleyWakeAdoption.REFUSED_SUCCESS && st.trainedCode <= HaleyWakeAdoption.REFUSED_SAME, "a refusal with its reason");
            check(l.live().challenger == null && l.live().current == null, "refused: nothing is tried or used");
            check(!new File(data, HaleyWakeHead.FILE).exists() && !new File(data, HaleyWakeTrainer.CHALLENGER).exists(), "the refused head is deleted");
        } else {
            int[] base = sealed(null), with = sealed(l.live().challenger);
            say("Haley, holding back on the sealed set (real): rejected " + base[1] + " -> " + with[1] + ", caught " + base[0] + " -> " + with[0]);
            check(with[1] > base[1] && with[0] >= base[0], "false wakes rejected better, no real wake lost");
        }
        check(HaleyWakeWiring.learnOnce("Haley", l, parts(), IDLE, () -> false, hour).equals(
                st.trainedCode == HaleyWakeAdoption.SHADOW ? "challenger in the shadow" : "waiting for more examples"), "no retraining on the same examples");

        // Better on one number and worse on the other (real scores): refused.
        HaleyWakeLoop m = seed(new File(root, "mixed"));
        check(code(HaleyWakeWiring.learnOnce("Haley", m, parts(), IDLE, () -> false, hour)) == 1, "a good layer first");
        HaleyWakeLayer good = m.live().challenger;
        HaleyWakeLoop n = seed(new File(root, "loose"));
        HaleyWakeHead h = good.head;
        HaleyWakeLayer loose = new HaleyWakeLayer(HaleyWakeLayer.RESCUE, 0.02f, new HaleyWakeHead(h.featureVersion, h.mean, h.scale, h.weights, h.bias, 0.1f));
        List<HaleyWakeUse.Sample> use = HaleyWakeUse.read(n.haley.data, trained().tag(), bundle.version, bundle.dims);
        List<HaleyWakeWiring.Held> held = HaleyWakeWiring.held(true, null, bundle, use, trained());
        int[] now = HaleyWakeWiring.score(null, held), then = HaleyWakeWiring.score(loose, held);
        say("Haley, the same head with its floor and its line let down (real): caught " + now[0] + " -> " + then[0] + ", rejected " + now[1] + " -> " + then[1] + " of " + held.size() + " held-out rows");
        check(then[0] > now[0] && then[1] < now[1], "it catches more and lets more false wakes through");
        final int[] verdict = {0};
        n.haley.withData(n.haley.epoch(), false, d -> verdict[0] = HaleyWakeAdoption.load(d, trained().tag()).propose(d, loose, now, then, hour, 66));
        n.changed();
        check(verdict[0] == HaleyWakeAdoption.REFUSED_FALSE && n.live().challenger == null && n.status(true, committed).trainedCode == HaleyWakeAdoption.REFUSED_FALSE,
                "worse on false wakes though better on wakes: refused and recorded");

        // In the silent trial: wakes of its own that nothing confirms count against it, and it is refused.
        HaleyWakeLayer ch = m.live().challenger;
        List<Integer> under = rows(haleyClips, 1, LINE * HaleyWakeLayer.RESCUE_FLOOR, LINE);
        int k = 0;
        for (int i : under) if (k < 3 && ch.wakes(haleyClips.base[i], haleyClips.x[i])) { m.shadowed(haleyClips.base[i], haleyClips.x[i], NO, hour); k++; }
        check(k == 3 && m.live().challenger == null && m.live().current == null && m.status(true, committed).lastCode == HaleyWakeAdoption.REFUSED_LIVE_FALSE,
                "three unconfirmed wakes of its own: refused, the base stays");

        // Reset erases and keeps learning on.
        check(m.reset() && m.status(true, committed).samples == 0 && m.status(true, committed).trainedCount < 0, "Reset erases Haley's learning");
    }

    /**
     * A false wake rejected better afterwards. SYNTHETIC: on the real clips no layer that only
     * holds back beat the pinned model (see refusals), so the repeated false wake here is made
     * up: one sound the detector scores 0.7 on, with its own made-up features, denied each time.
     * The owner's real wakes are the real clips.
     */
    static void suppress(File root) throws Exception {
        committed = "Haley";
        HaleyWakeLoop l = new HaleyWakeLoop(root, new HaleyWakeBudget());
        l.setPin(trained());
        List<Integer> real = rows(haleyClips, 1, LINE, 2f);
        java.util.Random random = new java.util.Random(7);
        float[][] sound = new float[80][];
        for (int i = 0; i < sound.length; i++) {
            sound[i] = haleyClips.x[real.get(0)].clone();
            for (int j = 0; j < 24; j++) sound[i][j * 8] += 6f + (float) random.nextGaussian() * 0.3f;
        }
        for (int i = 0; i < 40; i++) {
            wake(l, haleyClips.base[real.get(i)], haleyClips.x[real.get(i)], AGREE, "what time is it");
            wake(l, 0.7f, sound[i], NO, "not you");
        }
        Files.write(new File(l.haley.data, HaleyWakeWiring.PLAN).toPath(), ("0,80,80\n").getBytes(StandardCharsets.UTF_8));
        String did = HaleyWakeWiring.learnOnce("Haley", l, parts(), IDLE, () -> false, hour);
        say("SYNTHETIC false wake, a layer that holds back: " + did);
        check(code(did) == HaleyWakeAdoption.SHADOW, "holding the repeated false wake back passes the held-out check: " + did);
        HaleyWakeLayer ch = l.live().challenger;
        check(ch.kind == HaleyWakeLayer.SUPPRESS && l.live().current == null, "tried silently first");
        int[] base = sealed(null), with = sealed(ch);
        check(with[0] >= base[0] && with[1] >= base[1], "and gives up nothing on the real sealed set: " + with[0] + " " + with[1]);
        // She still wakes on it during the trial; each denial is a false wake the layer would have avoided.
        for (int i = 40; i < 46; i++) wake(l, 0.7f, sound[i], NO, "not you");
        check(l.live().current == null, "not adopted before enough listening");
        listen(l, 31);
        HaleyWakeLoop.Live live = l.live();
        check(live.current != null && live.current.id().equals(ch.id()) && l.status(true, committed).lastCode == HaleyWakeAdoption.ADOPTED, "adopted");
        int held = 0, woke = 0;
        for (int i = 46; i < 80; i++) if (!live.current.wakes(0.7f, sound[i])) held++;
        for (int i = 40; i < 90; i++) if (live.current.wakes(haleyClips.base[real.get(i)], haleyClips.x[real.get(i)])) woke++;
        say("SYNTHETIC false wake after adoption: held back " + held + "/34 new ones (the base woke on all); real clips still waking: " + woke + "/50");
        check(held >= 30 && woke == 50, "the false wake is rejected afterwards and no real wake is lost");
    }

    /** A kill in the middle of training: it carries on and ends with the very same layer. */
    static void killed(File root, String expected) {
        HaleyWakeLoop l = seed(root);
        final int[] asked = {0};
        String part = HaleyWakeWiring.learnOnce("Haley", l, parts(), IDLE, () -> ++asked[0] > 3, hour);
        check(part.equals("train stopped"), "stopped part way: " + part);
        check(new File(l.haley.data, HaleyWakeTrainer.STATE).isFile() && new File(l.haley.data, HaleyWakeWiring.PLAN).isFile(), "its place is kept");
        check(l.live().challenger == null && l.live().current == null, "a half-trained head is never used");
        // The process dies here: a new one starts from the files alone.
        HaleyWakeLoop again = new HaleyWakeLoop(root, new HaleyWakeBudget());
        again.setPin(trained());
        String did = HaleyWakeWiring.learnOnce("Haley", again, parts(), IDLE, () -> false, hour);
        check(code(did) == 1, "finished after the kill: " + did);
        check(again.live().challenger != null && again.live().challenger.id().equals(expected), "the same layer as an unbroken training");
        check(!new File(again.haley.data, HaleyWakeTrainer.STATE).exists(), "nothing half-done is left");
    }

    // ---- Every input of the loop keeps its production caller ----

    static String source(File repo, String path) throws Exception {
        String s = new String(Files.readAllBytes(new File(repo, path).toPath()), StandardCharsets.UTF_8);
        // Comments do not count as callers.
        return s.replaceAll("(?s)/\\*.*?\\*/", "").replaceAll("(?m)^\\s*//.*$", "");
    }

    static void calls(File repo, String path, String... needles) throws Exception {
        String s = source(repo, path);
        for (String n : needles) check(s.contains(n), path.substring(path.lastIndexOf('/') + 1) + " no longer calls " + n);
    }

    static void callers(File repo) throws Exception {
        String main = "android/app/src/main/java/com/local/haley/agent/", voice = "android/app/src/haleyVoice/java/com/local/haley/agent/";
        // The detector: its pin, every frame score, learning's say on each frame, the custom head.
        calls(repo, voice + "PackagedBackgroundWake.java", "HaleyWakeLearning.detector(", "HaleyWakeLearning.frame(", "HaleyWakeLearning.judge(",
                "HaleyWakeLearning.headDetects(", ".observe(", ".judge(", "model::features");
        calls(repo, voice + "HaleyTrainedWake.java", "j.wake(score, heard)", "publish(score, heard)");
        // The microphone loop: listening time, each wake, the half second after it, the hand-off.
        calls(repo, main + "HaleyBackgroundWakeService.java", "HaleyWakeLearning.listened(", "HaleyWakeLearning.woke(", "HaleyWakeLearning.after(",
                "HaleyWakeLearning.rearm(", "HaleyWakeSchedule.");
        // Both places a wake's conversation runs: claim, every spoken request, the end.
        calls(repo, main + "HaleyAssistantSessionService.java", "HaleyWakeLearning.claimPanel(", "HaleyWakeLearning.said(", "HaleyWakeLearning.sessionEnded(",
                "HaleyWakeLearning.listening(wakeAttempt)", "HaleyWakeLearning.technical(getContext(), wakeAttempt)", "HaleyWakeLearning.END_TIMED_OUT", "wakeTimedOut = true",
                "if (HaleyOtherListener.TIMED_OUT.equals(reason)) wakeTimedOut = true;");
        calls(repo, main + "HaleyOtherListener.java", "return TIMED_OUT;");
        calls(repo, main + "HaleyVisibleVoice.java", "HaleyWakeLearning.claimPanel(", "HaleyWakeLearning.said(", "HaleyWakeLearning.sessionEnded(",
                "HaleyWakeLearning.listening(wakeAttempt)", "HaleyWakeLearning.END_CONVERSATION", "HaleyWakeLearning.END_TECHNICAL",
                "HaleyWakeLearning.beginChange(", "HaleyWakeLearning.commitChange(", "HaleyWakeLearning.abortChange(");
        // Learning's own inputs to the loop.
        calls(repo, main + "HaleyWakeLearning.java", "loop.frame(", "loop.woke(", "loop.listened(", "loop.rearm()", "loop.checker(", "loop.example(",
                "loop.shadowed(", "loop.heard(", "loop.carriedOut(", "loop.dismissed(", "loop.endedFor(", "loop.cutOff(", "l.setPin(", "l.live()", "l.undo(",
                "HaleyWakeParts.checker(", "HaleyWakeParts.extractor(", "l.status(true, phrase)", "l.status(false, phrase)", "PROXY_SWIPE", "PROXY_SILENCE",
                // The recorded clips, the technical failures and the clear button.
                "HaleyWakeClips.make(HaleyWakeClipKey.seal(), heard, upTo)", "HaleyMediaPlaying.now(c)", "loop.technical(", "l.clearClips(", "s.clipsReal", "s.clipsFalse", "s.clipBytes",
                "getNoBackupFilesDir()");
        calls(repo, main + "HaleyWakeClipKey.java", "\"AndroidKeyStore\"", "HaleyWakeClips.aes(key)");
        // Training in downtime, with the real parts.
        calls(repo, main + "HaleyWakeSchedule.java", "parts.seal = HaleyWakeClipKey.seal()", "HaleyWakeWiring.learnOnce(", "HaleyWakeParts.extractor(", "HaleyWakeParts.bundle(", "HaleyWakeParts.checker(", "HaleyWakeParts.kokoro(");
        calls(repo, main + "HaleyWakeParts.java", "\"HaleyWakeFrontEnd\"", "\"HaleyWakeSpotCheck\"", "HaleyWakeBundle.ASSET", "HaleyWakeBundle.read(");
        calls(repo, main + "HaleyWakeWiring.java", ".propose(", "loop.changed()", "HaleyWakeUse.read(", "relearn(store, epoch, loop.budget, pin, extractor, parts.seal, waits)");
        calls(repo, voice + "HaleyWakeFrontEnd.java", "public synchronized float score()");
        calls(repo, main + "HaleyWakeLoop.java", "HaleyWakeClips.add(", "HaleyWakeClips::clear", "HaleyWakeUse.add(", "a.judge(", "a.demote(", ".undo(data, hourIndex)", "HaleyWakeAdoption.pair(");
        check(new File(repo, voice + "HaleyWakeFrontEnd.java").isFile() && new File(repo, voice + "HaleyWakeSpotCheck.java").isFile(), "the extractor and the checker exist");
        // The statistics reach the screen.
        calls(repo, main + "HaleyVoiceSettings.java", "HaleyWakeLearning.status(");
        calls(repo, "lib/services/haley_wake_training.dart", "m['stores']", "'wakeLearning'");
        calls(repo, "lib/screens/settings/haley_wake_training_section.dart", "s.stores", "one.wakesText", "one.trainingText", "one.clipsText",
                "'clearHaleyClips'", "'clearCustomClips'", "one.clearClipsWarning", "HaleyWakeTraining.keptText");
        calls(repo, "lib/services/haley_wake_training.dart", "count('clipBytes')", "voices or the", "backed up, shared or sent anywhere");
        calls(repo, "assets/haley/privacy.md", "keeps a short recording", "other people's voices or the television", "Delete recorded clips");
        // Nothing still tells the owner that only numbers are kept.
        for (String path : new String[] {"lib/services/haley_wake_training.dart", "lib/screens/settings/haley_wake_training_section.dart", "lib/screens/settings/haley_wake_settings_screen.dart"}) {
            String text = new String(Files.readAllBytes(new File(repo, path).toPath()), StandardCharsets.UTF_8);
            check(!text.contains("numbers only") && !text.contains("never audio") && !text.contains("Audio stays on this phone and is not"), path + " no longer says only numbers are kept");
        }
        calls(repo, "lib/screens/settings/haley_wake_settings_screen.dart", "HaleyWakeTrainingSection(", "HaleyWakeTraining.confirmWordChange(");
        // One way to change the word, and it cannot skip the warning: only the trial writes the
        // preference, only Haley's own screen starts the trial, and it asks learning first.
        int writers = 0, starters = 0;
        for (String dir : new String[] {main, voice}) {
            for (File f : new File(repo, dir).listFiles()) {
                String name = f.getName();
                if (!name.endsWith(".java")) continue;
                String s = source(repo, dir + name);
                if (s.contains("preference.activate(")) { writers++; check(name.equals("PackagedWakeTrial.java"), "the wake word is written only by the trial: " + name); }
                if (s.contains("tryWakePhrase(candidate, eraseConfirmed, result)")) { starters++; check(name.equals("HaleyVisibleVoice.java"), "the trial is started in one place: " + name); }
            }
        }
        check(writers == 1 && starters == 1, "one way to change the wake word: " + writers + " " + starters);
        String visible = source(repo, main + "HaleyVisibleVoice.java");
        int begin = visible.indexOf("HaleyWakeLearning.beginChange(");
        check(begin > 0 && visible.indexOf("confirm_needed", begin) > begin, "an unconfirmed erasing change is answered confirm_needed, before any trial");
    }
}
