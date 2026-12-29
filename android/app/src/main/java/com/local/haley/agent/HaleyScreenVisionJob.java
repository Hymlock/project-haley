package com.local.haley.agent;

import java.util.function.Supplier;

/** Separate capture from actual deferred work. An abandoned frame is not model input. */
final class HaleyScreenVisionJob {
    record Approval(boolean allowed, String refusal) {
        static Approval go() { return new Approval(true, null); }
        static Approval stop() { return new Approval(false, null); }
        static Approval refuse(String reason) { return new Approval(false, reason); }
    }
    interface Encode { byte[] image() throws Exception; }
    interface Infer { String describe(byte[] png) throws Exception; }

    static String run(Supplier<Approval> beforeEncoding, Supplier<Approval> beforeModel,
                      Supplier<Approval> beforeFallback, Encode encode, Infer infer,
                      Supplier<String> fallback) {
        try {
            Approval before = beforeEncoding.get();
            if (!before.allowed) return before.refusal;
            byte[] image = encode.image();
            Approval exact = beforeModel.get();
            if (!exact.allowed) return exact.refusal;
            return infer.describe(image);
        } catch (Exception | LinkageError | OutOfMemoryError failed) {
            Approval fallbackAllowed = beforeFallback.get();
            return fallbackAllowed.allowed ? fallback.get() : fallbackAllowed.refusal;
        }
    }

    private HaleyScreenVisionJob() {}
}
