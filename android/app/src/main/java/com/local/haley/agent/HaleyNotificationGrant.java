package com.local.haley.agent;

import android.app.NotificationManager;
import android.content.ComponentName;
import android.content.Context;
import android.os.Build;
import android.provider.Settings;

/** Exact grant for Haley's message reader, not any listener in a matching package. */
public final class HaleyNotificationGrant {
    private static final String READER = "com.privateagent.private_agent.InboxNotificationListenerService";

    private HaleyNotificationGrant() {}

    public static boolean granted(Context context) {
        try {
            String pkg = context.getPackageName();
            if (Build.VERSION.SDK_INT >= 27) {
                NotificationManager manager = context.getSystemService(NotificationManager.class);
                return manager != null && manager.isNotificationListenerAccessGranted(new ComponentName(pkg, READER));
            }
            // API 26 has no public exact grant method. Match the component, not a substring.
            return listed(Settings.Secure.getString(context.getContentResolver(),
                    "enabled_notification_listeners"), pkg, READER);
        } catch (RuntimeException unavailable) {
            return false;
        }
    }

    static boolean listed(String setting, String pkg, String cls) {
        if (setting == null) return false;
        String full = pkg + "/" + cls;
        String relative = cls.startsWith(pkg + ".") ? pkg + "/" + cls.substring(pkg.length()) : full;
        for (String token : setting.split(":")) {
            if (full.equals(token) || relative.equals(token)) return true;
        }
        return false;
    }
}