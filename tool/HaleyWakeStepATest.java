package com.local.haley.agent;

import java.io.File;
import java.io.FileInputStream;
import java.nio.file.Files;

/**
 * Runs the wake learning loop's Step A classes on the PC (the Android module has no JUnit).
 * Usage: java com.local.haley.agent.HaleyWakeStepATest <empty work folder>
 */
public final class HaleyWakeStepATest {
    private static int passed;
    private static void check(boolean ok, String what) {
        if (!ok) throw new AssertionError(what);
        passed++;
    }

    public static void main(String[] args) throws Exception {
        File work = new File(args[0]);
        if (args.length == 2 && "false-wake".equals(args[1])) {
            falseWake(new File(work, "explicit-false"));
            System.out.println("PASS: " + passed + " explicit false-wake checks");
            return;
        }
        words();
        pins();
        store(new File(work, "store"));
        ledger(new File(work, "ledger"));
        watcher();
        falseWake(new File(work, "explicit-false"));
        stats(new File(work, "stats"));
        downtime(new File(work, "downtime"));
        loop(new File(work, "loop"));
        oneWord(new File(work, "one"));
        System.out.println("PASS " + passed + " checks");
    }

    static void words() {
        check(HaleyWakeWord.id("Haley").equals("haley"), "Haley is haley");
        check(HaleyWakeWord.id("  HALEY! ").equals("haley"), "Haley normalized");
        String a = HaleyWakeWord.id("Hey Jarvis"), b = HaleyWakeWord.id("hey   jarvis"), c = HaleyWakeWord.id("Computer");
        check(a.startsWith("w-") && a.length() == 18, "custom id form");
        check(a.equals(b), "custom id stable");
        check(!a.equals(c), "different words differ");
        check(!a.contains("jarvis"), "the word itself is never in the id");
        check(HaleyWakeWord.id("123").isEmpty(), "no letters, no id");
        check(!HaleyWakeWord.id("Hey Haley").equals("haley"), "Hey Haley is a custom word");
    }

    static void pins() {
        HaleyWakePin s = HaleyWakePin.spotter("haley");
        check(s.valid() && !s.scored(), "spotter pin valid, unscored");
        HaleyWakePin t = new HaleyWakePin(HaleyWakePin.TRAINED, "haley", "abcdef0123456789", 0.7f, 1);
        check(t.valid() && t.scored(), "trained pin valid");
        check(t.tag().matches("[0-9a-f]{12}"), "tag is hex");
        check(!t.tag().equals(new HaleyWakePin(HaleyWakePin.TRAINED, "haley", "abcdef0123456789", 0.71f, 1).tag()), "threshold changes tag");
        check(!t.tag().equals(new HaleyWakePin(HaleyWakePin.TRAINED, "haley", "abcdef0123456789", 0.7f, 2).tag()), "feature version changes tag");
        check(!new HaleyWakePin(HaleyWakePin.TRAINED, "haley", "", 0.7f, 1).valid(), "no hash, no pin");
        check(!new HaleyWakePin(HaleyWakePin.TRAINED, "haley", "ab", Float.NaN, 1).valid(), "no threshold, no pin");
        check(!new HaleyWakePin(HaleyWakePin.TRAINED, "haley", "ab", 0.7f, 0).valid(), "no feature version, no pin");
    }

