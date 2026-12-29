package com.local.haley.agent;

/** Fail-closed inputs shared by startup, capture and the final assistant handoff. */
public final class HaleyWakeGate {
    private HaleyWakeGate() {}
    public static boolean allowed(boolean stopped, boolean microphone, boolean notification,
            boolean interactive, boolean deviceLocked, boolean keyguardLocked, boolean assistant) {
        return !stopped && microphone && notification && interactive &&
                !deviceLocked && !keyguardLocked && assistant;
    }
}
