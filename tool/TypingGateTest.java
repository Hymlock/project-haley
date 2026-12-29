package dev.offlineoffice.office;

/** Host check of which keyboard connections may type into the Office page, and what the page gets (javac only). */
public final class TypingGateTest {
    static void is(boolean got, boolean want, String what) { if (got != want) throw new AssertionError(what + ": got " + got); }
    static void eq(String got, String want, String what) { if (!got.equals(want)) throw new AssertionError(what + ": got [" + got + "] want [" + want + "]"); }

    /** The page as the engine would have it: text typed, removed as text, Backspace and Enter as keys. */
    static final StringBuilder page = new StringBuilder();
    static TypingText text() {
        page.setLength(0);
        return new TypingText((kind, t, a, b) -> {
            switch (kind) {
                case "text" -> page.append(t);
                case "remove" -> page.setLength(page.length() - a);
                case "key" -> { if (a == TypingText.KEY_DEL && page.length() > 0) page.setLength(page.length() - 1); else if (a == TypingText.KEY_ENTER) page.append('\n'); }
                default -> throw new AssertionError(kind);
            }
        });
    }

    public static void main(String[] args) {
        TypingGate g = new TypingGate();
        TypingGate.Ticket early = g.open();          // made on focus, before the tap
        is(g.accepts(early), false, "nothing types before a tap asks for typing");
        g.arm();
        TypingGate.Ticket b = g.open();              // a restart or a newer connection
        is(g.accepts(early), true, "the earlier connection still types after a newer one is made (the lost letter)");
        is(g.accepts(b), true, "the newer connection types");
        g.end();                                     // Done, hide, card closed, another document
        is(g.accepts(early), false, "after the session ends A never types");
        is(g.accepts(b), false, "after the session ends B never types");
        g.arm();                                     // the next Edit round
        is(g.accepts(b), false, "an old connection stays dead in the next round");
        TypingGate.Ticket c = g.open();
        is(g.accepts(c), true, "a connection of the new round types");

        // The composition is the text's, so a move to another connection mid-word goes on with it.
        TypingText t = text();
        t.compose("K", true);            // on A
        t.compose("Know", false);        // on B, a suggestion of the whole word
        eq(page.toString(), "Know", "K then Know");
        t = text(); t.compose("K", true); t.compose("K", true); t.compose("Kn", true);
        eq(page.toString(), "Kn", "the same composition sent again in full is not doubled");
        t = text(); t.compose("teh", true); t.compose("the", false);
        eq(page.toString(), "the", "autocorrect of earlier letters");
        t = text(); t.compose("know", true); t.compose("Know", false);
        eq(page.toString(), "Know", "a change of capitals");
        t = text(); t.compose("cafe", true); t.compose("café", false);
        eq(page.toString(), "café", "an accent");
        t = text(); t.compose("K", true); t.finish(); t.compose("n", true);
        eq(page.toString(), "Kn", "after the keyboard finished K, n is added");
        t = text(); t.compose("Ke", true); t.erase(1, 0); t.compose("y", true);
        eq(page.toString(), "Ky", "delete then more letters");
        t = text(); t.compose("K", true); t.enter(); t.compose("L", false);
        eq(page.toString(), "K\nL", "Enter ends the word, the next is added");
        t = text(); t.compose("hello wor", true); t.region(6, 9); t.compose("world", false);
        eq(page.toString(), "hello world", "the keyboard re-composes a word it names itself");
        // The keyboard's own finish counts on any live connection; Android's close-time finish is
        // dropped in OfficeTypingView (TypingOrdersTest checks that, A close after B, in every order).
        // B, the newest, finishes K explicitly before it has typed: n is added (Kn, never n).
        t = text(); t.compose("K", true); t.finish(); t.compose("n", true);
        eq(page.toString(), "Kn", "the newest connection's own finish before its first letter");
        is(g.newest(c), true, "the newest connection is told the composing region");
        TypingGate.Ticket d = g.open();
        is(g.newest(c), false, "an older one is not");
        System.out.println("TypingGateTest OK");
    }
}
