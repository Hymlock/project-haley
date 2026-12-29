package com.local.haley.agent;

import java.util.List;

/**
 * What Haley says after a close asked in words ("close the document", "close the card", "close office 1",
 * "close all the cards"), from what really happened: "Closed" only for cards that are gone, and each card
 * kept open for its unsaved edits named, with where to choose (owner, Dec 28: she said "Closed office 1."
 * while the card stayed open asking). Pure, so it is checked on its own (tool/HaleyCloseReplyTest).
 */
final class HaleyCloseReply {
    private HaleyCloseReply() {}

    /**
     * @param closed how many of the asked cards are gone now
     * @param kept the titles of asked cards still open because they have unsaved edits
     * @param said what would have been said with every card closed (used as is when none was kept)
     */
    static String after(int closed, List<String> kept, String said) {
        if (kept == null || kept.isEmpty()) return said;
        StringBuilder out = new StringBuilder();
        if (closed > 0) out.append(closed == 1 ? "Closed 1 card. " : "Closed " + closed + " cards. ");
        String names = kept.size() == 1 ? name(kept.get(0)) : kept.size() + " documents";
        out.append(names).append(kept.size() == 1 ? " has" : " have").append(" unsaved edits, so I kept ")
                .append(kept.size() == 1 ? "it" : "them").append(" open. Choose on the card what to do.");
        return out.toString();
    }

    private static String name(String title) {
        String t = title == null ? "" : title.trim();
        return t.isEmpty() ? "The document" : t;
    }
}
