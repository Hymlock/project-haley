package com.local.haley.agent;

import java.io.File;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/**
 * The wiring between the starter set and the phone (WAKE-LOOP-DESIGN Part 2 item 3): what runs
 * next for the active custom word (render Kokoro's clips, train the first head, or why neither),
 * one pass of it through HaleyWakeDowntime, and the check on each of the owner's takes before it
 * is kept in memory. The Android side (HaleyWakeSchedule, HaleyWakeTakes) only supplies the
 * phone's conditions, the microphone and the parts. Plain Java, so it is tested on the PC.
 */
final class HaleyWakeWiring {
    static final String RENDER = "render", TRAIN = "train";

    private HaleyWakeWiring() { }

    /**
     * What may run next: RENDER, TRAIN, or why not. Rendering needs only the extractor and
     * Kokoro; the first head also needs the owner's takes and the bundled negatives.
     */
    static String next(boolean custom, boolean on, boolean trained, boolean extractor, boolean kokoroDone,
                       boolean kokoro, boolean ownerTakes, boolean negatives) {
        if (!custom) return "not a custom word";
        if (!on) return "learning off or paused";
        if (trained) return "first head already trained";
        if (!extractor) return "waiting for the feature extractor";
        if (!kokoroDone) return kokoro ? RENDER : "Kokoro voice files missing";
        if (!ownerTakes) return "waiting for the owner's takes";
        if (!negatives) return "waiting for the bundled negatives";
        return TRAIN;
    }

    /**
     * One pass for [phrase] (the committed wake phrase, never stored): decides, then renders or
     * trains until done or downtime ends. A wake or a reply ([yield]) counts as the panel opening,
     * so the runner stops at once and saves where it was. Returns what happened, without words.
     */
    static String runOnce(String phrase, HaleyWakeStore store, HaleyWakeBudget budget, HaleyWakeExtractor extractor,
                          HaleyWakeNegatives negatives, HaleyWakeKokoro kokoro, HaleyWakeDowntime.Gate gate,
                          HaleyWakeKokoro.Yield yield) {
        long epoch = store.epoch();
        HaleyWakeStarter starter = new HaleyWakeStarter(store, epoch, budget);
        boolean custom = phrase != null && starter.isWord(phrase);
        boolean on = store.mode() == HaleyWakeStore.Mode.ON;
        boolean trained = custom && HaleyWakeTrainer.challenger(store, epoch) != null;
        int version = extractor == null ? 0 : extractor.version(), dims = extractor == null ? 0 : extractor.dimensions();
        boolean usable = extractor != null && version > 0 && dims > 0;
        boolean kokoroDone = usable && custom && !starter.kokoro(version, dims).isEmpty();
        boolean takes = usable && custom && starter.owner(version, dims).size() >= HaleyWakeStarter.MIN_TAKES;
        boolean bundled = usable && negatives != null && negatives.version() == version && negatives.dimensions() == dims;
        boolean voices = kokoro != null && kokoro.voices() != null && !kokoro.voices().isEmpty();
        String step = next(custom, on, trained, usable, kokoroDone, voices, takes, bundled);
        HaleyWakeKokoro.Yield waits = yield == null ? () -> false : yield;
        HaleyWakeDowntime.Gate g = HaleyWakeStarter.yielding(gate, waits);
        if (RENDER.equals(step)) {
            HaleyWakeDowntime.Result r = HaleyWakeDowntime.run(starter.renderJob(phrase, kokoro, extractor, waits), g, false, store, epoch);
            return "render " + r.name().toLowerCase(Locale.ROOT);
        }
        if (TRAIN.equals(step)) {
            HaleyWakeTrainer trainer = new HaleyWakeTrainer(starter, negatives, version, dims);
            String why = trainer.notReady();
            if (why != null) return why;
            return "train " + trainer.trainFirstHead(g).name().toLowerCase(Locale.ROOT);
        }
        return step;
    }

    // ---- Learning for the active word, "Haley" or custom: train, check, keep or refuse ----

    /** What the phone supplies to learning. Any of them may be missing; then learning waits and says why. */
    static final class Parts {
        HaleyWakeExtractor extractor;
        HaleyWakeBundle bundle;
        HaleyWakeKokoro kokoro;
        HaleyWakeChecker checker;
        /** Opens the recorded clips (null: they stay shut and only the kept numbers are used). */
        HaleyWakeClips.Seal seal;
    }

