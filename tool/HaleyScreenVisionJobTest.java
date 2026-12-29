package com.local.haley.agent;

import java.util.concurrent.atomic.AtomicInteger;

public final class HaleyScreenVisionJobTest {
    private static void check(boolean ok, String why) {
        if (!ok) throw new AssertionError(why);
    }

    public static void main(String[] args) {
        var encoded = new AtomicInteger();
        var inferred = new AtomicInteger();
        var rescued = new AtomicInteger();

        HaleyScreenVisionJob.Encode encode = () -> { encoded.incrementAndGet(); return new byte[]{7}; };
        HaleyScreenVisionJob.Infer infer = image -> { inferred.incrementAndGet(); return "fixture"; };
        java.util.function.Supplier<String> retry = () -> { rescued.incrementAndGet(); return "visible text"; };
        var go = (java.util.function.Supplier<HaleyScreenVisionJob.Approval>) HaleyScreenVisionJob.Approval::go;
        var stop = (java.util.function.Supplier<HaleyScreenVisionJob.Approval>) HaleyScreenVisionJob.Approval::stop;

        check(HaleyScreenVisionJob.run(stop, go, go, encode, infer, retry) == null, "cancelled job has no reply");
        check(encoded.get() == 0 && inferred.get() == 0, "queued cancellation precedes all processing");
        var changed = HaleyScreenVisionJob.run(go, () -> HaleyScreenVisionJob.Approval.refuse("different window"),
                go, encode, infer, retry);
        check("different window".equals(changed), "scope change has an independent refusal");
        check(encoded.get() == 1 && inferred.get() == 0, "old frame never becomes model input");
        var failed = HaleyScreenVisionJob.run(go, go, stop, encode, image -> {
            inferred.incrementAndGet();
            throw new IllegalStateException("local engine refused");
        }, retry);
        check(failed == null && rescued.get() == 0, "end after a started pass doesn't read the old words as fallback");
        check("fixture".equals(HaleyScreenVisionJob.run(go, go, go, encode, infer, retry)),
              "admitted local inference still returns text");
        check("visible text".equals(HaleyScreenVisionJob.run(go, go, go,
              () -> { throw new IllegalStateException(); }, infer, retry)),
              "current approved visible fallback still works");
        check(encoded.get() == 3 && inferred.get() == 2 && rescued.get() == 1, "exact effect count");
        System.out.println("8 selected-screen processing assertions passed");
    }
}
