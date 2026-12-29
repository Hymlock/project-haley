package com.local.haley.agent;

import java.util.List;

/** PC checks for HaleyPicks: what answers "which one?" and what is a new request. */
public final class HaleyPicksTest {
    public static void main(String[] args) {
        List<String> two = List.of("the phone's gallery", "Haley's pictures");
        for (String yes : List.of("the gallery", "The second one.", "Haley's pictures", "the gallery, always", "pictures", "neither", "2", "yes"))
            if (!HaleyPicks.takes(yes, two)) throw new AssertionError("a pick: " + yes);
        for (String no : List.of("what time is it", "open my calendar", "set a timer for two minutes", "go home", "stop listening", ""))
            if (HaleyPicks.takes(no, two)) throw new AssertionError("a new request: " + no);
        if (HaleyPicks.takes("the first one", List.of())) throw new AssertionError("nothing was asked");
        if (!HaleyPicks.takes("Discord", List.of("Messenger", "Discord"))) throw new AssertionError("one word");
        if (!HaleyPicks.takes("1235", List.of("the one ending 1 2 3 4", "the one ending 1 2 3 5"))) throw new AssertionError("digits");
        System.out.println("PASS picks");
    }
}
