package com.local.haley.agent.voice;

public final class VoiceStartupWindowTest {
    public static void main(String[] args) {
        expect(VoiceStartupWindow.canKeepBeginning(0, 160000, 16000, 512));
        expect(VoiceStartupWindow.canKeepBeginning(9300, 160000, 16000, 512));
        expect(!VoiceStartupWindow.canKeepBeginning(9936, 160000, 16000, 512));
        expect(!VoiceStartupWindow.canKeepBeginning(12000, 160000, 16000, 512));
        expect(!VoiceStartupWindow.canKeepBeginning(0, 0, 16000, 512));
        expect(!VoiceStartupWindow.canKeepBeginning(-1, 160000, 16000, 512));
    }

    private static void expect(boolean ok) {
        if (!ok) throw new AssertionError("Unexpected startup capture decision");
    }
}