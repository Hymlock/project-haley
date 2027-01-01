package com.local.haley.agent;

import android.app.ActivityManager;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.SharedPreferences;
import android.os.BatteryManager;
import android.os.Build;
import android.os.Debug;
import android.os.PowerManager;
import java.util.HashMap;
import java.util.Map;

/**
 * How the chat model on this phone is run, as far as its engine can be told: how many processor
 * cores it uses and whether it stays off the graphics chip. And how it went the last time: numbers
 * only, never words. Offline context and temperature are bounded, with greedy decoding by default.
 */
final class HaleyEngine {
    private static final String PREFS = "haley_engine", CORES = "cores", CPU = "processor_only";
    private static volatile Map<String, Object> last = Map.of();

    private HaleyEngine() { }

    private static SharedPreferences prefs(Context c) {
        return c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }

    static boolean processorOnly(Context c) { return prefs(c).getBoolean(CPU, false); }
    static void setProcessorOnly(Context c, boolean on) { prefs(c).edit().putBoolean(CPU, on).apply(); }

    /** The owner's choice, or what this phone's memory suits: earlier turns of the conversation
     *  live here, and 1,024 tokens held little more than her own instructions (Dec 14). */
    static int contextTokens(Context c) {
        int chosen = prefs(c).getInt("contextTokens", 0);
        if (chosen != 1024 && chosen != 2048 && chosen != 4096 && chosen != 8192) chosen = 0; // an older 1536
        // Dart packs history for this size, so it says 1024 whenever answers are on the 1024 path.
        if (!LocalChat.hasTuning() || failedThisRun || !tunedSafe(c)) return 1024;
        int most = largestContext(c);
        return chosen == 0 ? Math.min(4096, most) : Math.min(chosen, most);
    }

    /** Why answers are not using the full window right now, or null when they are. Never silent:
     *  the settings page and "what is my context set to" both say it (owner, Dec 14). */
    static volatile String fallback;

    /** A larger-window answer failed in this run: the rest of this run answers at 1024. */
    static volatile boolean failedThisRun;

    /** Whether to try the larger window. Only a real failure stops it: the app dying inside it twice
     *  in a row on this version of Haley. A failed answer falls back for that answer only, and the
     *  next start tries again; an update clears the count. */
    static boolean tunedSafe(Context c) {
        SharedPreferences p = prefs(c);
        long version;
        try { version = c.getPackageManager().getPackageInfo(c.getPackageName(), 0).lastUpdateTime; } catch (Exception e) { version = 0; }
        if (p.getLong("tunedInstall", 0) != version) p.edit().putLong("tunedInstall", version).putInt("tunedDeaths", 0).commit();
        // Deaths counted before exit reasons were read may be the phone's own kills: cleared once.
        if (!p.getBoolean("tunedReasonsRead", false)) p.edit().putBoolean("tunedReasonsRead", true).putInt("tunedDeaths", 0).commit();
        // The mark holds the process that set it: another answer still running in this same process
        // is not a death (Dec 14: overlapping answers counted one by mistake).
        int mark = p.getInt("tunedTryingPid", 0);
        int how = mark != 0 && mark != android.os.Process.myPid() ? howDied(c, mark) : DIED_OUTSIDE;
        if (how == DIED_LOW_MEMORY && !p.getBoolean("tunedLowMemoryOnce", false)) {
            // Android ran out of memory while she loaded or answered: one such kill passes (something
            // else may have filled the phone); a second in a row on this window steps it down.
            p.edit().putInt("tunedTryingPid", 0).putBoolean("tunedLowMemoryOnce", true).commit();
            HaleyDiagnostics.line("chat larger window: low memory ended the app inside it once; tried again");
        } else if (how == DIED_LOW_MEMORY) {
            p.edit().putInt("tunedTryingPid", 0).putInt("tunedDeaths", 2).putLong("tunedDiedAt", System.currentTimeMillis()).commit();
            HaleyDiagnostics.line("chat larger window: low memory ended the app inside it twice in a row");
        } else if (mark != 0 && mark != android.os.Process.myPid() && how == DIED_OUTSIDE) {
            // The phone ended it (its memory guard, a swipe, an update): not the window's fault.
            p.edit().putInt("tunedTryingPid", 0).commit();
            HaleyDiagnostics.line("chat larger window: the app was ended from outside inside it; not counted");
        } else if (mark != 0 && mark != android.os.Process.myPid()) {
            int deaths = p.getInt("tunedDeaths", 0) + 1;
            p.edit().putInt("tunedTryingPid", 0).putInt("tunedDeaths", deaths).putLong("tunedDiedAt", System.currentTimeMillis()).commit();
            HaleyDiagnostics.line("chat larger window: the app stopped inside it (" + deaths + " in a row)");
        }
        // Any death counts (a swipe away or a low-memory kill too), so the larger window is tried
        // again a day later rather than given up for good.
        boolean safe = p.getInt("tunedDeaths", 0) < 2 || System.currentTimeMillis() - p.getLong("tunedDiedAt", 0) > 24L * 3600_000L;
        if (!safe) fallback = "the app stopped twice while using the larger window, so I answer with 1024 tokens and try the larger one again tomorrow";
        return safe;
    }