    /**
     * Learning from use starts once START_AT wakes have a label (real or false), of which "Haley"
     * needs MIN_USE real ones to train on; every later step waits for RETRAIN_EVERY new ones
     * (owner, Dec 13: short steps).
     */
    static final int START_AT = 24, MIN_USE = 12, RETRAIN_EVERY = 20;
    /** Recorded clips worked out again in one go before the store's lock is let go. */
    static final int RELEARN_STEP = 10;

    /**
     * What the recorded clips are kept for. The numbers learning works on come out of the
     * detector built into the app; after an update with a new detector the old numbers no
     * longer fit and are dropped. Every kept clip whose numbers are missing under the detector
     * now in use is run through it again, so what the owner's own wakes taught is not lost.
     * Returns how many were worked out; stops when the phone is needed ([yield]). A clip that
     * can no longer be opened is deleted.
     */
    static int relearn(HaleyWakeStore store, long epoch, HaleyWakeBudget budget, HaleyWakePin pin, HaleyWakeExtractor extractor,
                       HaleyWakeClips.Seal seal, HaleyWakeKokoro.Yield yield) {
        final int version = extractor.version(), dims = extractor.dimensions();
        final int[] done = {0};
        final boolean[] more = {true};
        while (more[0] && !yield.now()) {
            more[0] = false;
            boolean ran = store.withData(epoch, false, data -> {
                List<HaleyWakeClips.Entry> clips = HaleyWakeClips.list(data);
                if (clips.isEmpty()) return;
                java.util.Set<Long> have = new java.util.HashSet<>();
                for (HaleyWakeUse.Sample s : HaleyWakeUse.read(data, pin.tag(), version, dims)) have.add(s.attempt);
                int step = 0;
                for (HaleyWakeClips.Entry c : clips) {
                    if (have.contains((long) (int) c.attempt)) continue;
                    if (step++ >= RELEARN_STEP) { more[0] = true; return; }
                    float[] sound = HaleyWakeClips.sound(seal, c.file);
                    if (sound == null) { c.file.delete(); continue; }
                    float[] x = extractor.features(sound, sound.length);
                    float base = pin.scored() ? extractor.score() : Float.NaN;
                    java.util.Arrays.fill(sound, 0f);
                    if (x == null || (pin.scored() && !Float.isFinite(base))) return; // the detector cannot run now: next time
                    HaleyWakeUse.add(data, budget, pin.tag(), version, c.real, c.attempt, base, x);
                    done[0]++;
                }
            });
            if (!ran) break;
        }
        return done[0];
    }
    static final String PLAN = "train.plan";

    /** One held-out row: what it is, the detector's score then, its features, and whether the base detector takes it. */
    static final class Held {
        final boolean positive, baseWakes;
        final float base;
        final float[] x;
        Held(boolean positive, boolean baseWakes, float base, float[] x) { this.positive = positive; this.baseWakes = baseWakes; this.base = base; this.x = x; }
    }

    /** {real wakes caught, false wakes rejected} of [layer] (null: the base detector alone) on the held-out rows. */
    static int[] score(HaleyWakeLayer layer, List<Held> held) {
        int caught = 0, rejected = 0;
        for (Held h : held) {
            boolean wakes = layer == null ? h.baseWakes : layer.wakes(h.base, h.x);
            if (h.positive && wakes) caught++;
            if (!h.positive && !wakes) rejected++;
        }
        return new int[] {caught, rejected};
    }

