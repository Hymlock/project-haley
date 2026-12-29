package dev.offlineoffice.office;

import java.util.ArrayList;
import java.util.List;

/**
 * Every order of keyboard calls up to a short length, on one or two connections, against what one
 * ordinary text field would hold (javac only). The connection wrapper mirrors OfficeTypingView's.
 */
public final class TypingOrdersTest {
    /** One ordinary text field: text, and the composing region at its end. */
    static final class Field {
        final StringBuilder t = new StringBuilder(); int comp;
        void compose(String s, boolean keep) { t.setLength(t.length() - comp); t.append(s); comp = keep ? s.length() : 0; }
        void finish() { comp = 0; }
        void del() { comp = 0; if (t.length() > 0) t.setLength(t.length() - 1); }
        void enter() { comp = 0; t.append('\n'); }
    }

    /** OfficeTypingView's connection, minus Android. */
    static final class Conn {
        final TypingGate g; final TypingText x; final TypingGate.Ticket mine; boolean closing;
        Conn(TypingGate g, TypingText x) { this.g = g; this.x = x; mine = g.open(); }
        boolean live() { return g.accepts(mine); }
        void compose(String s, boolean keep) { if (live()) x.compose(s, keep); }
        void finish() { if (!closing && live()) x.finish(); }
        void close() { closing = true; finish(); closing = false; }
        void del() { if (live()) x.erase(1, 0); }
        void enter() { if (live()) x.enter(); }
    }

    static final String[] OPS = {"cK", "cKn", "cKnow", "cTeh", "mKnow", "mn", "mThe", "f", "d", "e"};

    static void apply(Field f, String op) {
        switch (op.charAt(0)) {
            case 'c' -> f.compose(op.substring(1), true);
            case 'm' -> f.compose(op.substring(1), false);
            case 'f' -> f.finish();
            case 'd' -> f.del();
            default -> f.enter();
        }
    }
    static void apply(Conn c, String op) {
        switch (op.charAt(0)) {
            case 'c' -> c.compose(op.substring(1), true);
            case 'm' -> c.compose(op.substring(1), false);
            case 'f' -> c.finish();
            case 'd' -> c.del();
            default -> c.enter();
        }
    }

    static final StringBuilder page = new StringBuilder();
    static TypingText text() {
        page.setLength(0);
        return new TypingText((kind, t, a, b) -> {
            switch (kind) {
                case "text" -> page.append(t);
                case "remove" -> page.setLength(page.length() - a);
                case "key" -> { if (a == TypingText.KEY_DEL) { if (page.length() > 0) page.setLength(page.length() - 1); } else if (a == TypingText.KEY_ENTER) page.append('\n'); }
                default -> throw new AssertionError(kind);
            }
        });
    }

    static int runs;
    static void check(boolean ok, String what) { runs++; if (!ok) throw new AssertionError(what); }

    public static void main(String[] a) {
        List<String[]> seqs = new ArrayList<>();
        int n = OPS.length;
        for (int len = 1; len <= 4; len++) {
            int total = (int) Math.pow(n, len);
            for (int k = 0; k < total; k++) {
                String[] s = new String[len]; int v = k;
                for (int i = 0; i < len; i++) { s[i] = OPS[v % n]; v /= n; }
                seqs.add(s);
            }
        }
        for (String[] s : seqs) {
            Field want = new Field();
            for (String op : s) apply(want, op);
            String expect = want.t.toString();
            // One connection.
            { TypingGate g = new TypingGate(); g.arm(); TypingText x = text(); Conn A = new Conn(g, x);
              for (String op : s) apply(A, op);
              check(page.toString().equals(expect) && x.before.toString().equals(expect), "one connection " + String.join(",", s) + " got [" + page + "] want [" + expect + "]"); }
            // Android moves to B before step `at`: B is made, then A is ended (its close finishes).
            for (int at = 0; at <= s.length; at++) for (int variant = 0; variant < 1; variant++) {
                TypingGate g = new TypingGate(); g.arm(); TypingText x = text(); Conn A = new Conn(g, x); Conn B = null;
                for (int i = 0; i < s.length; i++) {
                    if (i == at) { B = new Conn(g, x); A.close(); }
                    apply(B != null ? B : A, s[i]);
                }
                if (at == s.length) { B = new Conn(g, x); A.close(); }
                check(page.toString().equals(expect), "switch before " + at + " v" + variant + " " + String.join(",", s) + " got [" + page + "] want [" + expect + "]");
            }
            // Android makes B but goes on typing on A (the lost letter of Dec 28), B maybe joining later.
            for (int at = 0; at <= s.length; at++) for (int join = at; join <= s.length; join++) {
                TypingGate g = new TypingGate(); g.arm(); TypingText x = text(); Conn A = new Conn(g, x); Conn B = null;
                for (int i = 0; i < s.length; i++) {
                    if (i == at) B = new Conn(g, x);
                    apply(B != null && i >= join ? B : A, s[i]);
                }
                check(page.toString().equals(expect), "A after B from " + at + ", B joins " + join + " " + String.join(",", s) + " got [" + page + "] want [" + expect + "]");
            }
            // The session ends part way: nothing after it reaches the page, from either connection.
            for (int at = 0; at <= s.length; at++) {
                TypingGate g = new TypingGate(); g.arm(); TypingText x = text(); Conn A = new Conn(g, x), B = new Conn(g, x);
                Field f = new Field();
                for (int i = 0; i < at; i++) { apply(B, s[i]); apply(f, s[i]); }
                g.end();
                for (int i = at; i < s.length; i++) { apply(A, s[i]); apply(B, s[i]); }
                check(page.toString().equals(f.t.toString()), "end at " + at + " " + String.join(",", s));
            }
        }
        System.out.println("TypingOrdersTest OK: " + runs + " orders");
    }
}
