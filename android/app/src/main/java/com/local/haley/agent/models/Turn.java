package com.local.haley.agent.models;

import java.util.ArrayList;
import java.util.List;

/**
 * One request, answered once. The turn is the single owner of what reaches the person: hops
 * write into buffers it holds, and only the turn releases words, whole sentences at a time and
 * from one hop at a time. Two models' words are never mixed into one answer.
 *
 * What it guarantees (plan §2, §5, §12c):
 * <ul>
 * <li>An outage before anything was said moves on without a word: the backup if there is time
 *     for it, then the phone.</li>
 * <li>While an online hop is open, a phone answer started early stays buffered. It is used only
 *     when the online hop fails as an outage; it is thrown away when the online hop answers or
 *     declines.</li>
 * <li>A refusal ends the online part of the turn, also after partial output. It is never sent
 *     to a second online provider. By the owner's setting it is tried once on the phone.</li>
 * <li>After words were said, a failure stops at the last whole sentence, says the one switching
 *     line and starts the phone on the original request.</li>
 * <li>The phone keeps a reserved slice of the turn's time. A late callback from a hop that was
 *     left behind changes nothing.</li>
 * <li>Opt-out mid-flight cancels the online call at once and discards its connection.</li>
 * </ul>
 * Lives on one {@link Scheduler}; not thread-safe by design.
 */
public final class Turn {
    public enum Outcome { ANSWERED, REFUSED, FAILED, NO_MODEL, OUT_OF_TIME, CANCELLED }

    public interface Delivery {
        /** Whole sentences, in order. */
        void say(String text);
        /** The one line said when a spoken answer has to be started over on the phone. */
        void switching();
        void end(Outcome outcome, Hop answeredBy);
    }

    public static final class Limits {
        public long firstTokenMs = 1500;
        public long idleMs = 2000;
        public long overallMs = 20_000;
        /** When the online hop has said nothing by now, the phone starts quietly alongside. */
        public long hedgeMs = 800;
        /** The slice of the turn kept for the phone, whatever the online hops do. */
        public long phoneReserveMs = 8000;
    }

    /** One line of the trace: which hop, how it ended, how long it took. Never the words. */
    public static final class Step {
        public final Hop hop;
        public final ErrorClass error;
        public final long ms;
        public final String note;
        Step(Hop hop, ErrorClass error, long ms, String note) {
            this.hop = hop; this.error = error; this.ms = ms; this.note = note;
        }
        @Override public String toString() {
            return hop + ":" + (error == null ? "ok" : error) + (note == null ? "" : "(" + note + ")");
        }
    }

    private final class Attempt implements Transport.Sink {
        final Hop hop;
        final long started = scheduler.now();
        final StringBuilder pending = new StringBuilder();
        Transport.Call call;
        boolean buffered, finished, dead;
        Runnable firstToken, idle;

        Attempt(Hop hop, boolean buffered) { this.hop = hop; this.buffered = buffered; }

        @Override public void text(String chunk) {
            if (dead || over) { late++; return; }
            cancel(firstToken); firstToken = null;
            if (!hop.phone) {
                cancel(idle);
                idle = scheduler.after(limits.idleMs, () -> timedOut(this));
            }
            pending.append(chunk);
            if (!buffered) release(this, false);
        }

        @Override public void done() {
            if (dead || over) { late++; return; }
            cancel(firstToken); cancel(idle);
            if (buffered) { finished = true; return; }
            release(this, true);
            dead = true;
            breakers.answered(hop, capability);
            trace.add(new Step(hop, null, scheduler.now() - started, null));
            end(Outcome.ANSWERED, hop);
        }

        @Override public void failed(ErrorClass why) {
            if (dead || over) { late++; return; }
            failure(this, why, null);
        }
    }

    private final Scheduler scheduler;
    private final Transport transport;
    private final Resolver resolver;
    private final ModelSettings settings;
    private final Breakers breakers;
    private final Limits limits;
    private final Capability capability;
    private final String request;
    private final Delivery delivery;

    private final List<Step> trace = new ArrayList<>();
    private List<Hop> chain = List.of();
    private int at = -1;
    private Attempt live, hedge;
    private boolean said, over, started;
    private long deadline;
    private int late;
    private Runnable overall, cutoff, hedgeTimer;