    /**
     * The held-out rows a new layer is checked on, never trained on: for "Haley" the bundled sealed
     * clip set (held-out voices, near names, continuous speech) and one in five of the owner's own
     * examples; for a custom word its sealed starter clips with what the spotter said of each, the
     * sealed bundled sources (which the head may not wake on at all) and the same share of use.
     */
    static List<Held> held(boolean haley, HaleyWakeStarter starter, HaleyWakeBundle bundle, List<HaleyWakeUse.Sample> use, HaleyWakePin pin) {
        List<Held> out = new ArrayList<>();
        if (haley) {
            for (int i = 0; i < bundle.count(); i++) {
                int k = bundle.kind[i];
                if (k < HaleyWakeBundle.SEALED_HALEY) continue;
                out.add(new Held(k == HaleyWakeBundle.SEALED_HALEY, bundle.base[i] > pin.threshold, bundle.base[i], bundle.x[i]));
            }
        } else {
            HaleyWakeStarter.Split s = starter.split(bundle, bundle.version, bundle.dims);
            if (s == null) return out;
            for (float[] x : s.sealedOwner) out.add(new Held(true, s.spotted.getOrDefault(x, true), Float.NaN, x));
            for (float[] x : s.sealedKokoro) out.add(new Held(true, s.spotted.getOrDefault(x, true), Float.NaN, x));
            for (float[] x : s.sealedAlike) out.add(new Held(false, s.spotted.getOrDefault(x, false), Float.NaN, x));
            for (float[] x : s.sealedBundled) out.add(new Held(false, false, Float.NaN, x));
        }
        // Every kept example was a moment she woke on; the base alone would have on its own line.
        for (HaleyWakeUse.Sample u : use) if (u.held) out.add(new Held(u.positive, !haley || !pin.scored() || u.base > pin.threshold, u.base, u.x));
        return out;
    }

    /** The rows a layer trains on, or null when there is not enough yet. */
    static HaleyWakeStarter.Split rows(boolean haley, HaleyWakeStarter starter, HaleyWakeBundle bundle, List<HaleyWakeUse.Sample> use) {
        HaleyWakeStarter.Split s;
        if (haley) {
            // The pinned model's score is one more feature of every row (HaleyWakeLayer.with).
            s = new HaleyWakeStarter.Split();
            s.trainKokoro.addAll(bundle.scored(HaleyWakeBundle.HALEY));
            s.trainNegative.addAll(bundle.scored(HaleyWakeBundle.NEGATIVE));
        } else {
            s = starter.split(bundle, bundle.version, bundle.dims);
            if (s == null) return null;
        }
        for (HaleyWakeUse.Sample u : use) {
            if (u.held) continue;
            (u.positive ? s.trainOwner : s.trainNegative).add(haley ? HaleyWakeLayer.with(u.x, u.base) : u.x);
        }
        if (haley && s.trainOwner.size() < MIN_USE) return null;
        return s.trainNegative.isEmpty() || s.trainOwner.size() + s.trainKokoro.size() == 0 ? null : s;
    }

