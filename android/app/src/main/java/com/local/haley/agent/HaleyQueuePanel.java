package com.local.haley.agent;

import java.util.List;
import java.util.Map;
import java.util.regex.Pattern;

/**
 * The wake card's queue rules, kept apart from the panel service (#1005). Plain Java over the
 * run news HaleyHeadless.runs() holds, so it is tested on the PC without Android.
 */
final class HaleyQueuePanel {
    private HaleyQueuePanel() { }

    private static final Pattern QUEUE_REQUEST = Pattern.compile(
            "^(?:what (?:is|are) (?:currently )?in|whats (?:currently )?in|(?:show|view|open|list)(?: me)?) "
            + "(?:the |my |our )?queue(?: card)?(?: please)?$", Pattern.CASE_INSENSITIVE);

    /** Queue-specific wording, not generic "show my list" or "status" with no run. */
    static boolean namesQueue(String normalizedWords) {
        return normalizedWords != null && QUEUE_REQUEST.matcher(normalizedWords).matches();
    }

    /**
     * True while a run that earned the queue card is still going (shown and not over), on either
     * engine. Standby keeps the panel up then, the same way it does for an open card, so a live
     * queue is never closed over (#1005 item 1).
     */
    static boolean live(List<Map<String, Object>> runs) {
        if (runs == null) return false;
        for (Map<String, Object> run : runs) {
            if (run != null && Boolean.TRUE.equals(run.get("shown")) && !Boolean.TRUE.equals(run.get("over"))) return true;
        }
        return false;
    }
}