    public Turn(Scheduler scheduler, Transport transport, Resolver resolver, ModelSettings settings, Breakers breakers,
                Limits limits, Capability capability, String request, Delivery delivery) {
        this.scheduler = scheduler;
        this.transport = transport;
        this.resolver = resolver;
        this.settings = settings;
        this.breakers = breakers;
        this.limits = limits;
        this.capability = capability;
        this.request = request;
        this.delivery = delivery;
    }

    public List<Step> trace() { return List.copyOf(trace); }
    /** Callbacks that arrived from a hop already left behind, and were ignored. */
    public int lateCallbacks() { return late; }

    public void start() {
        if (started) return;
        started = true;
        long now = scheduler.now();
        deadline = now + limits.overallMs;
        chain = resolver.chain(capability, now);
        if (chain.isEmpty()) { end(Outcome.NO_MODEL, null); return; }
        overall = scheduler.after(limits.overallMs, () -> {
            if (!over) end(said ? Outcome.FAILED : Outcome.OUT_OF_TIME, null);
        });
        if (phoneIndex() > 0) {
            // The latest moment an online hop may still be waited on with nothing said.
            cutoff = scheduler.after(Math.max(0, limits.overallMs - limits.phoneReserveMs), () -> {
                if (!over && live != null && !live.hop.phone && !said) {
                    live.call.cancel(false);
                    failure(live, ErrorClass.TIMEOUT, "online cutoff");
                }
            });
        }
        begin(0);
    }

    /** The owner said stop, or started something else. */
    public void cancel() {
        if (!over) end(Outcome.CANCELLED, null);
    }

    /** The Online switch, a "Phone only" setting or a consent changed: checked now, not at the next turn. */
    public void policyChanged() {
        if (over || live == null || live.hop.phone) return;
        if (resolver.eligible(live.hop, capability, scheduler.now())) return;
        Attempt a = live;
        a.call.cancel(true); // its connection is closed, not put back in the pool
        kill(a);
        trace.add(new Step(a.hop, ErrorClass.CANCELLED, scheduler.now() - a.started, "no longer allowed"));
        if (said) toPhone(Outcome.FAILED); else begin(at + 1);
    }

    // ---- moving along the chain ------------------------------------------------------------

    private int phoneIndex() {
        for (int i = 0; i < chain.size(); i++) if (chain.get(i).phone) return i;
        return -1;
    }

    private void begin(int from) {
        for (int i = from; i < chain.size(); i++) {
            Hop hop = chain.get(i);
            long now = scheduler.now();
            if (hop.phone) {
                at = i;
                cancel(hedgeTimer);
                if (hedge != null && !hedge.dead) adopt(hedge); else launch(hop);
                return;
            }
            if (!resolver.eligible(hop, capability, now)) {
                trace.add(new Step(hop, null, 0, "skipped: not eligible"));
                continue;
            }
            long reserve = phoneIndex() >= 0 ? limits.phoneReserveMs : 0;
            if (i > 0 && deadline - now - reserve < limits.firstTokenMs) {
                trace.add(new Step(hop, null, 0, "skipped: no time left for it"));
                continue;
            }
            at = i;
            launch(hop);
            return;
        }
        end(phoneIndex() < 0 && trace.stream().noneMatch(s -> s.error != null) ? Outcome.NO_MODEL : Outcome.FAILED, null);
    }

    private void launch(Hop hop) {
        Attempt a = new Attempt(hop, false);
        live = a;
        if (!hop.phone) {
            a.firstToken = scheduler.after(limits.firstTokenMs, () -> timedOut(a));
            int phone = phoneIndex();
            if (phone > at && hedge == null && !said) {
                cancel(hedgeTimer);
                hedgeTimer = scheduler.after(limits.hedgeMs, () -> {
                    if (over || live != a || a.dead || said || hedge != null || !settings.phoneReady(capability)) return;
                    Attempt h = new Attempt(chain.get(phone), true);
                    hedge = h;
                    h.call = transport.start(h.hop, capability, request, h);
                });
            }
        }
        a.call = transport.start(hop, capability, request, a);
    }

