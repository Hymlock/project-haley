package com.local.haley.agent;

import java.util.ArrayList;
import java.util.List;

public final class HaleyStepDetectorWindowTest {
    private static long ns(long ms) { return ms * 1_000_000L; }
    private static void check(boolean passes, String which) {
        if (!passes) throw new AssertionError(which);
    }

    public static void main(String[] args) {
        var detector = new ArrayList<>(List.of(ns(500), ns(1000), ns(1500), ns(2000), ns(2500),
                ns(3000), ns(3500), ns(4000), ns(4500), ns(5000)));
        long[] rides = {4500}, walks = {1500};
        var walking = HaleyStepJudge.settle(detector, 0, ns(2500), 5, rides, walks);
        check(walking.seen() == 5 && walking.walked() == 5 && walking.kept() == 5,
                "first snapshot owns only the five walked events");
        check(detector.size() == 5 && detector.get(0) == ns(3000),
                "the later detector batch waits for the matching raw snapshot");
        var car = HaleyStepJudge.settle(detector, ns(2500), ns(5000), 5, rides, walks);
        check(car.seen() == 5 && car.walked() == 0 && car.kept() == 0 && detector.isEmpty(),
                "the next snapshot can classify all five later ride shakes");

        long edge = ns(1000) + 1;
        detector.addAll(List.of(edge - 1, edge, edge + 1));
        var exact = HaleyStepJudge.settle(detector, edge - 1, edge, 1, new long[0], new long[0]);
        check(exact.seen() == 1 && detector.equals(List.of(edge + 1)),
                "past event retired, exact boundary owned now, same millisecond future event held");
        var delayed = HaleyStepJudge.settle(detector, edge, edge - 1, 9, rides, walks);
        check(delayed.kept() == 0 && detector.size() == 1, "old raw snapshot must not drain later events");
        var next = HaleyStepJudge.settle(detector, edge, edge + 1, 1, new long[0], new long[0]);
        check(next.seen() == 1 && detector.isEmpty(), "future event settles only once");
        var unseen = HaleyStepJudge.settle(detector, edge + 1, ns(2000), 3, rides, walks);
        check(unseen.kept() == 3, "keep the original unclassified rule when no detector events arrived");
        System.out.println("7 step detector window checks passed");
    }
}
