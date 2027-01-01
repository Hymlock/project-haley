package com.local.haley.agent;

import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/**
 * One answer put together from several stretches of writing (LocalChat.answerInFull). Holds what is
 * written, what is ready to be said, and the words the model is shown to go on from.
 */
final class HaleyLongAnswer {
    /** Gets whole sentences in order; false when nobody wants the rest. */
    interface Piece { boolean say(String words); }

    /** Pieces of words: a short first stretch, so she starts talking soon, then the most the engine gives. */
    // The first stretch is long enough that saying it covers writing the next one: at 40 tokens
    // the first part was 59 characters and she fell silent 15 s after it (RedMagic, Dec 31). Her
    // first words come sooner from the cores left free and "One moment", not from a shorter start.
    static final int FIRST = 72, LEAST_NEXT = 72, NEXT = 1024, LEGACY_NEXT = 192;
    private static final double NEXT_SECONDS = 12.0;

    /** First complete sentence sooner; then aim for about twelve seconds of decoding per piece. */
    static int nextBudget(long tokens, long micros) {
        if (tokens <= 0 || micros <= 0) return LEGACY_NEXT;
        double expected = tokens * (NEXT_SECONDS * 1_000_000.0) / micros;
        return (int) Math.max(LEAST_NEXT, Math.min(NEXT, expected));
    }
    /** Mirrors the native clamp, so hitting a smaller real window still continues the answer. */
    static int usedLimit(int requested, int window, int promptTokens, boolean supportsLongAnswers) {
        return supportsLongAnswers ? Math.min(requested, Math.max(1, window - promptTokens - 32))
                : Math.min(requested, LEGACY_NEXT);
    }
    /** Characters of the conversation and the answer so far shown to the model when it goes on. */
    static final int ROOM = 2000;
    /** About fifteen minutes of talking: an answer that never ends is ended there. */
    static final int MOST = 12_000;

    /** How much to say: in full unless the owner turned Short answers on (owner, Dec 14). */
    static final String ENOUGH = "Say as much as the request deserves, in natural spoken sentences with no lists or symbols: "
            + "a plain question gets a plain answer; a story, an explanation or anything else meant to be listened to is told "
            + "in full, in several paragraphs, with named people and places, vivid detail, something at stake and a proper ending.";
    static final String BRIEF = "Answer in one to three short spoken sentences, with no lists or symbols.";

    static boolean shortOnes(android.content.Context c) {
        return c.getSharedPreferences("FlutterSharedPreferences", android.content.Context.MODE_PRIVATE)
                .getBoolean("flutter.haley_short_answers", false);
    }

    private static final String GO_ON = "You are Haley, speaking aloud to the owner of this phone. You are in the middle of "
            + "your answer. Go on from exactly where your words stop, in the same voice and language, without starting over "
            + "or repeating anything, and finish it properly. Only spoken sentences, no lists or symbols.";

    private final List<String[]> turns;
    private final StringBuilder written = new StringBuilder();
    private int said;

    HaleyLongAnswer(List<String[]> turns) { this.turns = turns; }

    /** The conversation with long earlier answers cut to their last words, so a story told before leaves room. */
    static List<String[]> fitted(List<String[]> turns) {
        List<String[]> out = new ArrayList<>();
        for (String[] t : turns) {
            boolean cut = "assistant".equals(t[0]) && t[1].length() > 500;
            out.add(cut ? new String[]{t[0], "\u2026" + t[1].substring(t[1].indexOf(' ', t[1].length() - 450) + 1)} : t);
        }
        return out;
    }

    /** Without the oldest thing said; the instructions and the question stay. */
    static List<String[]> shorter(List<String[]> turns) {
        List<String[]> out = new ArrayList<>(turns);
        out.remove("system".equals(out.get(0)[0]) ? 1 : 0);
        return out;
    }

    boolean empty() { return written.length() == 0; }

    String text() { return written.toString().trim(); }

