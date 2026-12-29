package com.local.haley.agent;

import java.util.function.BooleanSupplier;

/**
 * Whether Haley's shell is connected, readable at any moment. Connecting can take many seconds
 * (the wait for Wireless debugging to announce itself, then the port search), so one attempt
 * runs at a time here and a reader gets the last known answer instead of waiting for it.
 */
final class HaleyShellState {
    /** Why the shell is being connected. */
    enum Why {
        /** Something needs the shell: use what is there. */
        NEEDED,
        /** The owner's own tap on something that uses the shell. */
        ASKED,
        /** The owner's tap on Reconnect or Restart, the only one that may switch Wireless debugging off and on. */
        RECONNECT;

        boolean owner() { return this != NEEDED; }
        boolean mayRestartWireless() { return this == RECONNECT; }
    }

    private volatile boolean connecting;
    private volatile boolean last;

    /** Runs one attempt at a time; others wait their turn. Never call this from the screen's own thread. */
    synchronized boolean connect(BooleanSupplier attempt) {
        connecting = true;
        try {
            return last = attempt.getAsBoolean();
        } finally {
            connecting = false;
        }
    }

    boolean connecting() { return connecting; }

    /** The answer now: asks [live] only while nothing is connecting. */
    boolean connected(BooleanSupplier live) {
        if (!connecting) last = live.getAsBoolean();
        return last;
    }
}
