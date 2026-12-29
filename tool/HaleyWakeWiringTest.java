package com.local.haley.agent;

import java.io.File;

/**
 * PC checks for the starter wiring (HaleyWakeWiring, HaleyWakeKokoroAudio), with the fake
 * extractor, Kokoro and negatives of HaleyWakeStarterTest. Usage: java ... HaleyWakeWiringTest <empty folder>
 */
public final class HaleyWakeWiringTest {
    private static int passed;
    private static void check(boolean ok, String what) {
        if (!ok) throw new AssertionError(what);
        passed++;
    }

    static final String WORD = HaleyWakeStarterTest.WORD;

    public static void main(String[] args) {
        File work = new File(args[0]);
        decisions();
        schedule(new File(work, "schedule"));
        takes();
        audio();
        System.out.println("PASS " + passed + " checks");
    }

    static void decisions() {
        check(HaleyWakeWiring.next(false, true, false, true, false, true, true, true).equals("not a custom word"), "Haley or no word: nothing");
        check(HaleyWakeWiring.next(true, false, false, true, false, true, true, true).equals("learning off or paused"), "off or paused: nothing");
        check(HaleyWakeWiring.next(true, true, true, true, true, true, true, true).equals("first head already trained"), "trained once only");
        check(HaleyWakeWiring.next(true, true, false, false, false, true, true, true).equals("waiting for the feature extractor"), "needs the extractor");
        check(HaleyWakeWiring.next(true, true, false, true, false, true, false, false).equals(HaleyWakeWiring.RENDER), "renders before the takes");
        check(HaleyWakeWiring.next(true, true, false, true, false, false, true, true).equals("Kokoro voice files missing"), "no Kokoro files");
        check(HaleyWakeWiring.next(true, true, false, true, true, true, false, true).equals("waiting for the owner's takes"), "train needs the takes");
        check(HaleyWakeWiring.next(true, true, false, true, true, true, true, false).equals("waiting for the bundled negatives"), "train needs the negatives");
        check(HaleyWakeWiring.next(true, true, false, true, true, true, true, true).equals(HaleyWakeWiring.TRAIN), "then the first head");
    }

    static void schedule(File root) {
        HaleyWakeStore store = HaleyWakeStarterTest.store(root, WORD);
        HaleyWakeBudget budget = new HaleyWakeBudget();
        HaleyWakeStarterTest.FakeExtractor extractor = new HaleyWakeStarterTest.FakeExtractor();
        HaleyWakeStarterTest.FakeKokoro kokoro = new HaleyWakeStarterTest.FakeKokoro(10);
        HaleyWakeStarterTest.FakeNegatives negatives = new HaleyWakeStarterTest.FakeNegatives(600, 12);
        HaleyWakeDowntime.Gate battery = () -> HaleyWakeStarterTest.idle(false, 80);
        HaleyWakeDowntime.Gate charging = () -> HaleyWakeStarterTest.idle(true, 30);
        HaleyWakeDowntime.Gate screen = () -> new HaleyWakeDowntime.Conditions(true, false, false, false, false, true, 100);

        check(HaleyWakeWiring.runOnce("Haley", store, budget, extractor, negatives, kokoro, battery, () -> false)
                .equals("not a custom word"), "another phrase than the store's word does nothing");
        check(HaleyWakeWiring.runOnce(WORD, store, budget, null, negatives, kokoro, battery, () -> false)
                .equals("waiting for the feature extractor"), "no extractor yet: says so");
        check(HaleyWakeWiring.runOnce(WORD, store, budget, extractor, negatives, null, battery, () -> false)
                .equals("Kokoro voice files missing"), "no Kokoro: says so");

        check(HaleyWakeWiring.runOnce(WORD, store, budget, extractor, negatives, kokoro, screen, () -> false)
                .equals("render stopped"), "screen on: rendering waits");
        check(kokoro.renders == 0, "nothing rendered with the screen on");
        check(HaleyWakeWiring.runOnce(WORD, store, budget, extractor, negatives, kokoro, battery, () -> true)
                .equals("render stopped"), "a wake or a reply: rendering stops at once");
        check(kokoro.renders == 0, "nothing rendered while yielding");

        final int[] asked = {0};
        String part = HaleyWakeWiring.runOnce(WORD, store, budget, extractor, negatives, kokoro, battery, () -> ++asked[0] > 20);
        check(part.equals("render stopped") && kokoro.renders > 0 && kokoro.renders < 30, "a wake mid-run stops it after a few clips: " + part + " " + kokoro.renders);
        int before = kokoro.renders;
        check(HaleyWakeWiring.runOnce(WORD, store, budget, extractor, negatives, kokoro, battery, () -> false)
                .equals("render done"), "resumes on battery above half and finishes");
        int planned = HaleyWakeStarter.plan(WORD, kokoro.voices().size()).size();
        check(kokoro.renders == planned, "every clip rendered exactly once across the stop: " + kokoro.renders + " of " + planned + " (" + before + " before)");

        check(HaleyWakeWiring.runOnce(WORD, store, budget, extractor, negatives, kokoro, battery, () -> false)
                .equals("waiting for the owner's takes"), "then waits for the owner's takes");
        HaleyWakeStarter starter = new HaleyWakeStarter(store, store.epoch(), budget);
        check(starter.ownerTakes(WORD, HaleyWakeStarterTest.ownerAudio(4, 0.2), extractor), "the owner's takes are kept as features");
        check(HaleyWakeWiring.runOnce(WORD, store, budget, extractor, null, kokoro, battery, () -> false)
                .equals("waiting for the bundled negatives"), "no negatives: says so");
        check(HaleyWakeWiring.runOnce(WORD, store, budget, extractor, negatives, kokoro, battery, () -> false)
                .equals("train stopped"), "the first head waits for charging");
        check(HaleyWakeWiring.runOnce(WORD, store, budget, extractor, negatives, kokoro, charging, () -> false)
                .equals("train done"), "trains while charging");
        check(HaleyWakeTrainer.challenger(store, store.epoch()) != null, "the head is kept as the challenger");
        check(HaleyWakeWiring.runOnce(WORD, store, budget, extractor, negatives, kokoro, charging, () -> false)
                .equals("first head already trained"), "only once");

        check(store.erase(HaleyWakeStore.Mode.OFF, store.wordId()), "Off erases");
        check(HaleyWakeWiring.runOnce(WORD, store, budget, extractor, negatives, kokoro, charging, () -> false)
                .equals("learning off or paused"), "nothing runs while learning is off");
    }

