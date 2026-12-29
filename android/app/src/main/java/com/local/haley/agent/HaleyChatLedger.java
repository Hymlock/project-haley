package com.local.haley.agent;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * Which chat a notification belongs to, and the owner's yes for one reply to it. One ledger
 * serves Haley's screen and the wake card, so a yes is used once whichever of them hears it.
 *
 * <p>A chat gets a token. A notification that is posted again keeps the token only when the app
 * gives the same conversation id for the same Android user and everything else that marks the
 * conversation and its reply box is unchanged too (the caller's [marks]). A title and old words
 * prove nothing, so without an id every post gets a new token: an approval made for the old one
 * then finds nothing to answer, and Haley reads the reply back again. A lock ends every token.
 *
 * <p>An approval is one token and the exact words, good for 90 seconds, held in memory only.
 * Using it up and writing a receipt happen in one locked step before the send, so nothing is
 * sent twice: not by two answers at once, and not after a restart. A receipt says "unknown"
 * until the app took the words; one left unknown is kept a day and told to the owner before the
 * same words go there again. Receipts that can't be read stop all sending until the owner, told so,
 * has them set aside, which sends nothing and is kept apart from any yes. Plain Java: tested on the host (tool/HaleyChatLedgerTest.java).
 */
public final class HaleyChatLedger {
    public static final long APPROVAL_MS = 90_000;
    static final long HANDED_MS = 10 * 60_000, UNKNOWN_MS = 24 * 60 * 60_000;
    private static final int MAX_IDS = 200;

    /** The small durable list of receipts. {@link #write} returns only once it is on disk. */
    public interface Journal {
        String read() throws Exception;
        void write(String all) throws Exception;
        /** Moves a damaged list out of the way, keeping it. */
        void setAside() throws Exception;
        /** A fingerprint of [words] that nobody without this phone's key can make or test. */
        String mark(String words) throws Exception;
    }

    /** Hands the words to the app. False: certainly not handed over. Throws: it can't be known. */
    public interface Send {
        boolean go(String token, String text) throws Exception;
    }

    /** What the receipts say about these words in this chat. */
    public enum Before { NONE, HANDED, UNKNOWN, UNREADABLE }

    public static final class Approval {
        public final String id;
        public final Before before;
        final String token, destination, text;
        final long until;

        Approval(String id, Before before, String token, String destination, String text, long until) {
            this.id = id; this.before = before; this.token = token; this.destination = destination; this.text = text; this.until = until;
        }
    }

    private record Receipt(String mark, long at, boolean handed) {}
    private record Place(String token, String marks) {}

    private final Journal journal;
    private final Map<String, Place> places = new LinkedHashMap<>(16, 0.75f, true) {
        @Override protected boolean removeEldestEntry(Map.Entry<String, Place> e) { return size() > MAX_IDS; }
    };
    private final String run = Long.toString(System.nanoTime(), 36);
    private long next;
    private Approval approval;

    public HaleyChatLedger(Journal journal) { this.journal = journal; }

    /**
     * The token for a posted notification; [conversation] is the app's own id for the chat, if any,
     * and [marks] whatever else must stay the same for it to be that chat and that reply box.
     */
    public synchronized String identify(String app, String user, String conversation, String marks) {
        if (conversation == null || conversation.isEmpty()) return fresh();
        String id = app + '\u0000' + user + '\u0000' + conversation;
        Place place = places.get(id);
        if (place == null || !place.marks.equals(marks)) places.put(id, place = new Place(fresh(), marks));
        return place.token;
    }

    private String fresh() { return run + '-' + (++next); }

    /** A switch changed, or the reader went away: nothing waiting may still be sent. */
    public synchronized void cancel() { approval = null; }

    /** The phone locked: the approval ends, and so does every chat Haley was pointing at. */
    public synchronized void lock() { approval = null; places.clear(); }

    /** Haley is about to read [text] back for the chat [token]; replaces any approval still waiting. */
    public synchronized Approval prepare(String token, String destination, String text, long now, long wall) {
        Before before = Before.NONE;
        try {
            String mark = journal.mark(destination + '\u0000' + text);
            for (Receipt r : load(wall)) {
                if (!r.mark.equals(mark)) continue;
                if (!r.handed) before = Before.UNKNOWN;
                else if (before == Before.NONE) before = Before.HANDED;
            }
        } catch (Exception unreadable) {
            before = Before.UNREADABLE; // no approval: nothing can go until the receipts are repaired
            approval = null;
            return new Approval("", before, token, destination, text, now);
        }
        approval = new Approval(fresh(), before, token, destination, text, now + APPROVAL_MS);
        return approval;
    }

    /** Sets damaged receipts aside and starts new ones. Ends any waiting yes and sends nothing. */
    public synchronized boolean repair() {
        approval = null;
        try { journal.mark(""); } catch (Exception noKey) { return false; } // a new list would not help
        try {
            load(0);
            return true; // readable after all: nothing is set aside
        } catch (Exception damaged) {
            try {
                journal.setAside();
                save(new ArrayList<>());
                return true;
            } catch (Exception stillDamaged) {
                return false;
            }
        }
    }

    /**
     * The owner said yes and getting to the chat takes time first (HaleyChatHands): the approval stays
     * good for [ms] more, for that one {@link #commit}. False when it had already ended.
     */
    public synchronized boolean begin(String id, long now, long ms) {
        Approval a = approval;
        if (a == null || !a.id.equals(id) || now > a.until) return false;
        approval = new Approval(a.id, a.before, a.token, a.destination, a.text, now + ms);
        return true;
    }

    /** The owner said yes. OK, EXPIRED (too late, replaced, or already used), NO_RECEIPT, FAILED or UNSURE. */
    public synchronized String commit(String id, long now, long wall, Send send) {
        Approval a = approval;
        if (a == null || !a.id.equals(id)) return "EXPIRED";
        approval = null;
        if (now > a.until) return "EXPIRED";
        List<Receipt> past;
        Receipt mine;
        try {
            past = load(wall);
            mine = new Receipt(journal.mark(a.destination + '\u0000' + a.text), wall, false);
            past.add(mine);
            save(past);
        } catch (Exception notWritten) {
            return "NO_RECEIPT";
        }
        boolean handed;
        try {
            handed = send.go(a.token, a.text);
        } catch (Exception unknown) {
            return "UNSURE";
        }
        past.remove(past.size() - 1); // only this one: an earlier receipt for the same words stays
        if (handed) past.add(new Receipt(mine.mark, wall, true));
        try { save(past); } catch (Exception kept) { /* it stays "unknown": at worst one needless question */ }
        return handed ? "OK" : "FAILED";
    }

    // "v2", then one "mark time H|U" line for each receipt. No names and no words.
    private List<Receipt> load(long wall) throws Exception {
        List<Receipt> out = new ArrayList<>();
        String all = journal.read();
        if (all == null) return out;
        String[] lines = all.split("\n");
        if (!lines[0].equals("v2")) throw new IllegalStateException("receipts");
        for (int i = 1; i < lines.length; i++) {
            String[] f = lines[i].split(" ");
            if (f.length != 3 || !(f[2].equals("H") || f[2].equals("U"))) throw new IllegalStateException("receipts");
            long at = Long.parseLong(f[1]);
            boolean handed = f[2].equals("H");
            if (Math.abs(wall - at) < (handed ? HANDED_MS : UNKNOWN_MS)) out.add(new Receipt(f[0], at, handed));
        }
        return out;
    }

    private void save(List<Receipt> past) throws Exception {
        StringBuilder all = new StringBuilder("v2");
        for (Receipt r : past) all.append('\n').append(r.mark).append(' ').append(r.at).append(r.handed ? " H" : " U");
        journal.write(all.toString());
    }
}