    static void store(File root) throws Exception {
        Object lock = new Object();
        HaleyWakeStore s = new HaleyWakeStore(root, "haley", "haley", lock);
        check(s.mode() == HaleyWakeStore.Mode.ON, "on by default");
        long e0 = s.epoch();
        check(s.withData(e0, false, d -> HaleyWakeFiles.writeDurably(new File(d, "x"), "1")), "write while on");
        check(s.setMode(HaleyWakeStore.Mode.PAUSED), "pause");
        check(!s.withData(e0, false, d -> { }), "no writes while paused");
        check(s.withData(e0, true, d -> { }), "paused data still readable");
        check(new HaleyWakeStore(root, "haley", "haley", lock).mode() == HaleyWakeStore.Mode.PAUSED, "pause survives restart");
        check(new File(s.data, "x").isFile(), "pause keeps everything");
        check(s.setMode(HaleyWakeStore.Mode.ON), "resume");
        check(s.erase(HaleyWakeStore.Mode.ON, null), "reset erases");
        check(!s.data.exists(), "data gone");
        check(s.epoch() == e0 + 1, "erase moves the epoch");
        check(!s.withData(e0, false, d -> HaleyWakeFiles.writeDurably(new File(d, "late"), "1")), "old epoch write refused");
        check(!s.data.exists(), "a late writer cannot bring data back");
        check(s.erase(HaleyWakeStore.Mode.OFF, null) && s.mode() == HaleyWakeStore.Mode.OFF, "off erases and stays off");
        check(new HaleyWakeStore(root, "haley", "haley", lock).mode() == HaleyWakeStore.Mode.OFF, "off survives restart");

        // A crash after "erasing" was written: the next start finishes the erase before reading.
        File r2 = new File(root, "crash");
        HaleyWakeStore c = new HaleyWakeStore(r2, "custom", "", lock);
        c.withData(c.epoch(), false, d -> HaleyWakeFiles.writeDurably(new File(d, "x"), "1"));
        HaleyWakeFiles.writeDurably(c.control, "mode=ERASING\nafter=ON\nepoch=4\nword=w-1\nnext=w-2\n");
        HaleyWakeStore c2 = new HaleyWakeStore(r2, "custom", "", lock);
        check(c2.mode() == HaleyWakeStore.Mode.ERASING, "erasing read first");
        check(c2.settle() && !c2.data.exists() && c2.mode() == HaleyWakeStore.Mode.ON, "erase finished at start");
        check(c2.wordId().equals("w-2"), "erase finishes with the new word");
        // A damaged control file never opens learned data.
        c2.withData(c2.epoch(), false, d -> HaleyWakeFiles.writeDurably(new File(d, "x"), "1"));
        HaleyWakeFiles.writeDurably(c2.control, "mode=WHAT\n");
        HaleyWakeStore c3 = new HaleyWakeStore(r2, "custom", "", lock);
        check(c3.mode() == HaleyWakeStore.Mode.ERASING, "damaged control means erase");
        check(c3.settle() && !c3.data.exists(), "damaged store erased");
        // Data with no control file is an unfinished erase.
        File r3 = new File(root, "orphan");
        check(new File(r3, "custom").mkdirs(), "mkdirs");
        check(new HaleyWakeStore(r3, "custom", "", lock).mode() == HaleyWakeStore.Mode.ERASING, "orphan data erased");

        // An erase that cannot delete yet keeps "erasing" and refuses all reads and writes.
        File r4 = new File(root, "held");
        HaleyWakeStore h = new HaleyWakeStore(r4, "haley", "haley", lock);
        h.withData(h.epoch(), false, d -> HaleyWakeFiles.writeDurably(new File(d, "held"), "1"));
        boolean erased;
        try (FileInputStream held = new FileInputStream(new File(h.data, "held"))) {
            erased = h.erase(HaleyWakeStore.Mode.ON, null);
            if (!erased) {
                check(h.mode() == HaleyWakeStore.Mode.ERASING, "unconfirmed erase stays erasing");
                check(!h.withData(h.epoch(), true, d -> { }), "nothing read while erasing");
                check(!h.setMode(HaleyWakeStore.Mode.ON), "cannot switch on mid-erase");
            }
            check(held.read() >= 0, "held file readable");
        }
        check(h.settle() && h.mode() == HaleyWakeStore.Mode.ON && !h.data.exists(), "erase retried until confirmed");
    }

    static void ledger(File dir) throws Exception {
        HaleyWakeLedger l = new HaleyWakeLedger(dir, new HaleyWakeBudget(2000, 4000));
        check(!l.append(HaleyWakeLedger.EPISODES, "abc,haley"), "words refused");
        check(!l.append(HaleyWakeLedger.EPISODES, "1.0E-5"), "upper case refused");
        check(!l.append("notes.csv", "1"), "unknown ledger refused");
        check(l.append(HaleyWakeLedger.EPISODES, "abcdef012345,1,1,0,0,1,1,0,1"), "numbers kept");
        check(l.rows(HaleyWakeLedger.EPISODES).size() == 1 && l.rows(HaleyWakeLedger.PROXIES).isEmpty(), "ledgers apart");
        for (int i = 0; i < 400; i++) {
            check(l.append(HaleyWakeLedger.HOURS, i + ",abcdef012345,1000,1,0,0"), "row " + i);
            check(HaleyWakeBudget.used(dir) <= 4000, "never past the hard maximum");
        }
        java.util.List<String[]> hours = l.rows(HaleyWakeLedger.HOURS);
        check(hours.get(hours.size() - 1)[0].equals("399"), "newest kept");
        check(!hours.get(0)[0].equals("0"), "oldest dropped first");
    }

