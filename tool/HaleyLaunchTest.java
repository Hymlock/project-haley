package com.local.haley.agent;

import java.util.ArrayList;
import java.util.List;

/** PC checks for HaleyLaunch. Usage: java ... HaleyLaunchTest */
public final class HaleyLaunchTest {
    private static int passed;
    private static void check(boolean ok, String what) {
        if (!ok) throw new AssertionError(what);
        passed++;
    }

    /** A fake panel: the voice is there until endVoice, and speaking needs it. */
    static final class Panel {
        final List<String> did = new ArrayList<>();
        boolean voice = true;
        void endVoice() { did.add("endVoice"); voice = false; }
        void hide() { did.add("hide"); }
        void say(String words) { did.add(voice ? "spoke: " + words : "silent: " + words); }
    }

    public static void main(String[] args) {
        Panel p = new Panel();
        check(HaleyLaunch.open(() -> { p.did.add("open"); return true; }, told -> told.accept(null), p::endVoice, p::hide, p::say, "no", "not up"), "opened");
        check(p.did.equals(List.of("open", "endVoice", "hide")), "opened: voice ends, panel hides: " + p.did);

        Panel q = new Panel();
        check(!HaleyLaunch.open(() -> { q.did.add("open"); return false; }, told -> told.accept(null), q::endVoice, q::hide, q::say,
                "I couldn't find a calendar app to open on this phone.", "not up"), "nothing opened");
        check(q.did.equals(List.of("open", "spoke: I couldn't find a calendar app to open on this phone.")),
                "calendar refusal is spoken, voice kept, panel stays: " + q.did);
        check(q.voice, "the conversation goes on");

        Panel r = new Panel();
        check(!HaleyLaunch.open(() -> { r.did.add("open"); throw new SecurityException("refused"); }, told -> told.accept(null), r::endVoice, r::hide, r::say,
                "Android didn't let me open pandora.", "not up"), "launch refused");
        check(r.did.equals(List.of("open", "spoke: Android didn't let me open pandora.")), "app refusal is spoken: " + r.did);
        check(r.voice, "voice still there after a refusal");

        // Android took the start and nothing came up (phone, Dec 12): said. The other ways are the arrival's.
        Panel n = new Panel();
        HaleyLaunch.open(() -> { n.did.add("open"); return true; }, told -> told.accept(false), n::endVoice, n::hide, n::say, "no", "not up");
        check(n.did.equals(List.of("open", "spoke: not up")), "never silent, never 'opened': " + n.did);

        // Under her card: the first app seen stands for the one that was there before (phone, Dec 12).
        var home = new HaleyLaunch.Mark(false, 0, "home");
        check(Boolean.FALSE.equals(HaleyLaunch.came(home, 0, "home", "home", "cal")), "still the home screen: it did not come up");
        check(Boolean.TRUE.equals(HaleyLaunch.came(home, 0, "cal", "cal", "cal")), "it came up");
        check(Boolean.TRUE.equals(HaleyLaunch.came(new HaleyLaunch.Mark(false, 0, "cal"), 0, null, "cal", "cal")), "wanted app already in front under the card, or seen first: it is there");
        check(HaleyLaunch.came(new HaleyLaunch.Mark(false, 0, null), 0, null, null, "cal") == null, "nothing to be seen: not known");

        System.out.println("PASS " + passed + " checks");
    }
}
