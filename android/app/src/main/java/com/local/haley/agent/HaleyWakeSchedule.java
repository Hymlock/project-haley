package com.local.haley.agent;

import android.app.KeyguardManager;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.media.AudioManager;
import android.os.BatteryManager;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.PowerManager;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * Runs wake learning's training for the active word ("Haley" or a custom word: its starter
 * clips, its head, the held-out check) from the wake service, only in real downtime
 * (HaleyWakeDowntime; WAKE-LOOP-DESIGN "When it trains"). The wake service starts and stops it.
 * It looks a minute after the screen goes off or the charger is plugged in, and every 20
 * minutes while wake is on. Each look is one pass of HaleyWakeWiring.runOnce on its own
 * low-priority thread. That pass stops at once (saving where it was) when the screen comes on,
 * a wake or a reply needs the phone, a job starts or the model slot is taken. Nothing here
 * touches wake: a failure is noted (without words) and dropped. CPU only.
 */
final class HaleyWakeSchedule {
    static final long AFTER_MS = 60_000L, EVERY_MS = 20 * 60_000L;
    /** A wake this recent means the owner may still be talking to her. */
    static final long WAKE_QUIET_MS = 120_000L;

    private static final ExecutorService worker = Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "haley-wake-training");
        t.setPriority(Thread.MIN_PRIORITY);
        return t;
    });
    private static Context app;
    private static Handler main;
    private static BroadcastReceiver receiver;
    private static volatile boolean running;
    private static final Runnable look = HaleyWakeSchedule::look;

    private HaleyWakeSchedule() { }

    /** The wake service started listening. */
    static synchronized void start(Context c) {
        if (receiver != null) return;
        try {
            app = c.getApplicationContext();
            main = new Handler(Looper.getMainLooper());
            receiver = new BroadcastReceiver() {
                @Override public void onReceive(Context context, Intent intent) { soon(AFTER_MS); }
            };
            IntentFilter filter = new IntentFilter(Intent.ACTION_SCREEN_OFF);
            filter.addAction(Intent.ACTION_POWER_CONNECTED);
            filter.addAction(Intent.ACTION_BATTERY_OKAY);
            if (Build.VERSION.SDK_INT >= 33) app.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED);
            else app.registerReceiver(receiver, filter);
            soon(AFTER_MS);
        } catch (RuntimeException failed) {
            receiver = null;
        }
    }

    /** The wake service ended. A pass in flight stops at its next check (the screen or the service). */
    static synchronized void stop(Context c) {
        if (receiver == null) return;
        try { app.unregisterReceiver(receiver); } catch (RuntimeException alreadyGone) { /* nothing to undo */ }
        receiver = null;
        if (main != null) main.removeCallbacks(look);
    }

    private static synchronized void soon(long delay) {
        if (main == null || receiver == null) return;
        main.removeCallbacks(look);
        main.postDelayed(look, delay);
    }

    private static void look() {
        soon(EVERY_MS);
        final Context c = app;
        if (c == null || running || blocked(c)) return;
        running = true;
        try {
            worker.execute(() -> {
                try {
                    String outcome = pass(c);
                    HaleyDiagnostics.init(c);
                    HaleyDiagnostics.line("wake training: " + outcome);
                } catch (RuntimeException | LinkageError | OutOfMemoryError failed) {
                    HaleyDiagnostics.init(c);
                    HaleyDiagnostics.line("wake training failed: " + failed.getClass().getSimpleName());
                } finally {
                    running = false;
                }
            });
        } catch (RuntimeException rejected) {
            running = false;
        }
    }

    /** Cheap check on the main thread, so no thread is started while the phone is in use. */
    private static boolean blocked(Context c) {
        HaleyWakeDowntime.Conditions now = conditions(c);
        return now.screenOn || now.inUse || now.panelOpen || now.longJob || now.slotBusy;
    }

    private static String pass(Context c) {
        HaleyWakeLoop loop = HaleyWakeLearning.loop(c);
        String phrase = HaleyWakeLearning.committedPhrase(c);
        HaleyWakeKokoro.Yield yield = () -> needed(c);
        boolean live = receiverLive();
        HaleyWakeDowntime.Gate gate = () -> receiverLive() ? conditions(c)
                : new HaleyWakeDowntime.Conditions(true, true, true, true, true, false, 0);
        if (!live) return "wake off";
        // Follows the committed phrase first (never erases without a confirmed change), then learns for it.
        if (!HaleyWakeLearning.reconcile(c)) return "waiting for word change";
        HaleyWakeWiring.Parts parts = new HaleyWakeWiring.Parts();
        parts.extractor = HaleyWakeParts.extractor(c);
        parts.bundle = HaleyWakeParts.bundle(c);
        parts.kokoro = HaleyWakeParts.kokoro(c);
        parts.checker = HaleyWakeParts.checker(c);
        parts.seal = HaleyWakeClipKey.seal();
        try {
            return HaleyWakeWiring.learnOnce(phrase, loop, parts, gate, yield, System.currentTimeMillis() / 3_600_000L);
        } finally {
            if (parts.extractor != null) parts.extractor.close();
        }
    }

    private static synchronized boolean receiverLive() { return receiver != null; }

    /** A wake or a reply needs the phone now: the screen came on, a wake was just heard, or the model is busy. */
    static boolean needed(Context c) {
        PowerManager power = c.getSystemService(PowerManager.class);
        return (power != null && power.isInteractive()) || HaleyWakeLearning.wokeWithin(WAKE_QUIET_MS)
                || LocalChat.modelBusy();
    }

    /** The phone as HaleyWakeDowntime sees it. */
    static HaleyWakeDowntime.Conditions conditions(Context c) {
        PowerManager power = c.getSystemService(PowerManager.class);
        KeyguardManager guard = c.getSystemService(KeyguardManager.class);
        AudioManager audio = c.getSystemService(AudioManager.class);
        boolean screenOn = power == null || power.isInteractive();
        int mode = audio == null ? AudioManager.MODE_NORMAL : audio.getMode();
        boolean call = mode == AudioManager.MODE_IN_CALL || mode == AudioManager.MODE_IN_COMMUNICATION
                || mode == AudioManager.MODE_RINGTONE;
        boolean unlockedAndOn = screenOn && guard != null && !guard.isKeyguardLocked();
        boolean inUse = call || unlockedAndOn || (audio != null && audio.isMusicActive());
        boolean panel = HaleyWakeLearning.wokeWithin(WAKE_QUIET_MS);
        boolean longJob = HaleyHeadless.longJobRunning();
        boolean slot = LocalChat.modelBusy();
        Intent battery = c.registerReceiver(null, new IntentFilter(Intent.ACTION_BATTERY_CHANGED));
        int level = battery == null ? -1 : battery.getIntExtra(BatteryManager.EXTRA_LEVEL, -1);
        int scale = battery == null ? -1 : battery.getIntExtra(BatteryManager.EXTRA_SCALE, -1);
        int plugged = battery == null ? 0 : battery.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0);
        int percent = level < 0 || scale <= 0 ? 0 : Math.round(100f * level / scale);
        return new HaleyWakeDowntime.Conditions(screenOn, inUse, panel, longJob, slot, plugged != 0, percent);
    }
}
