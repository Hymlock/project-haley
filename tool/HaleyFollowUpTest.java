package com.local.haley.agent;

import com.local.haley.agent.HaleyFollowUp.*;
import java.util.HashMap;
import java.util.Map;

/** Plain checks of the follow-up listening time; run with javac and java on the PC. */
public final class HaleyFollowUpTest {
    static int checks;
    static void is(boolean ok, String what) { checks++; if (!ok) throw new AssertionError(what); }

    static HaleyFollowUp fresh() {
        Map<String, Float> m = new HashMap<>();
        return new HaleyFollowUp(new Store() {
            public float get(String k, float o) { return m.getOrDefault(k, o); }
            public void put(String k, float v) { m.put(k, v); }
        });
    }
    static long now(HaleyFollowUp f, Where w) { return f.length(w, false, false, false, 0); }

    public static void main(String[] a) {
        HaleyFollowUp f = fresh();
        is(f.mode() == Mode.AUTOMATIC, "automatic by default");
        for (float bad : new float[] {-1, 9, 1.5f, Float.NaN}) {
            is(new HaleyFollowUp(new Store() {
                public float get(String k, float o) { return k.equals("follow_mode") ? bad : o; }
                public void put(String k, float v) { }
            }).mode() == Mode.OFF, "a broken setting is off: " + bad);
        }
        is(new HaleyFollowUp(new Store() {
            public float get(String k, float o) { throw new ClassCastException(); }
            public void put(String k, float v) { }
        }).mode() == Mode.OFF, "an unreadable setting is off");
        f.mode(Mode.OFF);
        is(now(f, Where.PLAIN) == 0, "off");
        f.learn(Where.PLAIN, Event.CALLED_AGAIN, 9000);
        f.mode(Mode.AUTOMATIC);
        is(now(f, Where.PLAIN) == 5000 && now(f, Where.WORKING) == 6000, "starting lengths");
        // The owner's own evening (Dec 11): her name again 2, 3, 4, 2, 3 and 2 s after each reply.
        for (int s : new int[] {2, 3, 4, 2, 3, 2}) f.learn(Where.WORKING, Event.CALLED_AGAIN, s * 1000L);
        is(now(f, Where.WORKING) > 12_000 && now(f, Where.WORKING) <= 20_000, "grows when her name is said over and over");
        is(now(f, Where.PLAIN) == 5000, "one place only");
        for (int i = 0; i < 40; i++) f.learn(Where.WORKING, Event.CALLED_AGAIN, 9000);
        is(now(f, Where.WORKING) == 20_000, "never past the longest");
        f.learn(Where.WORKING, Event.SENT_AWAY, 0);
        is(now(f, Where.WORKING) == 10_000, "shorter after being sent away");
        for (int i = 0; i < 9; i++) f.learn(Where.WORKING, Event.SENT_AWAY, 0);
        is(now(f, Where.WORKING) == 3000, "a noisy room never turns it off");
        f.learn(Where.WORKING, Event.CALLED_AGAIN, 3000);
        is(now(f, Where.WORKING) >= 4000, "and one quick call brings it back");
        f.learn(Where.PLAIN, Event.CALLED_AGAIN, 60_000);
        is(now(f, Where.PLAIN) == 5000, "a new talk a minute later teaches nothing");
        f.learn(Where.PLAIN, Event.DONE, 4500);
        is(now(f, Where.PLAIN) == 7500, "a late request leaves room for the next");
        f.learn(Where.PLAIN, Event.SILENT, 0);
        f.learn(Where.PLAIN, Event.SILENT, 0);
        is(now(f, Where.PLAIN) == 7500, "two quiet ones change nothing");
        f.learn(Where.PLAIN, Event.SILENT, 0);
        is(now(f, Where.PLAIN) == 6750, "three do, a little");
        f.forget();
        is(now(f, Where.PLAIN) == 5000 && now(f, Where.WORKING) == 6000, "forget");

        f.mode(Mode.FIXED); f.seconds(12);
        f.learn(Where.PLAIN, Event.CALLED_AGAIN, 14_000);
        is(now(f, Where.PLAIN) == 12_000, "fixed stays fixed");
        f.mode(Mode.AT_LEAST);
        is(now(f, Where.PLAIN) == 16_000, "at least: learning adds");
        f.seconds(25);
        is(now(f, Where.PLAIN) == 25_000, "at least: never less");
        f.seconds(99);
        is(f.seconds() == 30, "bounds");
        f.mode(Mode.OFF);
        is(now(f, Where.WORKING) == 0, "off");

        f = fresh();
        f.mode(Mode.AUTOMATIC);
        is(f.length(Where.PLAIN, true, false, false, 0) == 5000, "the lock screen listens too");
        f.when("unlocked", true);
        is(f.length(Where.PLAIN, true, false, false, 0) == 0, "only while unlocked, when chosen");
        f.when("unlocked", false);
        is(f.length(Where.PLAIN, false, true, false, 0) == 0, "other sound");
        f.when("quiet", false);
        is(f.length(Where.PLAIN, false, true, false, 0) == 5000, "other sound allowed");
        is(f.length(Where.PLAIN, false, false, true, 0) == 0, "never on a call");
        is(f.length(Where.PLAIN, false, false, false, 178_000) == 2000 && f.length(Where.PLAIN, false, false, false, 180_000) == 0, "the cap");
        is(f.where(true) == Where.WORKING && f.where(false) == Where.PLAIN, "where");
        f.when("working", false);
        is(f.where(true) == Where.PLAIN, "condition switched off");

        System.out.println("PASS " + checks + " checks");
    }
}
