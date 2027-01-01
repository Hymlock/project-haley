package com.local.haley.agent;

import android.Manifest;
import android.app.Activity;
import android.app.AppOpsManager;
import android.app.NotificationManager;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.os.Environment;
import android.os.PowerManager;
import android.os.Process;
import android.provider.Settings;

import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;

/**
 * The guided permission set-up: reports what is on, and opens the Android page for one step.
 *
 * Haley never changes a setting herself. She opens the page, the owner flips the switch, and the
 * state is read back from Android (never from how a screen looks), so it works on any maker's menus.
 * Each step tries the page for Haley alone first, then the general list, then Haley's App info.
 */
public final class HaleyPermissionSetup {
    private static final String CHANNEL = "com.local.haley/permission_setup";

    private static final int REQUEST_PHOTOS = 7084;
    private static final String PHOTO_IMAGES = "android.permission.READ_MEDIA_IMAGES";
    private static final String PHOTO_SELECTED = "android.permission.READ_MEDIA_VISUAL_USER_SELECTED";
    private HaleyPermissionSetup() {}

    private static String fullPhotoPermission() {
        return Build.VERSION.SDK_INT >= 33 ? PHOTO_IMAGES : Manifest.permission.READ_EXTERNAL_STORAGE;
    }

    // Called only when the owner taps Photos in the dashboard or guided setup.
    private static boolean requestPhotos(Activity activity) {
        String full = fullPhotoPermission();
        if (activity.isFinishing() || activity.isDestroyed()
                || activity.checkSelfPermission(full) == PackageManager.PERMISSION_GRANTED) return false;
        boolean modern = Build.VERSION.SDK_INT >= 34;
        boolean selected = modern && activity.checkSelfPermission(PHOTO_SELECTED) == PackageManager.PERMISSION_GRANTED;
        android.content.SharedPreferences prefs =
                activity.getSharedPreferences("haley_photo_permission_ui", Context.MODE_PRIVATE);
        // A blocked/denied prompt still has a route via Android App info. Selected access
        // can be reselected and must not be treated as permanent denial of full access.
        if (!selected && prefs.getBoolean(full, false)
                && !activity.shouldShowRequestPermissionRationale(full)) return false;
        try {
            activity.requestPermissions(modern ? new String[] { full, PHOTO_SELECTED }
                                               : new String[] { full }, REQUEST_PHOTOS);
            prefs.edit().putBoolean(full, true).apply();
            return true;
        } catch (RuntimeException unavailable) {
            return false; // Fall back to Android App info, never shell or a wider grant.
        }
    }

    public static void register(Activity activity, BinaryMessenger messenger) {
        new MethodChannel(messenger, CHANNEL).setMethodCallHandler((call, result) -> {
            switch (call.method) {
                case "state": result.success(state(activity)); break;
                case "open": result.success(open(activity, String.valueOf(call.arguments))); break;
                case "package": result.success(activity.getPackageName()); break;
                default: result.notImplemented();
            }
        });
    }

