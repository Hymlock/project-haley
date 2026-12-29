package com.local.haley.agent;
final class HaleyVisibleCameraWordsTest {
    public static void main(String[] args) {
        for (String words : new String[]{"open Haley's camera", "Haley, could you open the live camera, please?", "start live camera"})
            if (!HaleyVisibleCameraWords.opens(words)) throw new AssertionError(words);
        for (String words : new String[]{"open Android camera", "open camera", "open Haley's camera and record",
                "don't open Haley's camera", "can Haley open a camera", "start video", "open Camera settings"})
            if (HaleyVisibleCameraWords.opens(words)) throw new AssertionError(words);
    }
}