    /**
     * Whether the process that held the mark died of the engine itself: a crash, native or not, as
     * Android recorded its exit. A kill by the phone (its memory guard's SIGKILL, low memory, a swipe
     * away) is not the larger window failing (the RedMagic guard killed the model process nine times
     * on Dec 30). No record: not counted.
     */
    static final int DIED_OUTSIDE = 0, DIED_CRASH = 1, DIED_LOW_MEMORY = 2;
    static int howDied(Context c, int pid) {
        if (android.os.Build.VERSION.SDK_INT < 30) return DIED_CRASH; // no record there: the old rule
        try {
            ActivityManager am = c.getSystemService(ActivityManager.class);
            for (android.app.ApplicationExitInfo e : am.getHistoricalProcessExitReasons(c.getPackageName(), pid, 1)) {
                if (e.getPid() != pid) continue;
                return died(e.getReason());
            }
        } catch (RuntimeException unreadable) { }
        return DIED_OUTSIDE;
    }
    /** Android's low-memory kill can be the larger window's own doing on a smaller phone; the guard's
     *  SIGKILL (REASON_SIGNALED / OTHER), a swipe or an update never is. */
    static int died(int reason) {
        if (crashed(reason)) return DIED_CRASH;
        return reason == android.app.ApplicationExitInfo.REASON_LOW_MEMORY ? DIED_LOW_MEMORY : DIED_OUTSIDE;
    }
    static boolean crashed(int reason) {
        return reason == android.app.ApplicationExitInfo.REASON_CRASH
            || reason == android.app.ApplicationExitInfo.REASON_CRASH_NATIVE
            || reason == android.app.ApplicationExitInfo.REASON_ANR;
    }

    static void trying(Context c, boolean on) {
        SharedPreferences.Editor e = prefs(c).edit().putInt("tunedTryingPid", on ? android.os.Process.myPid() : 0);
        if (!on) e.putInt("tunedDeaths", 0).putBoolean("tunedLowMemoryOnce", false); // it worked: the count starts over
        e.commit();
    }

    static int largestContext(Context c) {
        ActivityManager.MemoryInfo m = new ActivityManager.MemoryInfo();
        c.getSystemService(ActivityManager.class).getMemoryInfo(m);
        long gb = m.totalMem >> 30;
        return gb >= 11 ? 8192 : gb >= 7 ? 4096 : gb >= 4 ? 2048 : 1024;
    }
    static int temperature(Context c) { return prefs(c).getInt("temperatureTenths", 0); }
    static void contextTokens(Context c, int value) {
        if (value != 1024 && value != 2048 && value != 4096 && value != 8192 || value > largestContext(c)) throw new IllegalArgumentException();
        prefs(c).edit().putInt("contextTokens", value).apply();
    }
    static void temperature(Context c, int value) {
        if (value < 0 || value > 10) throw new IllegalArgumentException();
        prefs(c).edit().putInt("temperatureTenths", value).apply();
    }

