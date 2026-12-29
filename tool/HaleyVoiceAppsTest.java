package com.local.haley.agent;

import java.util.List;

public final class HaleyVoiceAppsTest {
    public static void main(String[] args) {
        var weather = new HaleyVoiceApps.Installed("Weather", "example.weather");
        var pixel = new HaleyVoiceApps.Installed("Pixel Weather", "example.pixel");
        var vlc = new HaleyVoiceApps.Installed("VLC for Android", "org.videolan.vlc");
        var youTube = new HaleyVoiceApps.Installed("YouTube", "com.google.android.youtube");
        var pandora = new HaleyVoiceApps.Installed("Pandora", "com.pandora.android");
        var apps = List.of(weather, pixel, vlc, youTube, pandora);
        check(HaleyVoiceApps.matches("weather app, not a web search", apps).size() == 2);
        check(HaleyVoiceApps.matches("Pixel Weather", apps).equals(List.of(pixel)));
        check(HaleyVoiceApps.matches("V L C without playing anything", apps).equals(List.of(vlc)));
        check(HaleyVoiceApps.matches("You Tube", apps).equals(List.of(youTube)));
        check(HaleyVoiceApps.matches("Pandora radio", apps).equals(List.of(pandora)));
        check(HaleyVoiceApps.matches("pandor", apps).isEmpty());
        check(HaleyVoiceApps.matches("example.pixel", apps).equals(List.of(pixel)));
        check(HaleyVoiceApps.clarify(List.of(weather, pixel)).contains("Which should I open"));
        check(HaleyVoiceApps.matches("weather", List.of(weather, weather)).size() == 1);
        var otherYouTube = new HaleyVoiceApps.Installed("YouTube", "example.youtube.other");
        var japanese = new HaleyVoiceApps.Installed("日本語", "example.jp");
        var onlyVlc = new HaleyVoiceApps.Installed("VLC", "example.other.vlc");
        check(HaleyVoiceApps.matches("YouTube", List.of(otherYouTube, youTube)).size() == 2);
        check(HaleyVoiceApps.matches("com.google.android.youtube", List.of(otherYouTube, youTube)).equals(List.of(youTube)));
        check(HaleyVoiceApps.matches("YouTube 日本語", apps).isEmpty());
        check(HaleyVoiceApps.matches("日本語", List.of(japanese)).equals(List.of(japanese)));
        check(HaleyVoiceApps.matches("VLC", List.of(vlc, onlyVlc)).equals(List.of(onlyVlc)));
        var drive = new HaleyVoiceApps.Installed("Drive", "com.google.android.apps.docs");
        var word = new HaleyVoiceApps.Installed("Microsoft Word", "com.microsoft.office.word");
        var other = new HaleyVoiceApps.Installed("Calendar", "com.samsung.android.calendar");
        var made = List.of(drive, word, other);
        check(HaleyVoiceApps.matches("Google Drive", made).equals(List.of(drive)));
        check(HaleyVoiceApps.matches("Drive", made).equals(List.of(drive)));
        check(HaleyVoiceApps.matches("Word", made).equals(List.of(word)));
        check(HaleyVoiceApps.matches("Google Calendar", made).isEmpty());
        check(HaleyVoiceApps.matches("Samsung Calendar", made).equals(List.of(other)));
        System.out.println("All checks passed");
    }
    private static void check(boolean value) {
        if (!value) throw new AssertionError();
    }
}
