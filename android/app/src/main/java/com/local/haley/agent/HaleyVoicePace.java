package com.local.haley.agent;

import android.content.Context;
import android.content.SharedPreferences;

/** A device-local preference for general replies, not document reading or wake training. */
final class HaleyVoicePace {
    static final int NORMAL = 100, MIN = 70, MAX = 130, STEP = 10;
    private static final String KEY = "reply_pace_percent";
    private HaleyVoicePace() {}

    private static SharedPreferences prefs(Context context) {
        return context.getApplicationContext().getSharedPreferences("haley_voice", Context.MODE_PRIVATE);
    }

    static int clamp(int percent) { return Math.max(MIN, Math.min(MAX, percent)); }

    static int next(int current, String direction) {
        return switch (direction) {
            case "slower" -> clamp(clamp(current) - STEP);
            case "faster" -> clamp(clamp(current) + STEP);
            case "normal" -> NORMAL;
            default -> -1;
        };
    }

    static int percent(Context context) {
        try { return clamp(prefs(context).getInt(KEY, NORMAL)); }
        catch (ClassCastException invalid) { return NORMAL; }
    }

    static float factor(Context context) { return percent(context) / 100f; }

    static synchronized Integer set(Context context, String direction) {
        int before = percent(context);
        int after = next(before, direction);
        if (after < 0) return null;
        if (after == before) return after;
        SharedPreferences store = prefs(context);
        if (store.edit().putInt(KEY, after).commit() && percent(context) == after) return after;
        // A failed disk commit can still change SharedPreferences in this process.
        store.edit().putInt(KEY, before).commit();
        return null;
    }
}