    static float[] tone(int n, int from, int to, float amp, double hz) {
        float[] x = new float[n];
        for (int i = from; i < to && i < n; i++) x[i] = (float) (amp * Math.sin(2 * Math.PI * hz * i / 16000.0));
        return x;
    }

    static void takes() {
        int n = 3 * 16000;
        check("nothing heard".equals(HaleyWakeWiring.checkTake(new float[n], n).problem), "silence");
        check("nothing heard".equals(HaleyWakeWiring.checkTake(null, 0).problem), "no audio");
        HaleyWakeWiring.Take good = HaleyWakeWiring.checkTake(tone(n, 16000, 24000, 0.3f, 220), n);
        check(good.problem == null && good.audio != null, "a clear half-second take is kept");
        check(Math.abs(good.audio.length - (8000 + 3200)) <= 640, "trimmed to the voice plus 100 ms each side: " + good.audio.length);
        check("too quiet".equals(HaleyWakeWiring.checkTake(tone(n, 16000, 24000, 0.03f, 220), n).problem), "too quiet");
        float[] loud = new float[n];
        for (int i = 16000; i < 24000; i++) loud[i] = (i / 40) % 2 == 0 ? 1f : -1f;
        check("too loud".equals(HaleyWakeWiring.checkTake(loud, n).problem), "clipped is too loud");
        check("too short".equals(HaleyWakeWiring.checkTake(tone(n, 16000, 17600, 0.3f, 220), n).problem), "100 ms is too short");
        check("too long".equals(HaleyWakeWiring.checkTake(tone(n, 4000, 4000 + 40000, 0.3f, 220), n).problem), "2.5 s is too long");
        check("cut off".equals(HaleyWakeWiring.checkTake(tone(n, 0, 8000, 0.3f, 220), n).problem), "voice at the very start is cut off");
        check("cut off".equals(HaleyWakeWiring.checkTake(tone(n, n - 8000, n, 0.3f, 220), n).problem), "voice at the very end is cut off");
    }

    static double amplitude(float[] x, int from, int to) {
        double peak = 0;
        for (int i = from; i < to; i++) peak = Math.max(peak, Math.abs(x[i]));
        return peak;
    }

    static void audio() {
        int n = 24000;
        float[] low = new float[n], high = new float[n];
        for (int i = 0; i < n; i++) {
            low[i] = (float) (0.5 * Math.sin(2 * Math.PI * 1000 * i / 24000.0));
            high[i] = (float) (0.5 * Math.sin(2 * Math.PI * 10000 * i / 24000.0));
        }
        float[] l = HaleyWakeKokoroAudio.resample(low, 24000, 16000), h = HaleyWakeKokoroAudio.resample(high, 24000, 16000);
        check(l.length == 16000 && h.length == 16000, "one second stays one second at 16 kHz");
        check(Math.abs(amplitude(l, 1000, 15000) - 0.5) < 0.02, "1 kHz passes at its level: " + amplitude(l, 1000, 15000));
        check(amplitude(h, 1000, 15000) < 0.01, "10 kHz (above the new Nyquist) does not fold back: " + amplitude(h, 1000, 15000));
        float[] ready = HaleyWakeKokoroAudio.toWake(low, 24000);
        check(ready != null && Math.abs(amplitude(ready, 0, ready.length) - HaleyWakeKokoroAudio.PEAK) < 1e-4, "a steady level");
        check(HaleyWakeKokoroAudio.toWake(new float[n], 24000) == null, "silence is no clip");
        float[] broken = low.clone();
        broken[5] = Float.NaN;
        check(HaleyWakeKokoroAudio.toWake(broken, 24000) == null, "a damaged clip is no clip");
        check(HaleyWakeKokoroAudio.toWake(low, 4000) == null, "an odd rate is no clip");
        float[] same = HaleyWakeKokoroAudio.toWake(low, 16000);
        check(same != null && same.length == n && same != low, "16 kHz is kept as a copy");
    }
}
