// SPDX-License-Identifier: GPL-3.0-or-later
package dev.offlineoffice.office;

/**
 * What was typed from the app's keyboard since the last tap in the page, as the keyboard sees it
 * ([before]), and the part of it still being composed (its last [composing] characters). The
 * composition belongs to this text, as in a text field, not to one keyboard connection: a newer
 * connection goes on with it. Suggestions, autocorrect, swipe and voice typing replace composed
 * text; only the changed part is removed and typed again. Pure (tool/TypingGateTest). Never logged.
 */
final class TypingText {
    interface Sink { void send(String kind, String text, int a, int b); }

    static final int MAX_KEPT = 200;
    static final int KEY_DEL = 67, KEY_FORWARD_DEL = 112, KEY_ENTER = 66;

    final StringBuilder before = new StringBuilder();
    int composing;
    private final Sink sink;

    TypingText(Sink sink) { this.sink = sink; }

    /**
     * The keyboard finishes the composition, on whichever live connection it is using. The finish
     * Android itself sends while ending an old connection (AOSP 14 BaseInputConnection.closeConnection)
     * never gets here: OfficeTypingView drops it, so a newer connection's word is never cut short.
     */
    void finish() { composing = 0; }

    /** The composed text becomes [next]; with [keep] it is still being composed. */
    void compose(String next, boolean keep) {
        composing = Math.max(0, Math.min(composing, before.length()));
        String old = before.substring(before.length() - composing);
        int same = 0;
        while (same < old.length() && same < next.length() && old.charAt(same) == next.charAt(same)) same++;
        if (same > 0 && Character.isHighSurrogate(old.charAt(same - 1))) same--; // never split a character
        int drop = old.length() - same;
        // Composed text is exactly what was sent, the cursor at its end: removed as text, not as keys.
        if (drop > 0) { sink.send("remove", null, drop, 0); before.setLength(before.length() - drop); }
        String[] parts = next.substring(same).split("\n", -1);
        for (int i = 0; i < parts.length; i++) {
            if (i > 0) enter();
            if (!parts[i].isEmpty()) { sink.send("text", parts[i], 0, 0); before.append(parts[i]); }
        }
        // The whole composed text, newlines too, stays known until it is committed.
        composing = keep ? next.length() : 0;
        int excess = before.length() - MAX_KEPT;
        if (excess > 0) before.delete(0, Math.min(excess, before.length() - composing)); // never cut what is composed
    }

    /** Only a region that ends at the cursor, inside what was typed here, can be composed again. */
    void region(int start, int end) {
        if (end != before.length() || start < 0 || start > end) { composing = 0; return; }
        composing = end - start;
    }

    /** The keyboard's delete: Backspace in the document, once per character. */
    void erase(int units, int after) {
        composing = 0;
        int left = units;
        while (left > 0) {
            int n = before.length() > 0 ? Character.charCount(Character.codePointBefore(before, before.length())) : 1;
            if (before.length() > 0) before.setLength(before.length() - n);
            sink.send("key", null, KEY_DEL, 0);
            left -= n;
        }
        for (int i = 0; i < Math.max(0, after); i++) sink.send("key", null, KEY_FORWARD_DEL, 0);
    }

    void enter() {
        composing = 0;
        before.append('\n');
        sink.send("key", null, KEY_ENTER, 0);
    }

    /** A tap elsewhere in the page: the text starts afresh there. */
    void clear() { composing = 0; before.setLength(0); }
}
