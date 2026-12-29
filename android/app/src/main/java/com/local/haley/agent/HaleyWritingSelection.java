package com.local.haley.agent;

/** Shared admission and effect checks for the one selected-text request. */
final class HaleyWritingSelection {
    private static final int MAX = 4_000;
    enum Size { EMPTY, COMPLETE, TOO_LARGE }

    static Size size(CharSequence text) {
        if (text == null) return Size.EMPTY;
        if (text.length() > MAX) return Size.TOO_LARGE;
        return text.toString().trim().isEmpty() ? Size.EMPTY : Size.COMPLETE;
    }

    static boolean permits(boolean featureOn, boolean unlocked, boolean foreground) {
        return featureOn && unlocked && foreground;
    }

    // An exact rewrite uses the unleased 1,024-token native runner. It
    // refuses timeouts; the numeric result must also rule out both caps.
    static boolean completeOutput(int requested, long prompt, long written, int bytes) {
        if (requested < 1 || requested > 1024 || prompt < 1 || prompt >= 1024
                || written < 1 || bytes < 1) return false;
        long limit = Math.min(requested, Math.max(1, 1024 - prompt - 32));
        return written < limit && bytes <= (limit > 192 ? 32768 : 8192);
    }

    private HaleyWritingSelection() {}
}