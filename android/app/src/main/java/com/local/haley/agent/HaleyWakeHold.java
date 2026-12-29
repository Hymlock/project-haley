package com.local.haley.agent;

/** Revoking wake invalidates existing audio and callbacks, even after an immediate resume. */
final class HaleyWakeHold {
    private record State(boolean paused, long generation) {}
    private volatile State current = new State(false, 0);

    boolean paused() { return current.paused(); }
    long ticket() { return current.generation(); }

    boolean permits(long ticket) {
        State state = current;
        return !state.paused() && state.generation() == ticket;
    }

    synchronized void pause() {
        current = new State(true, current.generation() + 1);
    }

    synchronized void resume() {
        current = new State(false, current.generation() + 1);
    }

    synchronized void invalidate() {
        current = new State(current.paused(), current.generation() + 1);
    }

    static boolean canStartAutomatically(boolean enabled, boolean paused, boolean busy) {
        return enabled && !paused && !busy;
    }
}