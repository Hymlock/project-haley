package com.local.haley.agent;

import java.util.List;
import java.util.Map;

/** Host-only contract checks. Device readings and speech still require Android verification. */
public final class HaleyInstantFactsTest {
    private static int checks;
    private static void expect(boolean yes) {
        if (!yes) throw new AssertionError("check " + (checks + 1));
        checks++;
    }

    public static void main(String[] args) {
        expect(HaleyInstantFacts.classify("what's today's date?") == HaleyInstantFacts.Ask.DATE);
        expect(HaleyInstantFacts.classify("What day of the week is it?") == HaleyInstantFacts.Ask.DATE);
        expect(HaleyInstantFacts.classify("how much battery do I have?") == HaleyInstantFacts.Ask.BATTERY);
        expect(HaleyInstantFacts.classify("am I charging right now?") == HaleyInstantFacts.Ask.CHARGING);
        expect(HaleyInstantFacts.classify("is my media sound muted or just turned down?") == HaleyInstantFacts.Ask.MEDIA_VOLUME);
        expect(HaleyInstantFacts.classify("turn the media volume down") == HaleyInstantFacts.Ask.NONE);
        expect(HaleyInstantFacts.classify("what is the date and set a timer") == HaleyInstantFacts.Ask.NONE);
        expect(HaleyInstantFacts.classify("what date is the appointment") == HaleyInstantFacts.Ask.NONE);
        expect(HaleyInstantFacts.classify("yes, and what's today's date") == HaleyInstantFacts.Ask.NONE);
        var waiting = Map.of("steps", List.of(Map.of("state", "needsYou")));
        expect(HaleyInstantFacts.awaitingStep(List.of(Map.of("run", waiting, "over", false))));
        expect(HaleyInstantFacts.awaitingStep(List.of(waiting)));
        expect(!HaleyInstantFacts.awaitingStep(List.of(Map.of("run", waiting, "over", true))));
        expect(!HaleyInstantFacts.awaitingStep(List.of(Map.of("cancelled", true, "steps", waiting.get("steps")))));
        expect(!HaleyInstantFacts.awaitingStep(List.of(Map.of("steps", List.of(Map.of("state", "running"))))));
        expect(HaleyInstantFacts.media(7, 2, 12, false).contains("50 percent"));
        expect(HaleyInstantFacts.media(7, 2, 12, true).contains("muted"));
        expect(HaleyInstantFacts.media(0, 0, 12, false).contains("0 percent"));
        expect(HaleyInstantFacts.media(1, 1, 1, false).contains("couldn't read"));
        System.out.println(checks + " checks passed");
    }
}