    static void watcher() {
        HaleyWakeWatcher w = new HaleyWakeWatcher();
        float[] x = {0.9f, 0.8f, -3f, 1f, 0.1f, 0.5f};
        check(w.wake(1000, HaleyWakeWatcher.FOCUS_NONE, Float.NaN, x) == null, "first wake");
        long a = w.openAttempt();
        w.carriedOut(a);
        w.checker(a, HaleyWakeWatcher.CHECKER_AGREE);
        HaleyWakeWatcher.Episode e = w.end(a);
        check(e.label() == HaleyWakeWatcher.LABEL_POSITIVE, "carried out + checker = positive");
        check(e.repeat == -1, "spotter: repeat unknown");
        check(w.end(a) == null, "an attempt ends once");

        w.wake(20_000, HaleyWakeWatcher.FOCUS_MEDIA, Float.NaN, x);
        a = w.openAttempt();
        w.carriedOut(a); w.checker(a, HaleyWakeWatcher.CHECKER_AGREE);
        e = w.end(a);
        check(!e.eligible && e.label() == HaleyWakeWatcher.LABEL_UNKNOWN, "media playing: not counted");

        w.wake(30_000, HaleyWakeWatcher.FOCUS_OWN_VOICE, Float.NaN, x);
        a = w.openAttempt();
        w.carriedOut(a); w.checker(a, HaleyWakeWatcher.CHECKER_AGREE);
        check(w.end(a).label() == HaleyWakeWatcher.LABEL_UNKNOWN, "exact-word playback (her own voice) is never a verified positive");

        w.wake(40_000, 0, Float.NaN, x);
        a = w.openAttempt();
        w.carriedOut(a);
        w.checker(a, HaleyWakeWatcher.CHECKER_NO);
        check(w.end(a).label() == HaleyWakeWatcher.LABEL_POSITIVE, "a request after the wake makes it real, whatever the checker heard (owner, Dec 13)");

        // No input at all is a false wake, unless the second detector also heard her name; technical failures say nothing.
        HaleyWakeWatcher q = new HaleyWakeWatcher();
        q.wake(1000000, 0, Float.NaN, x);
        a = q.openAttempt();
        q.dismissed(a, HaleyWakeWatcher.PROXY_SILENCE); q.checker(a, HaleyWakeWatcher.CHECKER_NO);
        check(q.end(a).label() == HaleyWakeWatcher.LABEL_FALSE, "no input at all = false wake");
        q.wake(1020000, 0, Float.NaN, x);
        a = q.openAttempt();
        q.dismissed(a, HaleyWakeWatcher.PROXY_SILENCE); q.checker(a, HaleyWakeWatcher.CHECKER_AGREE);
        check(q.end(a).label() == HaleyWakeWatcher.LABEL_POSITIVE, "no input, but the second detector was confident = real");
        q.wake(1040000, 0, Float.NaN, x);
        a = q.openAttempt();
        q.dismissed(a, HaleyWakeWatcher.PROXY_SILENCE); q.checker(a, HaleyWakeWatcher.CHECKER_ERROR);
        check(q.end(a).label() == HaleyWakeWatcher.LABEL_UNKNOWN, "no input and no second opinion = not known");
        q.wake(1060000, 0, Float.NaN, x);
        a = q.openAttempt();
        q.dismissed(a, HaleyWakeWatcher.PROXY_SILENCE); q.checker(a, HaleyWakeWatcher.CHECKER_NO); q.technical(a);
        check(q.end(a).label() == HaleyWakeWatcher.LABEL_UNKNOWN, "a technical failure is never a false wake");
        q.wake(1080000, 0, Float.NaN, x);
        a = q.openAttempt();
        q.carriedOut(a); q.technical(a);
        check(q.end(a).label() == HaleyWakeWatcher.LABEL_POSITIVE, "a request that was heard before the failure still makes it real");
        q.wake(1100000, 0, Float.NaN, x);
        a = q.openAttempt();
        q.dismissed(a, HaleyWakeWatcher.PROXY_SWIPE); q.checker(a, HaleyWakeWatcher.CHECKER_NO);
        check(q.end(a).label() == HaleyWakeWatcher.LABEL_UNKNOWN, "put away by hand at once = not known");
        q.wake(1120000, 0, Float.NaN, x);
        a = q.openAttempt();
        q.dismissed(a, HaleyWakeWatcher.PROXY_SILENCE); q.checker(a, HaleyWakeWatcher.CHECKER_NO);
        HaleyWakeWatcher.Episode again = q.end(a);
        again.confirmed = true;
        check(again.label() == HaleyWakeWatcher.LABEL_POSITIVE, "woken again at once with a request = the first wake was real");

        w.wake(60_000, 0, Float.NaN, x);
        a = w.openAttempt();
        w.heard(a, "never mind", 500);
        w.checker(a, HaleyWakeWatcher.CHECKER_NO);
        e = w.end(a);
        check(e.proxy == HaleyWakeWatcher.PROXY_CANCEL && e.label() == HaleyWakeWatcher.LABEL_UNKNOWN, "never mind is unknown");

        w.wake(80_000, 0, Float.NaN, x);
        a = w.openAttempt();
        w.heard(a, "Not you, Haley", 1200);
        w.checker(a, HaleyWakeWatcher.CHECKER_NO);
        check(w.end(a).label() == HaleyWakeWatcher.LABEL_FALSE, "denial + checker did not confirm = false wake");

        w.wake(100_000, 0, Float.NaN, x);
        a = w.openAttempt();
        w.heard(a, "false alarm", 1000);
        w.checker(a, HaleyWakeWatcher.CHECKER_ERROR);
        check(w.end(a).label() == HaleyWakeWatcher.LABEL_FALSE, "\"false alarm\" is a false wake whatever the checker did");

        w.wake(120_000, 0, Float.NaN, x);
        a = w.openAttempt();
        w.heard(a, "go away", 3500);
        w.checker(a, HaleyWakeWatcher.CHECKER_NO);
        check(w.end(a).label() == HaleyWakeWatcher.LABEL_UNKNOWN, "a denial after 3 s is not wake-directed");

        w.wake(140_000, 0, Float.NaN, x);
        long old = w.openAttempt();
        HaleyWakeWatcher.Episode prev = w.wake(141_000, 0, Float.NaN, x);
        check(prev != null && prev.attempt == old, "an open episode ends when the next wake comes");
        w.carriedOut(old);
        w.checker(old, HaleyWakeWatcher.CHECKER_AGREE);
        HaleyWakeWatcher.Episode next = w.end(w.openAttempt());
        check(next.proxy == HaleyWakeWatcher.PROXY_NONE && next.checker == HaleyWakeWatcher.CHECKER_NOT_RUN,
                "a label never attaches to the next wake");
        w.wake(142_000, 0, Float.NaN, x);
        check(!w.end(w.openAttempt()).eligible, "three wakes in 10 s are a burst");

        // Repeats: a separate near-miss peak before the wake's own rise.
        HaleyWakeWatcher r = new HaleyWakeWatcher();
        long t = 200_000;
        float[] scores = {0.05f, 0.4f, 0.42f, 0.1f, 0.05f, 0.35f, 0.45f};
        for (int i = 0; i < scores.length; i++) r.frame(1, i, scores[i], t + i * 80L);
        r.wake(t + scores.length * 80L, 0, 0.5f, x);
        check(r.end(r.openAttempt()).repeat == 1, "near miss then wake = repeat");
        t = 300_000;
        float[] rise = {0.05f, 0.05f, 0.1f, 0.35f, 0.45f};
        for (int i = 0; i < rise.length; i++) r.frame(2, i, rise[i], t + i * 80L);
        r.wake(t + rise.length * 80L, 0, 0.5f, x);
        check(r.end(r.openAttempt()).repeat == 0, "the wake's own rise is not a repeat");
        t = 400_000;
        r.frame(3, 0, 0.45f, t);
        r.frame(3, 1, 0.05f, t + 80);
        r.frame(3, 1, 0.45f, t + 160); // same sequence number again: ignored
        r.frame(3, 2, Float.NaN, t + 240); // invalid frame: not kept
        r.frame(3, 3, 0.35f, t + 320);
        r.wake(t + 400, 0, 0.5f, x);
        check(r.end(r.openAttempt()).repeat == 1, "duplicate and invalid frames ignored");
        r.frame(4, 0, 0.45f, t + 1000);
        r.frame(4, 1, 0.05f, t + 1080);
        r.rearm();
        r.frame(4, 2, 0.35f, t + 1160);
        r.wake(t + 1240, 0, 0.5f, x);
        check(r.end(r.openAttempt()).repeat == 0, "scores cleared on re-arm");
        r.frame(5, 0, 0.45f, t + 2000);
        r.frame(5, 1, 0.05f, t + 2080);
        r.frame(6, 0, 0.35f, t + 2160);
        r.wake(t + 2240, 0, 0.5f, x);
        check(r.end(r.openAttempt()).repeat == 0, "a new session never joins the old frames");
        check(HaleyWakeWatcher.row("abcdef012345", next).matches("[0-9a-f.,\\-]+"), "episode row is numbers only");
    }