    /** Adds a stretch; true when the answer goes on after it ([full]: the model was stopped by the limit). */
    boolean add(String stretch, boolean full) {
        String s = stretch == null ? "" : stretch.replaceAll("\\uFFFD+$", "").trim();
        // Stopped in the middle of a word: that word is written again, whole, by the next stretch.
        if (full) {
            int space = Math.max(s.lastIndexOf(' '), s.lastIndexOf('\n'));
            if (space > s.length() / 2) s = s.substring(0, space).trim();
        }
        if (s.isEmpty()) return false;
        boolean again = repeats(s);
        if (again) s = fresh(s);
        if (!s.isEmpty()) {
            if (written.length() > 0 && !s.matches("(?s)^[,.;:!?\u2019'].*")) written.append(' ');
            written.append(s);
        }
        return full && !again && written.length() < MOST;
    }

    /** Going in circles: two sentences in a row that were already there (a refrain is one). */
    private boolean repeats(String s) {
        String before = plain(written.toString());
        int row = 0;
        for (String one : sentences(s)) {
            String p = plain(one);
            if (p.length() < 25) continue;
            row = before.contains(p) ? row + 1 : 0;
            if (row == 2) return true;
        }
        return false;
    }

    private String fresh(String s) {
        String before = plain(written.toString());
        StringBuilder out = new StringBuilder();
        for (String one : sentences(s)) {
            if (plain(one).length() >= 25 && before.contains(plain(one))) break;
            out.append(out.length() == 0 ? "" : " ").append(one);
        }
        return out.toString();
    }

    private static String[] sentences(String s) { return s.split("(?<=[.!?\u2026]['\"\u201D\u2019)]{0,2})\\s+"); }

    private static String plain(String s) { return s.toLowerCase(Locale.ROOT).replaceAll("[^\\p{L}\\p{N}]+", " ").trim(); }

    /** The whole sentences written since the last time, or "" when none has ended yet. */
    String ready() {
        int end = -1;
        for (int i = written.length() - 1; i > said; i--) {
            char c = written.charAt(i);
            if (c == '\u3002' || c == '\uFF01' || c == '\uFF1F') { end = i + 1; break; }
            if (c == '.' || c == '!' || c == '?' || c == '\u2026') {
                int after = i + 1;
                while (after < written.length() && "'\"\u201D\u2019)".indexOf(written.charAt(after)) >= 0) after++;
                if (after == written.length() || Character.isWhitespace(written.charAt(after))) { end = after; break; }
            }
        }
        if (end <= said) return "";
        String out = written.substring(said, end).trim();
        said = end;
        return out;
    }

    /** Everything not handed out by ready() yet. */
    String rest() { String out = written.substring(Math.min(said, written.length())).trim(); said = written.length(); return out; }

    String fallbackNext(ChatModel.Format format, List<String[]> fallbackTurns) {
        return HaleyContextFallback.continuation(format, fallbackTurns, GO_ON, text());
    }

    /** The prompt that goes on: the last of the conversation, how the answer began, and its latest words. */
    String next(ChatModel.Format format, int room) {
        List<String[]> out = new ArrayList<>();
        String all = text();
        int tail = room * 2 / 3;
        String system = GO_ON;
        if (all.length() > tail) system += " Your answer began: " + all.substring(0, Math.min(room / 6, all.length() - tail));
        out.add(new String[]{"system", system});
        int from = turns.size();
        int seen = 0;
        while (from > 0 && seen < 3 && !"system".equals(turns.get(from - 1)[0])) { from--; seen++; }
        if (from < turns.size() && "assistant".equals(turns.get(from)[0])) from++;
        for (int i = from; i < turns.size(); i++) {
            String[] t = turns.get(i);
            int most = i == turns.size() - 1 ? room / 5 : room / 10;
            // The owner's words come last in what they were sent with, so their end is kept.
            out.add(new String[]{t[0], t[1].length() > most ? t[1].substring(t[1].length() - most) : t[1]});
        }
        String latest = all.length() > tail ? all.substring(all.length() - tail) : all;
        int word = latest.length() < all.length() ? latest.indexOf(' ') + 1 : 0;
        return ChatModel.render(format, out) + ChatModel.escape(latest.substring(word));
    }
}
