package com.local.haley.agent;

import java.util.List;

/** Host check of what Haley says after a close in words, from the real outcome (javac only). */
public final class HaleyCloseReplyTest {
    static void eq(String got, String want) { if (!got.equals(want)) throw new AssertionError("got: " + got + "\nwant: " + want); }
    public static void main(String[] a) {
        eq(HaleyCloseReply.after(1, List.of(), "Closed office 1."), "Closed office 1.");
        eq(HaleyCloseReply.after(0, List.of("Office 1 · Fruit Stock.xlsx"), "Closed office 1."),
                "Office 1 · Fruit Stock.xlsx has unsaved edits, so I kept it open. Choose on the card what to do.");
        eq(HaleyCloseReply.after(2, List.of("Office 1 · Fruit Stock.xlsx"), "Closed them."),
                "Closed 2 cards. Office 1 · Fruit Stock.xlsx has unsaved edits, so I kept it open. Choose on the card what to do.");
        eq(HaleyCloseReply.after(0, List.of("", "B"), "Closed them."), "2 documents have unsaved edits, so I kept them open. Choose on the card what to do.");
        eq(HaleyCloseReply.after(0, List.of(" "), "x"), "The document has unsaved edits, so I kept it open. Choose on the card what to do.");
        System.out.println("HaleyCloseReplyTest OK");
    }
}
