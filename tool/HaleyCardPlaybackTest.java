package com.local.haley.agent;

public final class HaleyCardPlaybackTest {
    private static void check(boolean condition) { if (!condition) throw new AssertionError(); }
    public static void main(String[] args) {
        var playback = new HaleyCardPlayback();
        var a = playback.begin("a");
        check(playback.current(a) && playback.forCard("a"));
        var b = playback.begin("b");
        check(!playback.current(a) && !playback.forCard("a") && playback.current(b));
        var replay = playback.begin("b");
        check(!playback.current(b) && playback.current(replay));
        playback.clear();
        check(!playback.current(replay) && !playback.forCard("b"));
        System.out.println("4 Home sound preview ownership checks passed.");
    }
}
