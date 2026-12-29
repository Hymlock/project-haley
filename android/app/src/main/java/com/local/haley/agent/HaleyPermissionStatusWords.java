package com.local.haley.agent;

import java.util.Locale;
import java.util.regex.Pattern;

/** Exact owner questions. Permission changes and composite goals never enter this read-only route. */
final class HaleyPermissionStatusWords {
    enum Check {
        NONE, SUMMARY, SCREEN_CONTROL, BUBBLE_PERMISSION, CALENDAR
    }
    private static final String SCREEN = "(?:screen control|accessibility(?: service)?)";
    private static final String BUBBLE = "(?:floating bubble|overlay)";
    private static final Pattern SCREEN_CHECK = Pattern.compile(
            "(?:is (?:haley's )?" + SCREEN + " (?:on|enabled|connected|available)|(?:check |show )?(?:haley's )?"
            + SCREEN + " status|does haley have " + SCREEN + ")");
    private static final Pattern BUBBLE_CHECK = Pattern.compile(
            "(?:is (?:the )?" + BUBBLE + " permission (?:on|granted|enabled)|(?:check |show )?(?:the )?"
            + BUBBLE + " permission(?: status)?|does haley have (?:the )?" + BUBBLE + " permission)");
    private HaleyPermissionStatusWords() {}

    static Check parse(String said) {
        if (said == null) return Check.NONE;
        String words = said.toLowerCase(Locale.ROOT).replace('’', '\'')
                .strip().replaceFirst("[.?!]+$", "").strip().replaceAll("\\s+", " ");
        if (words.matches("(?:please )?.+")) words = words.replaceFirst("^please ", "");
        if (words.matches("(?:(?:check|show)(?: me)? (?:haley's |my |the )?)?permissions? status"
                + "|what permissions does haley have")) return Check.SUMMARY;
        if (SCREEN_CHECK.matcher(words).matches()) return Check.SCREEN_CONTROL;
        if (BUBBLE_CHECK.matcher(words).matches()) return Check.BUBBLE_PERMISSION;
        if (words.matches("is calendar (?:access|permission) (?:on|granted|enabled)"
                + "|(?:check |show )?calendar (?:access|permission) status"
                + "|does haley have calendar access")) return Check.CALENDAR;
        return Check.NONE;
    }

    static String status(Boolean declaredGrant) {
        return declaredGrant == null ? "not reported" : declaredGrant ? "on" : "off";
    }

    static String screenStatus(boolean connected, boolean listed) {
        return connected && listed ? "on" : listed ? "enabled in Android but disconnected" : "off";
    }
}