import com.local.haley.agent.models.*;
import com.local.haley.agent.models.ModelSettings.Knows;
import com.local.haley.agent.models.Turn.Outcome;
import java.util.*;

/**
 * Host test for the model router core (plan §2, §5, §12c). A pretend clock and pretend
 * providers: one that answers, one that is slow, one that drops mid-answer, one that declines.
 * Run: javac -d out (the models package) tool/ModelRouterTest.java, then java ModelRouterTest.
 */
public final class ModelRouterTest {
  static int passed = 0;

  static void check(boolean ok, String what) {
    if (!ok) throw new AssertionError("FAILED: " + what);
    passed++;
    System.out.println("ok  " + what);
  }

  /** A clock that only moves when the test moves it. */
  static final class Clock implements Scheduler {
    long now = 0;
    long seq = 0;
    final PriorityQueue<long[]> queue = new PriorityQueue<>((a, b) -> a[0] != b[0] ? Long.compare(a[0], b[0]) : Long.compare(a[1], b[1]));
    final Map<Long, Runnable> tasks = new HashMap<>();
    public long now() { return now; }
    public Runnable after(long delayMs, Runnable task) {
      long id = seq++;
      queue.add(new long[]{now + delayMs, id});
      tasks.put(id, task);
      return () -> tasks.remove(id);
    }
    void advance(long ms) {
      long until = now + ms;
      while (!queue.isEmpty() && queue.peek()[0] <= until) {
        long[] next = queue.poll();
        now = next[0];
        Runnable r = tasks.remove(next[1]);
        if (r != null) r.run();
      }
      now = until;
    }
  }

  /** What a pretend hop does: events at times after its start. */
  static final class Script {
    final List<Object[]> events = new ArrayList<>();
    Script text(long at, String s) { events.add(new Object[]{at, "text", s}); return this; }
    Script done(long at) { events.add(new Object[]{at, "done", null}); return this; }
    Script fail(long at, ErrorClass why) { events.add(new Object[]{at, "fail", why}); return this; }
  }

  static final class Provider implements Transport {
    final Clock clock;
    final Map<String, Script> scripts = new HashMap<>();
    final List<String> started = new ArrayList<>();
    final List<String> cancelled = new ArrayList<>();
    final List<String> discarded = new ArrayList<>();
    /** When set, events fire even after cancel (a hop that ignores cancellation). */
    boolean rude = false;
    Provider(Clock clock) { this.clock = clock; }

    public Call start(Hop hop, Capability c, String request, Sink sink) {
      started.add(hop.id());
      boolean[] stopped = {false};
      Script s = scripts.get(hop.id());
      if (s != null) for (Object[] e : s.events) {
        clock.after((Long) e[0], () -> {
          if (stopped[0] && !rude) return;
          switch ((String) e[1]) {
            case "text" -> sink.text((String) e[2]);
            case "done" -> sink.done();
            default -> sink.failed((ErrorClass) e[2]);
          }
        });
      }
      return discard -> { stopped[0] = true; cancelled.add(hop.id()); if (discard) discarded.add(hop.id()); };
    }
  }

  static final class Settings implements ModelSettings {
    boolean online = true, reachable = true, credential = true, privacy = true, phoneOnly = false;
    boolean phoneReady = true, retryRefusal = true;
    Hop main = MAIN, backup = null, phone = PHONE;
    final Map<String, Knows> knows = new HashMap<>();
    public boolean online() { return online; }
    public boolean reachable(Hop h) { return reachable; }
    public boolean credential(Hop h) { return credential; }
    public Knows can(Hop h, Capability c) { return knows.getOrDefault(h.id(), Knows.YES); }
    public boolean privacyAllows(Hop h, Capability c) { return privacy; }
    public boolean phoneOnly(Capability c) { return phoneOnly; }
    public Hop preferred(Capability c) { return main; }
    public Hop backup(Capability c) { return backup; }
    public Hop phone(Capability c) { return phone; }
    public boolean phoneReady(Capability c) { return phoneReady; }
    public boolean retryRefusalOnPhone() { return retryRefusal; }
  }

  static final class Heard implements Turn.Delivery {
    final List<String> lines = new ArrayList<>();
    Outcome outcome;
    Hop by;
    int ends = 0;
    public void say(String text) { lines.add(text); }
    public void switching() { lines.add("<switching>"); }
    public void end(Outcome o, Hop h) { outcome = o; by = h; ends++; }
    String all() { return String.join(" | ", lines); }
  }

  static final Hop MAIN = Hop.online("openai", "gpt"), BACKUP = Hop.online("xai", "grok"), PHONE = Hop.phone("gemma");

