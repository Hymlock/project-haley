package com.local.haley.agent;

import java.util.regex.Pattern;

/** No tool result is available to the native conversational model. */
final class HaleyModelDeviceClaims {
    private HaleyModelDeviceClaims() {}
    /** A question about the phone itself, and a figure in the reply: the chat model cannot know it. */
    private static final Pattern DEVICE_ASKED = Pattern.compile("\\b(?:storage|space|disk|battery|charge|charged|charging|memory|ram|wi-?fi|signal|data usage|screen time|(?:phone|device|battery) temperature|cpu|media volume|volume level|compass|sensor readings|gigabytes?|megabytes?)\\b", Pattern.CASE_INSENSITIVE);
    private static final Pattern FIGURE = Pattern.compile("\\b\\d[\\d.,]*\\s?(?:gb|gigabytes?|mb|megabytes?|tb|terabytes?|percent|%|mah|hours?|minutes?|degrees?|dbm?|m[av]|watts?)", Pattern.CASE_INSENSITIVE);

    private static final Pattern PERSONAL_READING = Pattern.compile(
            "\\byour (?:phone|device|battery|(?:media )?volume|wi-?fi|network|internet connection|sensor|storage) "
            + "(?:is|reads|reports|has|shows) (?:at |currently |now |about |roughly |around |not |fully |still )*"
            + "(?:\\d|charging\\b|discharging\\b|connected\\b|disconnected\\b|online\\b|offline\\b|muted\\b|unmuted\\b)",
            Pattern.CASE_INSENSITIVE);
    private static final Pattern LIVE_DEVICE_QUESTION = Pattern.compile(
            "^(?:(?:what(?:'s|s| is)|tell me|check) (?:my|this|the) (?:media volume|battery level|battery temperature|wi-?fi status)"
            + "|(?:is|am) (?:my (?:phone|wi-?fi|battery|device)|i) (?:online|connected|charging|muted))"
            + "(?: right now| now)?[?.! ]*$", Pattern.CASE_INSENSITIVE);

    static boolean unverifiedDeviceClaim(String said, String text) {
        return text != null && (LIVE_DEVICE_QUESTION.matcher(said.trim()).matches()
                || (DEVICE_ASKED.matcher(said).find() && FIGURE.matcher(text).find())
                || PERSONAL_READING.matcher(text).find());
    }

}
