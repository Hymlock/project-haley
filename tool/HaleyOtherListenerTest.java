package com.local.haley.agent;

import java.util.HashMap;
import java.util.Map;

/** Another app taking down speech keeps the wake phrase quiet; calls, films and all-day listeners do not. */
public final class HaleyOtherListenerTest {
    static void check(boolean ok, String what) { if (!ok) throw new AssertionError(what); }
    static HaleyOtherListener.Recorder rec(int session, int source, boolean muted) { return new HaleyOtherListener.Recorder(session, source, muted); }
    static boolean ask(Map<Integer, Long> since, long now, HaleyOtherListener.Recorder... open) { return HaleyOtherListener.dictating(open, 7, since, now); }
    public static void main(String[] a) {
        final int DEFAULT = 0, MIC = 1, CAMERA = 5, RECOGNITION = 6, CALL = 7, HOTWORD = 1999;
        check(!ask(new HashMap<>(), 0, rec(7, RECOGNITION, false)), "only her own recorder");
        check(ask(new HashMap<>(), 0, rec(7, RECOGNITION, false), rec(9, RECOGNITION, false)), "a keyboard dictating");
        check(ask(new HashMap<>(), 0, rec(9, MIC, false)) && ask(new HashMap<>(), 0, rec(9, DEFAULT, false)), "a voice app");
        check(!ask(new HashMap<>(), 0, rec(9, MIC, true)), "muted by Android");
        for (int s : new int[]{CAMERA, CALL, HOTWORD}) check(!ask(new HashMap<>(), 0, rec(9, s, false)), "source " + s);
        Map<Integer, Long> since = new HashMap<>();
        check(ask(since, 0, rec(9, MIC, false)), "new");
        check(!ask(since, HaleyOtherListener.LONGEST_MS, rec(9, MIC, false)), "listening all day");
        check(ask(since, HaleyOtherListener.LONGEST_MS, rec(10, MIC, false)), "another one counts afresh");
        check(since.size() == 1, "gone ones are forgotten");
        check(HaleyOtherListener.missedReason(true, false).equals(HaleyOtherListener.HAS_MIC), "active now");
        check(!HaleyOtherListener.missedReason(false, false).contains("Another app"), "recorder gone");
        check(HaleyOtherListener.missedReason(false, true).contains("Android muted"), "no invented other app");
        check(HaleyOtherListener.worthSaying(HaleyOtherListener.missedReason(false, true)) && !HaleyOtherListener.worthSaying("Conversation timed out."), "both reasons are shown");
        System.out.println("HaleyOtherListenerTest passed");
    }
}
