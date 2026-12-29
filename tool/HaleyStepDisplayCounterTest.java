package com.local.haley.agent;

public final class HaleyStepDisplayCounterTest {
    private static void check(boolean good) {
        if (!good) throw new AssertionError("step display assertion");
    }

    public static void main(String[] args) {
        HaleyStepDisplayCounter live = new HaleyStepDisplayCounter();
        check(live.read(9200, 0, 5) == 9200);
        live.reset(10);
        check(live.read(9200, 9200, 9) == null); // late event from previous session
        check(!live.current(9)); // late delivery queued after computation
        check(live.read(9200, 9200, 10) == 0);
        check(live.read(9207, 9200, 11) == 7);
        check(live.read(9204, 9200, 12) == 7); // filtering does not roll back the visible count
        check(new HaleyStepDisplayCounter().read(9210, 9200, 13) == 10); // restart with persisted origin
        live.reset(14);
        check(live.read(9210, 9210, 14) == 0);
        check(HaleyStepDisplayCounter.delta(56, 50, 2, 2) == 6);
        check(HaleyStepDisplayCounter.delta(56, 50, 2, 1) == 56); // reboot even after passing old raw count
        check(HaleyStepDisplayCounter.delta(5, 50, 0, 0) == 5); // legacy chip-backwards fallback
        check(HaleyStepDisplayCounter.delta(56, -1, 2, 0) == 0); // re-enabled, no off-period steps
        live.awaitOrigin(20);
        check(live.waitingForOrigin());
        check(live.read(3191, 0, 19) == null); // queued before reset
        check(live.read(3191, 0, 20) == 0); // stale origin can't revive the visible total
        check(live.read(3205, 0, 21) == 0); // still zero after a failed origin write
        HaleyStepDisplayCounter restartedPending = new HaleyStepDisplayCounter();
        restartedPending.awaitOrigin(0); // same persisted pending state after process restart
        check(restartedPending.read(3191, 0, 0) == 0);
        restartedPending.reset(1); // first valid, persisted sample anchors the new session
        check(!restartedPending.waitingForOrigin());
        check(restartedPending.read(3191, 3191, 1) == 0);
        check(restartedPending.read(3194, 3191, 2) == 3);
        double initialHaleyTotal = HaleyStepDisplayCounter.accumulated(251, -1, -1, 1, 0);
        if (initialHaleyTotal != 0) {
            throw new AssertionError("The first sample was a hardware baseline, not steps walked; got " + initialHaleyTotal);
        }
        check(HaleyStepDisplayCounter.accumulated(259, 251, initialHaleyTotal, 1, 1) == 8);
        check(HaleyStepDisplayCounter.accumulated(803, -1, 8, 1, 0) == 8); // disabled interval
        check(HaleyStepDisplayCounter.accumulated(808, 803, 8, 1, 1) == 13);
        check(!HaleyStepDisplayCounter.currentRaw(49, 50, 0)); // pre-enable cached event
        check(!HaleyStepDisplayCounter.currentRaw(60, 50, 61)); // delayed sampler behind committed sample
        check(HaleyStepDisplayCounter.currentRaw(61, 50, 61)); // repeated current reading allowed
        check(HaleyStepDisplayCounter.currentRaw(70, 50, 61));
        check(!HaleyStepDisplayCounter.currentRaw(0, 0, 0));
        // A previously deployed build could save its first boot total as the
        // filtered total, without an explicit display origin.
        final double retainedHistory = 646;
        check(HaleyStepDisplayCounter.needsStoredOrigin(false, null, false));
        check(!HaleyStepDisplayCounter.needsStoredOrigin(true, null, false));
        check(!HaleyStepDisplayCounter.needsStoredOrigin(false, "621", false));
        check(HaleyStepDisplayCounter.storedOrigin("621") == 621);
        check(new HaleyStepDisplayCounter().read(retainedHistory, retainedHistory, 1) == 0);
        check(new HaleyStepDisplayCounter().read(retainedHistory + 9, retainedHistory, 2) == 9);
        check(new HaleyStepDisplayCounter().read(retainedHistory, 621, 1) == 25);
        for (Object bad : new Object[]{"invalid", "NaN", "Infinity", "-1", 42}) {
            check(HaleyStepDisplayCounter.needsStoredOrigin(true, bad, false));
            check(HaleyStepDisplayCounter.storedOrigin(bad) == null);
        }
        check(!HaleyStepDisplayCounter.needsStoredOrigin(false, "invalid", true));
        System.out.println("47 step display, baseline, retained-state and observation checks passed");
    }
}