    static void stats(File dir) throws Exception {
        check(Math.abs(HaleyWakeStats.poissonUpper(0, 0.05) - 2.9957) < 0.001, "zero events upper bound 3.0");
        check(Math.abs(HaleyWakeStats.poissonUpper(5, 0.05) - 10.513) < 0.01, "five events upper bound 10.5");
        check(Double.isFinite(HaleyWakeStats.poissonUpper(1000, 0.05)), "large counts do not underflow");
        HaleyWakeStats none = new HaleyWakeStats(3, 0, 0, 0.2);
        check(!none.successKnown() && Double.isNaN(none.success()), "never a perfect score on no data");
        check(!none.rateKnown() && Double.isNaN(none.rateUpper()), "no rate under an hour");
        HaleyWakeLedger l = new HaleyWakeLedger(dir, new HaleyWakeBudget());
        for (int i = 0; i < 25; i++) {
            int repeat = i < 5 ? 1 : 0, label = i == 7 ? 0 : -1;
            l.append(HaleyWakeLedger.EPISODES, "aaaaaaaaaaaa," + i + ",1," + repeat + ",0,0,0,0," + label);
        }
        l.append(HaleyWakeLedger.EPISODES, "aaaaaaaaaaaa,99,0,1,1,0,0,0,-1");
        l.append(HaleyWakeLedger.EPISODES, "bbbbbbbbbbbb,100,1,1,0,0,0,0,0");
        l.append(HaleyWakeLedger.HOURS, "5,aaaaaaaaaaaa,3600000,25,5,1");
        l.append(HaleyWakeLedger.HOURS, "5,bbbbbbbbbbbb,3600000,1,1,1");
        HaleyWakeStats s = HaleyWakeStats.from(l, "aaaaaaaaaaaa", 3_600_000);
        check(s.wakes == 25 && s.repeats == 5 && s.falseWakes == 1, "counts eligible wakes of this pin only");
        check(Math.abs(s.eligibleHours - 2.0) < 1e-9, "eligible hours include pending time, not other pins");
        check(Math.abs(s.success() - 0.8) < 1e-9, "wake success estimated");
        check(Math.abs(s.rate() - 0.5) < 1e-9 && s.rateUpper() > s.rate(), "false wakes per eligible hour with bound");
    }

