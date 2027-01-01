package com.local.haley.agent;

import android.Manifest;
import android.app.*;
import android.content.*;
import android.content.pm.PackageManager;
import android.content.pm.ServiceInfo;
import android.media.*;
import android.os.*;
import android.service.voice.VoiceInteractionService;
import java.util.Arrays;
import java.util.UUID;

/**
 * "Haley" from Home or another app. The owner turns it on once with a visible tap; it then
 * stays on (remembered) until the owner turns it off from Settings or the notification's Stop.
 * It listens only while the phone is unlocked with the screen on and nothing else holds the
 * microphone; after each wake it hands the microphone to the conversation and re-arms when the
 * conversation lets go. Screen off or lock pauses listening instead of ending it.
 */
public final class HaleyBackgroundWakeService extends Service {
    public interface Detector extends AutoCloseable {
        boolean accept(float[] pcm);
        /** Start listening for the phrase afresh after a match. */
        default void rearm() { }
        default String sourceLabel() { return ""; }
        @Override void close();
    }
    static final String CHANNEL = "haley_background_wake";
    private static final String STOP = "com.local.haley.STOP_WAKE";
    private static final String PAUSE = "com.local.haley.PAUSE_WAKE", RESUME = "com.local.haley.RESUME_WAKE";
    private static final String SHOW = "com.local.haley.SHOW_WAKE_NOTICE";
    /** "Turn off" in the notification: off until Haley is opened again, never brought back behind the owner's back.
     *  Kept on disk too (review of 0.1.1-dev, finding 6): a restart or Android closing her brought it back. */
    private static volatile boolean offForNow;
    private static boolean offForNow(Context c) {
        if (offForNow) return true;
        try { return offForNow = wakePrivacy(c).getBoolean("off_for_now", false); }
        catch (RuntimeException unreadable) { return true; }
    }
    private static void offForNow(Context c, boolean off) {
        offForNow = off;
        try { wakePrivacy(c).edit().putBoolean("off_for_now", off).commit(); } catch (RuntimeException ignored) { }
    }
    /** Times listening was brought back without Haley's screen, so a broken microphone is not retried forever. */
    private static final long[] comebacks = new long[4];
    private boolean failed;

    private static void log(Context c, String line) {
        try { HaleyDiagnostics.init(c); HaleyDiagnostics.line("wake " + line); } catch (RuntimeException ignored) { }
    }

    /**
     * Brings "Haley" back without Haley's screen. Listening used to start only from her open
     * screen, so whenever it ended in the background (Android closed the app, the detector or the
     * microphone failed) the phrase stayed dead until the owner opened Haley, and a phrase said
     * with Haley open is answered on her screen: the owner only ever met Haley inside the app.
     * The assistant service, which Android keeps running for the chosen assistant, calls this
     * when it comes up, at every unlock, and after listening ends by itself. It never overrides
     * the owner: off in Wake settings or "Turn off" in the notification stays off.
     */
    static boolean startFromAssistant(Context context, String why) {
        Context c = context.getApplicationContext();
        if (offForNow(c)) return false;
        if (ownerWantsOn(c) && paused(c) && !busy()) { pausedNotice(c); return false; }
        if (!HaleyWakeHold.canStartAutomatically(ownerWantsOn(c), paused(c), busy())) return false;
        if (!allowed(c, false)) return false;
        long now = SystemClock.elapsedRealtime();
        synchronized (comebacks) {
            int recent = 0, oldest = 0;
            for (int i = 0; i < comebacks.length; i++) {
                if (comebacks[i] != 0 && now - comebacks[i] < 600_000) recent++;
                if (comebacks[i] < comebacks[oldest]) oldest = i;
            }
            if (recent >= comebacks.length) { log(c, "not restarted (" + why + "): too many restarts in ten minutes"); return false; }
            comebacks[oldest] = now;
        }
        String token = UUID.randomUUID().toString();
        pending = token;
        status = "Starting background wake.";
        try {
            c.startForegroundService(new Intent(c, HaleyBackgroundWakeService.class).putExtra("ownerTap", token));
            log(c, "listening restarted without the app (" + why + ")");
            return true;
        } catch (RuntimeException refused) {
            pending = null;
            status = "Android did not allow background wake to start.";
            log(c, "restart refused by Android (" + why + "): " + refused.getClass().getSimpleName());
            return false;
        }
    }
    /** A manual pause belongs to this device, even if Android removes the service. */
    private static final HaleyWakeHold hold = new HaleyWakeHold();

    private static SharedPreferences wakePrivacy(Context context) {
        return context.getApplicationContext().getSharedPreferences("haley_wake_privacy", MODE_PRIVATE);
    }

