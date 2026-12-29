package com.local.haley.agent;

import java.util.function.BooleanSupplier;
import java.util.function.Consumer;

/**
 * Opening another app from the wake panel. Her voice ends only once the
 * other app has really opened; when nothing opened or Android refused, she still has her
 * voice to say so, and the conversation goes on. Plain Java for the PC checks
 * (tool/verify_launch.ps1).
 */
final class HaleyLaunch {
    private HaleyLaunch() {}

    /** How things stood before the start. */
    record Mark(boolean haley, int leaves, String top) {}

    /** TRUE: something came up. FALSE: nothing has, so far. Null: there is no way to tell. */
    static Boolean came(Mark before, int leavesNow, String topNow, String underNow, String wanted) {
        // On top, or in sight under her card: it is there, also when it was there all along (review, Dec 12).
        if (wanted != null && (wanted.equals(topNow) || wanted.equals(underNow))) return true;
        if (before.top != null && underNow != null) {
            if (!underNow.equals(before.top)) return true;
            // The same app is still there, whatever Haley's own see-through screen or typing box did
            // meanwhile: their leaving was taken for the calendar coming up (owner's phone, Dec 12).
            if (wanted != null) return false;
        }
        if (before.haley) return leavesNow != before.leaves;
        return null;
    }

    /**
     * Runs {@code open} (true when Android took the start), then asks {@code arrival} whether anything
     * came up (null: cannot be told, taken as yes). Then either ends the voice and hides
     * the panel, or says {@code refusal}. A RuntimeException from {@code open} is a refusal.
     */
    static boolean open(BooleanSupplier open, Consumer<Consumer<Boolean>> arrival, Runnable endVoice, Runnable hide, Consumer<String> say, String refusal, String notUp) {
        boolean opened;
        try { opened = open.getAsBoolean(); } catch (RuntimeException refused) { opened = false; }
        if (!opened) { say.accept(refusal); return false; }
        arrival.accept(came -> {
            if (!Boolean.FALSE.equals(came)) { endVoice.run(); hide.run(); return; }
            // Accepted, and nothing there, whatever [arrival] tried since: said as it is.
            say.accept(notUp);
        });
        return true;
    }
}
