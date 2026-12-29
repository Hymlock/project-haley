package com.local.haley.agent;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.function.Consumer;
import java.util.function.LongSupplier;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * What Haley did last, so that one "undo" or "go back" takes it back whatever it was (owner, Dec 11:
 * "We need a universal go back as well"). One list for the wake panel and both engines, kept in
 * memory only and without the owner's words. Whoever did something leaves the way back here; what
 * has no way back leaves the sentence that says so, so an older thing is never taken back instead.
 * Plain Java, so the PC checks run it (tool/HaleyUndoLogTest.java).
 */
final class HaleyUndoLog {
    static final int MOST = 20;
    static final long KEEP_MS = 15 * 60_000;
    /** What went to Android's trash can be asked back for as long as a day: Android asks again itself. */
    static final long KEEP_TRASH_MS = 24 * 60 * 60_000L;

    /** DONE: it is back. FAILED: not now, it stays first in line. GONE: no longer as she left it. */
    static final String DONE = "done", FAILED = "failed", GONE = "gone";
    /** Another part of the same request already put this back: not counted, and nothing is said. */
    static final String NOTHING = "nothing";
    /** Sent, and no answer yet. Not an outcome: nothing else is sent until the real one comes. */
    static final String UNKNOWN = "unknown";
    /** This entry put away something that "bring it back" can mean. */
    static final String CLOSED = "closed", TRASH = "trash";
    /** A finished card was put out of the way. Nothing of the owner's changed, so "undo" means the thing before it. */
    static final String TIDIED = "tidied";

    /** Puts it back and tells how it went; "redo" in what it tells is the way to do it once more. */
    interface Reverse { void run(Consumer<Map<String, Object>> told); }

    private record Entry(String owner, String group, String kind, long at, Reverse back, String cannot) { }

    // The same three lines stand in lib/services/haley_undo.dart (a test compares them).
    static final String LEAD = "^(?:(?:please|ok|okay|and|then|now|no|oops|wait|can you|could you) )*";
    static final String PLAIN = "(?:undo(?: (?:that|it|this|them|those|the last (?:one|thing|action|change|command)|what you (?:just )?did))?|(?:put|change|set|switch) (?:it|that|them|those|everything) back(?: (?:to )?(?:how|where|the way) (?:it|they|that) (?:was|were)(?: before)?)?|take (?:that|it) back|undo (?:the last )?([2-9]|two|three|four|five|six)(?: (?:things|times|steps|changes))?)";
    static final String REOPEN = "(?:bring (?:it|them|that|those|the queue) back|bring back (?:it|them|that|those|(?:the |that |my |those |these )?(?:last )?(?:closed )?(?:cards?|queue))|reopen (?:it|them|that|those|(?:the |that |my )?(?:last |closed )?(?:cards?|queue)))";
    static final String REDO = "(?:redo(?: (?:that|it|this|them|those|the last (?:one|thing|action|change)))?|undo (?:that |the |my |your |this )?(?:last )?undo|do (?:that|it) again after all)";
    static final String BACK = "go back(?: (?:one )?step)?";
    static final String TAIL = "(?: please| again| now)*$";

    private static final Pattern UNDO_WORDS = Pattern.compile(LEAD + PLAIN + TAIL);
    private static final Pattern REOPEN_WORDS = Pattern.compile(LEAD + REOPEN + TAIL);
    private static final Pattern REDO_WORDS = Pattern.compile(LEAD + REDO + TAIL);
    private static final Pattern BACK_WORDS = Pattern.compile(LEAD + BACK + TAIL);

    /** The one the phone uses. */
    static final HaleyUndoLog ONE = new HaleyUndoLog(() -> System.nanoTime() / 1_000_000);