    static int cores(Context c) { return prefs(c).getInt(CORES, 0); }

    /** 0: she uses the phone's fast cores. */
    static void setCores(Context c, int cores) {
        int most = Runtime.getRuntime().availableProcessors();
        prefs(c).edit().putInt(CORES, cores <= 0 ? 0 : Math.max(1, Math.min(most, cores))).apply();
    }

    static int threads(Context c) {
        int most = Runtime.getRuntime().availableProcessors(), own = cores(c);
        return own > 0 ? Math.min(own, most) : Math.min(most, LocalChat.fastCores());
    }

    /**
     * Threads for a stretch written while her voice is saying the part before it. The model's
     * threads wait for each other at every step, so one of them sharing a core with the voice holds
     * all of them back; the voice's own share of the cores (LocalVoice.kokoroThreads: half the
     * cores, two to four) is left to it. At least two stay with the model.
     */
    static int whileSpeaking(Context c, int threads) {
        int cores = Runtime.getRuntime().availableProcessors();
        int voice = Math.max(2, Math.min(4, cores / 2));
        return Math.max(2, Math.min(threads, cores - voice));
    }

    /**
     * Threads for the first stretch of a spoken answer: her own process is busy then too (the card,
     * listening, the voice getting ready), and the engine's threads wait for each other, so one core
     * taken left all of them crawling: 2 tokens a second on all 8 cores, RedMagic Dec 31. Two cores
     * stay free.
     */
    static int beforeSpeaking(Context c, int threads) {
        int cores = Runtime.getRuntime().availableProcessors();
        return Math.max(2, Math.min(threads, cores - 2));
    }

    /** One finished answer: stats as LocalChat gets them. */
    static void ran(boolean chip, long[] stats) {
        if (stats[8] < 8 || stats[5] <= 0) return; // a word or two says nothing about speed
        Map<String, Object> m = new HashMap<>();
        m.put("write", stats[8] * 1_000_000.0 / stats[5]);
        if (stats[7] > 0 && stats[4] > 0) m.put("read", stats[7] * 1_000_000.0 / stats[4]);
        m.put("chip", chip);
        m.put("threads", (int) stats[9]);
        last = m;
    }

    /** Off the main thread. */
    static Map<String, Object> status(Context c) {
        Map<String, Object> m = new HashMap<>(last);
        int most = Runtime.getRuntime().availableProcessors();
        boolean tunable = LocalChat.hasTuning();
        m.put("tunable", tunable);
        if (!tunable) most = Math.min(4, most);
        m.put("context", contextTokens(c));
        m.put("largest", largestContext(c));
        if (!tunable) fallback = "this build's offline engine has only the 1024 token window";
        else tunedSafe(c);
        m.put("fallback", fallback);
        m.put("temperature", temperature(c));
        m.put("cores", cores(c));
        m.put("most", most);
        m.put("usual", Math.min(most, LocalChat.fastCores()));
        m.put("processorOnly", processorOnly(c));
        m.put("working", LocalChat.slotBusy());
        ActivityManager.MemoryInfo free = new ActivityManager.MemoryInfo();
        c.getSystemService(ActivityManager.class).getMemoryInfo(free);
        m.put("free", free.availMem);
        m.put("own", Debug.getPss() * 1024L);
        Intent battery = c.getApplicationContext().registerReceiver(null, new IntentFilter(Intent.ACTION_BATTERY_CHANGED));
        int warm = battery == null ? 0 : battery.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, 0);
        if (warm > 0) m.put("warm", warm / 10.0);
        if (Build.VERSION.SDK_INT >= 29) {
            PowerManager power = c.getSystemService(PowerManager.class);
            m.put("slowed", power != null && power.getCurrentThermalStatus() >= PowerManager.THERMAL_STATUS_MODERATE);
        }
        return m;
    }
}