    static void downtime(File root) throws Exception {
        HaleyWakeDowntime.Conditions idle = new HaleyWakeDowntime.Conditions(false, false, false, false, false, true, 30);
        check(HaleyWakeDowntime.blocked(idle, true) == null, "charging + idle trains");
        check(HaleyWakeDowntime.blocked(new HaleyWakeDowntime.Conditions(true, false, false, false, false, true, 90), false) != null, "screen on stops");
        check(HaleyWakeDowntime.blocked(new HaleyWakeDowntime.Conditions(false, true, false, false, false, true, 90), false) != null, "in use stops");
        check(HaleyWakeDowntime.blocked(new HaleyWakeDowntime.Conditions(false, false, true, false, false, true, 90), false) != null, "wake panel stops");
        check(HaleyWakeDowntime.blocked(new HaleyWakeDowntime.Conditions(false, false, false, true, false, true, 90), false) != null, "long job stops");
        check(HaleyWakeDowntime.blocked(new HaleyWakeDowntime.Conditions(false, false, false, false, true, true, 90), false) != null, "model slot busy stops");
        HaleyWakeDowntime.Conditions battery51 = new HaleyWakeDowntime.Conditions(false, false, false, false, false, false, 51);
        check(HaleyWakeDowntime.blocked(battery51, false) == null, "battery above half trains");
        check(HaleyWakeDowntime.blocked(battery51, true) != null, "first head waits for charging");
        check(HaleyWakeDowntime.blocked(new HaleyWakeDowntime.Conditions(false, false, false, false, false, false, 50), false) != null, "half charge does not train");

        Object lock = new Object();
        HaleyWakeStore s = new HaleyWakeStore(root, "haley", "haley", lock);
        final int[] slices = {0};
        final boolean[] screen = {false};
        HaleyWakeDowntime.Gate gate = () -> new HaleyWakeDowntime.Conditions(screen[0], false, false, false, false, true, 80);
        HaleyWakeDowntime.Job job = cursor -> {
            slices[0]++;
            if (cursor == 1) screen[0] = true; // the owner picks the phone up mid-run
            return cursor >= 4 ? -1 : cursor + 1;
        };
        check(HaleyWakeDowntime.run(job, gate, false, s, s.epoch()) == HaleyWakeDowntime.Result.STOPPED, "stops at once");
        check(HaleyWakeDowntime.readCursor(new File(s.data, HaleyWakeDowntime.JOURNAL)) == 2, "saved where it was");
        screen[0] = false;
        check(HaleyWakeDowntime.run(job, gate, false, s, s.epoch()) == HaleyWakeDowntime.Result.DONE, "resumes and finishes");
        check(slices[0] == 5, "resumed from the cursor, no slice repeated");
        check(!new File(s.data, HaleyWakeDowntime.JOURNAL).exists(), "journal removed when done");
        s.setMode(HaleyWakeStore.Mode.PAUSED);
        check(HaleyWakeDowntime.run(job, gate, false, s, s.epoch()) == HaleyWakeDowntime.Result.STOPPED, "pause stops training");
        s.setMode(HaleyWakeStore.Mode.ON);
        long epoch = s.epoch();
        HaleyWakeDowntime.Job eraser = cursor -> { s.erase(HaleyWakeStore.Mode.ON, null); return cursor + 1; };
        check(HaleyWakeDowntime.run(eraser, gate, false, s, epoch) == HaleyWakeDowntime.Result.ERASED, "reset mid-run ends it");
        check(!s.data.exists(), "nothing written back after the erase");
    }

