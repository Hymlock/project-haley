package com.local.haley.agent;

import android.service.voice.VoiceInteractionService;
import android.service.voice.VoiceInteractionSession;
import android.content.Context;
import android.os.Bundle;

/** OS-bound assistant entry point. Does not start recording or request screen content. */
public final class HaleyAssistantService extends VoiceInteractionService {
    private static volatile HaleyAssistantService active;
    /**
     * After a crash Android may leave this service out and still open her card for the assistant key
     * (owner's phone, Dec 12): what was typed was lost and her name went unheard. A card that has
     * been made can be shown again without the service.
     */
    static boolean ready() { return active != null || HaleyAssistantSessionService.made(); }
    private static boolean show(HaleyAssistantService service, Bundle args) {
        if (service == null) return HaleyAssistantSessionService.showAgain(args);
        service.showSession(args, 0); // Never request assist data or screenshots.
        return true;
    }
    /** Haley is the phone's assistant: only then can her card, or its line, be put on the screen. */
    static boolean chosen(Context context) {
        try {
            return VoiceInteractionService.isActiveService(context, new android.content.ComponentName(context, HaleyAssistantService.class));
        } catch (RuntimeException unknown) { return ready(); }
    }

    /** Told once, when the owner leaves her while she works: without the role no line can keep her. */
    static void tellSlower(Context context) {
        Context app = context.getApplicationContext();
        android.content.SharedPreferences told = app.getSharedPreferences("haley_told", Context.MODE_PRIVATE);
        android.app.NotificationManager nm = app.getSystemService(android.app.NotificationManager.class);
        if (nm == null || !nm.areNotificationsEnabled() || told.getBoolean("slower", false)) return;
        try {
            nm.createNotificationChannel(new android.app.NotificationChannel("haley_results", "Haley results",
                    android.app.NotificationManager.IMPORTANCE_DEFAULT));
            String words = "I can keep making things while you use other apps when I am your phone's assistant. Tap to choose me.";
            nm.notify("slower", 7314, new android.app.Notification.Builder(app, "haley_results")
                    .setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
                    .setContentTitle("Haley").setContentText(words)
                    .setStyle(new android.app.Notification.BigTextStyle().bigText(words)).setAutoCancel(true)
                    .setContentIntent(android.app.PendingIntent.getActivity(app, 7314,
                            new android.content.Intent(android.provider.Settings.ACTION_VOICE_INPUT_SETTINGS)
                                    .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK), android.app.PendingIntent.FLAG_IMMUTABLE)).build());
            told.edit().putBoolean("slower", true).apply();
        } catch (RuntimeException ignored) { }
    }

    /** Only the line of her card while she works; false when Haley is not the phone's assistant. */
    static boolean showHolding() {
        if (!ready()) return false;
        Bundle args = new Bundle();
        args.putBoolean(HaleyAssistantSessionService.ONLY_LINE, true);
        try { return show(active, args); } catch (RuntimeException rejected) { return false; }
    }
    static boolean showWakeSession(Context context) {
        HaleyAssistantService service = active;
        if (!ready() || !HaleyBackgroundWakeService.allowed(context, false)) return false;
        try {
            Bundle args = new Bundle();
            // Screen off followed by unlock must also invalidate an in-flight launch.
            Context app = context.getApplicationContext();
            android.content.BroadcastReceiver guard = new android.content.BroadcastReceiver() {
                @Override public void onReceive(Context c, android.content.Intent i) {
                    WakeConversationPermit.INSTANCE.clear();
                }
            };
            app.registerReceiver(guard,new android.content.IntentFilter(android.content.Intent.ACTION_SCREEN_OFF));
            new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(
                    () -> app.unregisterReceiver(guard), WakeConversationPermit.LIFETIME_MS + 1000);
            args.putString(WakeConversationPermit.EXTRA, WakeConversationPermit.INSTANCE.issue(android.os.SystemClock.elapsedRealtime()));
            return show(service, args); // Request accepted; Android does not promise a rendered window.
        } catch (RuntimeException rejected) { return false; }
    }
    /**
     * Opens the panel to show one finished result on its own card (no listening, no permit):
     * the owner asked for it earlier and it is done. Only while the phone is unlocked.
     */
    static boolean showResultSession(Context context) {
        HaleyAssistantService service = active;
        if (!ready() || !HaleyBackgroundWakeService.allowed(context, false)) return false;
        android.app.KeyguardManager lock = context.getSystemService(android.app.KeyguardManager.class);
        if (lock == null || lock.isKeyguardLocked()) return false;
        try {
            Bundle args = new Bundle();
            args.putBoolean(HaleyHeadless.SHOW_RESULT, true);
            return show(service, args);
        } catch (RuntimeException rejected) { return false; }
    }
    /** "Start dictating" on her own screen: the card comes up as its strip, over whatever app the owner goes to. */
    static boolean showDictationSession(Context context) {
        HaleyAssistantService service = active;
        android.app.KeyguardManager lock = context.getSystemService(android.app.KeyguardManager.class);
        if (!ready() || lock == null || lock.isKeyguardLocked()) return false;
        try {
            Bundle args = new Bundle();
            args.putBoolean(HaleyAssistantSessionService.DICTATE, true);
            return show(service, args);
        } catch (RuntimeException rejected) { return false; }
    }
    /** Back from the typing box or a picker when her hearing cannot come back (microphone muted or
     *  not allowed): the card still returns and runs what was typed. */
    static boolean showTypedSession(Context context) {
        HaleyAssistantService service = active;
        android.app.KeyguardManager lock = context.getSystemService(android.app.KeyguardManager.class);
        if (!ready() || lock == null || lock.isKeyguardLocked()) return false;
        try {
            Bundle args = new Bundle();
            args.putBoolean(HaleyAssistantSessionService.TYPED, true);
            return show(service, args);
        } catch (RuntimeException rejected) { return false; }
    }
    /** At every unlock: if "Haley" should be on and is not, it is started again (no screen needed). */
    private final android.content.BroadcastReceiver unlocked = new android.content.BroadcastReceiver() {
        @Override public void onReceive(Context c, android.content.Intent i) {
            HaleyBackgroundWakeService.startFromAssistant(c, "unlock");
            HaleySentry.comeBack(c);
            HaleyAdbShell.comeBack(c);
            HaleyScreenRepair.check(c);
        }
    };
    private boolean watching;
    private void watch(boolean on) {
        if (on == watching) return;
        watching = on;
        try {
            if (!on) { unregisterReceiver(unlocked); return; }
            android.content.IntentFilter filter = new android.content.IntentFilter(android.content.Intent.ACTION_USER_PRESENT);
            if (android.os.Build.VERSION.SDK_INT >= 33) registerReceiver(unlocked, filter, Context.RECEIVER_NOT_EXPORTED);
            else registerReceiver(unlocked, filter);
        } catch (RuntimeException ignored) { }
    }
    @Override public void onReady() {
        super.onReady();
        setDisabledShowContext(VoiceInteractionSession.SHOW_WITH_ASSIST |
                VoiceInteractionSession.SHOW_WITH_SCREENSHOT);
        active = this;
        watch(true);
        // Android has just started the assistant (boot, or the app was closed and came back):
        // the wake phrase comes back with it instead of waiting for Haley to be opened.
        HaleyBackgroundWakeService.startFromAssistant(this, "assistant ready");
        HaleySentry.comeBack(this);
        HaleyAdbShell.comeBack(this);
    }
    @Override public void onShutdown() {
        watch(false);
        if (active == this) active = null;
        HaleyBackgroundWakeService.halt();
        super.onShutdown();
    }
    @Override public void onDestroy() {
        watch(false);
        if (active == this) active = null;
        HaleyBackgroundWakeService.halt();
        super.onDestroy();
    }
}
