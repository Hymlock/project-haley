package com.local.haley.agent;

import android.content.Context;
import android.content.SharedPreferences;
import android.os.Build;

/**
 * Where each model engine runs on this phone: the graphics chip or the processor.
 *
 * Nothing here is shown to the owner. Each engine asks {@link #gpu} before a job and tells
 * {@link #ran} afterwards how long the job took and whether it worked. From that:
 * <ul>
 * <li>an engine with a graphics build starts on the graphics chip;</li>
 * <li>a failure there moves it to the processor at once (the caller repeats the job there), and
 *     it rests there for a day, then the chip is tried again ({@link HaleyChipRest});</li>
 * <li>a job cut off because the phone ended Haley says nothing about the chip: only an engine that
 *     crashed counts;</li>
 * <li>both ways are timed per unit of work (a step, a second of sound, a token), in real use and
 *     in the quiet check ({@link #due}), and the faster one is kept;</li>
 * <li>the choice is forgotten when the app version, the Android build or the model file changes,
 *     so an update is measured again.</li>
 * </ul>
 * The engines that are their own libraries (chat, pictures, sounds, songs) have no ready-made
 * selector to reuse; the ONNX engines use ONNX Runtime's own provider fallback and only report
 * their timings here.
 */
public final class HaleyAccel {
    private HaleyAccel() {}

    public static final String GPU = "gpu", CPU = "cpu";
    private static final String PREFS = "haley_accel";
    /** The other way must be this much faster before the choice moves (timings wobble with heat). */
    private static final double MARGIN = 0.85;

    private static SharedPreferences prefs(Context c) {
        return c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }

    /** Changes when the app, Android or the model file does: old measurements then count for nothing. */
    private static String stamp(Context c, long modelBytes) {
        long version = 0;
        try {
            version = c.getPackageManager().getPackageInfo(c.getPackageName(), 0).getLongVersionCode();
        } catch (android.content.pm.PackageManager.NameNotFoundException | RuntimeException ignored) { }
        return version + "|" + Build.FINGERPRINT + "|" + modelBytes;
    }

    private static void fresh(Context c, String engine, long modelBytes) {
        SharedPreferences p = prefs(c);
        // Drop stale picture fallback decisions recorded before model slots covered warm/hearing.
        String now = stamp(c, modelBytes) + (engine.startsWith("picture-") ? "|slot-v1" : "");
        if (now.equals(p.getString(engine + ".stamp", null))) return;
        p.edit().putString(engine + ".stamp", now).remove(engine + ".gpu.ms").remove(engine + ".cpu.ms")
                .remove(engine + ".gpu.failed").remove(engine + ".checked").remove(engine + ".gpu.open")
                .remove(engine + ".gpu.faults").remove(engine + ".gpu.fault.at").apply();
    }

    /** The graphics chip is rested after a failure or two crashes there, for a day. */
    private static boolean resting(Context c, String engine) {
        SharedPreferences p = prefs(c);
        int open = p.getInt(engine + ".gpu.open", 0);
        // Marks left by a Haley that is no longer running: how did she end? (A job of this run is simply under way.)
        if (open > 0 && p.getInt(engine + ".gpu.pid", 0) != android.os.Process.myPid()) {
            boolean crashed = crashed(c, p.getInt(engine + ".gpu.pid", 0), p.getLong(engine + ".gpu.began", 0));
            SharedPreferences.Editor e = p.edit().putInt(engine + ".gpu.open", 0);
            if (crashed) e.putInt(engine + ".gpu.faults", p.getInt(engine + ".gpu.faults", 0) + 1)
                    .putLong(engine + ".gpu.fault.at", System.currentTimeMillis());
            e.commit();
            try {
                HaleyDiagnostics.init(c);
                HaleyDiagnostics.line("accel " + engine + " cut off on gpu, counted=" + crashed);
            } catch (RuntimeException ignored) { }
        }
        return HaleyChipRest.resting(p.getBoolean(engine + ".gpu.failed", false), p.getInt(engine + ".gpu.faults", 0),
                p.getLong(engine + ".gpu.fault.at", 0), System.currentTimeMillis());
    }

    /** Android's own record of how that run of Haley ended. Unknown (before Android 11, or no record) is not a crash. */
    private static boolean crashed(Context c, int pid, long since) {
        if (pid == 0 || Build.VERSION.SDK_INT < 30) return false;
        try {
            android.app.ActivityManager am = c.getSystemService(android.app.ActivityManager.class);
            if (am == null) return false;
            for (android.app.ApplicationExitInfo x : am.getHistoricalProcessExitReasons(c.getPackageName(), pid, 0))
                if (x.getTimestamp() >= since) return HaleyChipRest.engineCrash(x.getReason(), x.getStatus());
        } catch (RuntimeException unreadable) { }
        return false;
    }

    /** The owner picked this engine's model again by hand: it gets the graphics chip back now. */
    public static void forgive(Context c, String engine) {
        prefs(c).edit().remove(engine + ".gpu.failed").remove(engine + ".gpu.faults").remove(engine + ".gpu.fault.at")
                .remove(engine + ".gpu.open").apply();
    }

