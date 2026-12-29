package com.local.haley.agent;

import java.util.regex.Pattern;

/** Only an explicit request about this sound; never infer the clip or apply it from speech. */
final class HaleySoundReviewWords {
    private static final Pattern REQUEST = Pattern.compile(
            "^(?:please )?(?:set|use|make) (?:that|this)(?: (?:sound|chime|clip))?"
            + " (?:as )?(?:my|the) (ringtone|alarm (?:sound|tone)|notification (?:sound|tone))"
            + "(?: (?:but )?ask me first)?$");

    enum Kind {
        RINGTONE("ringtone", "review-ringtone"),
        ALARM("alarm sound", "review-alarm"),
        NOTIFICATION("notification sound", "review-notification");

        final String label, action;
        Kind(String label, String action) { this.label = label; this.action = action; }
    }

    static Kind parse(String words) {
        if (words == null) return null;
        var match = REQUEST.matcher(words);
        if (!match.matches()) return null;
        String type = match.group(1);
        return type.equals("ringtone") ? Kind.RINGTONE
                : type.startsWith("alarm ") ? Kind.ALARM : Kind.NOTIFICATION;
    }

    static boolean notification(String words) { return parse(words) == Kind.NOTIFICATION; }
}