    /** The phrase the preference committed (the detector's), as the change transaction leaves it. */
    static String committed = "Haley";

    /** The change transaction as the trial runs it: confirm, preference committed, activate. */
    static boolean change(HaleyWakeLoop l, String phrase, boolean confirmed) {
        if (!l.beginChange(phrase, confirmed)) return false;
        committed = phrase;
        return l.commitChange(phrase);
    }

    static void oneWord(File root) throws Exception {
        committed = "Haley";
        HaleyWakeLoop l = new HaleyWakeLoop(root, new HaleyWakeBudget());
        long a = l.woke(1000, 0, null, 1);
        l.ended(a);
        File haleyData = l.haley.data;
        check(new File(haleyData, HaleyWakeLedger.EPISODES).isFile(), "Haley learned something");

        // 1. A stale label poll does nothing: status only reads.
        String before = HaleyWakeFiles.read(new File(root, HaleyWakeLoop.ACTIVE));
        HaleyWakeLoop.Status polled = l.status("Hey Jarvis");
        check(l.activeWord().equals("haley"), "a stale or wrong label never switches the word");
        check(polled.mismatch && polled.state.equals("waiting for word change"), "a mismatch is only reported");
        check(java.util.Objects.equals(before, HaleyWakeFiles.read(new File(root, HaleyWakeLoop.ACTIVE))), "status wrote nothing");
        check(new File(haleyData, HaleyWakeLedger.EPISODES).isFile(), "status erased nothing");

        // Haley -> custom needs no confirm (Haley is kept); custom learns.
        check(!l.changeErases("Hey Jarvis"), "leaving Haley erases nothing");
        check(change(l, "Hey Jarvis", false), "Haley -> custom");
        long b = l.woke(2000, 0, null, 1);
        l.ended(b);
        File customData = l.custom.data;
        check(new File(customData, HaleyWakeLedger.EPISODES).isFile(), "custom learned something");

        // 2. A change without confirm does nothing.
        check(l.changeErases("Computer") && l.changeErases("Haley"), "leaving a custom word always warns, also for Haley");
        check(!l.beginChange("Computer", false), "no confirm, no change");
        check(!l.commitChange("Computer"), "a commit without a confirmed change does nothing");
        check(!l.beginChange("Haley", false) && !l.commitChange("Haley"), "back to Haley also needs the confirm");
        check(l.activeWord().equals(HaleyWakeWord.id("Hey Jarvis")) && new File(customData, HaleyWakeLedger.EPISODES).isFile(),
                "nothing switched, nothing erased");
        // A trial that did not commit drops the confirmed change.
        check(l.beginChange("Computer", true), "confirmed");
        l.abortChange();
        check(!l.commitChange("Computer"), "aborted change cannot be committed later");
        check(new File(customData, HaleyWakeLedger.EPISODES).isFile(), "abort erased nothing");

        // 3. A confirmed change erases the custom store only.
        check(change(l, "Computer", true), "confirmed custom -> custom");
        check(!new File(customData, HaleyWakeLedger.EPISODES).exists(), "old custom learning erased");
        check(new File(haleyData, HaleyWakeLedger.EPISODES).isFile(), "Haley untouched");

        // 4. Haley's store survives Haley -> custom -> Haley.
        check(change(l, "Haley", true), "confirmed custom -> Haley");
        check(l.status(committed).haley && l.status(committed).stats.wakes == 1, "Haley resumes exactly where it was");
        check(l.custom.wordId().isEmpty(), "custom learning gone");

        // A crash after the confirmed change and the preference commit: finished at start.
        check(l.beginChange("Friday", false), "Haley -> custom needs no confirm");
        HaleyWakeLoop restarted = new HaleyWakeLoop(root, new HaleyWakeBudget());
        restarted.reconcile("Friday");
        check(restarted.activeWord().equals(HaleyWakeWord.id("Friday")), "confirmed change finished after a crash");
        // A committed phrase with no confirmed change never erases: learning waits instead.
        long c = restarted.woke(3000, 0, null, 1);
        restarted.ended(c);
        HaleyWakeLoop other = new HaleyWakeLoop(root, new HaleyWakeBudget());
        other.reconcile("Computer");
        check(other.activeWord().equals(HaleyWakeWord.id("Friday")) && new File(other.custom.data, HaleyWakeLedger.EPISODES).isFile(),
                "no confirmed change: nothing erased");
        check(other.woke(4000, 0, null, 1) == 0, "and nothing watched for the wrong word");
        other.reconcile("Friday");
        check(other.woke(5000, 0, null, 1) > 0, "watching again once the committed phrase matches");

        // The first worker event during a live trial leaves its change alone.
        HaleyWakeLoop live = new HaleyWakeLoop(new File(root, "live"), new HaleyWakeBudget());
        live.reconcile("Haley");
        check(live.beginChange("Hey Jarvis", false), "trial begun");
        live.reconcile("Haley");
        check(live.changePending(), "reconcile during the trial (preference not yet committed) keeps the change");
        check(live.activeWord().equals("haley") && live.status("Haley").state.equals("watching"), "still watching the old word meanwhile");
        check(live.commitChange("Hey Jarvis") && live.activeWord().equals(HaleyWakeWord.id("Hey Jarvis")) && !live.changePending(),
                "then the committed preference is followed");
        // A change left by a dead process whose trial never committed is dropped at start, nothing erased.
        long w = live.woke(100_000, 0, null, 1);
        live.ended(w);
        check(live.beginChange("Computer", true), "confirmed change begun");
        HaleyWakeLoop after = new HaleyWakeLoop(new File(root, "live"), new HaleyWakeBudget());
        after.reconcile("Hey Jarvis");
        check(!after.changePending() && after.activeWord().equals(HaleyWakeWord.id("Hey Jarvis"))
                && new File(after.custom.data, HaleyWakeLedger.EPISODES).isFile(), "crash leftover dropped, learning kept");
        check(!after.commitChange("Computer"), "and cannot be committed later");

        // 5. A late sessionEnded cannot close a newer attempt.
        HaleyWakeLoop g = new HaleyWakeLoop(new File(root, "gen"), new HaleyWakeBudget());
        long key = g.collectionKey();
        long first = g.woke(10_000, 0, null, 1, 1, key);
        long second = g.woke(40_000, 0, null, 1, 2, key);
        check(second > first, "a newer attempt");
        g.endedFor(1);
        check(g.openAttempt() == second, "the late end of wake 1 leaves wake 2 open");
        g.endedFor(2);
        check(g.openAttempt() == 0, "its own end closes it");

        // Features captured under an old key (before a pause, off or word change) are dropped.
        g.pause();
        g.resume();
        float[] x = {0.9f, 0.8f, -3f, 1f, 0.1f, 0.5f};
        long stale = g.woke(70_000, 0, x, 1, 3, key);
        g.carriedOut(stale);
        g.checker(stale, HaleyWakeWatcher.CHECKER_AGREE);
        g.endedFor(3);
        String positives = HaleyWakeFiles.read(new File(g.haley.data, HaleyWakeLedger.POSITIVES));
        check(positives != null && positives.trim().endsWith(",0"), "old-key features never become an example");
        check(g.collectionKey() != key, "pause moved the collection key");
    }

