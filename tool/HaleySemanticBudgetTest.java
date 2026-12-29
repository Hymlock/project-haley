package com.local.haley.agent;

/** A stale optional job stops before needing Android context or a loaded encoder. */
public final class HaleySemanticBudgetTest {
    public static void main(String[] args) throws Exception {
        try {
            HaleySemanticBridge.scoreWithin(null, "fixture", new String[]{"a"}, new String[]{"b"},
                    System.nanoTime() - 1000);
            throw new AssertionError("Expired semantic job entered the encoder");
        } catch (IllegalStateException expected) {
            assert expected.getMessage().equals("Optional semantic budget elapsed.");
        }
        assert HaleySemanticBridge.score(null, "", new String[]{"a"}, new String[]{"b"})[0] == 0.0;
        HaleySemanticBridge.timeLeft(System.nanoTime() + 10_000_000_000L);
        System.out.println("Native semantic timing guards: 3 checks passed.");
    }
}