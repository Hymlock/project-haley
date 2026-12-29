import com.local.haley.agent.voice.SpeechLedger;
import com.local.haley.agent.voice.SpeechLedger.End;
import java.util.*;
import java.util.concurrent.*;

/** Host test: every utterance id ends exactly once, and only a live, unmuted, fully played one completes. */
public final class SpeechLedgerTest {
  static int passed = 0;

  static void check(boolean ok, String what) {
    if (!ok) throw new AssertionError("FAILED: " + what);
    passed++;
    System.out.println("ok  " + what);
  }

  public static void main(String[] args) throws Exception {
    List<String> ends = Collections.synchronizedList(new ArrayList<>());
    SpeechLedger l = new SpeechLedger((id, end) -> ends.add(id + ":" + end));

    String a = l.begin();
    check(a.matches("u[0-9a-f]{24}"), "ids are unguessable 96-bit tokens");
    check(l.settle(a, End.COMPLETED) && ends.equals(List.of(a + ":COMPLETED")), "the live utterance settles once");
    check(!l.settle(a, End.COMPLETED) && !l.settle(a, End.FAILED) && ends.size() == 1,
        "a duplicate or late callback for a settled id reports nothing");

    String b = l.begin();
    String c = l.begin();
    check(!b.equals(c) && ends.get(1).equals(b + ":CANCELLED"), "a new utterance ends the previous one cancelled");
    check(!l.settle(b, End.COMPLETED) && ends.size() == 2, "a superseded utterance can never complete later");
    check(l.cancelLive() && ends.get(2).equals(c + ":CANCELLED") && !l.isLive(c), "barge-in or cancelSpeech ends it cancelled");
    check(!l.cancelLive() && !l.settle(c, End.COMPLETED), "cancelling twice or completing after cancel changes nothing");
    check(!l.settle("u" + "0".repeat(24), End.COMPLETED) && !l.settle(null, End.COMPLETED), "a forged or null id reports nothing");
    String d = l.begin();
    check(!l.settle(d, null) && l.isLive(d), "a null outcome is not an end");

    // The outcome a playback loop may claim.
    check(SpeechLedger.outcome(true, true, false, false, false) == End.COMPLETED, "head at the end, allowed, unmuted: completed");
    check(SpeechLedger.outcome(true, true, false, false, true) == End.MUTED, "muted or zero volume: never completed");
    check(SpeechLedger.outcome(true, false, false, false, false) == End.CANCELLED, "lock / session end at the last frame: cancelled");
    check(SpeechLedger.outcome(true, true, true, false, false) == End.CANCELLED, "cancelled at the last frame: cancelled");
    check(SpeechLedger.outcome(false, true, false, false, false) == End.FAILED, "deadline passed before the head reached the end: failed");
    check(SpeechLedger.outcome(true, true, false, true, false) == End.FAILED, "an exception during playback: failed");
    int completions = 0;
    for (int m = 0; m < 32; m++)
      if (SpeechLedger.outcome((m & 1) != 0, (m & 2) != 0, (m & 4) != 0, (m & 8) != 0, (m & 16) != 0) == End.COMPLETED)
        completions++;
    check(completions == 1, "of all 32 input combinations exactly one completes");

    // Concurrency: playback threads settling while new utterances and cancels race.
    List<String> raced = Collections.synchronizedList(new ArrayList<>());
    SpeechLedger r = new SpeechLedger((id, end) -> raced.add(id));
    ExecutorService pool = Executors.newFixedThreadPool(8);
    Set<String> issued = ConcurrentHashMap.newKeySet();
    List<Future<?>> fs = new ArrayList<>();
    for (int t = 0; t < 8; t++) {
      final int seed = t;
      fs.add(pool.submit(() -> {
        for (int i = 0; i < 500; i++) {
          String id = r.begin();
          issued.add(id);
          if ((i + seed) % 3 == 0) r.cancelLive();
          r.settle(id, End.COMPLETED);
          r.settle(id, End.FAILED);
        }
      }));
    }
    for (Future<?> f : fs) f.get();
    pool.shutdown();
    r.cancelLive();
    check(raced.size() == new HashSet<>(raced).size(), "under races no id ever ends twice (" + raced.size() + " ends)");
    check(raced.size() == issued.size() && issued.containsAll(raced), "and every issued id ends exactly once");

    System.out.println("\nAll " + passed + " speech ledger checks passed.");
  }
}
