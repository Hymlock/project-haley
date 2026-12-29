package com.local.haley.agent;

import java.io.File;
import java.io.FileInputStream;
import java.io.InputStream;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Random;

/**
 * A simulated household run through the real loop, day after day, to answer the owner's
 * questions of Dec 13: with the labels the loop can really get and the short steps, is a
 * version that is really better adopted in ordinary use, how long does that take, and how
 * often does a worse one slip through?
 *
 * REAL: every clip's detector score and features (the pinned model on the PC), the checker's
 * verdict on every clip (the phone's spotter settings on the clip's ring with its tail,
 * tool/wake-learning/fixture_checks.py), the bundled learning set and its sealed clips, and the
 * loop, trainer and gates themselves. SIMULATED: the household: who says what and how often,
 * whether a request follows, the television. The "owner" is a mix of the training voices, not
 * one person, so a real owner's own voice may be learned better or worse than here.
 *
 * The truth the loop never sees is used only to judge the outcome: a layer is WORSE when it
 * catches fewer real wakes or wakes on more that are not, on the household's own clips or on
 * the sealed set.
 *
 * Usage: java ... HaleyWakeHouseholdTest <empty folder> <wake-learning.bin> <tool/wake-learning> [full]
 */
public final class HaleyWakeHouseholdTest {
    private static int passed;
    private static void check(boolean ok, String what) {
        if (!ok) throw new AssertionError(what);
        passed++;
    }
    private static void say(String s) { System.out.println(s); }

    static HaleyWakeBundle bundle, clips;
    static byte[] agrees;
    static final List<Integer> real = new ArrayList<>(), near = new ArrayList<>();
    static final String HASH = "59051cc19459ea9716f783f765f3e57995923189021c226feb2c5b573b2fcec7";
    static final float LINE = 0.5f;
    static final int AGREE = HaleyWakeWatcher.CHECKER_AGREE, NO = HaleyWakeWatcher.CHECKER_NO;
    static final HaleyWakeDowntime.Gate IDLE = () -> new HaleyWakeDowntime.Conditions(false, false, false, false, false, true, 90);

    static HaleyWakeBundle read(File f) throws Exception {
        try (InputStream in = new FileInputStream(f)) { return HaleyWakeBundle.read(in); }
    }

    static HaleyWakePin trained() { return new HaleyWakePin(HaleyWakePin.TRAINED, "haley", HASH, LINE, 1); }

    static HaleyWakeWiring.Parts parts() {
        HaleyWakeWiring.Parts p = new HaleyWakeWiring.Parts();
        p.extractor = new HaleyWakeExtractor() {
            public int version() { return bundle.version; }
            public int dimensions() { return bundle.dims; }
            public String modelHash() { return bundle.modelHash; }
            public float[] features(float[] audio, int length) { return null; }
        };
        p.bundle = bundle;
        return p;
    }

    /** How one household lives. */
    static final class Home {
        final String name;
        /** Times a day somebody means her; the share of wakes nobody then says anything to; the share of misses not tried again. */
        int wakes = 35;
        double silent = 0.15, giveUp = 0.05;
        /** After a wake she said nothing to, the share of times the owner wakes her again within a few seconds and asks. */
        double again = 0.3;
        /** Names like hers from the television each day, and the share of its wakes where its talk is then taken as a request. */
        int tv = 0;
        double tvTalk = 0.2;
        Home(String name) { this.name = name; }
    }

    /** {real wakes caught, woken on names that are not hers} on the household's own clips, then the sealed set's {caught, rejected}. */
    static int[] truth(HaleyWakeLayer layer) {
        int caught = 0, wrong = 0, sc = 0, sr = 0;
        for (int i : real) if (layer == null ? clips.base[i] > LINE : layer.wakes(clips.base[i], clips.x[i])) caught++;
        for (int i : near) if (layer == null ? clips.base[i] > LINE : layer.wakes(clips.base[i], clips.x[i])) wrong++;
        for (int i = 0; i < bundle.count(); i++) {
            if (bundle.kind[i] < HaleyWakeBundle.SEALED_HALEY) continue;
            boolean w = layer == null ? bundle.base[i] > LINE : layer.wakes(bundle.base[i], bundle.x[i]);
            if (bundle.kind[i] == HaleyWakeBundle.SEALED_HALEY) { if (w) sc++; } else if (!w) sr++;
        }
        return new int[] {caught, wrong, sc, sr};
    }

