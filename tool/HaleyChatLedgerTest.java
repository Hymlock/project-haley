import com.local.haley.agent.HaleyChatLedger;

import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.atomic.AtomicInteger;

/** javac -d OUT android/app/src/main/java/com/local/haley/agent/HaleyChatLedger.java tool/HaleyChatLedgerTest.java && java -cp OUT HaleyChatLedgerTest */
public final class HaleyChatLedgerTest {
    static int checks;

    static void check(boolean ok, String what) {
        checks++;
        if (!ok) throw new AssertionError(what);
    }

    static final class Disk implements HaleyChatLedger.Journal {
        String all;
        boolean full;
        String aside;
        public void setAside() { aside = all; all = null; }
        public String mark(String w) { return Integer.toHexString((w + "key").hashCode()); }
        public String read() { return all; }
        public void write(String s) throws Exception { if (full) throw new Exception("full"); all = s; }
    }

    public static void main(String[] x) throws Exception {
        Disk disk = new Disk();
        HaleyChatLedger l = new HaleyChatLedger(disk);

        // Identity.
        String a = l.identify("discord", "0", "c1", "m");
        check(a.equals(l.identify("discord", "0", "c1", "m")), "the app's conversation id is the chat");
        check(!a.equals(l.identify("discord", "0", "c2", "m")), "other conversation");
        check(!a.equals(l.identify("discord", "10", "c1", "m")), "another Android user");
        String other = l.identify("discord", "0", "c1", "other account or reply box");
        check(!a.equals(other), "same id, other account line or reply box");
        check(!l.identify("chat", "0", null, "m").equals(l.identify("chat", "0", null, "m")), "no id, nothing proves it");
        l.lock();
        check(!other.equals(l.identify("discord", "0", "c1", "other account or reply box")), "a lock ends what she was pointing at");

        // One yes, the exact words, one send.
        List<String> sent = new ArrayList<>();
        HaleyChatLedger.Send ok = (t, w) -> { sent.add(t + "|" + w); return true; };
        HaleyChatLedger.Approval p = l.prepare(a, "discord|c1", " On my way ", 0, 0);
        check(p.before == HaleyChatLedger.Before.NONE, "first time");
        check(l.commit(p.id, 1000, 1000, ok).equals("OK"), "sent");
        check(sent.equals(List.of(a + "| On my way ")), "exact words");
        check(l.commit(p.id, 1001, 1001, ok).equals("EXPIRED") && sent.size() == 1, "a yes is used once");
        check(!disk.all.contains("way") && !disk.all.contains("discord"), "no words and no chat in the note");

        // A yes whose sending starts later: kept for a while, still once, and ended by a lock.
        p = l.prepare("type", "d|sam", "new", 0, 0);
        check(!l.begin("other", 1, 40_000) && !l.begin(p.id, HaleyChatLedger.APPROVAL_MS + 1, 40_000), "only the yes that is still good");
        check(l.begin(p.id, 80_000, 40_000) && l.commit(p.id, 110_000, 1, ok).equals("OK") && sent.size() == 2, "sent within the time it was given");
        check(l.commit(p.id, 110_001, 1, ok).equals("EXPIRED"), "once");
        p = l.prepare("type", "d|sam", "newer", 0, 0);
        l.begin(p.id, 1, 40_000); l.lock();
        check(l.commit(p.id, 2, 1, ok).equals("EXPIRED"), "locked on the way");
        sent.remove(1);

        // Replaced, late and cancelled approvals.
        HaleyChatLedger.Approval old = l.prepare(a, "d", "one", 0, 0);
        HaleyChatLedger.Approval now = l.prepare(a, "d", "two", 0, 0);
        check(l.commit(old.id, 1, 1, ok).equals("EXPIRED"), "the old words can't go");
        check(l.commit(now.id, HaleyChatLedger.APPROVAL_MS + 1, 1, ok).equals("EXPIRED"), "too late");
        now = l.prepare(a, "d", "two", 0, 0);
        l.cancel();
        check(l.commit(now.id, 1, 1, ok).equals("EXPIRED") && sent.size() == 1, "switched off");
        now = l.prepare(a, "d", "two", 0, 0);
        l.lock();
        check(l.commit(now.id, 1, 1, ok).equals("EXPIRED") && sent.size() == 1, "locked and unlocked with nothing asked in between");

        // Screen and card both hear yes.
        for (int i = 0; i < 200; i++) {
            AtomicInteger n = new AtomicInteger();
            String id = l.prepare(a, "d", "race " + i, 0, 0).id;
            CountDownLatch go = new CountDownLatch(1);
            Thread[] two = new Thread[2];
            for (int k = 0; k < 2; k++) {
                two[k] = new Thread(() -> {
                    try { go.await(); } catch (InterruptedException e) { return; }
                    l.commit(id, 1, 1, (t, w) -> { n.incrementAndGet(); return true; });
                });
                two[k].start();
            }
            go.countDown();
            for (Thread t : two) t.join();
            check(n.get() == 1, "one send");
        }

        // Restart: the approval is gone, and asking again for the same words says so.
        disk.all = null;
        HaleyChatLedger one = new HaleyChatLedger(disk);
        String id = one.prepare(a, "discord|c1", "hello", 0, 5000).id;
        check(one.commit(id, 1, 5000, (t, w) -> { throw new Exception("died while handing over"); }).equals("UNSURE"), "unknown");
        HaleyChatLedger two = new HaleyChatLedger(disk);
        check(two.commit(id, 2, 5001, ok).equals("EXPIRED"), "no resend after a restart");
        check(two.prepare(a, "discord|c1", "hello", 3, 6000).before == HaleyChatLedger.Before.UNKNOWN, "may already have gone");
        check(two.prepare(a, "discord|c2", "hello", 3, 6000).before == HaleyChatLedger.Before.NONE, "another chat is not a copy");
        check(two.prepare(a, "discord|c1", "hello", 3, 60 * 60_000).before == HaleyChatLedger.Before.UNKNOWN, "still said an hour later");

        // A second try that certainly failed keeps the first one's receipt, unknown or handed.
        id = two.prepare(a, "discord|c1", "hello", 0, 7000).id;
        check(two.commit(id, 1, 7000, (t, w) -> false).equals("FAILED"), "not handed over");
        check(two.prepare(a, "discord|c1", "hello", 3, 7001).before == HaleyChatLedger.Before.UNKNOWN, "the first is still unknown");
        id = two.prepare(a, "d", "x", 0, 9000).id;
        two.commit(id, 1, 9000, ok);
        check(two.prepare(a, "d", "x", 2, 9001).before == HaleyChatLedger.Before.HANDED, "handed a moment ago");
        check(two.prepare(a, "d", "x", 2, 9000 + 11 * 60_000).before == HaleyChatLedger.Before.NONE, "ten minutes later it is new");
        id = two.prepare(a, "d", "x", 0, 9002).id;
        two.commit(id, 1, 9002, (t, w) -> false);
        check(two.prepare(a, "d", "x", 2, 9003).before == HaleyChatLedger.Before.HANDED, "the earlier receipt stays");
        id = two.prepare(a, "d", "never", 0, 9000).id;
        two.commit(id, 1, 9000, (t, w) -> false);
        check(two.prepare(a, "d", "never", 2, 9001).before == HaleyChatLedger.Before.NONE, "never handed, not a copy");

        // No receipt, no send. Damaged receipts stop everything until the owner, told so, says yes.
        int before = sent.size();
        disk.full = true;
        id = two.prepare(a, "d", "y", 0, 9000).id;
        check(two.commit(id, 1, 9000, ok).equals("NO_RECEIPT") && sent.size() == before, "no receipt, no send");
        disk.full = false;
        id = two.prepare(a, "d", "z", 0, 9000).id;
        disk.all = "spoiled";
        check(two.commit(id, 1, 9000, ok).equals("NO_RECEIPT") && sent.size() == before, "spoiled after the read-back: not sent");
        check(disk.all.equals("spoiled"), "and not quietly replaced");
        HaleyChatLedger.Approval told = two.prepare(a, "d", "z", 0, 9000);
        check(told.before == HaleyChatLedger.Before.UNREADABLE, "the owner is told");
        check(two.commit(told.id, 1, 9000, ok).equals("EXPIRED") && sent.size() == before, "a yes to the words repairs and sends nothing");
        check(disk.all.equals("spoiled"), "still kept");
        id = one.prepare(a, "d", "z", 0, 9000).id;
        check(two.repair() && disk.aside.equals("spoiled"), "repaired by its own yes, the damaged list kept");
        check(one.commit(id, 1, 9000, ok).equals("EXPIRED") && sent.size() == before, "nothing waiting survives the repair");
        id = two.prepare(a, "d", "z", 0, 9000).id;
        check(two.commit(id, 1, 9000, ok).equals("OK"), "a fresh yes sends");
        check(two.repair() && two.prepare(a, "d", "z", 2, 9001).before == HaleyChatLedger.Before.HANDED, "a readable list is never set aside");
        System.out.println("HaleyChatLedgerTest: " + checks + " checks passed");
    }
}
