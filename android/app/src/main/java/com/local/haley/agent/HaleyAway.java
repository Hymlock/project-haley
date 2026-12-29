package com.local.haley.agent;

import android.app.AlarmManager;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.ServiceInfo;
import android.media.AudioManager;
import android.os.Build;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.PowerManager;
import android.os.SystemClock;

import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.atomic.AtomicLong;
import java.util.function.Consumer;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;

/**
 * What goes on with Haley's screen closed (owner, Dec 13): the reminders the owner turned on, and
 * requests from the paired Telegram chat. Both off until turned on, and both follow the saved
 * switches however those were changed: her settings, her voice, the card or an undo.
 *
 * <p>Reminders: an alarm every few minutes asks the card's engine whether something is due. Phone in
 * use: her card says it and takes the answer. Locked, in a call or on Do Not Disturb: a notice, which
 * names nothing private while the phone is locked.
 *
 * <p>Files from the owner's computer: this service keeps the engine that takes them.
 *
 * <p>Telegram: one engine asks Telegram at a time, her screen's while there is one, else the card's.
 * This service, under her one notice, keeps that engine alive.
 */
public final class HaleyAway extends Service {
    static final long EVERY_MS = 10 * 60_000L, SOON_MS = 2 * 60_000L;
    private static final String CHANNEL = "haley_reminders", TOLD = "com.local.haley.REMINDER_TICK";
    private static final int NOTE = 7316;
    private static final Handler MAIN = new Handler(Looper.getMainLooper());
    private static volatile HaleyAway current;
    private static boolean screenAlive;
    private static MethodChannel card;
    private static SharedPreferences saved;
    private static final AtomicLong REMINDER_EPOCH = new AtomicLong();
    private static final HaleyReminderClaims CLAIMS = new HaleyReminderClaims();

    private static SharedPreferences deliveries(Context app) {
        return app.getSharedPreferences("haley_reminder_delivery", MODE_PRIVATE);
    }

    private static long claim(Context app) {
        SharedPreferences p = deliveries(app);
        return CLAIMS.begin(SystemClock.elapsedRealtime(), System.currentTimeMillis(),
                p.getLong("reserved_at", 0L), at -> p.edit().putLong("reserved_at", at).commit());
    }

    private static boolean finishClaim(Context app, long ticket, boolean attempted) {
        return CLAIMS.finish(ticket, attempted,
                at -> deliveries(app).edit().putLong("reserved_at", at).commit());
    }

    /** Where a reminder goes. Pure, kept apart for the host check. */
    enum Way { SAY, NOTICE, LATER }
    static Way way(boolean locked, boolean screenOn, boolean talking, boolean call, boolean quiet) {
        if (talking) return Way.LATER; // never over a conversation with her
        return locked || !screenOn || call || quiet ? Way.NOTICE : Way.SAY;
    }

    private static boolean on(String key) { return saved != null && saved.getBoolean("flutter." + key, false); }
    private static boolean reminders(Context c) { return on("jarvis_auto_speak_enabled") && HaleyBackgroundWakeService.backgroundTools(c); }
    private static boolean remote(Context c) {
        return on("telegram_enabled") && on("haley_online_allowed") && HaleyBackgroundWakeService.backgroundTools(c);
    }
    /** The card's engine is needed for Telegram, and is not freed. */
    static boolean holdsEngine() { return current != null && (!screenAlive || receiver != null && receiver == card); }
    static Service service() { return current; }