    /**
     * One downtime pass of learning for the active word. In order: a head left by a stop or a
     * kill is checked first; a custom word's Kokoro clips are rendered; when there are enough
     * new examples a head is trained (resumable) and checked on the held-out rows against what
     * is in use; it becomes the challenger in the shadow only when it is better, and is refused
     * and recorded otherwise. One challenger at a time. Returns what happened, without words.
     */
    static String learnOnce(String phrase, HaleyWakeLoop loop, Parts parts, HaleyWakeDowntime.Gate gate,
                            HaleyWakeKokoro.Yield yield, long hour) {
        HaleyWakeStore store = loop.activeStore();
        String id = HaleyWakeWord.id(phrase);
        if (id.isEmpty() || !id.equals(store.wordId())) return "waiting for word change";
        if (store.mode() != HaleyWakeStore.Mode.ON) return "learning off or paused";
        boolean haley = HaleyWakeWord.isHaley(id);
        HaleyWakeExtractor extractor = parts.extractor;
        int version = extractor == null ? 0 : extractor.version(), dims = extractor == null ? 0 : extractor.dimensions();
        if (version <= 0 || dims <= 0) return "waiting for the feature extractor";
        HaleyWakeBundle bundle = parts.bundle;
        if (bundle == null || bundle.version != version || bundle.dims != dims
                || (!extractor.modelHash().isEmpty() && !extractor.modelHash().equals(bundle.modelHash))) return "waiting for the bundled negatives";
        HaleyWakePin pin = loop.pin();
        long epoch = store.epoch();
        HaleyWakeStarter starter = new HaleyWakeStarter(store, epoch, loop.budget);
        starter.checker = parts.checker;
        final HaleyWakeAdoption[] record = {null};
        final List<HaleyWakeUse.Sample> use = new ArrayList<>();
        final String[] plan = {null};
        boolean read = store.withData(epoch, false, data -> {
            record[0] = HaleyWakeAdoption.load(data, pin.tag());
            use.addAll(HaleyWakeUse.read(data, pin.tag(), version, dims));
            plan[0] = HaleyWakeFiles.read(new File(data, PLAN));
        });
        if (!read) return "learning off or paused";
        HaleyWakeAdoption a = record[0];
        if (HaleyWakeTrainer.challenger(store, epoch) != null) return check(loop, store, epoch, starter, bundle, use, pin, plan[0], hour);
        if (!HaleyWakeAdoption.NONE.equals(a.challenger)) return "challenger in the shadow";
        if (a.quarantined(hour)) return "quarantined";
        if (haley && !pin.scored()) return "spotter in use: watching only";
        HaleyWakeKokoro.Yield waits = yield == null ? () -> false : yield;
        if (parts.seal != null) {
            int again = relearn(store, epoch, loop.budget, pin, extractor, parts.seal, waits);
            if (again > 0) return "clips worked out again: " + again;
        }
        HaleyWakeDowntime.Gate g = HaleyWakeStarter.yielding(gate, waits);
        if (!haley) {
            HaleyWakeKokoro kokoro = parts.kokoro;
            boolean voices = kokoro != null && kokoro.voices() != null && !kokoro.voices().isEmpty();
            String step = next(true, true, false, true, !starter.kokoro(version, dims).isEmpty(), voices,
                    starter.owner(version, dims).size() >= HaleyWakeStarter.MIN_TAKES, true);
            if (RENDER.equals(step)) {
                HaleyWakeDowntime.Result r = HaleyWakeDowntime.run(starter.renderJob(phrase, kokoro, extractor, waits), g, false, store, epoch);
                return "render " + r.name().toLowerCase(Locale.ROOT);
            }
            if (!TRAIN.equals(step)) return step;
        }
        long newest = -1;
        int fresh = 0;
        for (HaleyWakeUse.Sample u : use) { newest = Math.max(newest, u.attempt); if (u.attempt > a.trainedUpTo) fresh++; }
        // The first step from use waits for START_AT labelled wakes, each later one for RETRAIN_EVERY new ones.
        // (A custom word's very first head comes from its starter set and waits for neither.)
        if (a.trainedCount >= 0 ? fresh < RETRAIN_EVERY : haley && use.size() < START_AT) return "waiting for more examples";
        // The plan survives a stop: a resumed training is the same kind from the same examples, or starts again.
        int kind = haley ? a.nextKind() : HaleyWakeLayer.DETECTOR;
        if (haley && plan[0] != null && plan[0].trim().matches("[0-1],\\d+,-?\\d+")) kind = plan[0].trim().charAt(0) - '0';
        HaleyWakeTrainer trainer = new HaleyWakeTrainer(starter, bundle, version, haley ? dims + 1 : dims, () -> rows(haley, starter, bundle, use));
        trainer.kind = kind;
        trainer.baseLine = pin.threshold;
        String why = trainer.notReady();
        if (why != null) return haley || !"not enough examples yet".equals(why) ? "waiting for more examples" : "starter set not usable";
        if (plan[0] == null) {
            final String text = kind + "," + use.size() + "," + newest + "\n";
            if (!store.withData(epoch, false, data -> HaleyWakeFiles.writeDurably(new File(data, PLAN), text))) return "learning off or paused";
            plan[0] = text;
        }
        HaleyWakeDowntime.Result r = trainer.train(g, !haley && a.trainedCount < 0);
        if (r != HaleyWakeDowntime.Result.DONE) return "train " + r.name().toLowerCase(Locale.ROOT);
        return check(loop, store, epoch, starter, bundle, use, pin, plan[0], hour);
    }