    static boolean paused(Context context) {
        if (hold.paused()) return true;
        try {
            return wakePrivacy(context).getBoolean("manual_pause", false);
        } catch (RuntimeException unreadable) {
            return true; // a broken preference cannot switch the microphone on
        }
    }

    static boolean running() {
        HaleyBackgroundWakeService service = current;
        return service != null && !service.stopped;
    }

    private static final String MANUAL_PAUSE = "Wake is paused. Tap Resume or Start listening to listen again.";
    /** True while the wake phrase is really being listened for. */
    /**
     * True only while one of Haley's screens is really in front. The remembered "visible" flag
     * goes stale when Haley is swiped away, and the first wake phrase after that was lost.
     */
    static boolean inFront() {
        android.app.ActivityManager.RunningAppProcessInfo me = new android.app.ActivityManager.RunningAppProcessInfo();
        android.app.ActivityManager.getMyMemoryState(me);
        return me.importance <= android.app.ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND;
    }
    static boolean listening() { return running() && !hold.paused(); }
    /**
     * "Start listening" from the notification or the Quick Settings tile. Resumes a paused wake
     * in place. When wake is fully off it records the owner's choice and returns false: Android
     * starts a microphone service only from a visible screen, so the caller opens Haley.
     */
    static boolean listenAgain(Context c) {
        if (paused(c) && !resume(c)) return false;
        if (running()) return true;
        remember(c, true);
        return false;
    }

    /** Release background wake and invalidate any wake phrase still in transit. */
    static synchronized boolean pause(Context c) {
        hold.pause();
        revocation();
        status = MANUAL_PAUSE;
        refreshNotice();
        try {
            return wakePrivacy(c).edit().putBoolean("manual_pause", true).commit();
        } catch (RuntimeException failure) {
            return false; // the current process is still paused
        }
    }

    /** Only an explicit action can clear a held pause. Starting fresh may still need the app. */
    static synchronized boolean resume(Context c) {
        try {
            if (!wakePrivacy(c).edit().remove("manual_pause").commit()) return false;
        } catch (RuntimeException failure) {
            return false;
        }
        hold.resume();
        status = running() ? "Resuming wake listening." : "Wake is not running yet.";
        refreshNotice();
        return true;
    }

    private static void revocation() {
        WakeConversationPermit.INSTANCE.clear();
        HaleyWakeHandoff.discardAudio();
    }
    static final int NOTICE = 7412;
    private static volatile String pending;
    private static volatile HaleyBackgroundWakeService current;
    private static volatile String status = "Background wake is off.";
    private volatile boolean stopped;
    private boolean registered;
    private Thread worker;
    private static final class WakeSample {
        final Object lease;
        final long ticket;
        volatile long at;
        WakeSample(Object lease, long ticket) { this.lease = lease; this.ticket = ticket; }
    }
    private volatile WakeSample latestWakeSample;

    static String listeningPhase(Context context) {
        final HaleyBackgroundWakeService service = current;
        final WakeSample sample = service == null ? null : service.latestWakeSample;
        final boolean running = service != null && !service.stopped;
        return HaleyWakeListeningProof.phase(
                !offForNow(context) && ownerWantsOn(context), paused(context),
                allowed(context, service != null && service.stopped), running,
                                sample != null && sample == service.latestWakeSample && hold.permits(sample.ticket) &&
                        HaleyMicLease.holds(sample.lease),
                sample == null ? 0 : sample.at, SystemClock.elapsedRealtime());
    }
    private final Handler main = new Handler(Looper.getMainLooper());
    private static final String PREFS = "haley_wake", KEY_ON = "wake_anywhere", KEY_LOCKED = "while_locked";