    /** Something the owner is told once: true the first time, until {@link #untell}. */
    static boolean tell(Context c, String what) {
        if (prefs(c).getBoolean(what + ".told", false)) return false;
        prefs(c).edit().putBoolean(what + ".told", true).apply();
        return true;
    }

    static void untell(Context c, String what) {
        if (prefs(c).getBoolean(what + ".told", false)) prefs(c).edit().remove(what + ".told").apply();
    }

    /**
     * True when the engine should use the graphics chip for this job. [modelBytes] identifies the
     * model (its size); pass 0 when the engine has one fixed model.
     */
    public static boolean gpu(Context c, String engine, long modelBytes) {
        return gpu(c, engine, modelBytes, true, false);
    }

    /**
     * [gpuFirst]: which way an engine with no measurements starts (what the same engine did on
     * the phone it was measured on). [tryOther]: for a job of a few seconds, the way not yet
     * timed gets one job so the two can be compared; a job of minutes is never spent on that
     * (its other timing arrives when the job runs off screen, which is always the processor).
     */
    public static boolean gpu(Context c, String engine, long modelBytes, boolean gpuFirst, boolean tryOther) {
        fresh(c, engine, modelBytes);
        SharedPreferences p = prefs(c);
        if (resting(c, engine)) return false;
        float g = p.getFloat(engine + ".gpu.ms", 0f), cpu = p.getFloat(engine + ".cpu.ms", 0f);
        if (g <= 0 && cpu <= 0) return gpuFirst;
        if (g <= 0) return tryOther || gpuFirst;
        if (cpu <= 0) return !tryOther && gpuFirst;
        // Both measured: the faster one; the one in use must lose by a margin before it moves.
        return gpuFirst ? !(cpu < g * MARGIN) : g < cpu * MARGIN;
    }

    /**
     * Right before a job that {@link #gpu} placed on the graphics chip. Written to disk at once,
     * so a job that ends the process is still counted; {@link #ran} or {@link #stopped} clears it.
     */
    public static void starting(Context c, String engine, long modelBytes) {
        fresh(c, engine, modelBytes);
        prefs(c).edit().putInt(engine + ".gpu.open", 1).putInt(engine + ".gpu.pid", android.os.Process.myPid())
                .putLong(engine + ".gpu.began", System.currentTimeMillis()).commit();
    }

    /** The owner stopped the job: it says nothing about either way. */
    public static void stopped(Context c, String engine, boolean onGpu) {
        if (!onGpu) return;
        prefs(c).edit().putInt(engine + ".gpu.open", 0).apply();
    }

    /**
     * After a job: which way it ran, how long one unit of work took, and whether it worked.
     * A failure on the graphics chip is remembered; the caller repeats the job on the processor.
     */
    public static void ran(Context c, String engine, long modelBytes, boolean onGpu, double msPerUnit, boolean ok) {
        fresh(c, engine, modelBytes);
        SharedPreferences p = prefs(c);
        String way = onGpu ? GPU : CPU;
        SharedPreferences.Editor e = p.edit();
        if (onGpu) e.putInt(engine + ".gpu.open", 0);
        if (!ok) {
            if (onGpu) e.putBoolean(engine + ".gpu.failed", true).putLong(engine + ".gpu.fault.at", System.currentTimeMillis());
        } else if (msPerUnit > 0) {
            if (onGpu) e.remove(engine + ".gpu.failed").remove(engine + ".gpu.faults").remove(engine + ".gpu.fault.at");
            // A moving average: one hot or busy run does not flip the choice.
            float before = p.getFloat(engine + "." + way + ".ms", 0f);
            e.putFloat(engine + "." + way + ".ms", before <= 0 ? (float) msPerUnit : (float) (before * 0.7 + msPerUnit * 0.3));
        }
        e.apply();
        try {
            HaleyDiagnostics.init(c);
            HaleyDiagnostics.line("accel " + engine + " on=" + way + " msPerUnit=" + Math.round(msPerUnit) + " ok=" + ok
                    + " next=" + (gpu(c, engine, modelBytes) ? GPU : CPU));
        } catch (RuntimeException ignored) { }
    }

    /**
     * True when the way not in use has never been timed since the last change: the quiet check
     * (idle, charging, cool) may then run one small job that way. Marks it as checked.
     */
    public static boolean due(Context c, String engine, long modelBytes) {
        fresh(c, engine, modelBytes);
        SharedPreferences p = prefs(c);
        if (p.getBoolean(engine + ".checked", false) || resting(c, engine)) return false;
        boolean both = p.getFloat(engine + ".gpu.ms", 0f) > 0 && p.getFloat(engine + ".cpu.ms", 0f) > 0;
        if (both) return false;
        p.edit().putBoolean(engine + ".checked", true).apply();
        return true;
    }

    /** For the diagnostics page and the speed report: "engine gpu=..ms cpu=..ms using=..". */
    public static String describe(Context c, String engine, long modelBytes) {
        SharedPreferences p = prefs(c);
        return engine + " gpu=" + Math.round(p.getFloat(engine + ".gpu.ms", 0f)) + "ms cpu="
                + Math.round(p.getFloat(engine + ".cpu.ms", 0f)) + "ms failed=" + p.getBoolean(engine + ".gpu.failed", false)
                + " using=" + (gpu(c, engine, modelBytes) ? GPU : CPU);
    }
}
