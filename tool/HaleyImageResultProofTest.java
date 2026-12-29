package com.local.haley.agent;

public final class HaleyImageResultProofTest {
    private static void check(boolean answer, String reason) {
        if (!answer) throw new AssertionError(reason);
    }

    public static void main(String[] args) {
        check(HaleyImageResultProof.current(2, 2, true, false), "current request can return");
        check(!HaleyImageResultProof.current(2, 3, true, false), "reopened bridge cannot return old pixels");
        check(!HaleyImageResultProof.current(2, 2, false, false), "locked or closed bridge cannot return pixels");
        check(!HaleyImageResultProof.current(2, 2, true, true), "cancelled job cannot return pixels");
        check(!HaleyImageResultProof.current(0, 0, true, false), "missing token is not accepted");
        check(HaleyImageResultProof.explicitOptions(0, 768, 0), "height alone is a real request");
        check(HaleyImageResultProof.explicitOptions(768, 0, 0), "width alone is a real request");
        check(HaleyImageResultProof.explicitOptions(0, 0, 4), "steps alone are a real request");
        check(!HaleyImageResultProof.explicitOptions(0, 0, 0), "default allows default model policy");
        check(HaleyImageResultProof.editSample(768, 1024) == 1, "in-bound bitmap keeps resolution");
        check(HaleyImageResultProof.editSample(1025, 1) == 2, "past cap without rounding down");
        check(HaleyImageResultProof.editSample(8000, 1500) == 8, "large source sampled before decoding");
        check(HaleyImageResultProof.editSample(18001, 1) == 0, "oversized declared dimension refused");
        check(HaleyImageResultProof.editSample(0, 1) == 0, "malformed dimensions refused");
        System.out.println("14 local-image boundary checks passed");
    }
}