  static final class World {
    final Clock clock = new Clock();
    final Provider net = new Provider(clock);
    final Settings settings = new Settings();
    final Breakers breakers = new Breakers();
    final Resolver resolver = new Resolver(settings, breakers);
    final Heard heard = new Heard();
    final Turn.Limits limits = new Turn.Limits();
    Turn turn;
    World script(Hop hop, Script s) { net.scripts.put(hop.id(), s); return this; }
    Turn run() { return run(Capability.CHAT); }
    Turn run(Capability c) {
      turn = new Turn(clock, net, resolver, settings, breakers, limits, c, "the request", heard);
      turn.start();
      return turn;
    }
    void play() { clock.advance(60_000); }
  }

  static Script answers(String... parts) {
    Script s = new Script();
    long t = 200;
    for (String p : parts) { s.text(t, p); t += 100; }
    return s.done(t);
  }

  public static void main(String[] args) {
    // ---- where a request may go (§2) ----
    World w = new World();
    check(w.resolver.chain(Capability.CHAT, 0).equals(List.of(MAIN, PHONE)), "main model first, the phone last");
    w.settings.backup = BACKUP;
    check(w.resolver.chain(Capability.CHAT, 0).equals(List.of(MAIN, BACKUP, PHONE)), "a backup the owner added sits between them");
    w.settings.online = false;
    check(w.resolver.chain(Capability.CHAT, 0).equals(List.of(PHONE)), "Online off: the phone only, no online hop listed");
    w.settings.online = true; w.settings.phoneOnly = true;
    check(w.resolver.chain(Capability.CHAT, 0).equals(List.of(PHONE)), "Phone only beats every preference");
    w.settings.phoneOnly = false; w.settings.knows.put(MAIN.id(), Knows.UNKNOWN);
    check(w.resolver.chain(Capability.CHAT, 0).equals(List.of(BACKUP, PHONE)), "an ability not yet known is treated as no");
    w.settings.knows.clear(); w.settings.privacy = false;
    check(w.resolver.chain(Capability.CHAT, 0).equals(List.of(PHONE)), "a privacy gate that says no makes the hop ineligible");
    w.settings.privacy = true; w.settings.main = null; w.settings.backup = null;
    check(w.resolver.chain(Capability.CHAT, 0).equals(List.of(PHONE)), "no main model set: the phone, as today");
    w.settings.phone = null;
    check(w.resolver.chain(Capability.MUSIC, 0).isEmpty(), "nothing set and no phone model: no hop at all");

    // ---- the happy path ----
    w = new World().script(MAIN, answers("Hello there. ", "It is sunny."));
    w.run(); w.play();
    check(w.heard.outcome == Outcome.ANSWERED && w.heard.by.equals(MAIN), "the main model answers");
    check(w.heard.all().equals("Hello there. | It is sunny."), "words are released as whole sentences, in order");
    check(w.net.started.equals(List.of(MAIN.id())), "a fast answer never starts the phone");

    // ---- outage before anything was said: silent ----
    w = new World().script(MAIN, new Script().fail(300, ErrorClass.SERVER)).script(PHONE, answers("From the phone."));
    w.run(); w.play();
    check(w.heard.outcome == Outcome.ANSWERED && w.heard.by.equals(PHONE), "a server error falls back to the phone");
    check(w.heard.all().equals("From the phone."), "nothing is said about the failure");

    // ---- slow online: the phone starts early, stays buffered, and is used after the timeout ----
    w = new World().script(MAIN, new Script()).script(PHONE, new Script().text(300, "Phone answer. ").done(400));
    w.run();
    w.clock.advance(1400);
    check(w.net.started.equals(List.of(MAIN.id(), PHONE.id())), "with no first word by 800 ms the phone starts alongside");
    check(w.heard.lines.isEmpty(), "the phone's early answer is held while the online hop is still open");
    w.play();
    check(w.heard.outcome == Outcome.ANSWERED && w.heard.by.equals(PHONE) && w.heard.all().equals("Phone answer."),
        "at the first-word deadline the held phone answer is released");
    check(w.net.cancelled.contains(MAIN.id()), "the timed-out online call is cancelled");

    // ---- the online hop wins: the early phone answer is discarded ----
    w = new World().script(MAIN, new Script().text(1000, "Online answer. ").done(1100)).script(PHONE, new Script().text(100, "Phone answer.").done(150));
    w.run(); w.play();
    check(w.heard.all().equals("Online answer.") && w.heard.by.equals(MAIN), "a finished early phone answer never replaces the online one");
    check(w.net.cancelled.contains(PHONE.id()) || w.turn.trace().toString().contains("not needed"), "the phone attempt is dropped");

    // ---- refusal: never a second online provider; owner's setting retries on the phone ----
    w = new World().script(MAIN, new Script().fail(300, ErrorClass.REFUSED)).script(BACKUP, answers("Backup.")).script(PHONE, answers("Phone says this."));
    w.settings.backup = BACKUP;
    w.run(); w.play();
    check(!w.net.started.contains(BACKUP.id()), "a declined request is never sent to a second online provider");
    check(w.heard.outcome == Outcome.ANSWERED && w.heard.by.equals(PHONE) && w.heard.all().equals("Phone says this."),
        "owner's setting on: it is tried once, quietly, on the phone");
    check(w.breakers.closed(MAIN, Capability.CHAT, w.clock.now), "a refusal is not counted against the provider's health");

    w = new World().script(MAIN, new Script().fail(300, ErrorClass.REFUSED)).script(PHONE, answers("Phone."));
    w.settings.retryRefusal = false;
    w.run(); w.play();
    check(w.heard.outcome == Outcome.REFUSED && w.heard.lines.isEmpty() && !w.net.started.contains(PHONE.id()),
        "owner's setting off: the refusal ends the turn and the phone is not asked");

    // ---- refusal after the early phone answer finished: that answer is discarded ----
    w = new World().script(MAIN, new Script().fail(1200, ErrorClass.REFUSED)).script(PHONE, new Script().text(100, "Early phone answer.").done(150));
    w.settings.retryRefusal = false;
    w.run(); w.play();
    check(w.heard.outcome == Outcome.REFUSED && w.heard.lines.isEmpty(), "a finished early phone answer is thrown away when the online hop declines");

    // ---- an unclear policy outcome is not an outage ----
    w = new World().script(MAIN, new Script().fail(300, ErrorClass.UNKNOWN_POLICY)).script(PHONE, answers("Phone."));
    w.run(); w.play();
    check(w.heard.outcome == Outcome.REFUSED && w.heard.lines.isEmpty(), "an unclear policy outcome ends the turn; it is not retried as an outage");

    // ---- partial, then refused ----
    w = new World().script(MAIN, new Script().text(200, "First sentence. Second half").fail(400, ErrorClass.REFUSED)).script(PHONE, answers("Phone from the start."));
    w.run(); w.play();
    check(w.heard.all().equals("First sentence. | <switching> | Phone from the start."),
        "partial then refused: stops at the last whole sentence, says the switching line, the phone starts over");

    // ---- partial, then the connection drops ----
    w = new World().script(MAIN, new Script().text(200, "One. Two is cut").fail(500, ErrorClass.NETWORK)).script(BACKUP, answers("Backup.")).script(PHONE, answers("Phone again."));
    w.settings.backup = BACKUP;
    w.run(); w.play();
    check(w.heard.all().equals("One. | <switching> | Phone again.") && !w.net.started.contains(BACKUP.id()),
        "partial then dropped: no second online voice, the half sentence is never spoken");
    check(w.heard.ends == 1, "the turn ends exactly once");

    // ---- stalled mid-answer ----
    w = new World().script(MAIN, new Script().text(200, "Start. ")).script(PHONE, answers("Phone."));
    w.run(); w.play();
    check(w.heard.all().equals("Start. | <switching> | Phone."), "a stream that goes quiet is cut at the idle limit");

    // ---- backup only when there is time for it ----
    w = new World().script(MAIN, new Script().fail(300, ErrorClass.SERVER)).script(BACKUP, answers("Backup answer."));
    w.settings.backup = BACKUP; w.settings.phoneReady = false;
    w.run(); w.play();
    check(w.heard.by.equals(BACKUP), "the backup answers when the main model is down");
    w = new World().script(MAIN, new Script()).script(BACKUP, answers("Backup.")).script(PHONE, answers("Phone."));
    w.settings.backup = BACKUP; w.settings.phoneReady = false;
    w.limits.firstTokenMs = 11_500; // main eats the turn up to the online cutoff
    w.run(); w.play();
    check(w.heard.by.equals(PHONE) && !w.net.started.contains(BACKUP.id()), "no time left for the backup's first word: straight to the phone");

    // ---- the online cutoff keeps the phone's slice ----
    w = new World().script(MAIN, new Script()).script(PHONE, new Script().text(3000, "Phone made it. ").done(3100));
    w.settings.phoneReady = false; w.limits.firstTokenMs = 30_000;
    w.run(); w.play();
    check(w.heard.outcome == Outcome.ANSWERED && w.heard.by.equals(PHONE), "an online hop can never eat the phone's reserved time");

    // ---- no time at all ----
    w = new World().script(MAIN, new Script()).script(PHONE, new Script());
    w.settings.phoneReady = false;
    w.run(); w.play();
    check(w.heard.outcome == Outcome.OUT_OF_TIME && w.heard.lines.isEmpty() && w.heard.ends == 1, "nothing answered in time: said honestly, once");

    // ---- a callback after the hop was left behind ----
    w = new World().script(MAIN, new Script().text(1700, "Too late. ").done(1800)).script(PHONE, new Script().text(1000, "Phone. ").done(1100));
    w.net.rude = true;
    w.run(); w.play();
    check(w.heard.all().equals("Phone.") && w.turn.lateCallbacks() >= 1, "a late callback from an abandoned hop changes nothing");

    // ---- opt-out mid-flight ----
    w = new World().script(MAIN, new Script().text(2000, "Never said. ").done(2100)).script(PHONE, new Script().text(300, "Phone only now. ").done(400));
    w.limits.firstTokenMs = 5000;
    w.run();
    w.clock.advance(500);
    w.settings.online = false;
    w.turn.policyChanged();
    w.play();
    check(w.net.discarded.contains(MAIN.id()), "opt-out: the online call is cancelled and its connection discarded");
    check(w.heard.all().equals("Phone only now.") && w.heard.by.equals(PHONE), "the phone answers within the turn");

    w = new World().script(MAIN, new Script().text(200, "Said this. ").text(3000, "Not this. ")).script(PHONE, answers("Phone."));
    w.limits.idleMs = 10_000;
    w.run();
    w.clock.advance(500);
    w.settings.phoneOnly = true;
    w.turn.policyChanged();
    w.play();
    check(w.heard.all().equals("Said this. | <switching> | Phone."), "opt-out during a streamed answer: no further online words");

    // ---- no phone model and no eligible online hop ----
    w = new World();
    w.settings.phone = null; w.settings.online = false;
    w.run(Capability.MUSIC); w.play();
    check(w.heard.outcome == Outcome.NO_MODEL && w.net.started.isEmpty(), "no model anywhere: said so, nothing tried");
    w = new World().script(MAIN, new Script().fail(200, ErrorClass.SERVER));
    w.settings.phone = null;
    w.run(Capability.MUSIC); w.play();
    check(w.heard.outcome == Outcome.FAILED, "no phone model and the online hop fails: an honest failure");

    // ---- health ----
    Breakers b = new Breakers();
    b.failed(MAIN, Capability.CHAT, ErrorClass.SERVER, 0);
    check(b.closed(MAIN, Capability.CHAT, 1), "one failure does not open the breaker");
    b.failed(MAIN, Capability.CHAT, ErrorClass.TIMEOUT, 30_000);
    check(!b.closed(MAIN, Capability.CHAT, 31_000) && b.closed(MAIN, Capability.VISION, 31_000), "two in a minute open it, for that capability only");
    check(b.closed(MAIN, Capability.CHAT, 30_000 + 2 * 60_000), "it is tried again after two minutes");
    b.failed(MAIN, Capability.CHAT, ErrorClass.RATE_LIMIT, 200_000);
    check(!b.closed(MAIN, Capability.CHAT, 200_000 + 4 * 60_000) && b.closed(MAIN, Capability.CHAT, 200_000 + 5 * 60_000), "the second opening lasts five minutes");
    b.failed(MAIN, Capability.CHAT, ErrorClass.AUTH, 0);
    check(!b.closed(MAIN, Capability.VISION, 9_999_999), "a rejected key closes the provider for everything");
    b.newKey(MAIN.provider);
    check(b.closed(MAIN, Capability.VISION, 9_999_999), "until the owner enters a new key");
    b.failed(BACKUP, Capability.CHAT, ErrorClass.REFUSED, 0);
    b.failed(BACKUP, Capability.CHAT, ErrorClass.BAD_OUTPUT, 1);
    check(b.closed(BACKUP, Capability.CHAT, 2), "refusals and bad output are not outages");

    w = new World().script(MAIN, new Script().fail(100, ErrorClass.RATE_LIMIT)).script(PHONE, answers("Phone."));
    w.run(); w.play();
    Heard second = new Heard();
    new Turn(w.clock, w.net, w.resolver, w.settings, w.breakers, w.limits, Capability.CHAT, "again", second).start();
    w.play();
    check(Collections.frequency(w.net.started, MAIN.id()) == 1 && second.by.equals(PHONE), "an open breaker skips the hop without a call");

    // ---- owner stop ----
    w = new World().script(MAIN, answers("Never. "));
    w.run();
    w.turn.cancel();
    w.play();
    check(w.heard.outcome == Outcome.CANCELLED && w.heard.lines.isEmpty() && w.heard.ends == 1, "stop ends the turn and nothing is said afterwards");

    System.out.println(passed + " checks passed");
  }
}