    static void falseWake(File root) {
        for (String yes : new String[]{"false wake", "Haley, false wake.", "Hey, Hailey: that’s a false wake!",
                // How the phone's listeners misheard it (Dec 20-26).
                "BOSSWAKE", "BOASTWAKE", "CROSS WAKE", "Pass wake.", "Fast week.", "False week."}) {
            check(HaleyFalseWake.matches(yes), "accept whole command: " + yes);
        }
        for (String no : new String[]{"what is a false wake?", "define false wake", "false alarm", "false wake?",
                "not a false wake", "false wake is a phrase", "write false wake",
                "FIRST WEEK", "the past week", "boss", "my boss woke me", "fast", "cross the street"}) {
            check(!HaleyFalseWake.matches(no), "do not swallow ordinary content: " + no);
        }
        for (int kind = 0; kind < 3; kind++) {
            HaleyWakeLoop l = new HaleyWakeLoop(new File(root, "case-" + kind), new HaleyWakeBudget());
            long a = l.woke(1000, 0, null, 1);
            l.carriedOut(a);
            l.checker(a, HaleyWakeWatcher.CHECKER_AGREE);
            l.falseWake(a);
            l.ended(a);
            l.listened(kind == 1 ? 300 : HaleyWakeWatcher.AGAIN_MS + 1, 0, false, 1);
            if (kind != 0) {
                long b = l.woke(kind == 1 ? 1300 : 11_000, 0, null, 1);
                l.carriedOut(b);
                l.ended(b);
            }
            HaleyWakeStats stats = l.status("Haley").stats;
            check(stats.falseWakes == (kind == 1 ? 0 : 1)
                    && stats.real == (kind == 0 ? 0 : kind == 1 ? 2 : 1),
                    "explicit false wake settles unless a quick new wake actually carries out a request: " + kind);
        }
    }