    static Map<String, Object> state(Context context) {
        Map<String, Object> out = new HashMap<>();
        String pkg = context.getPackageName();
        List<String> declared = declared(context);
        out.put("maker", Build.MANUFACTURER == null ? "" : Build.MANUFACTURER.toLowerCase());
        out.put("sdk", Build.VERSION.SDK_INT);
        runtime(context, out, declared, "microphone", Manifest.permission.RECORD_AUDIO);
        // Before Android 13 there is no such permission, and asking about it always reads "off":
        // an app may notify unless its owner switched it off.
        NotificationManager notes = context.getSystemService(NotificationManager.class);
        if (Build.VERSION.SDK_INT >= 33) runtime(context, out, declared, "notifications", "android.permission.POST_NOTIFICATIONS");
        else out.put("notifications", notes != null && notes.areNotificationsEnabled());
        runtime(context, out, declared, "camera", Manifest.permission.CAMERA);
        runtime(context, out, declared, "location", Manifest.permission.ACCESS_FINE_LOCATION);
        if (Build.VERSION.SDK_INT >= 29) {
            runtime(context, out, declared, "backgroundLocation", Manifest.permission.ACCESS_BACKGROUND_LOCATION);
            runtime(context, out, declared, "activity", Manifest.permission.ACTIVITY_RECOGNITION);
        }
        if (Build.VERSION.SDK_INT >= 31) runtime(context, out, declared, "bluetooth", Manifest.permission.BLUETOOTH_CONNECT);
        runtime(context, out, declared, "contacts", Manifest.permission.READ_CONTACTS);
        runtime(context, out, declared, "sms", Manifest.permission.READ_SMS);
        runtime(context, out, declared, "answerCalls", "android.permission.ANSWER_PHONE_CALLS");
        if (Build.VERSION.SDK_INT >= 33) runtime(context, out, declared, "music", "android.permission.READ_MEDIA_AUDIO");
        runtime(context, out, declared, "calendar", Manifest.permission.READ_CALENDAR);
        Boolean fullPhotos = runtimeValue(context, declared, fullPhotoPermission());
        Boolean selectedPhotos = Build.VERSION.SDK_INT >= 34
                ? runtimeValue(context, declared, PHOTO_SELECTED) : null;
        boolean full = Boolean.TRUE.equals(fullPhotos);
        boolean selected = Boolean.TRUE.equals(selectedPhotos);
        if (fullPhotos != null || selectedPhotos != null) {
            out.put("photos", full || selected);
            out.put("photosScope", full ? "full" : selected ? "selected" : "off");
        }
        boolean screenControl = listed(context, "enabled_accessibility_services", pkg);
        boolean noteAccess = HaleyNotificationGrant.granted(context);
        // Android does not always let an app read this lock about itself, and hides its menu item
        // once it is lifted. Either locked switch being on proves the lock is off.
        out.put("restricted", screenControl || noteAccess || !restrictedLocked(context));
        // Listed is not enough: after an update Android can leave the service listed but
        // disconnected ("Screen control unavailable" while this check said all was well).
        // Only a live connection counts; the fix is the same switch, off and on again.
        out.put("accessibility", screenControl && com.privateagent.private_agent.AgentAccessibilityService.Companion.isConnected());
        out.put("accessibilityStale", screenControl && !com.privateagent.private_agent.AgentAccessibilityService.Companion.isConnected());
        out.put("notificationAccess", noteAccess);
        out.put("systemSettings", Settings.System.canWrite(context));
        // First run on a new phone: Developer options, then Haley's own shell paired once
        // over Wireless debugging; after that the rest is one tap.
        // Shizuku is optional: its row shows only when the app is on the phone (owner, Dec 8).
        boolean shizukuApp;
        try { context.getPackageManager().getPackageInfo("moe.shizuku.privileged.api", 0); shizukuApp = true; }
        catch (Exception none) { shizukuApp = false; }
        out.put("shizukuInstalled", shizukuApp);
        // Wireless debugging came with Android 11. Before it her own shell cannot be paired, so
        // the steps that lead to it are left out instead of waiting for what cannot happen.
        boolean ownShell = Build.VERSION.SDK_INT >= 30;
        if (ownShell) out.put("developer", Settings.Global.getInt(context.getContentResolver(), Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, 0) == 1);
        if (ownShell) out.put("shell", HaleyAdbShell.paired(context));
        if (ownShell) out.put("secureSettings", context.checkSelfPermission("android.permission.WRITE_SECURE_SETTINGS") == android.content.pm.PackageManager.PERMISSION_GRANTED);
        out.put("usageAccess", op(context, AppOpsManager.OPSTR_GET_USAGE_STATS) == AppOpsManager.MODE_ALLOWED);
        // All-files management came with Android 11. Before it the plain read permission cannot
        // promise what that step says, so the step is left out there instead of shown as granted.
        if (Build.VERSION.SDK_INT >= 30) out.put("allFiles", Environment.isExternalStorageManager());
        PowerManager power = context.getSystemService(PowerManager.class);
        out.put("battery", power != null && power.isIgnoringBatteryOptimizations(pkg));
        out.put("overlay", Settings.canDrawOverlays(context));
        String assistant = Settings.Secure.getString(context.getContentResolver(), "voice_interaction_service");
        out.put("assistant", assistant != null && assistant.startsWith(pkg + "/"));
        out.put("doNotDisturb", notes != null && notes.isNotificationPolicyAccessGranted());
        out.put("lockedWake", HaleyBackgroundWakeService.lockedWake(context));
        if (zte()) out.put("autoStart", autoStart(context));
        return out;
    }

    // ---- ZTE / Nubia / RedMagic: the phone's own Auto-start switches ----------------------
    // Owner's RedMagic, Dec 30: with "Auto-start" and "Secondary launch" on Automatic, the
    // phone's AutoLaunch policy refused every restart after Android closed Haley ("SelfStart
    // BlockResult = true ... not allowed by policy"), so wake, screen control and the assistant
    // stayed dead. Set to Allowed they all came back within 15 seconds. The page is
    // Settings > Battery > Haley > App optimization; it cannot be opened directly.

