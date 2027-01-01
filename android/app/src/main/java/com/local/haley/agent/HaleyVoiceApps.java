package com.local.haley.agent;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;

/** Strict spoken launcher matching. Multiple packages never auto-select. */
public final class HaleyVoiceApps {
    public record Installed(String label, String pkg) { }
    private HaleyVoiceApps() { }

    private static String compact(String text) {
        String t = text.strip().toLowerCase(Locale.ROOT);
        return t.matches("[a-z0-9 _-]+") ? t.replaceAll("[ _-]+", "") : "";
    }

    static String subject(String text) {
        return text.trim().replaceFirst("(?i)[,; ]+(?:not (?:a )?web search|without playing anything)[.?! ]*$", "")
                .replaceFirst("(?i)\\s+(?:app|application)(?: please)?[.?! ]*$", "").trim();
    }

    static boolean expectsApp(String said) {
        String name = compact(subject(said));
        return List.of("weather", "calculator", "vlc", "vlcplayer", "vlcmediaplayer",
                "youtube", "yt", "pandora", "pandoraradio", "playstore", "googleplay", "googleplaystore").contains(name);
    }

    /** Who makes the app, as people say it. */
    static List<String> makers(String pkg) {
        String p = pkg.toLowerCase(Locale.ROOT);
        if (p.startsWith("com.google.") || p.equals("com.android.chrome") || p.equals("com.android.vending")) return List.of("google");
        if (p.startsWith("com.microsoft.")) return List.of("microsoft");
        if (p.startsWith("com.samsung.") || p.startsWith("com.sec.")) return List.of("samsung");
        if (p.startsWith("com.amazon.") || p.startsWith("com.audible.")) return List.of("amazon");
        if (p.startsWith("com.facebook.")) return List.of("facebook", "meta");
        if (p.startsWith("com.adobe.")) return List.of("adobe");
        if (p.startsWith("com.apple.")) return List.of("apple");
        if (p.startsWith("com.motorola.")) return List.of("motorola");
        return List.of();
    }

    static List<Installed> matches(String said, Iterable<Installed> apps) {
        String raw = subject(said), want = compact(raw);
        var eligible = new ArrayList<Installed>();
        for (Installed app : apps) {
            if (raw.equalsIgnoreCase(app.pkg())) return List.of(app);
            eligible.add(app);
        }
        var named = new LinkedHashMap<String, Installed>();
        var spaced = new LinkedHashMap<String, Installed>();
        boolean generic = want.equals("weather") || want.equals("calculator");
        for (Installed app : eligible) {
            if (raw.equalsIgnoreCase(app.label()) || (generic &&
                    app.label().toLowerCase(Locale.ROOT).matches(".*\\b" + want + "\\b.*"))) {
                named.putIfAbsent(app.pkg(), app);
            }
            if (want.length() >= 3 && want.equals(compact(app.label()))) {
                spaced.putIfAbsent(app.pkg(), app);
            }
        }
        if (!named.isEmpty()) return new ArrayList<>(named.values());
        if (!spaced.isEmpty()) return new ArrayList<>(spaced.values());
        // "Google Drive" for the app labelled "Drive", "Word" for "Microsoft Word": the maker's name
        // counts for that maker's apps. Anything looser is decided by HaleyAppMatch (Dart).
        var made = new LinkedHashMap<String, Installed>();
        for (Installed app : eligible) {
            String label = compact(app.label());
            for (String maker : makers(app.pkg())) {
                if (label.length() >= 3 && want.equals(maker + label) || want.length() >= 3 && label.equals(maker + want)) {
                    made.putIfAbsent(app.pkg(), app);
                }
            }
        }
        if (!made.isEmpty()) return new ArrayList<>(made.values());
        String preferred = switch (want) {
            case "vlc", "vlcplayer", "vlcmediaplayer" -> "org.videolan.vlc";
            case "youtube", "yt" -> "com.google.android.youtube";
            case "pandora", "pandoraradio" -> "com.pandora.android";
            case "googleplay", "playstore", "googleplaystore" -> "com.android.vending";
            default -> "";
        };
        if (!preferred.isEmpty()) {
            for (Installed app : eligible) if (preferred.equals(app.pkg())) return List.of(app);
        }
        return List.of();
    }

    static String clarify(List<Installed> apps) {
        // Two apps with one name are told apart by who makes them ("Clock by Google"), the same
        // names her screen uses, so "open Clock by Google" opens that one.
        List<String> names = new ArrayList<>();
        for (String name : labels(apps)) {
            if (!names.contains(name)) names.add(name);
            if (names.size() == 3) break;
        }
        if (names.size() < 2) return "Two installed apps have that same name. Open the one you want from your launcher.";
        return "Say open and the app name. Which should I open: " + String.join(" or ", names) + "?";
    }

    /** The names [apps] are told apart by, in the same order: a label only one has stays as it is. */
    static List<String> labels(List<Installed> apps) {
        java.util.Map<String, Integer> count = new java.util.HashMap<>();
        for (Installed app : apps) count.merge(app.label(), 1, Integer::sum);
        java.util.Map<String, Integer> seen = new java.util.HashMap<>();
        List<String> out = new ArrayList<>();
        for (Installed app : apps) {
            String name = count.get(app.label()) > 1 ? app.label() + " by " + maker(app.pkg()) : app.label();
            int n = seen.merge(name, 1, Integer::sum);
            out.add(n == 1 ? name : name + ", number " + n);
        }
        return out;
    }

