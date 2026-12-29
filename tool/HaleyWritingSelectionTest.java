package com.local.haley.agent;

public final class HaleyWritingSelectionTest {
    private static void require(boolean passed) {
        if (!passed) throw new AssertionError("Writing selection exceeded its exact request");
    }

    public static void main(String[] args) {
        require(HaleyWritingSelection.size(null) == HaleyWritingSelection.Size.EMPTY);
        require(HaleyWritingSelection.size(" \n\t") == HaleyWritingSelection.Size.EMPTY);
        require(HaleyWritingSelection.size("  Hello \uD83D\uDE00  ") == HaleyWritingSelection.Size.COMPLETE);
        require(HaleyWritingSelection.size("a".repeat(4000)) == HaleyWritingSelection.Size.COMPLETE);
        require(HaleyWritingSelection.size("a".repeat(3999) + "\uD83D\uDE00") == HaleyWritingSelection.Size.TOO_LARGE);
        require(HaleyWritingSelection.size("a".repeat(4000) + " Keep this tail.") == HaleyWritingSelection.Size.TOO_LARGE);
        require(HaleyWritingSelection.permits(true, true, true));
        require(!HaleyWritingSelection.permits(false, true, true));
        require(!HaleyWritingSelection.permits(true, false, true));
        require(!HaleyWritingSelection.permits(true, true, false));
        // A native success prefix alone does not prove a whole rewrite.
        // The measured, unleased runner cannot return a timed partial reply.
        require(HaleyWritingSelection.completeOutput(128, 100, 18, 95));
        require(!HaleyWritingSelection.completeOutput(128, 100, 128, 720));
        require(!HaleyWritingSelection.completeOutput(128, 950, 42, 210));
        require(!HaleyWritingSelection.completeOutput(128, 0, 16, 86));
        require(!HaleyWritingSelection.completeOutput(128, 100, 0, 86));
        require(!HaleyWritingSelection.completeOutput(128, 100, 17, 8193));
        require(HaleyWritingSelection.completeOutput(512, 300, 420, 2500));
        require(!HaleyWritingSelection.completeOutput(512, 980, 12, 120));
        System.out.println("Exact writing selection and effect checks passed");
    }
}