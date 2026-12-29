package com.local.haley.agent;

import android.app.AppOpsManager;
import android.app.KeyguardManager;
import android.app.usage.UsageStats;
import android.app.usage.UsageStatsManager;
import android.content.Context;
import android.content.Intent;

import java.util.ArrayList;
import java.util.Calendar;
import java.util.Comparator;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.regex.Pattern;

/** The app's existing local package and Usage access queries, shared by the screen and wake card. */
public final class HaleyAppUsage {
    enum Ask { NONE, INSTALLED, TODAY }
    private static final Pattern WORDS = Pattern.compile(
        "^(?:(?:please|show(?: me)?|list(?: me)?|check|read(?: me)?|what are|tell me) )*"
        + "(?:(?:my|the|today's) )?(installed apps|app usage|most used apps|top used apps|"
        + "which apps did i use|what apps did i use)(?: today| now)?[.?!]*$", Pattern.CASE_INSENSITIVE);
    private HaleyAppUsage() {}

    static Ask parse(String text) {
        if (text == null || text.length() > 150) return Ask.NONE;
        var m = WORDS.matcher(text.trim());
        if (!m.matches()) return Ask.NONE;
        return m.group(1).equalsIgnoreCase("installed apps") ? Ask.INSTALLED : Ask.TODAY;
    }

    public static boolean allowed(Context app) {
        AppOpsManager ops = app.getSystemService(AppOpsManager.class);
        try {
            return ops != null && ops.checkOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS,
                    android.os.Process.myUid(), app.getPackageName()) == AppOpsManager.MODE_ALLOWED;
        } catch (RuntimeException denied) { return false; }
    }

    static boolean unlocked(Context app) {
        KeyguardManager lock = app.getSystemService(KeyguardManager.class);
        return lock != null && !lock.isDeviceLocked() && !lock.isKeyguardLocked();
    }

    public static List<Map<String, Object>> installed(Context app, int limit) {
        var pm = app.getPackageManager();
        var items = new ArrayList<Map<String, Object>>();
        var packages = new HashSet<String>();
        var launchable = new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER);
        for (var activity : pm.queryIntentActivities(launchable, 0)) {
            String pkg = activity.activityInfo.packageName;
            if (!packages.add(pkg)) continue;
            String label = cleanName(String.valueOf(activity.loadLabel(pm)));
            if (!label.isEmpty()) items.add(Map.of("name", label, "packageName", pkg));
        }
        items.sort(Comparator.comparing(row -> ((String)row.get("name")).toLowerCase(Locale.ROOT)));
        return List.copyOf(items.subList(0, Math.min(Math.max(0, Math.min(200, limit)), items.size())));
    }

    public static List<Map<String, Object>> today(Context app) {
        if (!unlocked(app) || !allowed(app)) return List.of();
        UsageStatsManager manager = app.getSystemService(UsageStatsManager.class);
        if (manager == null) return List.of();
        Calendar start = Calendar.getInstance();
        long end = start.getTimeInMillis();
        start.set(Calendar.HOUR_OF_DAY, 0);
        start.set(Calendar.MINUTE, 0);
        start.set(Calendar.SECOND, 0);
        start.set(Calendar.MILLISECOND, 0);
        var data = manager.queryAndAggregateUsageStats(start.getTimeInMillis(), end);
        if (data == null) return List.of();
        var sorted = new ArrayList<UsageStats>(data.values());
        sorted.sort(Comparator.comparingLong(UsageStats::getTotalTimeInForeground).reversed());
        var pm = app.getPackageManager();
        var items = new ArrayList<Map<String, Object>>();
        for (var entry : sorted) {
            long minutes = entry.getTotalTimeInForeground() / 60_000;
            if (minutes < 1 || minutes > 1440) continue;
            String pkg = entry.getPackageName();
            try {
                String label = cleanName(String.valueOf(pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0))));
                if (label.isEmpty()) continue;
                String duration = minutes >= 60 ? minutes / 60 + " h " + minutes % 60 + " min" : minutes + " min";
                items.add(Map.of("name", label, "packageName", pkg, "minutes", minutes,
                        "formatted", duration));
            } catch (android.content.pm.PackageManager.NameNotFoundException unavailable) { /* don't speak package names */ }
            if (items.size() >= 10) break;
        }
        return items;
    }

    static String say(Context app, Ask what) {
        if (!unlocked(app)) return "Unlock your phone before asking about your apps.";
        if (what == Ask.TODAY && !allowed(app)) return "Turn on Usage access for Haley in Android Settings before asking about app time.";
        try {
            var rows = what == Ask.TODAY ? today(app) : installed(app, 7);
            if (!unlocked(app) || (what == Ask.TODAY && !allowed(app))) return "I couldn't verify access to those app details.";
            return describe(rows, what);
        } catch (RuntimeException unavailable) {
            return "I couldn't read app details right now.";
        }
    }

    static String describe(List<Map<String, Object>> rows, Ask what) {
        if (rows.isEmpty()) return what == Ask.TODAY
                ? "Android didn't return any named foreground app entries of at least one minute today."
                : "Android didn't return any launchable apps.";
        var items = new ArrayList<String>();
        int count = what == Ask.TODAY ? 4 : 6;
        for (var row : rows) {
            if (!(row.get("name") instanceof String name) || name.isBlank()) continue;
            items.add(what == Ask.TODAY ? name + ", " + row.get("formatted") : name);
            if (items.size() >= count) break;
        }
        return (what == Ask.TODAY ? "Android's reported foreground app time today: " : "Your launchable apps include ")
                + String.join("; ", items) + ".";
    }

    private static String cleanName(String name) {
        String clean = name.replaceAll("[\\p{Cc}\\p{Cf}]", " ").trim();
        return clean.substring(0, Math.min(72, clean.length()));
    }
}
