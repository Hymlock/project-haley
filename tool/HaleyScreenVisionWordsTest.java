package com.local.haley.agent;
final class HaleyScreenVisionWordsTest {
    private static void check(HaleyScreenVisionWords.Ask want, String... phrases) {
        for (String phrase : phrases) {
            var actual = HaleyScreenVisionWords.parse(phrase);
            if (actual != want) throw new AssertionError(phrase + ": " + actual + " vs " + want);
        }
    }
    public static void main(String[] unused) {
        check(HaleyScreenVisionWords.Ask.READ, "read my screen", "Haley, take a screenshot and read it to me", "screenshot this and tell me what it says");
        check(HaleyScreenVisionWords.Ask.DESCRIBE, "describe this screen", "Can you take a screenshot and tell me what's in it?");
        check(HaleyScreenVisionWords.Ask.OLD_SHOT, "read the last screenshot", "what is in this screenshot?");
        check(HaleyScreenVisionWords.Ask.SOLVER, "open the optical solver", "solve this math problem");
        check(HaleyScreenVisionWords.Ask.CHART, "make a chart from this screenshot");
        check(HaleyScreenVisionWords.Ask.NONE, "take a screenshot", "take a screenshot and send it to Sam",
            "don't read my screen", "turn on screen control and read my screen",
            "read my screen and send what you find", "describe the screenshots folder", "read it to me");
    }
}
