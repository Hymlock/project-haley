package com.local.haley.agent;

import java.util.Locale;
import java.util.regex.Pattern;

/** Only a direct request about the document card in front, never a filename guess. */
final class HaleyDocumentCardWords {
    enum Action { NONE, READ, SUMMARY, CHART }
    private static final String THAT = "(?:this|that|the (?:open|current)) (?:document(?: card)?|file|pdf)";
    private static final Pattern READ = Pattern.compile("^read (?:" + THAT + "|(?:this|that) card)(?: to me| aloud| out loud)?$");
    private static final Pattern SUM = Pattern.compile("^(?:summari[sz]e " + THAT + "|give me a (?:short |quick )?summary of " + THAT + ")$");
    private static final Pattern CHART = Pattern.compile("^(?:make|create|draw|show) (?:me )?(?:a |the )?(?:chart|graph) (?:from|of|for) " + THAT + "$");

    static Action parse(String said) {
        if (said == null || said.length() > 180) return Action.NONE;
        String t = said.trim().toLowerCase(Locale.ROOT).replaceFirst("[!.?]+$", "")
                .replaceAll("\\s+", " ").replaceFirst("^(?:(?:hey )?haley[ ,]+|please |can you |could you )+", "")
                .replaceFirst(",? please$", "").trim();
        if (READ.matcher(t).matches()) return Action.READ;
        if (SUM.matcher(t).matches()) return Action.SUMMARY;
        if (CHART.matcher(t).matches()) return Action.CHART;
        return Action.NONE;
    }

    private HaleyDocumentCardWords() {}
}