    static boolean worse(int[] t, int[] base) { return t[0] < base[0] || t[1] > base[1] || t[2] < base[2] || t[3] < base[3]; }
    static boolean better(int[] t, int[] base) { return !worse(t, base) && (t[0] > base[0] || t[1] < base[1]); }
    static String told(int[] t) { return "household " + t[0] + "/" + real.size() + " caught, " + t[1] + "/" + near.size() + " wrong; sealed " + t[2] + " caught, " + t[3] + " rejected"; }

    /** What happened in one run. */
    static final class Run {
        int adoptedDay = -1, refusedHeldOut, refusedLive, shadows, demoted, adoptions, worseDays;
        int[] adopted, last2;
        boolean everWorse;
        String inUse = "", worst = "";
        String last = "";
    }

    static final class Sim {
        final HaleyWakeLoop l;
        final Home home;
        final Random random;
        long hour = 480_000, liveStamp = -1;
        HaleyWakeLoop.Live liveNow;
        Sim(File root, Home home, long seed) {
            l = new HaleyWakeLoop(root, new HaleyWakeBudget());
            l.setPin(trained());
            this.home = home;
            random = new Random(seed);
        }

        /** One thing said at [t]; true when she woke. */
        boolean utter(int i, boolean owner, long t) { return utter(i, owner, t, false) != 0; }

        /** 0: she did not wake; 1: she woke and was asked something; 2: she woke and nothing was said. */
        int utter(int i, boolean owner, long t, boolean asks) {
            float base = clips.base[i];
            float[] x = clips.x[i];
            int checker = agrees[i] == 1 ? AGREE : NO;
            if (l.liveStamp() != liveStamp) { liveStamp = l.liveStamp(); liveNow = l.live(); }
            HaleyWakeLoop.Live live = liveNow;
            boolean wake = live.current == null ? base > LINE : live.current.wakes(base, x);
            if (!wake) {
                if (base > LINE || (live.challenger != null && live.challenger.wakes(base, x))) l.shadowed(base, x, checker, hour, t);
                return 0;
            }
            long a = l.woke(t, 0, null, hour);
            if (a == 0) return 1;
            l.checker(a, checker);
            l.example(a, base, x, bundle.version);
            boolean words = asks || (owner ? random.nextDouble() >= home.silent : random.nextDouble() < home.tvTalk);
            if (words) { l.heard(a, "what time is it", 1500); l.carriedOut(a); }
            else l.dismissed(a, HaleyWakeWatcher.PROXY_SILENCE);
            l.ended(a);
            return words ? 1 : 2;
        }

        /** Listening goes on between the things said (what makes a wake nobody answered final, and an unanswered moment old). */
        long fed;
        void feed(long upTo) {
            if (upTo > fed) { l.listened(upTo - fed, 0, false, hour, true); fed = upTo; }
        }

        /** Ten hours of listening with what the household says in them. */
        void day() {
            for (int h = 0; h < 10; h++) {
                hour++;
                List<long[]> events = new ArrayList<>();
                for (int k = 0; k < home.wakes; k++) if (random.nextInt(10) == 0) events.add(new long[] {random.nextInt(3_500_000), 1});
                for (int k = 0; k < home.tv; k++) if (random.nextInt(10) == 0) events.add(new long[] {random.nextInt(3_500_000), 0});
                events.sort((p, q) -> Long.compare(p[0], q[0]));
                long start = hour * 3_600_000L, last = -60_000;
                fed = 0;
                for (long[] e : events) {
                    long at = Math.max(e[0], last + 30_000); // things said are at least 30 s apart
                    last = at;
                    feed(at);
                    if (e[1] == 0) { utter(near.get(random.nextInt(near.size())), false, start + at); continue; }
                    // The owner says it, and says it again when she does not answer.
                    for (int tries = 0; tries < 3; tries++) {
                        feed(at + tries * 2500L);
                        int got = utter(real.get(random.nextInt(real.size())), true, start + at + tries * 2500L, false);
                        if (got == 2 && random.nextDouble() < home.again) {
                            // She woke, the owner missed the moment, wakes her again a few seconds later and asks.
                            for (int more = 1; more <= 2; more++) {
                                feed(at + tries * 2500L + more * 4000L);
                                if (utter(real.get(random.nextInt(real.size())), true, start + at + tries * 2500L + more * 4000L, true) != 0) break;
                            }
                        }
                        if (got != 0) break;
                        if (random.nextDouble() < home.giveUp) break;
                    }
                }
                feed(3_600_000);
            }
            hour += 14;
            l.flush();
        }
    }