    private final LongSupplier clock;
    private final ArrayDeque<Entry> entries = new ArrayDeque<>(), undone = new ArrayDeque<>();
    private final java.util.Set<Runnable> watchers = new java.util.concurrent.CopyOnWriteArraySet<>();
    private boolean busy;
    /** The one put-back now running: what was sent last, who asked, and whether the owner was told it is slow. */
    private Entry sent;
    private Consumer<Map<String, Object>> asker;
    private boolean slow;
    private int adds, addsThen;
    /** How a slow one ended, told at the next "undo" before anything else is taken back. */
    private Map<String, Object> news;
    private int turn;
    private long movedAt = Long.MIN_VALUE;

    HaleyUndoLog(LongSupplier clock) { this.clock = clock; }

    static Map<String, Object> told(String how, String say) { return Map.of("how", how, "say", say); }
    static Map<String, Object> told(String how, String say, Reverse redo) { return Map.of("how", how, "say", say, "redo", redo); }

    private void add(Entry e) {
        synchronized (this) {
            entries.push(e);
            adds++;
            news = null;
            undone.clear(); // something new was done: the old "redo" is over
            while (entries.size() > MOST) entries.removeLast();
        }
        changed();
    }

    /** Back where it was in time: something newer stays in front of it. */
    private static void restore(ArrayDeque<Entry> list, Entry e) {
        ArrayDeque<Entry> newer = new ArrayDeque<>();
        while (!list.isEmpty() && list.peek().at > e.at) newer.push(list.poll());
        list.push(e);
        while (!newer.isEmpty()) list.push(newer.poll());
    }

    private void changed() { for (Runnable w : watchers) w.run(); }
    void watch(Runnable w) { watchers.add(w); }
    void unwatch(Runnable w) { watchers.remove(w); }
    long now() { return clock.getAsLong(); }

    /** What "undo" means: the newest entry, past cards that were only put away unless there is nothing else. */
    private Entry undoTop() {
        for (Entry e : entries) if (!TIDIED.equals(e.kind)) return e;
        return entries.peek();
    }

    /** The last thing she did since [since] can be taken back, and nothing was opened after it. */
    synchronized boolean fresh(long since) {
        Entry top = undoTop();
        return top != null && top.back != null && top.at >= since && movedAt < top.at;
    }

    /** The newest thing done is [owner]'s, done as [group]. */
    synchronized boolean newestIs(String owner, String group) {
        Entry top = undoTop();
        return !busy && top != null && top.owner.equals(owner) && group.equals(top.group);
    }

    /** The last thing since [since] was an undo that can be done again. */
    synchronized boolean canRedo(long since) {
        Entry top = undone.peek();
        return top != null && top.back != null && top.at >= since;
    }

    /** Something she did, and the way back. Entries next to each other with the same [group] go back as one. */
    void did(String owner, String group, String kind, Reverse back) { add(new Entry(owner, group, kind, clock.getAsLong(), back, null)); }

    /** Something she did that has no way back, with the sentence that says so. */
    void cannot(String owner, String say) { cannot(owner, null, say); }

    void cannot(String owner, String group, String say) { add(new Entry(owner, group, null, clock.getAsLong(), null, say)); }

    /** She opened another app or screen: "go back" now means that, not the thing before it. */
    void moved() {
        synchronized (this) { movedAt = clock.getAsLong(); }
        changed();
    }

    /** An engine or panel that is gone takes its ways back with it. */
    void forget(String owner) {
        Consumer<Map<String, Object>> waiting = null;
        synchronized (this) {
            entries.removeIf(e -> e.owner.equals(owner) && e.back != null);
            undone.removeIf(e -> e.owner.equals(owner) && e.back != null);
            if (busy && sent != null && sent.owner.equals(owner)) {
                // Its answer can never come now. Nothing is sent again, and nothing older is taken back
                // until the owner has heard this and asks once more.
                restore(entries, new Entry(owner, null, null, sent.at, null, LOST));
                if (!slow) waiting = asker;
                busy = false;
                turn++;
                sent = null;
                asker = null;
            }
        }
        changed();
        if (waiting != null) waiting.accept(told(UNKNOWN, "I was interrupted while I was putting that back, so I do not know whether it worked."));
    }

    private static final String LOST = "I was interrupted while I was putting something back, so I do not know whether that worked. Have a look. Say undo again for the thing before it.";

