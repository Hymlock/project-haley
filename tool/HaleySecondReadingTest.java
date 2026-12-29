package com.local.haley.agent;

import java.util.ArrayList;
import java.util.List;

/** One utterance, one second reading: never the one of another request that sounded the same. */
public final class HaleySecondReadingTest {
    private static void same(Object want, Object got) { if (!java.util.Objects.equals(want, got)) throw new AssertionError(want + " but " + got); }

    public static void main(String[] args) throws Exception {
        // Case, Dec 12: the older worker finishes after the same words were said again.
        List<String> a = new ArrayList<>(), b = new ArrayList<>();
        var one = HaleySecondReading.begin("Pictures.");
        var two = HaleySecondReading.begin("pictures");
        same(one, HaleySecondReading.take("" + one.id));
        same(two, HaleySecondReading.take("" + two.id));
        same(null, HaleySecondReading.take("" + two.id));
        same(null, HaleySecondReading.take(""));
        one.ask(a::add);
        two.ask(b::add);
        one.end("dock pictures");
        same(List.of("dock pictures"), a);
        same(List.of(), b);
        two.end("show pictures");
        same(List.of("show pictures"), b);
        one.end("something else");
        same(1, a.size());
        // Given up: nothing arrives. The same words again, or none: nothing different.
        var three = HaleySecondReading.begin("stop");
        three.ask(a::add);
        three.enough();
        three.end("shop");
        same(1, a.size());
        var four = HaleySecondReading.begin("what's up");
        same(true, four.of("Whats up?"));
        same(false, four.of("what time is it"));
        four.end("Whats up");
        same(false, four.of("what's up"));
        // Old ones are let go.
        long old = HaleySecondReading.begin("x").id;
        for (int i = 0; i < 4; i++) HaleySecondReading.begin("y");
        same(null, HaleySecondReading.take("" + old));
        // Many at once, all with the same words: each gets its own.
        var threads = new ArrayList<Thread>();
        var wrong = java.util.Collections.synchronizedList(new ArrayList<String>());
        for (int i = 0; i < 200; i++) {
            final String mine = "reading " + i;
            var r = HaleySecondReading.begin("pictures");
            var asks = new Thread(() -> r.ask(s -> { if (!mine.equals(s)) wrong.add(mine + " got " + s); }));
            var ends = new Thread(() -> r.end(mine));
            threads.add(asks); threads.add(ends); ends.start(); asks.start();
        }
        for (Thread t : threads) t.join();
        same(List.of(), wrong);
    }
}