    static boolean zte() {
        String m = Build.MANUFACTURER == null ? "" : Build.MANUFACTURER.toLowerCase();
        return m.contains("zte") || m.contains("nubia");
    }

    private static android.content.SharedPreferences autoPrefs(Context c) {
        return c.getApplicationContext().getSharedPreferences("haley_autostart", Context.MODE_PRIVATE);
    }

    /**
     * Whether the phone lets Haley start again by herself. Read from the phone's own policy
     * through her shell when it is connected ("selfStartMode=3, relatedStartMode=3" is Allowed);
     * without her shell, the owner's word after they visited the page, and "checked" says which.
     */
    static boolean autoStart(Context c) {
        final Context app = c.getApplicationContext();
        if (HaleyAdbShell.paired(app)) {
            new Thread(() -> readAutoStart(app), "haley-autostart-read").start();
        }
        return autoPrefs(app).getBoolean("allowed", false);
    }

    /** The phone's policy, read only (dumpsys AutoLaunch -p). Null when it could not be read. */
    static Boolean readAutoStart(Context app) {
        String said = HaleyAdbShell.run(app, "dumpsys AutoLaunch -p " + app.getPackageName() + " 2>&1", 4000);
        if (said == null) return null;
        java.util.regex.Matcher self = java.util.regex.Pattern.compile("selfStartMode=(\\d+)").matcher(said);
        java.util.regex.Matcher related = java.util.regex.Pattern.compile("relatedStartMode=(\\d+)").matcher(said);
        if (!self.find() || !related.find()) return null;
        boolean allowed = "3".equals(self.group(1)) && "3".equals(related.group(1));
        autoPrefs(app).edit().putBoolean("allowed", allowed).putBoolean("checked", true).apply();
        HaleyDiagnostics.init(app);
        HaleyDiagnostics.line("phone auto-start self=" + self.group(1) + " related=" + related.group(1));
        return allowed;
    }

    /**
     * Haley says when the phone kept her from coming back: Android closed her, and she started
     * again only minutes later (a permitted restart takes seconds). On ZTE phones the notice
     * opens Battery, where Auto-start is; never when the switch is known to be Allowed.
     */
    public static void tellIfBlocked(Context c) {
        if (Build.VERSION.SDK_INT < 30 || !zte()) return;
        final Context app = c.getApplicationContext();
        try {
            android.app.ActivityManager am = app.getSystemService(android.app.ActivityManager.class);
            if (am == null) return;
            android.app.ApplicationExitInfo last = null; // her main process only, not the model's
            for (android.app.ApplicationExitInfo e : am.getHistoricalProcessExitReasons(app.getPackageName(), 0, 8)) {
                if (app.getPackageName().equals(e.getProcessName())) { last = e; break; }
            }
            if (last == null) return;
            int why = last.getReason();
            boolean closedByPhone = why == android.app.ApplicationExitInfo.REASON_LOW_MEMORY
                    || why == android.app.ApplicationExitInfo.REASON_OTHER
                    || why == android.app.ApplicationExitInfo.REASON_SIGNALED;
            // From her last close to this process's start, not to now: the assistant can be
            // ready again later without her having been away.
            long started = System.currentTimeMillis() - (android.os.SystemClock.elapsedRealtime() - Process.getStartElapsedRealtime());
            long away = started - last.getTimestamp();
            android.content.SharedPreferences p = autoPrefs(app);
            if (!closedByPhone || away < 3 * 60_000L || p.getLong("toldFor", 0) == last.getTimestamp()) return;
            if (p.getBoolean("allowed", false) && p.getBoolean("checked", false)) return;
            p.edit().putLong("toldFor", last.getTimestamp()).apply();
            HaleyDiagnostics.init(app);
            HaleyDiagnostics.line("closed by the phone and not started again for " + away / 60_000L + " min");
            NotificationManager nm = app.getSystemService(NotificationManager.class);
            if (nm == null) return;
            final String channel = "haley_autostart";
            if (nm.getNotificationChannel(channel) == null)
                nm.createNotificationChannel(new android.app.NotificationChannel(channel, "Haley could not start again", NotificationManager.IMPORTANCE_DEFAULT));
            Intent battery = new Intent(Intent.ACTION_POWER_USAGE_SUMMARY).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            android.app.PendingIntent open = android.app.PendingIntent.getActivity(app, 7414, battery,
                    android.app.PendingIntent.FLAG_IMMUTABLE | android.app.PendingIntent.FLAG_UPDATE_CURRENT);
            String text = "The phone closed Haley and did not let her start again, so the wake phrase and screen control were off. "
                    + "In Battery, tap Haley, then App optimization, and set Auto-start, Secondary launch and Background running to Allowed.";
            nm.notify(7414, new android.app.Notification.Builder(app, channel)
                    .setSmallIcon(com.privateagent.private_agent.R.drawable.ic_haley)
                    .setContentTitle("Haley was kept from coming back")
                    .setContentText(text)
                    .setStyle(new android.app.Notification.BigTextStyle().bigText(text))
                    .setContentIntent(open).setAutoCancel(true)
                    .build());
        } catch (RuntimeException unreadable) { /* nothing to say */ }
    }