    /** The household lives [days] days; each night she trains when she can. [forced]: a layer put straight into the silent trial instead. */
    static Run live(File root, Home home, long seed, int days, HaleyWakeLayer forced) throws Exception {
        Sim sim = new Sim(root, home, seed);
        Run run = new Run();
        int[] base = truth(null);
        HaleyWakeLoop l = sim.l;
        if (forced != null) {
            sim.day(); // the store exists
            l.haley.withData(l.haley.epoch(), false, d -> {
                HaleyWakeAdoption a = HaleyWakeAdoption.load(d, trained().tag());
                HaleyWakeStarter.writeDurably(new File(d, HaleyWakeLayer.file(forced.id())), forced.bytes());
                a.challenger = forced.id();
                a.attempts++;
                a.save(d);
            });
            l.changed();
        }
        int lastTrained = -1, lastCode = 0;
        long lastHour = -1;
        for (int day = 1; day <= days; day++) {
            sim.day();
            if (forced == null) {
                String did = HaleyWakeWiring.learnOnce("Haley", l, parts(), IDLE, () -> false, sim.hour);
                if (did.startsWith("trained: ")) {
                    int code = did.charAt(9) - '0';
                    if (code == HaleyWakeAdoption.SHADOW) run.shadows++; else run.refusedHeldOut++;
                }
            }
            HaleyWakeLoop.Status st = l.status(true, "Haley");
            if (st.lastHour != lastHour || st.lastCode != lastCode) {
                lastHour = st.lastHour; lastCode = st.lastCode;
                if (st.lastCode >= HaleyWakeAdoption.REFUSED_LIVE_SUCCESS && st.lastCode <= HaleyWakeAdoption.REFUSED_NO_EVIDENCE) run.refusedLive++;
                if (st.lastCode == HaleyWakeAdoption.DEMOTED) run.demoted++;
            }
            HaleyWakeLayer cur = l.live().current;
            if (cur != null) {
                int[] t = truth(cur);
                if (worse(t, base)) {
                    run.everWorse = true; run.worseDays++;
                    run.worst = (cur.kind == HaleyWakeLayer.RESCUE ? "one that takes more" : "one that holds back") + ", " + told(t);
                }
                if (run.adoptedDay < 0) { run.adoptedDay = day; run.adopted = t; }
                if (!cur.id().equals(run.inUse)) { run.adoptions++; run.inUse = cur.id(); }
                run.last2 = t;
            } else run.inUse = "";
            if (forced != null && l.live().challenger == null && l.live().current == null) break;
        }
        HaleyWakeLoop.Status st = l.status(true, "Haley");
        run.last = "wakes " + st.stats.all + " real " + st.stats.real + " false " + st.stats.falseWakes + " not known " + st.stats.unknown + ", examples " + st.samples;
        return run;
    }

    static String line(Run r) {
        return (r.adoptedDay < 0 ? "nothing adopted" : "first adopted on day " + r.adoptedDay + " (" + told(r.adopted) + "), " + r.adoptions + " adopted in all"
                + (r.inUse.isEmpty() ? ", none in use at the end" : ", at the end " + told(r.last2)))
                + "; trials " + r.shadows + ", refused on the saved wakes " + r.refusedHeldOut + ", refused in the trial " + r.refusedLive
                + ", taken back " + r.demoted + (r.everWorse ? "; A WORSE LAYER WAS IN USE on " + r.worseDays + " days (" + r.worst + ")" : "") + " [" + r.last + "]";
    }