    /** The owner's opt-in to hear "Haley" with the screen off or the phone locked (off by default). */
    static boolean lockedWake(Context c) {
        return c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(KEY_LOCKED, false);
    }
    static void setLockedWake(Context c, boolean on) {
        c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(KEY_LOCKED, on).apply();
    }
    /** The faint edge glow while Haley answers over another app (on by default; the owner can turn it off). */
    static boolean edgeGlow(Context c) {
        return c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean("edge_glow", true);
    }
    static void setEdgeGlow(Context c, boolean on) {
        c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean("edge_glow", on).apply();
    }
    /**
     * Whether the owner may talk over Haley to interrupt her. Off by default: on phones whose echo
     * cancelling lets her own voice through, she heard herself and cut her own replies short
     * (owner's test, Dec 6). Off means the microphone waits until she has finished speaking.
     */
    /** How long she listens after a reply without her name (HaleyFollowUp); automatic by default. */
    static HaleyFollowUp followUp(Context c) {
        final android.content.SharedPreferences p = c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE);
        return new HaleyFollowUp(new HaleyFollowUp.Store() {
            @Override public float get(String key, float otherwise) { return p.getFloat(key, otherwise); }
            @Override public void put(String key, float value) { p.edit().putFloat(key, value).apply(); }
        });
    }
    /**
     * The phone's noise suppressor in front of the wake listener. Off unless switched on: the
     * wake model was trained on the plain microphone, so this is compared on the phone first
     * (Dec 11). There is no screen switch yet; the stored value "wake_quiet" decides.
     */
    static boolean wakeQuiet(Context c) {
        return c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean("wake_quiet", false);
    }
    static boolean bargeIn(Context c) {
        return c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean("barge_in", false);
    }
    static void setBargeIn(Context c, boolean on) {
        c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean("barge_in", on).apply();
    }
    /**
     * Haley's tools (pictures, songs, readings, translation, macros) answered from the wake panel
     * without opening her screen. They run in a second, windowless copy of Haley that uses memory
     * while the panel is up, so it is the owner's switch, off by default.
     */
    static boolean backgroundTools(Context c) {
        // On unless the owner turned it off: Haley never opens her own screen to finish a
        // request (owner, Dec 8: "open files" from the home screen opened the app first; a new
        // install had this off, so every tool request was sent into the app).
        return c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean("background_tools", true);
    }
    static void setBackgroundTools(Context c, boolean on) {
        c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean("background_tools", on).apply();
        if (!on) HaleyHeadless.stopWhenIdle();
    }
    /**
     * "Close Pandora" really ends the app instead of only putting it away. The owner's switch,
     * off by default, and it works only in a build that declares KILL_BACKGROUND_PROCESSES.
     */
    static boolean canCloseApps(Context c) {
        return c.checkSelfPermission(android.Manifest.permission.KILL_BACKGROUND_PROCESSES)
                == android.content.pm.PackageManager.PERMISSION_GRANTED;
    }
    static boolean closeApps(Context c) {
        return canCloseApps(c) && c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .getBoolean("close_apps", false);
    }
    static void setCloseApps(Context c, boolean on) {
        c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean("close_apps", on).apply();
    }
    /** True while Haley's own screen is showing: a wake then goes straight to her screen. */
    static volatile boolean appVisible;
    private final BroadcastReceiver screen = new BroadcastReceiver() {
        @Override public void onReceive(Context context, Intent intent) {
            // Pause, not stop: the listening loop waits until the phone is unlocked again.
            hold.invalidate();
            revocation();
            if (hold.paused()) { status = MANUAL_PAUSE; return; }
            status = lockedWake(context) ? "Listening with the screen off."
                    : "Paused while the screen is off. Resumes when you unlock.";
        }
    };

    /** The owner's choice to keep "Haley" on. On unless the owner turned it off (owner, Dec 6 2026): it still starts only once the microphone is allowed, and an explicit stop is remembered. */
    private static final String KEY_OFF_AT = "wake_off_switch_at";
    /**
     * "Haley" is on unless the owner turned it off. An "off" saved by an earlier build
     * carries no time and is not trusted (owner, Dec 6 2026: it was off without being asked
     * for), so it counts as on; every "off" from now on records when it was pressed.
     */
    static boolean ownerWantsOn(Context c) {
        android.content.SharedPreferences p = c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE);
        return p.getBoolean(KEY_ON, true) || p.getLong(KEY_OFF_AT, 0L) == 0L;
    }
    private static void remember(Context c, boolean on) {
        android.content.SharedPreferences.Editor e = c.getApplicationContext()
                .getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(KEY_ON, on);
        if (on) e.remove(KEY_OFF_AT); else e.putLong(KEY_OFF_AT, System.currentTimeMillis());
        e.apply();
    }

    /** Restart after Haley is opened again, only if the owner left it on. Needs a focused window. */
    static boolean resumeIfOwnerWantsOn(Activity activity) {
        return HaleyWakeHold.canStartAutomatically(ownerWantsOn(activity), paused(activity), busy())
                && requestStart(activity, false);
    }

    public static boolean busy() { return pending != null || current != null; }
    public static String status(Context context) {
        if (!ownerWantsOn(context)) return "Background wake is off.";
        return paused(context) ? MANUAL_PAUSE : status;
    }

    // Called only by the visible bridge after an explicit owner tap.
    static boolean requestStart(Activity activity) { return requestStart(activity, true); }

    private static boolean requestStart(Activity activity, boolean explicit) {
        if (explicit && running() && paused(activity)) return resume(activity);
        if (!activity.hasWindowFocus() || activity.isFinishing() || busy() ||
                !allowed(activity, false)) return false;
        if (paused(activity) && (!explicit || !resume(activity))) return false;
        offForNow(activity, false);
        String token = UUID.randomUUID().toString();
        pending = token;
        remember(activity, true);
        status = "Starting background wake.";
        try {
            activity.startForegroundService(new Intent(activity, HaleyBackgroundWakeService.class)
                    .putExtra("ownerTap", token));
            return true;
        } catch (RuntimeException failure) {
            pending = null;
            status = "Android did not allow background wake to start.";
            return false;
        }
    }

    public static void requestStop(Context context) {
        remember(context, false);
        halt();
    }

    /** Stops listening without forgetting the owner's choice (Android shut the assistant down). */
    static void halt() {
        hold.invalidate();
        revocation();
        HaleyBackgroundWakeService service = current;
        if (service != null) service.cancel("Background wake stopped.");
        // Pending starts still run onStartCommand and clean up without recording.
        else if (pending != null) {
            pending = null;
            status = "Background wake stopped.";
        }
    }

    static boolean allowed(Context context, boolean stopped) {
        KeyguardManager keyguard = context.getSystemService(KeyguardManager.class);
        PowerManager power = context.getSystemService(PowerManager.class);
        NotificationManager notifications = context.getSystemService(NotificationManager.class);
        AudioManager audio = context.getSystemService(AudioManager.class);
        NotificationChannel channel = notifications == null ? null : notifications.getNotificationChannel(CHANNEL);
        boolean locked = lockedWake(context);
        return HaleyWakeGate.allowed(stopped,
                context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED &&
                        audio != null && !audio.isMicrophoneMute(),
                notifications != null && notifications.areNotificationsEnabled() &&
                        (channel == null || channel.getImportance() != NotificationManager.IMPORTANCE_NONE),
                locked || (power != null && power.isInteractive()),
                !locked && (keyguard == null || keyguard.isDeviceLocked()),
                !locked && (keyguard == null || keyguard.isKeyguardLocked()),
                VoiceInteractionService.isActiveService(context,
                        new ComponentName(context, HaleyAssistantService.class)) && HaleyAssistantService.ready());
    }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        String action = intent == null ? null : intent.getAction();
        if (PAUSE.equals(action)) { pause(this); return START_NOT_STICKY; }
        if (RESUME.equals(action)) {
            if (resume(this) && worker == null) startFromAssistant(this, "explicit resume");
            if (worker == null && pending == null) stopSelf();
            return START_NOT_STICKY;
        }
        // The notice was swiped away: listening goes on, so the notice comes back. Only
        // "Turn off" ends it; a swipe that silently killed the wake phrase was a trap.
        if (SHOW.equals(action)) { if (worker == null) stopSelf(); else showNotice(); return START_NOT_STICKY; }
        if (intent != null && STOP.equals(intent.getAction())) {
            hold.invalidate();
            // The notification button stops listening for now. It is one stray tap away in the
            // shade, so it does not change the owner's lasting choice (Dec 6 2026: "Haley"
            // was found off twice with nobody having chosen that). Only the switch in Wake
            // settings turns it off for good; opening Haley brings it back otherwise.
            offForNow(this, true);
            log(this, "turned off from the notification");
            cancel("Background wake stopped.");
            if (worker == null) stopSelf();
            return START_NOT_STICKY;
        }
        String requested = intent == null ? null : intent.getStringExtra("ownerTap");
        // Intents cross Binder: equal strings need not have the lease owner's identity.
        // Keep the original in-process object for the eventual identity-based release.
        String token = pending;
        if (worker != null) return START_NOT_STICKY;
        if (token == null || !token.equals(requested)) { stopSelf(); return START_NOT_STICKY; }
        if (paused(this)) { pending = null; stopSelf(); return START_NOT_STICKY; }
        current = this;
        pending = null;
        try {
            NotificationManager manager = getSystemService(NotificationManager.class);
            manager.createNotificationChannel(new NotificationChannel(CHANNEL,
                    "Haley background wake", NotificationManager.IMPORTANCE_LOW));
            Notification notification = notice();
            if (Build.VERSION.SDK_INT >= 29)
                startForeground(NOTICE, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE);
            else startForeground(NOTICE, notification);
            if (!allowed(this, stopped)) throw new SecurityException("Wake unavailable");
            if (stopped) throw new SecurityException("Wake unavailable");
            IntentFilter filter = new IntentFilter(Intent.ACTION_SCREEN_OFF);
            if (Build.VERSION.SDK_INT >= 33) registerReceiver(screen, filter, Context.RECEIVER_NOT_EXPORTED);
            else registerReceiver(screen, filter);
            registered = true;
            // The starter set renders and trains only in downtime while wake is on (#1007 item 6).
            HaleyWakeSchedule.start(this);
            worker = new Thread(() -> listen(token), "haley-background-wake");
            worker.start();
            HaleyVisibleVoice.warmListener(this);
        } catch (RuntimeException failure) {
            stopped = true;
            log(this, "could not start: " + failure.getClass().getSimpleName());
            status = "Wake unavailable. Check microphone, notifications and the selected assistant.";
            stopForeground(STOP_FOREGROUND_REMOVE);
            stopSelf();
        }
        return START_NOT_STICKY;
    }

    private PendingIntent tap(String action, int code) {
        return PendingIntent.getService(this, code,
                new Intent(this, HaleyBackgroundWakeService.class).setAction(action),
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
    }

    /**
     * Listening is wanted but paused, and nothing of hers is showing it (review of 0.1.1-dev, finding
     * 31): after a restart, or Android closing her, the pause stayed with no Start listening button
     * anywhere and she simply did not answer. A plain notice brings the button back.
     */
    static void pausedNotice(Context context) {
        Context c = context.getApplicationContext();
        try {
            android.app.NotificationManager nm = c.getSystemService(android.app.NotificationManager.class);
            if (nm == null || current != null) return;
            if (nm.getNotificationChannel(CHANNEL) == null)
                nm.createNotificationChannel(new android.app.NotificationChannel(CHANNEL, "Haley wake", android.app.NotificationManager.IMPORTANCE_LOW));
            PendingIntent resume = PendingIntent.getService(c, 2, new Intent(c, HaleyBackgroundWakeService.class).setAction(RESUME),
                    PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
            nm.notify(NOTICE, new Notification.Builder(c, CHANNEL)
                    .setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
                    .setContentTitle("Haley is not listening")
                    .setContentText("You paused listening. Tap Start listening to listen for \"Haley\" again.")
                    .setVisibility(Notification.VISIBILITY_PUBLIC)
                    .addAction(new Notification.Action.Builder(null, "Start listening", resume).build()).build());
        } catch (RuntimeException notShown) {
            log(c, "paused notice not shown: " + notShown.getClass().getSimpleName());
        }
    }

    /** The ongoing notification: Pause or Resume listening, and Turn off. */
    private Notification notice() {
        PendingIntent stop = tap(STOP, 0);
        Intent haley = HaleyScreen.intent(this);
        PendingIntent open = haley == null ? null : PendingIntent.getActivity(this, 4, haley,
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        Notification.Builder made = new Notification.Builder(this, CHANNEL)
                .setContentIntent(open)
                .setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
                .setContentTitle((HaleySentry.armed() ? "Sentry armed. " : "")
                        + (HaleyAway.receiving() == null ? "" : HaleyAway.receiving() + ". ") + (hold.paused() ? "Haley is not listening" : "Haley wake microphone is on"))
                .setContentText(hold.paused() ? "Tap Start listening to listen for \"Haley\" again."
                        : HaleySoundEvents.listening() ? "Listening for \"Haley\" and the sounds you chose. Sound recognition saves no audio."
                        : HaleyPlaybackSound.held() ? "Say \"Haley\" anywhere. What the phone plays is kept out of her microphone."
                        : "Say \"Haley\" anywhere. Tap here to open Haley.")
                .setVisibility(Notification.VISIBILITY_PUBLIC).setOngoing(true)
                .setDeleteIntent(tap(SHOW, 3))
                .addAction(new Notification.Action.Builder(null, hold.paused() ? "Start listening" : "Pause",
                        hold.paused() ? tap(RESUME, 2) : tap(PAUSE, 1)).build())
                .addAction(new Notification.Action.Builder(null, "Turn off", stop).build());
        if (HaleyAway.receiving() != null) made.addAction(new Notification.Action.Builder(null, "Stop receiving", HaleyAway.stopReceiving(this)).build());
        else if (HaleyPlaybackSound.offering(this)) made.addAction(new Notification.Action.Builder(null,
                "Sound filtering paused: resume", HaleyPlaybackSound.question(this)).build());
        return made.build();
    }

    /**
     * Haley has one notification, whatever she is doing (owner, Dec 12). Another of her
     * foreground services shows this same one, under the same number; null when wake is off.
     */
    static Notification sharedNotice() {
        HaleyBackgroundWakeService service = current;
        return service == null || service.stopped ? null : service.notice();
    }
    static void refreshNotice() {
        HaleyBackgroundWakeService service = current;
        if (service != null) service.main.post(service::showNotice);
    }

    /** Microphones other recorders have open now, so the end of one is noticed. */
    private int otherMicrophones(int mine) {
        int open = 0;
        try {
            for (AudioRecordingConfiguration one : getSystemService(AudioManager.class).getActiveRecordingConfigurations())
                if (one.getClientAudioSessionId() != mine
                        && one.getClientAudioSource() != MediaRecorder.AudioSource.REMOTE_SUBMIX) open++;
        } catch (RuntimeException unavailable) { }
        return open;
    }

    private void showNotice() {
        if (stopped || current != this) return;
        NotificationManager manager = getSystemService(NotificationManager.class);
        if (manager != null) try { manager.notify(NOTICE, notice()); } catch (RuntimeException ignored) { }
    }

    private void cancel(String reason) {
        stopped = true;
        hold.invalidate();
        revocation();
        status = reason;
    }

    /** Waits while the phone is locked, the screen is off, or another recorder has the mic. */
    private boolean waitUntilListenable() {
        while (!stopped) {
            if (hold.paused()) { SystemClock.sleep(400); continue; }
            if (allowed(this, false) && !HaleyMicLease.busy()) return true;
            if (!HaleyMicLease.busy() && !allowed(this, false)) {
                PowerManager power = getSystemService(PowerManager.class);
                if (power != null && power.isInteractive()) status = "Paused until you unlock.";
            }
            // Short, so the microphone is open again almost as soon as the phone is unlocked or
            // a conversation ends; a phrase said right then is not half missed.
            SystemClock.sleep(120);
        }
        return false;
    }

    private volatile String detectorSource = "";
    static String detectorSource() {
        HaleyBackgroundWakeService service = current;
        return service == null ? "" : service.detectorSource;
    }

    private void listen(String ignoredToken) {
        try (Detector detector = prepareDetector()) {
            detectorSource = detector.sourceLabel();
            while (waitUntilListenable()) {
                final long ticket = hold.ticket();
                if (!hold.permits(ticket)) continue;
                final Object lease = new Object();
                if (!HaleyMicLease.acquire(lease)) { SystemClock.sleep(200); continue; }
                final WakeSample wakeSample = new WakeSample(lease, ticket);
                // Listening for the phrase never blocks Haley: her own voice can take the mic.
                HaleyMicLease.markYieldable(lease);
                boolean detected = false, again = false, given = false;
                int loudest = 0;
                if (!HaleyMicLease.awaitClosed(3000)) log(this, "opening while another recorder is still open");
                final int closedBefore = HaleyMicLease.recordersClosed();
                AudioRecord record = null;
                HaleyMicLease.recorderOpening();
                HaleyApm clean = null;
                long samples = 0;
                short[] input = new short[512];
                float[] pcm = new float[512];
                try {
                    int min = AudioRecord.getMinBufferSize(16000, AudioFormat.CHANNEL_IN_MONO,
                            AudioFormat.ENCODING_PCM_16BIT);
                    if (min <= 0) throw new IllegalStateException("No microphone");
                    record = new AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION, 16000,
                            AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, Math.max(64000, min)); // two seconds: it may be handed on as it is
                    if (record.getState() != AudioRecord.STATE_INITIALIZED) throw new IllegalStateException();
                    if (!hold.permits(ticket) || !allowed(this, stopped)) continue;
                    record.startRecording();
                    if (record.getRecordingState() != AudioRecord.RECORDSTATE_RECORDING) throw new IllegalStateException();
                    status = "Listening locally from Home or another app. Stop is in the notification.";
                    latestWakeSample = wakeSample;
                    final long listeningSince = SystemClock.elapsedRealtime();
                    HaleyDiagnostics.init(this);
                    HaleyDiagnostics.line("wake listening");
                    if (wakeQuiet(this) && android.media.audiofx.NoiseSuppressor.isAvailable()) {
                        boolean on = false;
                        try {
                            android.media.audiofx.NoiseSuppressor quiet = android.media.audiofx.NoiseSuppressor.create(record.getAudioSessionId());
                            on = quiet != null && (quiet.getEnabled() || quiet.setEnabled(true) == android.media.audiofx.AudioEffect.SUCCESS);
                        } catch (RuntimeException ignored) { }
                        HaleyDiagnostics.line("wake noise suppressor on=" + on);
                    }
                    int others = otherMicrophones(record.getAudioSessionId());
                    long othersAt = listeningSince;
                    while (hold.permits(ticket) && allowed(this, stopped) && HaleyMicLease.holds(lease)) {
                        // Another recorder closed: on some phones this one now runs but hears only
                        // hiss (moto g play 2023, Dec 12), so the microphone is opened again.
                        if (HaleyMicLease.recordersClosed() != closedBefore) { again = true; break; }
                        long now = SystemClock.elapsedRealtime();
                        if (now - othersAt >= 1000) {
                            othersAt = now;
                            int open = otherMicrophones(record.getAudioSessionId());
                            if (open < others) { again = true; break; }
                            others = open;
                        }
                        if (Build.VERSION.SDK_INT >= 29) {
                            AudioRecordingConfiguration config = record.getActiveRecordingConfiguration();
                            // Another app (a call, a recorder) took the mic: pause and try again later.
                            if (config != null && config.isClientSilenced()) break;
                        }
                        int n = record.read(input, 0, input.length, AudioRecord.READ_NON_BLOCKING);
                        if (n < 0) throw new IllegalStateException("Microphone interrupted");
                        if (n == 0) { SystemClock.sleep(12); continue; }
                        if (!hold.permits(ticket) || !allowed(this, stopped)) break;
                        wakeSample.at = SystemClock.elapsedRealtime();
                        clean = withoutPlayback(record, clean, input, n, samples);
                        samples += n;
                        for (int i = 0; i < n; i++) loudest = Math.max(loudest, Math.abs((int) input[i]));
                        for (int i = 0; i < n; i++) pcm[i] = input[i] / 32768f;
                        float[] chunk = n == pcm.length ? pcm : Arrays.copyOf(pcm, n);
                        // Wake learning watches only, never in the way: a few numbers per step and its own RAM ring
                        // (of which only the 2.5 s up to a wake that gets a label is kept, sealed: HaleyWakeClips).
                        HaleyWakeLearning.listened(this, chunk, n);
                        try {
                            detected = detector.accept(chunk);
                            HaleySoundTap.heard(chunk); // nothing unless sound recognition is switched on
                            detectorSource = detector.sourceLabel();
                        }
                        finally {
                            Arrays.fill(chunk, 0f);
                            Arrays.fill(pcm, 0f);
                            Arrays.fill(input, (short) 0);
                        }
                        if (detected && HaleyOtherListener.dictating(this, record.getAudioSessionId())) {
                            HaleyDiagnostics.line("wake phrase ignored: another app is taking down speech");
                            detected = false;
                            detector.rearm();
                        }
                        if (detected) break;
                    }
                    latestWakeSample = null; // the wake listener is no longer reading the phrase
                    if (!hold.permits(ticket)) detected = false;
                    if (detected) android.util.Log.i("flutter", "[HaleyWake] phrase detected");
                    if (detected) HaleyWakeLearning.woke(this);
                    if (detected) HaleyPlaybackSound.woke(this);
                    HaleyDiagnostics.line("wake " + (detected ? "phrase heard" : "listening paused") + " after "
                            + (SystemClock.elapsedRealtime() - listeningSince) / 1000 + " s, loudest=" + loudest
                            + (again ? ", another recorder closed: opening the microphone again" : ""));
                    if (detected && hold.permits(ticket) && allowed(this, stopped)
                            && HaleyWakeHandoff.begin(() -> hold.permits(ticket) && !stopped)) {
                        // Open Haley now, and keep catching the words said in the same breath
                        // until the conversation is ready for them (at most 8 seconds).
                        // In Haley: her own screen answers. Elsewhere: a small panel over the
                        // current app, which stays where it is.
                        main.post(() -> {
                            if (!hold.permits(ticket) || !allowed(this, stopped)) return;
                            status = (appVisible && inFront() && HaleyVisibleVoice.wakeInApp())
                                    || HaleyAssistantService.showWakeSession(this) ?
                                    "Phrase heard. Haley is listening; wake resumes after the conversation." :
                                    "Android could not show the assistant. Still listening for the phrase.";
                        });
                        HaleyMicLease.markYieldable(lease);
                        float[] heard = new float[16000 * 8];
                        int kept = 0;
                        long until = SystemClock.elapsedRealtime() + 8000;
                        try {
                            while (hold.permits(ticket) && allowed(this, stopped) && !HaleyWakeHandoff.wanted && kept < heard.length
                                    && SystemClock.elapsedRealtime() < until) {
                                int n = record.read(input, 0, Math.min(input.length, heard.length - kept),
                                        AudioRecord.READ_NON_BLOCKING);
                                if (n < 0) break;
                                if (n == 0) { SystemClock.sleep(10); continue; }
                                if (!hold.permits(ticket) || !allowed(this, stopped)) break;
                                clean = withoutPlayback(record, clean, input, n, samples);
                                samples += n;
                                for (int i = 0; i < n; i++) heard[kept + i] = input[i] / 32768f;
                                kept += n;
                                // Wake learning's checker needs the half second after the phrase (RAM only).
                                HaleyWakeLearning.after(input, n);
                            }
                            if (HaleyWakeHandoff.publish(record, samples, heard, kept,
                                    () -> hold.permits(ticket) && allowed(this, stopped))) { record = null; given = true; }
                        } finally {
                            Arrays.fill(heard, 0f);
                            HaleyWakeHandoff.capturing = false;
                        }
                    }
                } catch (IllegalStateException | SecurityException micUnavailable) {
                    latestWakeSample = null;
                    status = "Microphone busy. Trying again shortly.";
                    SystemClock.sleep(1500);
                } finally {
                    latestWakeSample = null;
                    if (clean != null) clean.close();
                    if (record != null) {
                        try { record.stop(); } catch (RuntimeException ignored) { }
                        finally { try { record.release(); } catch (RuntimeException failure) { detected = false; } }
                    }
                    if (!given) HaleyMicLease.recorderClosed();
                    Arrays.fill(input, (short) 0);
                    Arrays.fill(pcm, 0f);
                    HaleyMicLease.release(lease);
                }
                detector.rearm(); // Never join partial or recurrent frames across recorder lifetimes.
                HaleyWakeLearning.rearm(this);
                if (detected) {
                    // Give the conversation time to take the microphone before re-arming.
                    SystemClock.sleep(2000);
                }
            }
        } catch (ReflectiveOperationException | RuntimeException | LinkageError failure) {
            failed = true;
            log(this, "listening failed: " + failure.getClass().getSimpleName());
            cancel("Background wake ended: local detector or microphone unavailable.");
        } finally {
            detectorSource = "";
            final Context app = getApplicationContext();
            main.post(() -> {
                final boolean byItself = failed || !stopped;
                if (!stopped) status = "Background wake ended. Open Haley to start it again.";
                // Ended without the owner asking: it comes back by itself (startFromAssistant).
                if (byItself) main.postDelayed(() -> startFromAssistant(app, "ended by itself"), 3000);
                stopped = true;
                stopForeground(STOP_FOREGROUND_REMOVE);
                stopSelf();
            });
        }
    }

    /**
     * With the owner's switch on, music and other apps' sound are taken out of [input] before the
     * wake phrase is looked for. Only while something can really be heard: otherwise the wake
     * model gets the plain microphone it was trained on.
     */
    private HaleyApm withoutPlayback(AudioRecord record, HaleyApm clean, short[] input, int n, long samples) {
        HaleyPlaybackSound.level(input, n);
        if (!HaleyPlaybackSound.on(this)) return clean;
        if (!HaleyPlaybackSound.held()) {
            if (samples % 32_000 < n) HaleyPlaybackSound.remind(this);
            return clean;
        }
        HaleyPlaybackSound.want(false, input, n);
        if (!HaleyPlaybackSound.running() || !HaleyPlaybackSound.reference.audible(4000)) {
            if (clean != null) clean.close();
            return null;
        }
        if (clean == null) clean = HaleyApm.open(16000, false);
        if (clean != null) clean.capture(this, input, 0, n, HaleyApm.heardAt(record, samples, n));
        return clean;
    }

    private Detector prepareDetector() throws ReflectiveOperationException {
        if (!allowed(this, stopped)) throw new SecurityException("Wake stopped");
        return Class.forName("com.local.haley.agent.PackagedBackgroundWake")
                .asSubclass(Detector.class).getConstructor(Context.class).newInstance(this);
    }

    /** Swiping Haley away keeps wake on (the icon stays up top); only Stop or Settings ends it. */
    @Override public void onTaskRemoved(Intent rootIntent) { }

    @Override public void onDestroy() {
        stopped = true;
        log(this, "service ended: " + status);
        if (registered) unregisterReceiver(screen);
        HaleyWakeSchedule.stop(this);
        if (current == this) current = null;
        HaleySentry.keepNotice(); // the same notice, and Sentry may still be watching
        // Wake is off: the windowless engine is freed once no accepted job is still running.
        HaleyHeadless.stopWhenIdle();
        // The worker retains the lease until its recorder and detector close.
        super.onDestroy();
    }
    @Override public IBinder onBind(Intent ignored) { return null; }
}
