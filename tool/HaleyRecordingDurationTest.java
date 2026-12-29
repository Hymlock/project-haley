package com.local.haley.agent;

import java.io.IOException;

public final class HaleyRecordingDurationTest {
    public static void main(String[] args) throws IOException {
        long limitUs = 3L * 3600 * 1_000_000;
        HaleyRecordingTranscriber.requireWholeRecording(0);
        HaleyRecordingTranscriber.requireWholeRecording(-1);
        HaleyRecordingTranscriber.requireWholeRecording(limitUs);
        try {
            HaleyRecordingTranscriber.requireWholeRecording(limitUs + 1);
            throw new AssertionError("An over-limit recording must not count as a complete transcript");
        } catch (IOException expected) {
            if (!expected.getMessage().contains("three hours")) throw expected;
        }
        System.out.println("Recording duration guard checks passed");
    }
}
