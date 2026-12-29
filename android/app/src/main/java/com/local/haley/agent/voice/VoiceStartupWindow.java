package com.local.haley.agent.voice;

/** Stop before treating an overrun-clipped command as complete. */
public final class VoiceStartupWindow {
    public static final String RETRY = "Speech took too long to get ready. Please try again.";

    private VoiceStartupWindow() {}

    public static boolean canKeepBeginning(long elapsedMs, int bufferFrames, int sampleRate, int readFrame) {
        if (elapsedMs < 0 || sampleRate <= 0 || readFrame <= 0 || bufferFrames <= 2L * readFrame) return false;
        // Leave two reads of room between the observed time and first consumption.
        long safeMs = ((long) bufferFrames - 2L * readFrame) * 1000L / sampleRate;
        return elapsedMs < safeMs;
    }
}