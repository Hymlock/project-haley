package com.local.haley.agent;

/** Shared lifecycle and input bounds for the local image job bridge. */
final class HaleyImageResultProof {
    private HaleyImageResultProof() {}

    static boolean current(long token, long generation, boolean accessible, boolean stopped) {
        return token > 0 && token == generation && accessible && !stopped;
    }

    static boolean explicitOptions(int width, int height, int steps) {
        return width > 0 || height > 0 || steps > 0;
    }

    /** Decode at most 1024 pixels on the longest edge; the renderer resizes again. */
    static int editSample(int width, int height) {
        if (width < 1 || height < 1 || width > 18000 || height > 18000) return 0;
        int sample = 1, longest = Math.max(width, height);
        while ((longest + sample - 1) / sample > 1024) sample *= 2;
        return sample;
    }
}