    private synchronized void expire() {
        long now = clock.getAsLong();
        entries.removeIf(e -> now - e.at > (TRASH.equals(e.kind) ? KEEP_TRASH_MS : KEEP_MS));
        undone.removeIf(e -> now - e.at > KEEP_MS);
    }

    /** Words that may be for the undo; whether there is anything to take back is asked of [ask]. */
    static boolean words(String plain) {
        return UNDO_WORDS.matcher(plain).matches() || REOPEN_WORDS.matcher(plain).matches() || REDO_WORDS.matcher(plain).matches() || BACK_WORDS.matcher(plain).matches();
    }

    static boolean goBack(String plain) { return BACK_WORDS.matcher(plain).matches(); }

    private static int count(String plain) {
        Matcher m = UNDO_WORDS.matcher(plain);
        if (!m.matches() || m.group(1) == null) return 1;
        return switch (m.group(1).toLowerCase(Locale.ROOT)) {
            case "two" -> 2; case "three" -> 3; case "four" -> 4; case "five" -> 5; case "six" -> 6;
            default -> Integer.parseInt(m.group(1));
        };
    }

    /**
     * Runs the undo or redo [plain] asks for; done gets {how, say, ...}, or null when it is not for
     * her or there is nothing. "Go back" is hers only while what she did last is in front of the owner
     * ([visible]) and nothing was opened since; "undo" always means undo.
     */
    void ask(String plain, boolean visible, Consumer<Map<String, Object>> done) {
        expire();
        Entry top;
        boolean redo = REDO_WORDS.matcher(plain).matches(), reopen = REOPEN_WORDS.matcher(plain).matches();
        synchronized (this) { top = redo ? undone.peek() : reopen ? entries.peek() : undoTop(); }
        if (!words(plain) || goBack(plain) && !visible) { done.accept(null); return; }
        Map<String, Object> late = null;
        boolean running;
        synchronized (this) {
            running = busy;
            if (!busy && news != null) { late = news; news = null; }
        }
        if (running) { done.accept(told(UNKNOWN, STILL)); return; }
        if (late != null) { done.accept(late); return; }
        if (top == null) { done.accept(null); return; }
        if (reopen && !CLOSED.equals(top.kind) && !TRASH.equals(top.kind) && !TIDIED.equals(top.kind)) { done.accept(null); return; }
        if (goBack(plain) && (top.back == null || movedAt >= top.at)) { done.accept(null); return; }
        int mine;
        synchronized (this) {
            busy = true;
            slow = false;
            asker = done;
            addsThen = adds;
            mine = ++turn;
        }
        next(redo, reopen, count(plain), mine, new ArrayList<>(), new HashMap<>(), done);
    }

    private static final String STILL = "I am still waiting to hear whether the last one was put back. I will not try anything else until I know.";

    /** One request at a time, newest first. */
    private void next(boolean redo, boolean reopen, int left, int mine, List<String> said, Map<String, Object> out, Consumer<Map<String, Object>> done) {
        List<Entry> group = new ArrayList<>();
        ArrayDeque<Entry> entries = redo ? undone : this.entries;
        synchronized (this) {
            List<Entry> aside = new ArrayList<>();
            if (left > 0 && !redo && !reopen && undoTop() != null && !TIDIED.equals(undoTop().kind))
                while (TIDIED.equals(entries.peek().kind)) aside.add(entries.poll());
            Entry top = left > 0 ? entries.poll() : null;
            if (top != null) group.add(top);
            while (top != null && top.group != null && !entries.isEmpty() && top.group.equals(entries.peek().group)) group.add(entries.poll());
            for (int i = aside.size() - 1; i >= 0; i--) entries.push(aside.get(i));
        }
        if (group.isEmpty()) { finish(mine, said, out, done); return; }
        if (group.stream().allMatch(e -> e.back == null)) { add1(said, group.get(0).cannot); out.put("how", GONE); finish(mine, said, out, done); return; }
        run(redo, group, 0, new ArrayList<>(), mine, said, out, (failed, anything) -> {
            if (!failed.isEmpty()) {
                synchronized (this) { for (int i = failed.size() - 1; i >= 0; i--) restore(entries, failed.get(i)); }
                finish(mine, said, out, done);
            } else if (!anything) { // what was asked for is settled already: something older is never taken instead
                out.put("how", GONE);
                add1(said, "That was already put back or changed since, so I left it.");
                finish(mine, said, out, done);
            } else next(redo, reopen, left - 1, mine, said, out, done);
        });
    }

