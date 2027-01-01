package com.local.haley.agent;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;

/**
 * Screen control's safety net (owner, Dec 30: "I definitely want self repair if we need it. But I
 * want to know why it started happening and fix it also.").
 *
 * When Haley Screen Control is switched on in Android's settings but Android has not connected
 * it (the "malfunctioning" state), Haley does the owner's own off-and-on for her own entry and
 * says so. She never turns it on when the owner turned it off: the entry must already be there.
 * Every repair is logged, so it shows whether the cause is really gone. It needs the secure
 * settings grant; without it she only says it is disconnected.
 */
public final class HaleyScreenRepair {
    private HaleyScreenRepair() {}

    private static final String OWN = "/com.privateagent.private_agent.AgentAccessibilityService";
    private static final int NOTE = 7415;
    private static final String CHANNEL = "haley_screen_repair";
    private static final Handler MAIN = new Handler(Looper.getMainLooper());
    private static final java.util.concurrent.atomic.AtomicBoolean REPAIRING = new java.util.concurrent.atomic.AtomicBoolean();

    private static SharedPreferences prefs(Context c) {
        return c.getApplicationContext().getSharedPreferences("haley_screen_repair", Context.MODE_PRIVATE);
    }

    /** Off only for a test of the cause (so the net cannot hide a fault); on otherwise. */
    static boolean on(Context c) { return prefs(c).getBoolean("on", true); }

    /**
     * Looks once Android has had time to connect it after Haley started (it takes a few seconds),
     * and repairs if it is switched on and still not connected.
     */
    public static void check(Context c) {
        final Context app = c.getApplicationContext();
        MAIN.postDelayed(() -> new Thread(() -> repairIfNeeded(app), "haley-screen-repair").start(), 20_000L);
    }

    static void repairIfNeeded(Context app) {
        if (!REPAIRING.compareAndSet(false, true)) return; // one at a time
        try { repairOnce(app); } finally { REPAIRING.set(false); }
    }

    private static void repairOnce(Context app) {
        String entry = app.getPackageName() + OWN;
        String list = Settings.Secure.getString(app.getContentResolver(), Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES);
        boolean switchedOn = list != null && java.util.Arrays.asList(list.split(":")).contains(entry);
        if (!switchedOn || com.privateagent.private_agent.AgentAccessibilityService.Companion.isConnected()) return;
        HaleyDiagnostics.init(app);
        if (!on(app)) { HaleyDiagnostics.line("screen control switched on but not connected; repair is off for a test"); return; }
        if (app.checkSelfPermission("android.permission.WRITE_SECURE_SETTINGS") != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            HaleyDiagnostics.line("screen control switched on but not connected; no secure settings grant to repair it");
            tell(app, false);
            return;
        }
        try {
            boolean wasEnabled = Settings.Secure.getInt(app.getContentResolver(), Settings.Secure.ACCESSIBILITY_ENABLED, 0) == 1;
            if (!wasEnabled) { HaleyDiagnostics.line("screen control not repaired: accessibility is off on this phone"); return; }
            String without = list.replace(":" + entry, "").replace(entry + ":", "").replace(entry, "");
            Settings.Secure.putString(app.getContentResolver(), Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES, without);
            Thread.sleep(1500);
            // Read again: if anything changed meanwhile (the owner may have turned it off in that
            // moment), Haley's entry is not put back; she only says it is disconnected.
            String now = Settings.Secure.getString(app.getContentResolver(), Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES);
            String same = now == null || "null".equals(now) ? "" : now;
            if (!same.equals(without)) {
                HaleyDiagnostics.line("screen control repair left alone: the list changed meanwhile");
                tell(app, false);
                return;
            }
            Settings.Secure.putString(app.getContentResolver(), Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES,
                    same.isEmpty() ? entry : same + ":" + entry);
            if (wasEnabled) Settings.Secure.putInt(app.getContentResolver(), Settings.Secure.ACCESSIBILITY_ENABLED, 1);
            for (int i = 0; i < 20 && !com.privateagent.private_agent.AgentAccessibilityService.Companion.isConnected(); i++) Thread.sleep(500);
            boolean ok = com.privateagent.private_agent.AgentAccessibilityService.Companion.isConnected();
            int count = prefs(app).getInt("repairs", 0) + 1;
            prefs(app).edit().putInt("repairs", count).putLong("last", System.currentTimeMillis()).apply();
            HaleyDiagnostics.line("screen control repaired=" + ok + " (repair " + count + ")");
            tell(app, ok);
        } catch (Exception refused) {
            HaleyDiagnostics.line("screen control repair refused " + refused.getClass().getSimpleName());
            tell(app, false);
        }
    }

    private static void tell(Context app, boolean repaired) {
        NotificationManager nm = app.getSystemService(NotificationManager.class);
        if (nm == null) return;
        try {
            if (nm.getNotificationChannel(CHANNEL) == null)
                nm.createNotificationChannel(new NotificationChannel(CHANNEL, "Screen control", NotificationManager.IMPORTANCE_LOW));
            String text = repaired
                    ? "Android had disconnected Haley Screen Control. Haley switched it off and on again, and it works."
                    : "Android has disconnected Haley Screen Control. In Accessibility, turn Haley Screen Control off and on again.";
            Intent open = new Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            nm.notify(NOTE, new Notification.Builder(app, CHANNEL)
                    .setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
                    .setContentTitle(repaired ? "Screen control reconnected" : "Screen control is disconnected")
                    .setContentText(text)
                    .setStyle(new Notification.BigTextStyle().bigText(text))
                    .setContentIntent(android.app.PendingIntent.getActivity(app, NOTE, open,
                            android.app.PendingIntent.FLAG_IMMUTABLE | android.app.PendingIntent.FLAG_UPDATE_CURRENT))
                    .setAutoCancel(true)
                    .build());
        } catch (RuntimeException notAllowed) { /* the Permissions page shows the same */ }
    }

    /** For tests over USB only (guarded by DUMP): "off" or "on" for the safety net. */
    public static final class Test extends BroadcastReceiver {
        @Override public void onReceive(Context context, Intent intent) {
            prefs(context).edit().putBoolean("on", !"off".equals(intent.getStringExtra("net"))).apply();
            HaleyDiagnostics.init(context);
            HaleyDiagnostics.line("screen repair net " + (on(context) ? "on" : "off"));
        }
    }
}
