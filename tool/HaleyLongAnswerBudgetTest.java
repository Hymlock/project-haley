package com.local.haley.agent;

import java.util.List;

/** This host test does not load Android or an inference model. */
public final class HaleyLongAnswerBudgetTest {
    private static void expect(int expected, int actual) {
        if (expected != actual) throw new AssertionError(expected + " != " + actual);
    }

    public static void main(String[] args) {
        expect(72, HaleyLongAnswer.usedLimit(HaleyLongAnswer.FIRST, 1024, 760, true));
        expect(1024, HaleyLongAnswer.usedLimit(HaleyLongAnswer.NEXT, 4096, 1200, true));
        expect(232, HaleyLongAnswer.usedLimit(HaleyLongAnswer.NEXT, 1024, 760, true));
        expect(192, HaleyLongAnswer.usedLimit(HaleyLongAnswer.NEXT, 1024, 760, false));
        expect(128, HaleyLongAnswer.usedLimit(128, 1024, 760, true));
        HaleyLongAnswer answer = new HaleyLongAnswer(List.of(new String[]{"user", "Tell a story."}, new String[]{"assistant", ""}));
        if (!answer.add("The lights went out. Then a hand reached", true)
                || !answer.ready().equals("The lights went out.")
                || answer.add("out of the dark.", false)
                || !answer.rest().endsWith("out of the dark.")) {
            throw new AssertionError("First complete sentence or continuation was lost");
        }
        expect(192, HaleyLongAnswer.nextBudget(0, 0));
        expect(72, HaleyLongAnswer.nextBudget(60, 20_000_000)); // slow CPU, don't wait for 192
        expect(144, HaleyLongAnswer.nextBudget(72, 6_000_000)); // medium device
        expect(1024, HaleyLongAnswer.nextBudget(400, 2_000_000)); // fast device still bounded
        expect(1024, HaleyLongAnswer.nextBudget(1, 1));
        System.out.println("11 long-answer host checks passed");
    }
}