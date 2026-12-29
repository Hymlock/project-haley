package com.local.haley.agent;

import java.util.Map;

/** Host check for HaleyPhoneTheme.stats (the home-screen colour reading). Compile with android.jar. */
public final class Check {
    public static void main(String[] a) {
        int[] px = new int[1000];
        for (int i = 0; i < px.length; i++) {
            px[i] = i < 600 ? 0xFF101010 : i < 900 ? 0xFF7B1FA2 : 0xFF00897B; // dark, purple icons, teal dock
        }
        Map<String, Object> s = HaleyPhoneTheme.stats(px);
        int accent = (Integer) s.get("accent"), second = (Integer) s.get("secondary");
        boolean ok = accent == 0xFF7B1FA2 && second == 0xFF00897B && (Double) s.get("brightness") < 0.5;
        System.out.println((ok ? "ALL PASS " : "FAIL ") + Integer.toHexString(accent) + " " + Integer.toHexString(second) + " " + s.get("brightness"));
        if (!ok) System.exit(1);
    }
}