    /** The engine taking files from the owner's computer (HaleyFileDrop), and how many have come. */
    private static MethodChannel receiver;
    private static int received;
    /** The file on its way now, in words; null between files. */
    private static String coming;
    private static final String STOP_RECEIVING = "com.local.haley.STOP_RECEIVING";
    static String receiving() {
        return receiver == null ? null : coming != null ? coming : received == 0 ? "Ready for files from your computer" : received == 1 ? "1 file received" : received + " files received";
    }
    static PendingIntent stopReceiving(Context c) {
        return PendingIntent.getService(c, 6, new Intent(c, HaleyAway.class).setAction(STOP_RECEIVING), PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
    }
    private static boolean wanted(Context c) { return remote(c) || receiver != null; }

    private static SharedPreferences.OnSharedPreferenceChangeListener watch; // held here: Android keeps only a weak one

    /** From every way Haley starts. Cheap to call again. */
    public static void follow(Context c) {
        Context app = c.getApplicationContext();
        if (watch == null) {
            saved = app.getSharedPreferences("FlutterSharedPreferences", MODE_PRIVATE);
            watch = (p, key) -> {
                if (key == null || key.equals("flutter.jarvis_auto_speak_enabled") || key.startsWith("flutter.proactive_")) {
                    REMINDER_EPOCH.incrementAndGet();
                }
                if (key == null || key.equals("flutter.jarvis_auto_speak_enabled") || key.equals("flutter.telegram_enabled")
                        || key.equals("flutter.haley_online_allowed")) MAIN.post(() -> match(app));
            };
            saved.registerOnSharedPreferenceChangeListener(watch);
        }
        match(app);
    }

    private static void match(Context app) {
        if (reminders(app)) next(app, EVERY_MS);
        else app.getSystemService(AlarmManager.class).cancel(tick(app));
        if (wanted(app) && current == null) {
            try { app.startForegroundService(new Intent(app, HaleyAway.class)); }
            catch (RuntimeException notNow) { } // tried again at the next start of hers
        } else if (!wanted(app) && current != null) current.end();
        if (card != null) card.invokeMethod("look", null);
    }

    public static void register(Context context, BinaryMessenger messenger, boolean isScreen) {
        Context app = context.getApplicationContext();
        MethodChannel channel = new MethodChannel(messenger, "haley/away");
        if (isScreen) screenAlive = true; else card = channel;
        channel.setMethodCallHandler((call, result) -> {
            switch (call.method) {
                // Two engines asking Telegram at once are both refused: her screen's goes first.
                case "mayPoll" -> result.success(isScreen || !screenAlive && current != null);
                case "unlocked" -> result.success(!locked(app));
                case "claimReminder" -> {
                    // Foreground reminders do not require the separate background-tools opt-in.
                    if (!isScreen || !HaleyFront.ownScreenInFront()
                            || !on("jarvis_auto_speak_enabled") || wayNow(app) != Way.SAY) {
                        result.success(0L);
                        return;
                    }
                    result.success(claim(app));
                }
                case "finishReminder" -> {
                    Object exact = call.argument("ticket");
                    Object attempted = call.argument("attempted");
                    result.success(isScreen && exact instanceof Number n && attempted instanceof Boolean a
                            && finishClaim(app, n.longValue(), a));
                }
                case "receiving" -> {
                    Number files = call.argument("files"); // null: no longer receiving
                    if (files == null && receiver != null && receiver != channel) { result.success(null); return; } // the other one took over
                    receiver = files == null ? null : channel;
                    received = files == null ? 0 : files.intValue();
                    coming = files == null ? null : call.argument("now");
                    match(app);
                    HaleySentry.keepNotice();
                    result.success(null);
                }
                // Her screen and the card each have an engine: only one receives, and either can stop it.
                case "stopReceiving" -> {
                    if (receiver == null || receiver == channel) { result.success(false); return; }
                    receiver.invokeMethod("stopReceiving", null, new MethodChannel.Result() {
                        @Override public void success(Object done) { result.success(true); }
                        @Override public void error(String code, String message, Object details) { result.success(false); }
                        @Override public void notImplemented() { result.success(false); }
                    });
                }
                default -> result.notImplemented();
            }
        });
        follow(app);
    }

    /** Her screen's engine ended: the card's takes Telegram over. */
    public static void screenGone() {
        screenAlive = false;
        if (receiver != card) receiver = null; // it went with her screen
        if (current != null) match(current);
        HaleyAway s = current;
        if (s != null) { HaleyHeadless.start(s); if (card != null) card.invokeMethod("look", null); }
    }
    /** The card's engine ended. */
    static void cardGone() {
        boolean receiving = receiver != null && receiver == card;
        card = null;
        if (receiving) { receiver = null; MAIN.post(() -> { if (current != null) match(current); }); }
    }

    // ------------------------------------------------------------- Telegram's service

    @Override public IBinder onBind(Intent i) { return null; }

    // Android may start this again by itself, with no intent at all.
    @Override public int onStartCommand(Intent intent, int flags, int id) {
        current = this; // the shared notice says so from its first showing
        Notification note = HaleySentry.notice(this);
        if (Build.VERSION.SDK_INT >= 34) startForeground(HaleyBackgroundWakeService.NOTICE, note, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE);
        else startForeground(HaleyBackgroundWakeService.NOTICE, note);
        if (intent != null && STOP_RECEIVING.equals(intent.getAction()) && receiver != null) receiver.invokeMethod("stopReceiving", null);
        follow(this);
        if (!wanted(this)) { end(); return START_NOT_STICKY; }
        if (!screenAlive) HaleyHeadless.start(this);
        return START_STICKY;
    }

    private void end() {
        if (current != this) return;
        current = null;
        stopForeground(STOP_FOREGROUND_REMOVE);
        stopSelf();
        HaleySentry.keepNotice();
        if (!HaleyBackgroundWakeService.busy()) HaleyHeadless.stopWhenIdle();
    }

    @Override public void onDestroy() { end(); super.onDestroy(); }

    // ------------------------------------------------------------- reminders

    private static PendingIntent tick(Context app) {
        return PendingIntent.getBroadcast(app, 1, new Intent(app, Tick.class).setAction(TOLD), PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
    }
    private static void next(Context app, long in) {
        app.getSystemService(AlarmManager.class).setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, SystemClock.elapsedRealtime() + in, tick(app));
    }

    /** The alarm, and the phone having started or Haley having been updated. */
    public static final class Tick extends BroadcastReceiver {
        @Override public void onReceive(Context c, Intent i) {
            Context app = c.getApplicationContext();
            follow(app);
            if (!TOLD.equals(i.getAction()) || !reminders(app)) return;
            PendingResult held = goAsync();
            PowerManager.WakeLock awake = app.getSystemService(PowerManager.class).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "haley:reminders");
            awake.acquire(25_000);
            boolean[] over = {false};
            Runnable done = () -> { if (!over[0]) { over[0] = true; if (awake.isHeld()) awake.release(); held.finish(); } };
            MAIN.postDelayed(done, 9_000); // Android allows a receiver about ten seconds
            try { look(app, done); } catch (RuntimeException failed) { done.run(); }
        }
    }