    /** The owner came back from the page: their word stands until her shell can read it. */
    static void ownerSetAutoStart(Context c) {
        // With her shell paired she reads the real switch on the next look; only without it does
        // the owner's visit count, and the closed-and-blocked notice still watches (review Dec 30).
        if (HaleyAdbShell.paired(c)) return;
        autoPrefs(c).edit().putBoolean("allowed", true).putBoolean("checked", false).apply();
    }

    // Read only the named capabilities; don't fetch pairing state or any owner data.
    static String voiceStatus(Context context, HaleyPermissionStatusWords.Check check) {
        String settings = " You can review this in Haley's Permissions screen.";
        if (check == HaleyPermissionStatusWords.Check.BUBBLE_PERMISSION) {
            return "Floating bubble permission is " + HaleyPermissionStatusWords.status(
                    Settings.canDrawOverlays(context)) + ". This checks permission, not whether a bubble is visible." + settings;
        }
        if (check == HaleyPermissionStatusWords.Check.CALENDAR) {
            return "Calendar access is " + HaleyPermissionStatusWords.status(
                    runtimeValue(context, declared(context), Manifest.permission.READ_CALENDAR))
                    + ". Review calendar access in Android App info, under Permissions for Haley.";
        }
        boolean listed = listed(context, "enabled_accessibility_services", context.getPackageName());
        boolean connected = com.privateagent.private_agent.AgentAccessibilityService.Companion.isConnected();
        String screen = HaleyPermissionStatusWords.screenStatus(connected, listed);
        if (check == HaleyPermissionStatusWords.Check.SCREEN_CONTROL) {
            return "Screen control is " + screen + "." + settings;
        }
        if (check != HaleyPermissionStatusWords.Check.SUMMARY) return null;
        List<String> declared = declared(context);
        return "Microphone is " + HaleyPermissionStatusWords.status(
                runtimeValue(context, declared, Manifest.permission.RECORD_AUDIO))
                + ". Screen control is " + screen + ". Calendar access is "
                + HaleyPermissionStatusWords.status(runtimeValue(context, declared, Manifest.permission.READ_CALENDAR))
                + ". Floating bubble permission is "
                + HaleyPermissionStatusWords.status(Settings.canDrawOverlays(context))
                + ". For the full list, open Haley's Permissions screen.";
    }

    private static List<String> declared(Context context) {
        try {
            PackageInfo info = context.getPackageManager()
                    .getPackageInfo(context.getPackageName(), PackageManager.GET_PERMISSIONS);
            return info.requestedPermissions == null ? List.of() : Arrays.asList(info.requestedPermissions);
        } catch (PackageManager.NameNotFoundException e) { return List.of(); }
    }

    /** A step for a permission this build does not declare is left out (absent key). */
    private static void runtime(Context context, Map<String, Object> out, List<String> declared,
                                String key, String permission) {
        Boolean value = runtimeValue(context, declared, permission);
        if (value != null) out.put(key, value);
    }

    private static Boolean runtimeValue(Context context, List<String> declared, String permission) {
        return declared.contains(permission)
                ? context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED : null;
    }

    private static boolean listed(Context context, String setting, String pkg) {
        String value = Settings.Secure.getString(context.getContentResolver(), setting);
        if (value == null) return false;
        for (String item : value.split(":")) {
            ComponentName name = ComponentName.unflattenFromString(item);
            if (name != null && pkg.equals(name.getPackageName())) return true;
        }
        return false;
    }