    /** The phone's early answer becomes the answer: only ever after the online hop failed as an outage. */
    private void adopt(Attempt h) {
        hedge = null;
        live = h;
        h.buffered = false;
        if (h.finished) h.done(); else release(h, false);
    }

    private void toPhone(Outcome ifNone) {
        int phone = phoneIndex();
        killHedge();
        if (phone < 0) { end(ifNone, null); return; }
        if (deadline - scheduler.now() <= 0) { end(said ? Outcome.FAILED : Outcome.OUT_OF_TIME, null); return; }
        if (said) delivery.switching();
        at = phone;
        launch(chain.get(phone)); // from the original request, never from the half answer
    }

    private void timedOut(Attempt a) {
        if (a.dead || over) return;
        a.call.cancel(false);
        failure(a, ErrorClass.TIMEOUT, null);
    }

    private void failure(Attempt a, ErrorClass why, String note) {
        if (a == hedge) { // the quiet phone attempt failed: nothing was promised, nothing is said
            kill(a);
            hedge = null;
            trace.add(new Step(a.hop, why, scheduler.now() - a.started, "early phone attempt"));
            return;
        }
        kill(a);
        a.pending.setLength(0); // words not yet released are never released
        trace.add(new Step(a.hop, why, scheduler.now() - a.started, note));
        breakers.failed(a.hop, capability, why, scheduler.now());
        if (a.hop.phone) {
            end(why == ErrorClass.REFUSED || why == ErrorClass.UNKNOWN_POLICY ? Outcome.REFUSED : Outcome.FAILED, null);
            return;
        }
        switch (why) {
            case REFUSED -> {
                // An answer, not an outage: never a second online provider. The owner's setting
                // decides whether the phone is asked once.
                if (settings.retryRefusalOnPhone()) toPhone(Outcome.REFUSED);
                else { killHedge(); end(Outcome.REFUSED, null); }
            }
            case UNKNOWN_POLICY -> { killHedge(); end(Outcome.REFUSED, null); }
            case CANCELLED -> end(Outcome.CANCELLED, null);
            default -> {
                if (said) toPhone(Outcome.FAILED); // started speaking: the phone starts over, no second online voice
                else begin(at + 1);
            }
        }
    }

    // ---- releasing words -------------------------------------------------------------------

    private void release(Attempt a, boolean all) {
        String text = a.pending.toString();
        int cut = all ? text.length() : lastSentenceEnd(text);
        if (cut <= 0) return;
        String out = text.substring(0, cut).trim();
        a.pending.delete(0, cut);
        if (out.isEmpty()) return;
        if (!said) {
            said = true;
            if (!a.hop.phone) killHedge(); // the online hop is the answer now
            cancel(hedgeTimer);
        }
        delivery.say(out);
    }

    /** The end of the last whole sentence that is followed by more text. */
    private static int lastSentenceEnd(String s) {
        for (int i = s.length() - 2; i >= 0; i--) {
            char c = s.charAt(i);
            if ((c == '.' || c == '!' || c == '?') && Character.isWhitespace(s.charAt(i + 1))) return i + 1;
        }
        return -1;
    }

    // ---- ending ----------------------------------------------------------------------------

    private void kill(Attempt a) {
        a.dead = true;
        cancel(a.firstToken); cancel(a.idle);
        if (live == a) live = null;
    }

    private void killHedge() {
        cancel(hedgeTimer);
        hedgeTimer = null;
        Attempt h = hedge;
        if (h == null) return;
        hedge = null;
        if (!h.dead) {
            h.dead = true;
            h.call.cancel(false);
            trace.add(new Step(h.hop, ErrorClass.CANCELLED, scheduler.now() - h.started, "early phone attempt not needed"));
        }
    }

    private void end(Outcome outcome, Hop by) {
        if (over) return;
        over = true;
        cancel(overall); cancel(cutoff); cancel(hedgeTimer);
        if (live != null && !live.dead) { live.dead = true; cancel(live.firstToken); cancel(live.idle); live.call.cancel(false); }
        if (hedge != null && !hedge.dead) { hedge.dead = true; hedge.call.cancel(false); }
        live = null;
        hedge = null;
        delivery.end(outcome, by);
    }

    private static void cancel(Runnable handle) {
        if (handle != null) handle.run();
    }
}
