package com.local.haley.agent;

public final class HaleyWakeHoldTest {
    public static void main(String[] args) {
        HaleyWakeHold gate = new HaleyWakeHold();
        long started = gate.ticket();
        assert gate.permits(started);
        gate.pause();
        assert gate.paused();
        assert !gate.permits(started);
        assert !gate.permits(gate.ticket());
        assert !HaleyWakeHold.canStartAutomatically(true, true, false);
        assert !HaleyWakeHold.canStartAutomatically(false, false, false);
        assert !HaleyWakeHold.canStartAutomatically(true, false, true);
        assert HaleyWakeHold.canStartAutomatically(true, false, false);
        gate.resume();
        long resumed = gate.ticket();
        assert gate.permits(resumed);
        assert !gate.permits(started);
        gate.invalidate();
        assert !gate.permits(resumed);
        assert gate.permits(gate.ticket());
        gate.pause();
        gate.invalidate();
        assert gate.paused();
        assert !gate.permits(gate.ticket());
        System.out.println("Wake hold: 14 checks passed.");
    }
}