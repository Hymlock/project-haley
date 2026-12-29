package com.local.haley.agent;

import java.util.Locale;
import java.util.Map;
import java.util.regex.Pattern;

/** Narrow, read-only Home lane. Anything compound or imperative takes normal routing. */
final class HaleyInstantFacts {
    enum Ask { NONE, DATE, BATTERY, CHARGING, MEDIA_VOLUME }

    private static Pattern exact(String body) {
        return Pattern.compile("^(?:please )?(?:" + body + ")(?: please)?$", Pattern.CASE_INSENSITIVE);
    }

    private static final Pattern DATE = exact(
            "date|what(?:'s|s| is) (?:today(?:'s|s)|the) date(?: today)?|what day is it(?: today)?"
            + "|what(?:'s|s| is) today|what day of the week is it|tell me (?:the|today(?:'s|s)) date");
    private static final Pattern BATTERY = exact(
            "how much (?:battery|charge)(?: do i have| is left)?|how much battery (?:do i have left|is remaining)"
            + "|(?:what(?:'s|s| is)|tell me) (?:my|the) battery(?: level| percentage)?");
    private static final Pattern CHARGING = exact(
            "am i charging(?: right now| now)?|is (?:my|the|this) (?:phone|battery) charging(?: right now| now)?");
    private static final Pattern VOLUME = exact(
            "what(?:'s|s| is) (?:my|the) media volume(?: at)?|tell me (?:my|the) media volume"
            + "|how loud is (?:my|the) media volume|is (?:my|the) media (?:sound|volume) muted(?: or just turned down)?");

    private HaleyInstantFacts() {}

    static Ask classify(String heard) {
        String words = heard.toLowerCase(Locale.ROOT).trim()
                .replace('\u2019', '\'').replaceAll("[?!.]+$", "").replaceAll("\\s+", " ");
        if (DATE.matcher(words).matches()) return Ask.DATE;
        if (BATTERY.matcher(words).matches()) return Ask.BATTERY;
        if (CHARGING.matcher(words).matches()) return Ask.CHARGING;
        if (VOLUME.matcher(words).matches()) return Ask.MEDIA_VOLUME;
        return Ask.NONE;
    }

    static boolean awaitingStep(Iterable<? extends Map<String, ?>> snapshots) {
        for (Map<String, ?> envelope : snapshots) {
            if (Boolean.TRUE.equals(envelope.get("over"))) continue;
            Object inner = envelope.get("run");
            Map<?, ?> run = inner instanceof Map<?, ?> m ? m : envelope;
            if (Boolean.TRUE.equals(run.get("cancelled"))) continue;
            if (!(run.get("steps") instanceof Iterable<?> steps)) continue;
            for (Object row : steps) {
                if (row instanceof Map<?, ?> step && "needsYou".equals(step.get("state"))) return true;
            }
        }
        return false;
    }

    static String media(int level, int min, int max, boolean muted) {
        if (max <= min || min < 0 || level < min || level > max) return "I couldn't read the media volume just now.";
        if (muted) return "Media volume is muted.";
        return "Media volume is at " + Math.round((level - min) * 100.0 / (max - min)) + " percent.";
    }
}
