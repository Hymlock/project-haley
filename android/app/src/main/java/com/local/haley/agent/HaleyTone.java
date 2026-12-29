package com.local.haley.agent;

import android.content.Context;
import android.content.res.Configuration;

/**
 * Haley's look outside Flutter, the same as HaleyDesign and HaleyLook (lib/theme): spacing, corner,
 * touch size, text sizes (sp), motion, her accent, and the slate colours of HaleyPalette.
 */
public final class HaleyTone {
    public static final int GUTTER = 16, RADIUS = 16, TOUCH = 48, SMALL = 12, LABEL = 14, TITLE = 16, HEADLINE = 20, MOTION_MS = 280;
    private static final int CLASSIC = 0xFF00E5FF;

    private HaleyTone() { }

    /** Her accent as her own screen last drew it: the classic cyan, or the phone's colour. */
    public static int accent(Context c) {
        try {
            long kept = c.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                    .getLong("flutter.haley_look_accent_v1", CLASSIC);
            return 0xFF000000 | (int) kept;
        } catch (RuntimeException unreadable) { // locked since the phone started, or another type
            return CLASSIC;
        }
    }

    public static int accent(Context c, int alpha) { return accent(c) & 0xFFFFFF | alpha << 24; }

    /** Dark or light as the owner set it for Haley (System, Light or Dark in Appearance); the phone's own when unset. */
    public static boolean dark(Context c) {
        String kept = null;
        try {
            kept = c.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE).getString("flutter.ui_theme_mode", null);
        } catch (RuntimeException unreadable) { } // as in accent
        if ("dark".equals(kept)) return true;
        if ("light".equals(kept)) return false;
        return (c.getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES;
    }

    /** The colours for one of her own small windows (a menu, a dialog). What lies over other apps uses HaleyPalette.GLASS. */
    public static HaleyPalette look(Context c) { return dark(c) ? HaleyPalette.DARK : HaleyPalette.LIGHT; }

    public static int dp(Context c, float v) { return Math.round(v * c.getResources().getDisplayMetrics().density); }
}
