package com.local.haley.agent;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/** PC check of the one undo list: javac with HaleyUndoLog.java, then run. */
public final class HaleyUndoLogTest {
    static int checks;
    static long now = 1_000;
    static boolean visible = true;
    static void is(boolean ok, String what) { checks++; if (!ok) throw new AssertionError(what); }
    static final List<String> ran = new ArrayList<>();
    static HaleyUndoLog.Reverse back(String name, String how, String say) { return t -> { ran.add(name); t.accept(HaleyUndoLog.told(how, say)); }; }
    static String ask(HaleyUndoLog log, String words) {
        String[] out = {"(nothing)"};
        log.ask(words, visible, r -> out[0] = r == null ? null : String.valueOf(r.get("say")));
        return out[0];
    }
    static HaleyUndoLog fresh() { ran.clear(); return new HaleyUndoLog(() -> now); }

    public static void main(String[] a) {
        for (String yes : new String[] {"undo", "undo that", "put it back", "put them back how they were", "take that back", "no undo that", "oops undo", "undo the last two",
                "undo three things", "change it back", "bring them back", "bring back the cards", "reopen the last card", "go back", "go back one step", "please undo it now", "redo", "redo that", "undo that undo"})
            is(HaleyUndoLog.words(yes), yes);
        for (String no : new String[] {"undo the last evolve", "undo picture edit", "go back two versions", "go back a page", "back", "press back", "go back home", "turn it back on",
                "call him back", "put the milk back", "bring back the document", "undo that audio trim", "go back to classic"})
            is(!HaleyUndoLog.words(no), no);

        HaleyUndoLog log = fresh();
        is(ask(log, "undo") == null, "empty");
        log.did("card", null, null, back("a", "done", "A is back."));
        log.did("panel", null, "closed", back("b", "done", "B is back."));
        log.did("phone", null, null, back("c", "done", "C is back."));
        is(!log.newestIs("phone", "one-1") && !log.newestIs("card", "one-1"), "no such request");
        log.did("card", "one-1", null, back("g", "done", "G is back."));
        is(log.newestIs("card", "one-1") && !log.newestIs("screen", "one-1"), "only its own");
        is("G is back.".equals(ask(log, "undo")), "that one");
        is("C is back.".equals(ask(log, "undo")), "newest first");
        is("B is back.".equals(ask(log, "bring it back")), "then the one before");
        is(ask(log, "bring it back") == null && ran.size() == 3, "nothing was closed: the card words go on");
        is("A is back.".equals(ask(log, "undo that")), "and the first");
        is(ask(log, "undo") == null, "used up");

        log = fresh();
        for (String n : new String[] {"1", "2", "3"}) log.did("card", null, null, back(n, "done", n + "."));
        is("3. 2.".equals(ask(log, "undo the last two")) && ran.equals(List.of("3", "2")), "two");

        log = fresh(); // one request over both card layers
        log.did("card", null, null, back("old", "done", "old"));
        log.did("card", "say-1", "closed", back("l", "done", "The card is back."));
        log.did("panel", "say-1", "closed", back("p", "done", "The card is back."));
        is("The card is back.".equals(ask(log, "undo")) && ran.equals(List.of("p", "l")), "group");

        log = fresh(); // what cannot be taken back says so, and the older thing is left alone
        log.did("card", null, null, back("old", "done", "old"));
        log.cannot("card", "That text has gone out.");
        is("That text has gone out.".equals(ask(log, "undo")) && ran.isEmpty(), "cannot");
        is("old".equals(ask(log, "undo")), "again goes to the one before");

        log = fresh(); // "the last two" stops at what cannot be undone
        log.did("card", null, null, back("old", "done", "old"));
        log.cannot("card", "no");
        log.did("card", null, null, back("new", "done", "new"));
        is("new no".equals(ask(log, "undo the last two")) && ran.equals(List.of("new")), "stops there");

        log = fresh(); // already undone by hand, or changed since: said, and no further
        log.did("card", null, null, back("old", "done", "old"));
        log.did("card", null, null, back("gone", "gone", ""));
        is(ask(log, "undo").startsWith("That was already") && ran.equals(List.of("gone")), "left alone");
        is("old".equals(ask(log, "undo")), "asked again: the one before");
        log.did("card", null, null, back("old", "done", "old"));
        log.did("card", null, null, back("x", "gone", "The volume has been changed since."));
        is("The volume has been changed since.".equals(ask(log, "undo")), "changed");
        is("old".equals(ask(log, "undo")), "before that");

        log = fresh(); // not now: it stays first
        String[] how = {"failed"};
        log.did("card", null, null, t -> t.accept(HaleyUndoLog.told(how[0], how[0])));
        is("failed".equals(ask(log, "undo")), "failed"); how[0] = "done";
        is("done".equals(ask(log, "undo")), "tried again");

        log = fresh(); // one at a time; the next waits until it is settled
        List<java.util.function.Consumer<Map<String, Object>>> held = new ArrayList<>();
        log.did("card", null, null, back("old", "done", "old"));
        log.did("card", null, null, held::add);
        is("(nothing)".equals(ask(log, "undo")), "waiting");
        is(ask(log, "undo").startsWith("I am still") && ran.isEmpty(), "still not settled");
        held.get(0).accept(HaleyUndoLog.told("done", "late"));
        held.get(0).accept(HaleyUndoLog.told("done", "twice"));
        is("old".equals(ask(log, "undo")) && ask(log, "undo") == null, "settled once");

        for (String end : new String[] {"done", "failed"}) { // slow: told once, the rest of the request waits, and the real end is told first
            log = fresh(); held.clear();
            log.did("card", null, null, back("old", "done", "old"));
            log.did("card", "g", null, back("part", "done", "part"));
            log.did("panel", "g", null, held::add);
            List<String> heard = new ArrayList<>();
            log.ask("undo", true, r -> heard.add(String.valueOf(r.get("how"))));
            held.get(0).accept(HaleyUndoLog.told("unknown", ""));
            held.get(0).accept(HaleyUndoLog.told("unknown", ""));
            is(heard.equals(List.of("unknown")) && ran.isEmpty(), "told once, nothing more is sent");
            is(ask(log, "undo").startsWith("I am still") && ask(log, "redo").startsWith("I am still") && ran.isEmpty() && held.size() == 1, "nothing is sent meanwhile");
            visible = false; is(ask(log, "go back") == null, "Back still works in another app"); visible = true;
            held.get(0).accept(HaleyUndoLog.told(end, end.equals("done") ? "It is back." : "It would not."));
            held.get(0).accept(HaleyUndoLog.told("unknown", ""));
            is(heard.size() == 1 && ran.equals(List.of("part")), "the same request went on once");
            is(ask(log, "undo").startsWith("About the last one: It ") && ran.size() == 1, "the end is told before anything older");
            if (end.equals("done")) {
                is(ask(log, "redo").startsWith("I have no way to redo") && "old".equals(ask(log, "undo")), "then the one before");
            } else {
                is("(nothing)".equals(ask(log, "undo")) && held.size() == 2, "a real failure can be tried again");
            }
        }

        log = fresh(); held.clear(); // something new was done while the slow one was open
        log.did("card", null, null, held::add);
        ask(log, "undo");
        held.get(0).accept(HaleyUndoLog.told("unknown", ""));
        now += 5; log.did("panel", null, null, back("new", "done", "new"));
        held.get(0).accept(HaleyUndoLog.told("failed", "It would not."));
        is("new".equals(ask(log, "undo")) && "(nothing)".equals(ask(log, "undo")), "the newer one comes first");

        for (boolean told : new boolean[] {false, true}) { // the engine is started again before its answer
            log = fresh(); held.clear();
            log.did("panel", null, null, back("old", "done", "old"));
            now += 5; log.did("card", null, null, held::add);
            List<Object> heard = new ArrayList<>();
            log.ask("undo", true, r -> heard.add(r.get("how")));
            if (told) held.get(0).accept(HaleyUndoLog.told("unknown", ""));
            log.forget("screen");
            is(ask(log, "undo").startsWith("I am still"), "the other engine changes nothing");
            log.forget("card");
            is(heard.equals(List.of("unknown")), "whoever asked is told once");
            held.get(0).accept(HaleyUndoLog.told("done", "too late"));
            is(!log.canRedo(0) && ask(log, "undo").startsWith("I was interrupted") && ran.isEmpty() && held.size() == 1, "told first, nothing sent");
            is("old".equals(ask(log, "undo")), "asked again: the one before");
        }

        log = fresh(); // part of a group had changed
        log.did("card", "g", null, back("a", "gone", ""));
        log.did("panel", "g", null, back("b", "done", "The card is back."));
        is("The card is back. Part of it had changed since, so I left that part.".equals(ask(log, "undo")), "partial");

        log = fresh(); // go back: undo just after, otherwise Android's
        log.did("card", null, null, back("a", "done", "A"));
        log.moved();
        is(ask(log, "go back") == null, "another app was opened since");
        now += 5; log.did("card", null, null, back("b", "done", "B"));
        is("B".equals(ask(log, "go back")), "just now");
        visible = false;
        is(ask(log, "go back") == null, "nothing of hers is in front");
        is("A".equals(ask(log, "undo")), "undo still does");
        visible = true;
        log.cannot("card", "no"); is(ask(log, "go back") == null, "go back never answers with a no");

        log = fresh(); // undo, redo, undo
        boolean[] on = {true};
        HaleyUndoLog.Reverse[] flip = new HaleyUndoLog.Reverse[1];
        flip[0] = t -> { on[0] = !on[0]; t.accept(HaleyUndoLog.told("done", on[0] ? "on" : "off", flip[0])); };
        log.did("card", null, null, flip[0]);
        is(log.fresh(0) && !log.canRedo(0) && ask(log, "redo") == null, "nothing to redo yet");
        is("off".equals(ask(log, "undo")) && log.canRedo(0) && "on".equals(ask(log, "undo that undo")) && "off".equals(ask(log, "undo")) && "on".equals(ask(log, "redo")), "back and forth");
        is("off".equals(ask(log, "undo")), "once more");
        log.did("card", null, null, back("new", "done", "new"));
        is(ask(log, "redo") == null, "something new was done");
        is("new".equals(ask(log, "undo")) && ask(log, "redo").startsWith("I have no way to redo"), "no way to redo");

        log = fresh(); // a finished card put away between a deleted note and "undo"
        log.did("screen", null, null, back("note", "done", "The note is back."));
        log.did("screen", null, HaleyUndoLog.TIDIED, back("q", "done", "The queue is back."));
        is("The note is back.".equals(ask(log, "undo")) && "The queue is back.".equals(ask(log, "undo")) && ask(log, "undo") == null, "the note first, then the card");
        log.did("screen", null, null, back("note", "done", "The note is back."));
        log.did("screen", null, HaleyUndoLog.TIDIED, back("q", "done", "The queue is back."));
        is("The queue is back.".equals(ask(log, "bring back the queue")) && "The note is back.".equals(ask(log, "undo")), "asked for by name");

        log = fresh(); // a skill: what can goes back, the rest is said
        log.did("card", "one-1", null, back("v", "done", "Volume back."));
        log.cannot("card", "one-1", "The text has gone out.");
        is("The text has gone out. Volume back.".equals(ask(log, "undo")) && ask(log, "undo") == null, "partly");

        log = fresh(); // the phone's trash, hours later
        log.did("phone", null, HaleyUndoLog.TRASH, back("t", "done", "asked"));
        now += 60 * 60_000;
        is(log.fresh(0) && "asked".equals(ask(log, "bring it back")), "trash is kept");

        log = fresh(); // old ones and those of an engine that is gone
        log.did("card", null, null, back("a", "done", "A"));
        now += HaleyUndoLog.KEEP_MS + 1;
        is(ask(log, "undo") == null, "too old");
        log.did("card", null, null, back("a", "done", "A")); log.did("screen", null, null, back("b", "done", "B"));
        log.forget("screen");
        is("A".equals(ask(log, "undo")), "forgotten");
        for (int i = 0; i < 30; i++) log.did("card", null, null, back("n" + i, "done", "n" + i));
        int n = 0; while (ask(log, "undo") != null) n++;
        is(n == HaleyUndoLog.MOST, "twenty");
        System.out.println("PASS " + checks + " checks");
    }
}