    private interface After { void done(List<Entry> failed, boolean anything); }

    private void run(boolean redo, List<Entry> group, int i, List<Entry> failed, int mine, List<String> said, Map<String, Object> out, After after) {
        if (i == group.size()) { 
            boolean left = Boolean.TRUE.equals(out.remove("left")), any = Boolean.TRUE.equals(out.remove("any"));
            if (left && any) add1(said, "Part of it had changed since, so I left that part.");
            after.done(failed, any);
            return; }
        Entry e = group.get(i);
        if (e.back == null) { // part of one request that has no way back: said, and the rest still goes
            add1(said, e.cannot);
            run(redo, group, i + 1, failed, mine, said, out, after);
            return;
        }
        final boolean[] heard = {false};
        synchronized (this) { sent = e; }
        Consumer<Map<String, Object>> told = r -> {
            if (r != null && UNKNOWN.equals(r.get("how"))) { // the owner hears it once; the rest of the request waits
                Consumer<Map<String, Object>> who;
                synchronized (this) {
                    if (heard[0] || turn != mine || slow) return;
                    slow = true;
                    who = asker;
                }
                who.accept(told(UNKNOWN, "I asked for that to be put back, but I have not heard whether it was. Say undo again in a moment and I will tell you."));
                return;
            }
            synchronized (this) { if (heard[0] || turn != mine) return; heard[0] = true; }
            String how = r == null ? GONE : String.valueOf(r.get("how"));
            String say = r != null && r.get("say") instanceof String s ? s : "";
            if (FAILED.equals(how)) failed.add(e);
            if (DONE.equals(how)) {
                Reverse again = r.get("redo") instanceof Reverse x ? x : null;
                Entry other = new Entry(e.owner, e.group, e.kind, clock.getAsLong(), again, again != null ? null
                        : redo ? "I did that again, but I have no way to undo it now." : "I have no way to redo that by myself. Ask me for it again.");
                synchronized (this) {
                    if (redo) restore(entries, other);
                    else if (adds == addsThen) undone.push(other); // something new since: no redo of this one
                }
            }
            if (NOTHING.equals(how)) { run(redo, group, i + 1, failed, mine, said, out, after); return; }
            if (GONE.equals(how) && say.isEmpty()) out.put("left", true);
            else { out.put("any", true); out.put("how", how); }
            add1(said, say);
            if (r != null) for (Map.Entry<String, Object> x : r.entrySet())
                if (!x.getKey().equals("how") && !x.getKey().equals("say") && !x.getKey().equals("redo") && x.getValue() != null) out.put(x.getKey(), x.getValue());
            run(redo, group, i + 1, failed, mine, said, out, after);
        };
        try { e.back.run(told); } catch (RuntimeException broken) { told.accept(told(FAILED, "I could not put that back.")); }
    }

    private static void add1(List<String> said, String say) { if (say != null && !say.isEmpty() && !said.contains(say)) said.add(say); }

    private void finish(int mine, List<String> said, Map<String, Object> out, Consumer<Map<String, Object>> done) {
        if (!said.isEmpty()) out.put("say", String.join(" ", said));
        boolean late;
        synchronized (this) {
            if (turn != mine) return;
            busy = false;
            sent = null;
            asker = null;
            late = slow;
            if (late && !said.isEmpty() && adds == addsThen) {
                news = new HashMap<>(out);
                news.put("say", "About the last one: " + out.get("say"));
            }
        }
        changed();
        if (!late) done.accept(said.isEmpty() ? null : out);
    }
}
