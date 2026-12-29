package com.local.haley.agent;

/** Host check of the spirit level words and phrases (javac with android.jar; no device). */
public final class HaleySensorLevelTest {
    static int fails = 0;
    static void eq(String got, String want) { if (!got.equals(want)) { fails++; System.out.println("FAIL\n  got:  " + got + "\n  want: " + want); } }
    static void has(String got, String part) { if (!got.contains(part)) { fails++; System.out.println("FAIL " + got + " lacks " + part); } }
    static void check(boolean ok, String what) { if (!ok) { fails++; System.out.println("FAIL " + what); } }
    static double r(double deg) { return Math.toRadians(deg); }
    static float g(double v) { return (float) (9.81 * v); }

    public static void main(String[] a) {
        eq(HaleySensorFacts.levelWords(0, 0, 9.81f), "Lying flat, it is level.");
        java.util.List<Object> frame = HaleySpiritLevel.frame(0, 0, 9.81f);
        check(frame != null && frame.size() == 4, "stream sends three axes plus one same-sample description");
        if (frame != null) eq((String) frame.get(3), "Lying flat, it is level.");
        check(HaleySpiritLevel.frame(Float.NaN, 0, 9.81f) == null, "NaN is never a level reading");
        check(HaleySpiritLevel.frame(0, 0, 0) == null, "freefall is never a level reading");
        check(HaleySpiritLevel.frame(0, 0, 20) == null, "a strong bump is never a level reading");
        java.util.List<Object> rotated = HaleySpiritLevel.displayFrame(1, 0, 9.8f, android.view.Surface.ROTATION_90);
        check(rotated != null && Math.abs((Double) rotated.get(0)) < 1e-6
                && ((Double) rotated.get(1)) == -1, "landscape tilt is relative to current display");
        if (rotated != null) has((String) rotated.get(3), "top edge");


        eq(HaleySensorFacts.levelWords(g(Math.sin(r(3))), 0, g(Math.cos(r(3)))), "Lying flat, it tips 3.0 degrees down to the left.");
        eq(HaleySensorFacts.levelWords(0, g(-Math.sin(r(1))), g(Math.cos(r(1)))), "Lying flat, it tips 1.0 degrees down toward the top edge. Nearly level.");
        has(HaleySensorFacts.levelWords(g(-Math.sin(r(4))), g(Math.sin(r(2))), g(Math.cos(r(4)))), "down to the right and 2.0 degrees down toward the bottom edge");
        eq(HaleySensorFacts.levelWords(0, 9.81f, 0), "Standing on its short edge, it is level.");
        eq(HaleySensorFacts.levelWords(g(Math.sin(r(5))), g(Math.cos(r(5))), 0), "Standing on its short edge, it is 5.0 degrees off, low on the left side.");
        eq(HaleySensorFacts.levelWords(g(-Math.sin(r(1.5))), g(Math.cos(r(1.5))), 0), "Standing on its short edge, it is 1.5 degrees off, low on the right side. Nearly level.");
        eq(HaleySensorFacts.levelWords(9.81f, g(Math.sin(r(2.5))) * 0 + g(Math.sin(r(2.5))), 0).replaceAll("\\d\\.\\d", "N"), "On its long edge, it is N degrees off, low at the bottom end of the screen.");
        eq(HaleySensorFacts.levelWords(0.1f, 0.1f, 0.1f), "I couldn't get a steady reading; hold the phone still and ask again.");
        String[] yes = {"is this straight", "Is it level?", "spirit level", "use the level", "bubble level", "how crooked is this",
            "check if this is straight", "which way is it tilting", "is the phone lying flat", "haley is this level"};
        String[] no = {"what level is the battery", "open the bubble level", "turn on the level", "level up", "is this right", "straight to the point", "what is my level"};
        for (String t : yes) if (!HaleySensorFacts.LEVEL.matcher(t).matches()) { fails++; System.out.println("FAIL not taken: " + t); }
        for (String t : no) if (HaleySensorFacts.LEVEL.matcher(t).matches()) { fails++; System.out.println("FAIL taken: " + t); }
        eq(HaleySensorFacts.soundWords(-50, -45), "Roughly 40 decibels, quiet, like a calm room. Phone microphones are not calibrated, so take it as a guide.");
        eq(HaleySensorFacts.soundWords(-30, -12), "Roughly 60 decibels, about normal talking, with peaks near 78. Phone microphones are not calibrated, so take it as a guide.");
        has(HaleySensorFacts.soundWords(-2, 0), "harm hearing");
        check(Math.abs(HaleySensorFacts.dbfs(32768) - 0) < 1e-9 && HaleySensorFacts.dbfs(0) == -120, "dbfs");
        String[] loud = {"how loud is it in here", "what's the noise level", "measure the sound level", "sound meter", "open the decibel meter", "how many decibels is it"};
        String[] notLoud = {"how loud is the music", "turn the sound up", "what's the volume", "meter reading"};
        for (String t : loud) if (!HaleySensorFacts.SOUND.matcher(t).matches()) { fails++; System.out.println("FAIL not taken: " + t); }
        for (String t : notLoud) if (HaleySensorFacts.SOUND.matcher(t).matches()) { fails++; System.out.println("FAIL taken: " + t); }
        System.out.println(fails == 0 ? "PASS" : fails + " failed");
        System.exit(fails == 0 ? 0 : 1);
    }
}
