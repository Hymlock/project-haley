package com.local.haley.agent;

import java.util.Locale;
import java.util.regex.Pattern;

/**
 * The owner's whole answer to a wake photo read-back (job 13): only a plain yes or no, with
 * nothing else in the same breath. "Yes, and close it" or "yes what time is it" is not a yes.
 */
public final class HaleyPhotoReply {
    private HaleyPhotoReply() {}

    private static final Pattern YES = Pattern.compile(
            "(?:yes|yeah|yep|yup|yes please|please send it|send it|send|send the photo|send this photo|go ahead|do it|okay send it|ok send it)");
    private static final Pattern NO = Pattern.compile(
            "(?:no|nope|no thanks|no thank you|don't|do not|don't send it|do not send it|keep it|keep it on the phone|keep it on my phone|keep on phone|cancel|never ?mind)");

    static String plain(String said) {
        if (said == null) return "";
        return said.trim().toLowerCase(Locale.ROOT).replace('\u2019', '\'')
                .replaceFirst("^(?:haley|hailey|hayley)[,.]?\\s+", "")
                .replaceAll("[.!?,]+", "").replaceAll("\\s+", " ").trim();
    }

    public static boolean yes(String said) { return YES.matcher(plain(said)).matches(); }

    public static boolean no(String said) { return NO.matcher(plain(said)).matches(); }
}
