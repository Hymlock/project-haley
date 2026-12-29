// SPDX-License-Identifier: GPL-3.0-or-later
package dev.offlineoffice.office;

/**
 * Which keyboard connections may type into the page (see OfficeTypingView). Each connection belongs
 * to the editing session it was made in: while that session lasts, every one of its connections
 * types, the newest or not (Android may keep typing on an earlier one after making a new one:
 * emulator, Dec 28, the first letter after a fresh open died on a connection the view had replaced).
 * Ending the session (Done, the keyboard put away, the card closed, another document) stops all of
 * them for good. Pure, so it is checked on its own (tool/TypingGateTest). Main thread only.
 */
final class TypingGate {
    /** One connection: its own number and the editing session it belongs to. */
    static final class Ticket {
        final int id;
        final int session;
        Ticket(int id, int session) { this.id = id; this.session = session; }
    }

    private int session;
    private int made;
    private boolean armed;

    /** A new connection, for the session now. */
    Ticket open() { return new Ticket(++made, session); }

    /** Typing is wanted in the session now (a tap in the page). */
    void arm() { armed = true; }

    /** The session ends: no connection made so far ever types again. */
    void end() { session++; armed = false; }

    /** Whether no connection was made after [t]. */
    boolean newest(Ticket t) { return t != null && t.id == made; }

    /** Whether [t] may type now. */
    boolean accepts(Ticket t) { return t != null && armed && t.session == session; }
}