    /** Who makes the app in [pkg], as a word: com.google.android.deskclock is "Google". */
    static String maker(String pkg) {
        java.util.Set<String> skip = java.util.Set.of("com", "org", "net", "android", "app", "apps", "mobile", "cn", "io");
        for (String p : pkg.split("\\.")) {
            if (skip.contains(p) || p.length() < 2) continue;
            if (p.equals("deskclock")) return "Android";
            return Character.toUpperCase(p.charAt(0)) + p.substring(1);
        }
        return pkg;
    }

    /** The package the phone uses for the built-in job [spoken] names ("clock", "camera"), or null. */
    public static String phoneDefault(android.content.Context c, String spoken) {
        String q = spoken.toLowerCase(Locale.ROOT).replaceAll("[^a-z ]", "").trim()
                .replaceFirst("^(?:the|my) ", "").replaceFirst(" app$", "");
        android.content.Intent ask;
        switch (q) {
            case "clock": case "alarm": case "alarms": case "alarm clock": case "timer": case "timers": case "stopwatch":
                // The one "open my clock" uses (HaleyStandardCommands): both open the same clock.
                ask = new android.content.Intent(android.provider.AlarmClock.ACTION_SET_ALARM); break;
            case "phone": case "dialer": case "phone app": case "call": ask = new android.content.Intent(android.content.Intent.ACTION_DIAL); break;
            case "camera": ask = new android.content.Intent(android.provider.MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA); break;
            default:
                String cat = switch (q) {
                    case "calendar" -> android.content.Intent.CATEGORY_APP_CALENDAR;
                    case "messages", "messaging", "message", "texts", "sms" -> android.content.Intent.CATEGORY_APP_MESSAGING;
                    case "contacts", "people" -> android.content.Intent.CATEGORY_APP_CONTACTS;
                    case "browser", "internet", "web" -> android.content.Intent.CATEGORY_APP_BROWSER;
                    case "email", "mail" -> android.content.Intent.CATEGORY_APP_EMAIL;
                    case "maps", "map" -> android.content.Intent.CATEGORY_APP_MAPS;
                    case "music" -> android.content.Intent.CATEGORY_APP_MUSIC;
                    case "gallery", "photos" -> android.content.Intent.CATEGORY_APP_GALLERY;
                    case "calculator" -> android.content.Intent.CATEGORY_APP_CALCULATOR;
                    default -> null;
                };
                if (cat == null) return null;
                ask = android.content.Intent.makeMainSelectorActivity(android.content.Intent.ACTION_MAIN, cat);
        }
        try {
            boolean clock = android.provider.AlarmClock.ACTION_SET_ALARM.equals(ask.getAction());
            // The Clock the owner picked before comes first (the one her alarms go to).
            if (clock) {
                String chosen = c.getSharedPreferences("haley_clock", android.content.Context.MODE_PRIVATE).getString("chosen", null);
                if (chosen != null && c.getPackageManager().getLaunchIntentForPackage(chosen) != null) return chosen;
            }
            // Launcher filters often leave out CATEGORY_DEFAULT, so not MATCH_DEFAULT_ONLY.
            var info = c.getPackageManager().resolveActivity(ask, 0);
            String pkg = info == null || info.activityInfo == null ? null : info.activityInfo.packageName;
            if (pkg != null && !pkg.equals("android")) return pkg;
            // No default (Android would show its chooser): the one the phone's maker put on it.
            return phonesOwn(c, ask.getSelector() != null ? ask.getSelector() : ask, clock);
        } catch (RuntimeException e) {
            return null;
        }
    }

    /**
     * Of the apps that do [job], the one the phone came with from its maker, or null when that does
     * not settle it (RedMagic, Dec 30: ZTE's clock and Google's, and no default). A preinstalled app
     * comes before one the owner added; among preinstalled ones, the maker's before Google's.
     */
    public static String phonesOwn(android.content.Context c, android.content.Intent job, boolean defaultOnly) {
        var pm = c.getPackageManager();
        List<String> all = new ArrayList<>();
        for (var r : pm.queryIntentActivities(job, defaultOnly ? android.content.pm.PackageManager.MATCH_DEFAULT_ONLY : 0)) {
            if (r.activityInfo == null || all.contains(r.activityInfo.packageName) || c.getPackageName().equals(r.activityInfo.packageName)) continue;
            all.add(r.activityInfo.packageName);
        }
        return phonesOwn(all, pkg -> {
            try {
                return (pm.getApplicationInfo(pkg, 0).flags & (android.content.pm.ApplicationInfo.FLAG_SYSTEM | android.content.pm.ApplicationInfo.FLAG_UPDATED_SYSTEM_APP)) != 0;
            } catch (android.content.pm.PackageManager.NameNotFoundException gone) {
                return false;
            }
        });
    }

    /** The rule alone, for tests: [preinstalled] tells which came with the phone. */
    static String phonesOwn(List<String> all, java.util.function.Predicate<String> preinstalled) {
        if (all.size() == 1) return all.get(0);
        List<String> came = new ArrayList<>();
        for (String pkg : all) if (preinstalled.test(pkg)) came.add(pkg);
        if (came.size() == 1) return came.get(0);
        List<String> maker = new ArrayList<>();
        for (String pkg : came) if (!pkg.startsWith("com.google.") && !pkg.startsWith("com.android.")) maker.add(pkg);
        return maker.size() == 1 ? maker.get(0) : null;
    }
}