    /** The held-out check of a trained head against what is in use; the head's own files are cleared either way. */
    private static String check(HaleyWakeLoop loop, HaleyWakeStore store, long epoch, HaleyWakeStarter starter, HaleyWakeBundle bundle,
                                List<HaleyWakeUse.Sample> use, HaleyWakePin pin, String plan, long hour) {
        HaleyWakeTrainer.Challenger trained = HaleyWakeTrainer.challenger(store, epoch);
        boolean haley = HaleyWakeWord.isHaley(store.wordId());
        boolean planned = plan != null && plan.trim().matches("[0-2],\\d+,-?\\d+");
        final int kind = planned ? plan.trim().charAt(0) - '0' : -1;
        final int count = planned ? Integer.parseInt(plan.trim().split(",")[1]) : 0;
        final long upTo = planned ? Long.parseLong(plan.trim().split(",")[2]) : -1;
        final boolean usable = trained != null && planned && (kind == HaleyWakeLayer.DETECTOR) != haley && (!haley || pin.scored());
        final List<Held> held = usable ? held(haley, starter, bundle, use, pin) : new ArrayList<>();
        final int[] verdict = {-1};
        final String[] numbers = {""};
        boolean done = store.withData(epoch, false, data -> {
            if (usable) {
                HaleyWakeLayer layer = new HaleyWakeLayer(kind, HaleyWakeLayer.floor(kind, pin.threshold), trained.head);
                HaleyWakeAdoption a = HaleyWakeAdoption.load(data, pin.tag());
                int[] now = score(a.currentLayer(data), held), then = score(layer, held);
                verdict[0] = a.propose(data, layer, now, then, hour, count, upTo);
                // For the diagnostics line: counts only.
                numbers[0] = " (held-out: caught " + now[0] + " -> " + then[0] + ", rejected " + now[1] + " -> " + then[1] + " of " + held.size() + ")";
            }
            for (String name : new String[] {HaleyWakeHead.FILE, HaleyWakeTrainer.CHALLENGER, HaleyWakeTrainer.STATE, PLAN}) {
                File f = new File(data, name);
                if (f.exists() && !f.delete()) throw new java.io.IOException("kept " + name);
            }
        });
        if (!done) return "learning off or paused";
        loop.changed();
        return verdict[0] < 0 ? "trained head dropped" : "trained: " + verdict[0] + numbers[0];
    }

    // ---- The owner's takes ----

    static final int RATE = 16000;
    /** 20 ms frames. */
    static final int FRAME = RATE / 50;
    static final float SILENT = 0.01f, QUIET = 0.05f, CLIPPED = 0.99f;
    static final double MAX_CLIPPED = 0.005;
    static final int MIN_MS = 250, MAX_MS = 2000, PAD_MS = 100;

    /** One take: the trimmed audio, or the problem the owner is told about (and then nothing is kept). */
    static final class Take {
        final float[] audio;
        final String problem;
        Take(float[] audio, String problem) { this.audio = audio; this.problem = problem; }
    }

    /**
     * Checks one recording of the owner saying the word once and trims it to the voice with a
     * little room on each side. Problems: "nothing heard", "too quiet", "too loud", "too short",
     * "too long", "cut off".
     */
    static Take checkTake(float[] pcm, int n) {
        if (pcm == null || n <= 0 || n > pcm.length) return new Take(null, "nothing heard");
        float peak = 0f;
        int clipped = 0;
        for (int i = 0; i < n; i++) {
            float a = Math.abs(pcm[i]);
            if (!Float.isFinite(a)) return new Take(null, "nothing heard");
            peak = Math.max(peak, a);
            if (a >= CLIPPED) clipped++;
        }
        if (peak < SILENT) return new Take(null, "nothing heard");
        if (clipped > MAX_CLIPPED * n) return new Take(null, "too loud");
        int frames = n / FRAME;
        if (frames == 0) return new Take(null, "nothing heard");
        double[] rms = new double[frames];
        double loudest = 0;
        for (int f = 0; f < frames; f++) {
            double sum = 0;
            for (int i = f * FRAME; i < (f + 1) * FRAME; i++) sum += pcm[i] * (double) pcm[i];
            rms[f] = Math.sqrt(sum / FRAME);
            loudest = Math.max(loudest, rms[f]);
        }
        if (peak < QUIET) return new Take(null, "too quiet");
        double line = Math.max(SILENT / 2, loudest * 0.15);
        int first = -1, last = -1;
        for (int f = 0; f < frames; f++) {
            if (rms[f] >= line) {
                if (first < 0) first = f;
                last = f;
            }
        }
        if (first < 0) return new Take(null, "nothing heard");
        if (first == 0 || last == frames - 1) return new Take(null, "cut off");
        int voicedMs = (last - first + 1) * 20;
        if (voicedMs < MIN_MS) return new Take(null, "too short");
        if (voicedMs > MAX_MS) return new Take(null, "too long");
        int pad = PAD_MS * RATE / 1000;
        int from = Math.max(0, first * FRAME - pad), to = Math.min(n, (last + 1) * FRAME + pad);
        float[] out = new float[to - from];
        System.arraycopy(pcm, from, out, 0, out.length);
        return new Take(out, null);
    }
}
