package com.local.haley.agent;

import java.util.List;

public final class HaleyPageReadBufferTest {
    private static final String FIRST = "The first paragraph of this synthetic local article.";
    private static final String MIDDLE = "An exact overlapping line continues onto the next viewport.";
    private static final String LAST = "The last complete paragraph appears after scrolling.";
    private static void check(boolean ok, String why) {
        if (!ok) throw new AssertionError(why);
    }

    public static void main(String[] args) {
        var b = new HaleyPageReadBuffer();
        check(b.append(List.of()) == HaleyPageReadBuffer.Step.NO_OVERLAP, "empty viewport cannot start");
        check(b.append(List.of("  " + FIRST, FIRST, MIDDLE)) == HaleyPageReadBuffer.Step.APPENDED, "first visible lines in order");
        check(b.append(List.of(FIRST, MIDDLE)) == HaleyPageReadBuffer.Step.SAME, "no movement has no new text");
        check(b.append(List.of(MIDDLE, LAST)) == HaleyPageReadBuffer.Step.APPENDED, "requires a substantial exact overlap");
        check(b.words().equals(FIRST + "\n" + MIDDLE + "\n" + LAST), "overlap spoken once");
        check(b.append(List.of("Not the same page at all.", "A different window's private text.")) ==
                HaleyPageReadBuffer.Step.NO_OVERLAP, "do not append a new page");
        var repeated = new HaleyPageReadBuffer();
        repeated.append(List.of(MIDDLE, FIRST, MIDDLE));
        check(repeated.append(List.of(MIDDLE, LAST)) == HaleyPageReadBuffer.Step.NO_OVERLAP, "repeating heading is not an anchor");
        var footer = new HaleyPageReadBuffer();
        footer.append(List.of(FIRST, "Next"));
        check(footer.append(List.of("Next", LAST)) == HaleyPageReadBuffer.Step.NO_OVERLAP, "generic controls are not an anchor");
        check(b.append(List.of(LAST, "x".repeat(48_000))) == HaleyPageReadBuffer.Step.LIMIT, "never silently cut inside a line");
        check(!b.words().contains("xxx"), "limit never adds a truncated line");
        System.out.println("10 exact page overlap assertions passed");
    }
}
