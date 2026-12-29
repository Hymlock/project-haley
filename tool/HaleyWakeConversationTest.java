package com.local.haley.agent;

public final class HaleyWakeConversationTest {
    private static int checks;
    private static void yes(boolean result) {
        if (!result) throw new AssertionError("check " + (checks + 1));
        checks++;
    }

    public static void main(String[] args) {
        var history = new HaleyWakeConversation();
        var first = history.snapshot("0", true, 1000);
        yes(first.turns().isEmpty());
        yes(history.keep(first, "0", true, 2000, "A pale bird", "What is its habitat?"));
        // The first panel goes to standby. A clock command doesn't add a chat pair.
        var second = history.snapshot("0", true, 132000);
        yes(second.turns().size() == 2 && second.turns().get(0)[1].equals("A pale bird"));
        yes(history.keep(second, "0", true, 133000, "Ice is one clue", "Here is my guess."));
        second.turns().get(0)[1] = "changed copy";
        yes(history.snapshot("0", true, 134000).turns().get(0)[1].equals("A pale bird"));
        for (int i = 0; i < 5; i++) {
            var turn = history.snapshot("0", true, 134000 + i);
            yes(history.keep(turn, "0", true, 134000 + i, "x".repeat(600), "reply"));
        }
        var bounded = history.snapshot("0", true, 134010);
        yes(bounded.turns().size() == 8 && bounded.turns().get(0)[1].length() == 400);
        yes(history.snapshot("1", true, 134020).turns().isEmpty());
        yes(!history.active(bounded, "1", true, 134021));
        yes(!history.keep(bounded, "1", true, 134030, "past", "stale"));
        var current = history.snapshot("1", true, 134040);
        yes(history.keep(current, "1", true, 134041, "new", "thread"));
        yes(history.snapshot("1", false, 134072).turns().isEmpty());
        yes(!history.keep(current, "1", true, 134110, "before lock", "late"));
        var shortVisit = history.snapshot("1", true, 135000);
        yes(history.keep(shortVisit, "1", true, 135001, "recent", "valid"));
        yes(history.snapshot("1", true, 135001 + HaleyWakeConversation.KEEP_MS).turns().isEmpty());
        yes(!history.keep(shortVisit, "1", true, 135002 + HaleyWakeConversation.KEEP_MS, "expired", "late"));
        // A real new show snapshots the same boundary, not an already-carried
        // Session history. Two delivered clues survive three quiet minutes.
        var field = new HaleyWakeConversation();
        var clueOne = field.snapshot("field-1", true, 10000L);
        yes(field.keep(clueOne, "field-1", true, 10010L, "It lives on sea ice.", "Sea ice, got it."));
        var clueTwo = field.snapshot("field-1", true, 10020L);
        yes(field.keep(clueTwo, "field-1", true, 10030L, "It has broad paws.", "Broad paws also fit."));
        var resumed = field.snapshot("field-1", true, 190030L);
        yes(resumed.turns().size() == 4);
        yes(resumed.turns().get(0)[1].equals("It lives on sea ice."));
        yes(resumed.turns().get(2)[1].equals("It has broad paws."));
        yes(field.keep(resumed, "field-1", true, 190040L, "It swims between ice floes.", "That fits."));
        yes(field.snapshot("field-1", false, 190041L).turns().isEmpty());
        yes(field.snapshot("field-1", true, 190042L).turns().isEmpty());
        yes(!field.keep(resumed, "field-1", true, 190043L, "Stale", "Never published"));
        var beforeStop = history.snapshot("1", true, 735003);
        history.clear();
        yes(!history.keep(beforeStop, "1", true, 735004, "stopped", "late"));
        yes(history.snapshot(null, true, 735005).turns().isEmpty());
        yes("1000".equals(HaleyWakeConversation.nextBoundary(null, 1000)));
        yes("1001".equals(HaleyWakeConversation.nextBoundary("1000", 1000)));
        yes("2001".equals(HaleyWakeConversation.nextBoundary("2000", 1000)));
        yes("1000".equals(HaleyWakeConversation.nextBoundary("wrong", 1000)));
        System.out.println("wake conversation: " + checks + " checks passed");
    }
}
