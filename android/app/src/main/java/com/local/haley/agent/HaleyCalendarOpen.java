package com.local.haley.agent;

import java.util.Locale;
import java.util.regex.Pattern;

/**
 * Which calendar app "open ..." asks for. "Open my calendar" is the
 * phone's default calendar. "Open Google Calendar" names one app: Google Calendar
 * ({@link #GOOGLE_PACKAGE}) opens if it is installed, and otherwise she says it isn't; another
 * calendar is never opened in its place. Plain Java for the PC checks (tool/verify_calendar_open.ps1).
 */
final class HaleyCalendarOpen {
    private HaleyCalendarOpen() {}

    static final String DEFAULT = "default", GOOGLE = "google";
    static final String GOOGLE_PACKAGE = "com.google.android.calendar";

    private static final Pattern MINE = Pattern.compile("(?:my |the )?calendar(?: app)?");
    private static final Pattern GOOGLES = Pattern.compile("(?:my |the )?google calendar(?: app)?");

    /** For the words after "open" (OPEN_APP's app name): DEFAULT, GOOGLE, or null when not a calendar. */
    static String which(String app) {
        if (app == null) return null;
        String w = app.trim().toLowerCase(Locale.ROOT).replaceAll("\\s+", " ");
        if (MINE.matcher(w).matches()) return DEFAULT;
        if (GOOGLES.matcher(w).matches()) return GOOGLE;
        return null;
    }

    /** The calendar a tool answer's 'launch' entry asks for ("calendar-app", "google-calendar"), or null. */
    static String forLaunch(Object launch) {
        if ("calendar-app".equals(launch)) return DEFAULT;
        if ("google-calendar".equals(launch)) return GOOGLE;
        return null;
    }

    /** The package that must open, or null when any default calendar will do. */
    static String packageFor(String which) { return GOOGLE.equals(which) ? GOOGLE_PACKAGE : null; }

    /** What she says when that calendar did not open. */
    static String missing(String which) {
        return GOOGLE.equals(which) ? "Google Calendar isn't installed on this phone."
                : "I couldn't find a calendar app to open on this phone.";
    }
}
