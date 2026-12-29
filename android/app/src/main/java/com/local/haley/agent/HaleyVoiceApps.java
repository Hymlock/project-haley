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
        List<String> names = new ArrayList<>();
        for (Installed app : apps) {
            if (!names.contains(app.label())) names.add(app.label());
            if (names.size() == 3) break;
        }
        if (names.size() < 2) return "Two installed apps have that same name. Open the one you want from your launcher.";
        return "Say open and the app name. Which should I open: " + String.join(" or ", names) + "?";
    }
}