    private static boolean locked(Context c) {
        android.app.KeyguardManager k = c.getSystemService(android.app.KeyguardManager.class);
        return k == null || k.isKeyguardLocked() || k.isDeviceLocked();
    }

    private static Way wayNow(Context app) {
        int quiet = app.getSystemService(NotificationManager.class).getCurrentInterruptionFilter();
        return way(locked(app), app.getSystemService(PowerManager.class).isInteractive(),
                HaleyAssistantSessionService.windowUp() || HaleyMicLease.busy(),
                app.getSystemService(AudioManager.class).getMode() != AudioManager.MODE_NORMAL,
                quiet != NotificationManager.INTERRUPTION_FILTER_ALL && quiet != NotificationManager.INTERRUPTION_FILTER_UNKNOWN);
    }

    private static void look(Context app, Runnable done) {
        if (HaleyFront.ownScreenInFront()) { done.run(); return; } // her screen says its own
        Way way = wayNow(app);
        if (way == Way.LATER) { next(app, SOON_MS); done.run(); return; }
        final long requestedEpoch = REMINDER_EPOCH.get();
        final long expires = SystemClock.elapsedRealtime() + 8_000L;
        boolean fresh = !HaleyHeadless.ready();
        HaleyHeadless.start(app);
        HaleyHeadless.remind(Map.of("locked", locked(app), "say", way == Way.SAY), 40, due -> {
            try {
                if (due != null) tell(app, way, due, requestedEpoch, expires);
            } catch (RuntimeException failed) {
                if (reminders(app)) next(app, EVERY_MS);
            }
            // Started only for this: freed again, unless something else has come to use it.
            if (fresh) MAIN.postDelayed(() -> {
                if (!HaleyBackgroundWakeService.busy() && !HaleyAssistantSessionService.windowUp()) HaleyHeadless.stopWhenIdle();
            }, 90_000);
            done.run();
        });
    }