    public static void main(String[] args) throws Exception {
        File work = new File(args[0]), tool = new File(args[2]);
        boolean full = args.length > 3 && args[3].equals("full");
        bundle = read(new File(args[1]));
        clips = read(new File(tool, "haley-use-fixture.bin"));
        agrees = Files.readAllBytes(new File(tool, "haley-use-checks.bin").toPath());
        check(agrees.length == clips.count(), "a checker verdict for every clip");
        for (int i = 0; i < clips.count(); i++) (clips.kind[i] == 1 ? real : near).add(i);
        int[] base = truth(null);
        int ra = 0, na = 0, under = 0, underAgree = 0, wokenReal = 0, wokenRealNo = 0, wokenNear = 0, wokenNearNo = 0;
        for (int i : real) {
            if (agrees[i] == 1) ra++;
            if (clips.base[i] <= LINE) { under++; if (agrees[i] == 1) underAgree++; } else { wokenReal++; if (agrees[i] != 1) wokenRealNo++; }
        }
        for (int i : near) { if (agrees[i] == 1) na++; if (clips.base[i] > LINE) { wokenNear++; if (agrees[i] != 1) wokenNearNo++; } }
        say("The model alone: " + told(base));
        say("The checker (real): agrees with " + ra + "/" + real.size() + " real clips (" + underAgree + "/" + under + " of those under the line) and " + na + "/" + near.size() + " names that are not hers");
        say("A wake with no input at all is called false when the checker also says no: that is " + wokenRealNo + "/" + wokenReal + " of the real wakes she takes (wrongly, when the owner then says nothing) and "
                + wokenNearNo + "/" + wokenNear + " of the wrong ones (rightly). Without the checker it would be every silent real wake.");

        Home plain = new Home("no television"), tv = new Home("television, 60 names like hers a day"), quiet = new Home("half the wakes get no request, television"),
                light = new Home("8 wakes a day, television");
        tv.tv = 60;
        quiet.tv = 60; quiet.silent = 0.5;
        light.tv = 60; light.wakes = 8;
        Home[] homes = {plain, tv, quiet, light};
        int seeds = full ? 10 : 3, days = full ? 60 : 30, n = 0;
        if (args.length > 5 && args[3].equals("one")) {
            // One household alone, to look at closely: one <home 0-3> <household> [days]
            Run r = live(new File(work, "one"), homes[Integer.parseInt(args[4])], Integer.parseInt(args[5]), args.length > 6 ? Integer.parseInt(args[6]) : 60, null);
            say(homes[Integer.parseInt(args[4])].name + " | household " + args[5] + ": " + line(r));
            return;
        }

        // 1. The rules as decided on Dec 13, in each household.
        check(HaleyWakeWatcher.SILENCE_IS_FALSE && !HaleyWakeWatcher.REQUEST_NEEDS_CHECKER && HaleyWakeWatcher.REPEAT_CONFIRMS, "the app's own label rules");
        int runs = 0, adopted = 0, worseRuns = 0, worseDays = 0, allDays = 0;
        List<Integer> firstDays = new ArrayList<>();
        // Every household is its own loop in its own folder; they are run side by side only to save time.
        java.util.concurrent.ExecutorService pool = java.util.concurrent.Executors.newFixedThreadPool(8);
        List<java.util.concurrent.Future<Run>> going = new ArrayList<>();
        for (Home home : homes) {
            for (int seed = 1; seed <= seeds; seed++) {
                final File dir = new File(work, "run" + n++);
                final int s0 = seed, d0 = days;
                going.add(pool.submit(() -> live(dir, home, s0, d0, null)));
            }
        }
        int g = 0;
        for (Home home : homes) {
            for (int seed = 1; seed <= seeds; seed++) {
                Run r = going.get(g++).get();
                say("As decided | " + home.name + " | household " + seed + ": " + line(r));
                runs++; allDays += days;
                if (r.adoptedDay >= 0) { adopted++; firstDays.add(r.adoptedDay); }
                if (r.everWorse) { worseRuns++; worseDays += r.worseDays; }
            }
        }
        firstDays.sort(null);
        say("RESULT, as decided: a layer was adopted in " + adopted + " of " + runs + " households over " + days + " days"
                + (firstDays.isEmpty() ? "" : "; the first one on day " + firstDays.get(0) + " at the soonest, day " + firstDays.get(firstDays.size() / 2) + " in the middle household, day " + firstDays.get(firstDays.size() - 1) + " at the latest")
                + "; a worse layer was in use in " + worseRuns + " households, on " + worseDays + " of " + allDays + " days in all");

        // 2. Layers that are worse, put straight into the trial (as if the saved wakes had let them by).
        Sim seedSim = new Sim(new File(work, "seed"), plain, 99);
        HaleyWakeLayer good = null;
        String did = "";
        for (int d = 0; d < 10 && good == null; d++) {
            seedSim.day();
            did = HaleyWakeWiring.learnOnce("Haley", seedSim.l, parts(), IDLE, () -> false, seedSim.hour);
            good = seedSim.l.live().challenger;
        }
        check(good != null, "a first layer to build the worse ones from: " + did);
        HaleyWakeHead h = good.head;
        // Takes nearly anything a little like her name: more real wakes and many more wrong ones.
        HaleyWakeLayer loose = new HaleyWakeLayer(HaleyWakeLayer.RESCUE, 0.02f, new HaleyWakeHead(h.featureVersion, h.mean, h.scale, h.weights, h.bias, 0.02f));
        // Holds back most of what she would wake on: fewer wrong wakes and many fewer real ones.
        HaleyWakeLayer tight = new HaleyWakeLayer(HaleyWakeLayer.SUPPRESS, LINE, new HaleyWakeHead(h.featureVersion, h.mean, h.scale, h.weights, h.bias, 0.97f));
        // Only a little worse, the hardest to tell: takes a few more of both, or holds back a few more of both.
        HaleyWakeLayer bitLoose = null, bitTight = null;
        for (float t = 0.9f; t > 0.02f && bitLoose == null; t -= 0.02f) {
            HaleyWakeLayer c = new HaleyWakeLayer(HaleyWakeLayer.RESCUE, 0.3f, new HaleyWakeHead(h.featureVersion, h.mean, h.scale, h.weights, h.bias, t));
            int[] ct = truth(c);
            if (ct[1] >= base[1] + 3 || ct[3] <= base[3] - 3) bitLoose = c;
        }
        for (float t = 0.05f; t < 0.99f && bitTight == null; t += 0.02f) {
            HaleyWakeLayer c = new HaleyWakeLayer(HaleyWakeLayer.SUPPRESS, LINE, new HaleyWakeHead(h.featureVersion, h.mean, h.scale, h.weights, h.bias, t));
            int[] ct = truth(c);
            if (ct[0] <= base[0] - 6) bitTight = c;
        }
        check(bitLoose != null && bitTight != null, "two layers that are only a little worse");
        HaleyWakeLayer[] bad = {loose, tight, bitLoose, bitTight};
        String[] badName = {"takes far too much", "holds back far too much", "takes a little too much", "holds back a little too much"};
        int[] passed2 = new int[bad.length], tried = new int[bad.length], badDays = new int[bad.length], passedTv = new int[bad.length];
        // The first check every trained layer meets: the saved wakes it was not trained on, and the sealed clips.
        List<HaleyWakeWiring.Held> held = HaleyWakeWiring.held(true, null, bundle,
                HaleyWakeUse.read(seedSim.l.haley.data, trained().tag(), bundle.version, bundle.dims), trained());
        int[] heldBase = HaleyWakeWiring.score(null, held);
        boolean[] replayRefuses = new boolean[bad.length];
        for (int b = 0; b < bad.length; b++) {
            int[] t = truth(bad[b]);
            int[] then = HaleyWakeWiring.score(bad[b], held);
            replayRefuses[b] = HaleyWakeAdoption.heldOut(heldBase, then) != HaleyWakeAdoption.SHADOW;
            say("Worse layer that " + badName[b] + ": " + told(t) + ". On the saved wakes: caught " + heldBase[0] + " -> " + then[0] + ", rejected " + heldBase[1] + " -> " + then[1]
                    + (replayRefuses[b] ? ": REFUSED there, it never reaches a trial" : ": passes there, so only the trial and the watch afterwards stand in its way"));
            check(worse(t, base), "it is worse");
            going.clear();
            for (Home home : homes) {
                for (int seed = 1; seed <= seeds; seed++) {
                    final File dir = new File(work, "run" + n++);
                    final int s0 = seed;
                    final HaleyWakeLayer layer = bad[b];
                    going.add(pool.submit(() -> live(dir, home, s0, 12, layer)));
                }
            }
            g = 0;
            for (Home home : homes) {
                for (int seed = 1; seed <= seeds; seed++) {
                    Run r = going.get(g++).get();
                    tried[b]++;
                    if (r.adoptedDay >= 0) {
                        passed2[b]++; badDays[b] += r.worseDays;
                        if (home.tv > 0) passedTv[b]++;
                        say("  passed the trial alone | " + home.name + " | household " + seed + ": in use " + r.worseDays + " days, " + (r.inUse.isEmpty() ? "then taken back by itself" : "still in use after 12 days"));
                    }
                }
            }
            say("RESULT, " + badName[b] + ": put straight into the trial (as if the saved wakes had let it by) it passed in " + passed2[b] + " of " + tried[b] + " households"
                    + (passed2[b] > 0 ? ", in use " + badDays[b] + " days in all before it was taken back or the 12 days ended" : ""));
        }
        pool.shutdown();
        // What is claimed, and no more. In ordinary use a worse layer is rare and small (measured over 40
        // households and 60 days: one household, 7 of 2400 days, a layer that took one more of 234 names that
        // are not hers, which none of her saved wakes could show). The saved wakes
        // refuse every layer here that loses real wakes or takes far too much. The one-day trial alone refuses
        // what is plainly worse wherever the household gives it the chance to show, and is NOT enough against
        // a layer that is only a little worse: that one is taken back after three wrong moments of its own.
        check(worseDays * 100 <= allDays, "in ordinary use a worse layer was in use on fewer than one day in a hundred: " + worseDays + " of " + allDays);
        check(adopted == runs, "and every household got a better one");
        check(replayRefuses[0] && replayRefuses[1] && replayRefuses[3], "the saved wakes refuse the layers that take far too much or lose real wakes");
        check(passed2[1] == 0 && passedTv[0] == 0, "a layer that is plainly worse never passes the trial where there is anything to show it");
        System.out.println("PASS " + passed + " checks");
    }
}