    static void loop(File root) throws Exception {
        HaleyWakeLoop l = new HaleyWakeLoop(root, new HaleyWakeBudget());
        check(l.activeWord().equals("haley"), "Haley by default");
        HaleyWakeLoop.Status st = l.status(committed);
        check(st.haley && st.stage.equals("spotter only") && st.state.equals("watching"), "watching from day one");
        check(!st.stats.successKnown(), "no numbers yet");
        long hour = 10;
        for (int i = 0; i < 3; i++) {
            long a = l.woke(1000L + i * 60_000, 0, null, hour);
            check(a > 0, "wake recorded");
            l.carriedOut(a);
            l.checker(a, HaleyWakeWatcher.CHECKER_AGREE);
            l.ended(a);
        }
        l.listened(600_000, 0, false, hour);
        l.listened(600_000, HaleyWakeWatcher.FOCUS_MEDIA, false, hour);
        l.listened(600_000, 0, true, hour);
        l.flush();
        st = l.status(committed);
        check(st.stats.wakes == 3, "three wakes taken");
        check(Math.abs(st.stats.eligibleHours - 600_000 / 3_600_000.0) < 1e-9, "only eligible time counted");
        File haleyData = l.haley.data;
        check(new File(haleyData, HaleyWakeLedger.POSITIVES).isFile(), "checker-confirmed positives kept");
        String episodes = HaleyWakeFiles.read(new File(haleyData, HaleyWakeLedger.EPISODES));
        check(episodes != null && !episodes.contains("haley"), "no words on disk");

        // Custom word: Haley's store is kept and paused.
        check(change(l, "Hey Jarvis", true), "custom word chosen");
        String jarvis = HaleyWakeWord.id("Hey Jarvis");
        check(l.activeWord().equals(jarvis) && !l.status(committed).haley, "custom word active");
        check(new File(haleyData, HaleyWakeLedger.EPISODES).isFile(), "Haley's learning untouched by a word change");
        long a = l.woke(5_000_000, 0, null, hour);
        l.ended(a);
        check(l.status(committed).stats.wakes == 1, "custom word counts its own wakes");
        check(HaleyWakeFiles.read(new File(haleyData, HaleyWakeLedger.EPISODES)).split("\n").length == 3, "Haley paused while custom is active");

        // Restart keeps the active custom word.
        HaleyWakeLoop again = new HaleyWakeLoop(root, new HaleyWakeBudget());
        check(again.activeWord().equals(jarvis) && again.status(committed).stats.wakes == 1, "custom word survives restart");
        long b = again.woke(6_000_000, 0, null, hour);
        check(b > a, "attempt numbering continues after restart");
        again.ended(b);

        // Another custom word erases the old custom learning only.
        check(change(again, "Computer", true), "second custom word");
        check(again.status(committed).stats.wakes == 0, "old custom learning erased");
        check(!again.custom.data.exists(), "custom store emptied");
        check(new File(haleyData, HaleyWakeLedger.EPISODES).isFile(), "Haley still kept");

        // Off is kept for the next custom word; pause keeps everything.
        long c = again.woke(7_000_000, 0, null, hour);
        again.ended(c);
        check(again.pause() && again.woke(7_100_000, 0, null, hour) == 0, "paused: nothing watched");
        check(again.status(committed).stats.wakes == 1 && again.status(committed).state.equals("paused"), "pause keeps everything");
        check(again.resume(), "resume");
        check(again.off() && again.status(committed).state.equals("off") && !again.custom.data.exists(), "off erases");
        check(again.woke(7_200_000, 0, null, hour) == 0, "off: nothing watched");
        check(change(again, "Friday", true) && again.status(committed).state.equals("off"), "the owner's Off carries to the next custom word");
        check(again.resume() && again.status(committed).state.equals("watching"), "on again");

        // Back to Haley: custom erased, Haley resumes exactly where it was.
        check(change(again, "Haley", true), "back to Haley");
        check(again.custom.wordId().isEmpty(), "custom word ended");
        HaleyWakeLoop.Status hs = again.status(committed);
        check(hs.haley && hs.stats.wakes == 3, "Haley resumes where it was");
        check(!again.undo() && !hs.canUndo, "nothing to undo in Step A");

        // A pin change keeps old records out.
        HaleyWakePin trained = new HaleyWakePin(HaleyWakePin.TRAINED, "haley", "abcdef0123456789", 0.7f, 1);
        check(!again.setPin(new HaleyWakePin(HaleyWakePin.TRAINED, jarvis, "ab", 0.7f, 1)), "pin for another word ignored");
        check(again.setPin(trained) && again.status(committed).stage.equals("trained model"), "trained model pinned");
        check(again.status(committed).stats.wakes == 0, "records under the old pin are not counted");

        // Only Reset/Off in the Haley section erases Haley.
        check(again.reset() && !haleyData.exists() && again.status(committed).state.equals("watching"), "Haley reset erases Haley only on request");
        System.out.println("loop ok");
        Files.deleteIfExists(new File(root, "none").toPath());
    }
}