    private static int op(Context context, String name) {
        AppOpsManager ops = context.getSystemService(AppOpsManager.class);
        if (ops == null) return AppOpsManager.MODE_ERRORED;
        try {
            return Build.VERSION.SDK_INT >= 29 ? ops.unsafeCheckOpNoThrow(name, Process.myUid(), context.getPackageName())
                    : ops.checkOpNoThrow(name, Process.myUid(), context.getPackageName());
        }
        catch (RuntimeException e) { return AppOpsManager.MODE_ERRORED; }
    }

    /** Android's sideload lock on accessibility and notification access (Android 13 and later). */
    private static int lastRestrictedMode = -99;

    private static boolean restrictedLocked(Context context) {
        if (Build.VERSION.SDK_INT < 33) return false;
        int mode = op(context, "android:access_restricted_settings");
        if (mode != lastRestrictedMode) {
            lastRestrictedMode = mode;
            HaleyDiagnostics.line("setup sideload lock mode=" + mode); // owner, Dec 8: the row lagged
        }
        return mode != AppOpsManager.MODE_ALLOWED;
    }

    /** Opens the page for a step. Returns "direct", "list", "appInfo" or "none". */
    static String open(Activity activity, String step) {
        if ("photos".equals(step) && requestPhotos(activity)) return "prompt";
        Uri me = Uri.fromParts("package", activity.getPackageName(), null);
        Intent appInfo = appInfoIntent(activity);
        Intent[] tries;
        if ("autoStart".equals(step)) {
            // No direct link: the page is guarded by a ZTE permission. Battery opens; the owner
            // taps Haley, then App optimization, and sets the three switches to Allowed.
            if (!start(activity, new Intent(Intent.ACTION_POWER_USAGE_SUMMARY))) start(activity, appInfo);
            ownerSetAutoStart(activity);
            return "list";
        }
        if ("lockedWake".equals(step)) {
            // Haley's own switch, turned on by the owner's tap on this step.
            HaleyBackgroundWakeService.setLockedWake(activity, true);
            return "done";
        }
        switch (step) {
            case "accessibility":
                tries = new Intent[] { new Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS) }; break;
            case "notifications": // the switch itself, on every Android version
                tries = new Intent[] { new Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        .putExtra(Settings.EXTRA_APP_PACKAGE, activity.getPackageName()) }; break;
            case "notificationAccess":
                tries = new Intent[] { new Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS) }; break;
            case "systemSettings":
                tries = new Intent[] { new Intent(Settings.ACTION_MANAGE_WRITE_SETTINGS, me),
                        new Intent(Settings.ACTION_MANAGE_WRITE_SETTINGS) }; break;
            case "usageAccess":
                tries = new Intent[] { new Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS, me),
                        new Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS) }; break;
            case "allFiles":
                tries = new Intent[] {
                        new Intent("android.settings.MANAGE_APP_ALL_FILES_ACCESS_PERMISSION", me),
                        new Intent("android.settings.MANAGE_ALL_FILES_ACCESS_PERMISSION") }; break;
            case "battery":
                tries = new Intent[] { new Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS) }; break;
            case "overlay":
                tries = new Intent[] { new Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, me),
                        new Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION) }; break;
            case "assistant":
                tries = new Intent[] { new Intent(Settings.ACTION_VOICE_INPUT_SETTINGS),
                        new Intent(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS) }; break;
            case "doNotDisturb":
                tries = new Intent[] { new Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS) }; break;
            case "developer": // Build number lives on About phone
                tries = new Intent[] { new Intent(Settings.ACTION_DEVICE_INFO_SETTINGS) }; break;
            case "secureSettings": // granted over USB; USB debugging lives in Developer options
                tries = new Intent[] { new Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS),
                        new Intent(Settings.ACTION_DEVICE_INFO_SETTINGS) }; break;
            default: // runtime permissions and the sideload lock live on Haley's App info page
                tries = new Intent[0];
        }
        for (int i = 0; i < tries.length; i++) {
            if (start(activity, tries[i])) return i == 0 && tries[i].getData() != null ? "direct" : "list";
        }
        return start(activity, appInfo) ? "appInfo" : "none";
    }

    static Intent appInfoIntent(Context context) {
        return new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.fromParts("package", context.getPackageName(), null));
    }

    private static boolean start(Activity activity, Intent intent) {
        try { activity.startActivity(intent); return true; }
        catch (RuntimeException e) { return false; }
    }
}