    private static void tell(Context app, Way way, Map<?, ?> due, long requestedEpoch, long expires) {
        if (!reminders(app) || HaleyFront.ownScreenInFront()) return;
        if (requestedEpoch != REMINDER_EPOCH.get() || SystemClock.elapsedRealtime() >= expires) {
            next(app, SOON_MS);
            return;
        }
        Way now = wayNow(app);
        // Recheck the route and physical lock after the data arrives.
        if (now == Way.LATER || (locked(app) && !Boolean.TRUE.equals(due.get("locked")))) {
            next(app, SOON_MS);
            return;
        }
        final long exact = claim(app);
        if (exact == 0) return;
        boolean attempted = false;
        try {
            if (!reminders(app) || HaleyFront.ownScreenInFront()
                    || requestedEpoch != REMINDER_EPOCH.get() || SystemClock.elapsedRealtime() >= expires) return;
            now = wayNow(app);
            if (now == Way.LATER || (locked(app) && !Boolean.TRUE.equals(due.get("locked")))) return;
            if (way == Way.SAY && now == Way.SAY && due.get("spoken") instanceof String spoken
                    && due.get("receipt") instanceof String receipt) {
                Map<String, Object> news = new HashMap<>();
                news.put("reminder", true);
                news.put("privateRead", true);
                news.put("spoken", spoken);
                HaleyHeadless.showNext(news);
                attempted = true;
                if (HaleyAssistantService.showResultSession(app)) {
                    HaleyHeadless.reminded(due.get("id"), !locked(app) && reminders(app)
                            && requestedEpoch == REMINDER_EPOCH.get() ? receipt : null);
                    return;
                }
                HaleyHeadless.takeToShow();
                attempted = false; // the session did not open; the passive notice may still be delivered
            }
            NotificationManager nm = app.getSystemService(NotificationManager.class);
            nm.createNotificationChannel(new NotificationChannel(CHANNEL, "Haley reminders", NotificationManager.IMPORTANCE_HIGH));
            NotificationChannel remindersChannel = nm.getNotificationChannel(CHANNEL);
            if (!nm.areNotificationsEnabled() || remindersChannel == null
                    || remindersChannel.getImportance() == NotificationManager.IMPORTANCE_NONE) return;
            Intent haley = HaleyScreen.intent(app);
            String words = String.valueOf(due.get("notice"));
            attempted = true;
            nm.notify(NOTE, new Notification.Builder(app, CHANNEL)
                    .setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
                    .setContentTitle("Haley").setContentText(words).setStyle(new Notification.BigTextStyle().bigText(words))
                    .setContentIntent(haley == null ? null : PendingIntent.getActivity(app, 5, haley, PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT))
                    .setVisibility(Notification.VISIBILITY_PRIVATE)
                    .setPublicVersion(new Notification.Builder(app, CHANNEL).setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
                            .setContentTitle("Haley").setContentText("A reminder from Haley").build())
                    .setAutoCancel(true).build());
            HaleyHeadless.reminded(due.get("id"), null);
        } finally {
            finishClaim(app, exact, attempted);
        }
    }
}
