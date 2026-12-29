package com.local.haley.agent;

public final class HaleyScreenTapWordsTest {
    private static void is(String said, String name, String kind, int which, boolean sure) {
        var a = HaleyScreenTapWords.parse(said);
        if (a == null || !a.name().equals(name) || !a.kind().equals(kind) || a.which() != which || a.sure() != sure) throw new AssertionError(said + " -> " + a);
    }
    private static void none(String... words) {
        for (String w : words) if (HaleyScreenTapWords.parse(w) != null) throw new AssertionError(w + " -> " + HaleyScreenTapWords.parse(w));
    }
    private static void fit(int want, String label, String said) {
        int got = HaleyScreenTapWords.fits(label, HaleyScreenTapWords.parse(said));
        if (got != want) throw new AssertionError(label + " / " + said + " -> " + got);
    }
    public static void main(String[] args) {
        for (String command : new String[]{"tap the first photo", "tap the second photo",
                "tap the first one", "tap the second one", "tap Search", "tap Reply", "tap Wi-Fi"}) {
            if (HaleyScreenTapWords.parse(command) == null) throw new AssertionError(command);
        }
        is("tap send", "send", "", 0, true);
        is("Haley, please click on the Sign in button.", "sign in", "button", 0, true);
        is("press play", "play", "", 0, false);
        is("click the first result", "", "item", 1, true);
        is("open the second link", "", "link", 2, false);
        is("select the second one", "", "item", 2, false);
        is("tap the third", "", "item", 3, true);
        is("tap the last reply", "reply", "", -1, true);
        is("tap the search bar", "search", "box", 0, true);
        is("select the line that says total", "total", "item", 0, false);
        is("tap the one that says no thanks", "no thanks", "item", 0, true);
        is("select the top photo", "", "photo", 1, false);
        is("tap the last picture", "", "photo", -1, true);
        is("tap top up", "top up", "", 0, true);
        is("tap the top stories", "top stories", "", 0, true);
        none("open the first photo", "open the top photo", "tap the top", "open spotify", "open the first email", "select all", "pick a card", "press and hold send", "tap it",
                "close the picture", "type hello", "scroll down", "tap", null);
        fit(3, "Send", "tap send");
        fit(2, "Send message", "tap send");
        fit(1, "Tap to send", "tap send");
        fit(0, "Sender", "tap send");
        fit(3, "7", "press seven");
        fit(3, "OK", "tap okay");
        fit(3, "Don’t allow", "tap don't allow");
        fit(0, "Don't allow", "tap allow");
        fit(0, "Deny", "tap allow");
        fit(3, "Allow", "tap allow");
        fit(2, "Allow all", "tap allow");
        fit(3, "No thanks", "tap no thanks");
        fit(0, "Play Store", "hit play");
        fit(3, "Play", "hit play");
        fit(2, "Send SMS", "hit send");
        fit(0, "Tap to send", "press send");
        fit(1, "Grand total", "select the line that says total");
        for (String l : new String[] {"Buy now", "Place your order", "Pay $12.99", "Checkout"})
            if (!HaleyScreenTapWords.spends(l)) throw new AssertionError(l);
        for (String l : new String[] {"Send", "Display", "Payments settings", "Check"})
            if (HaleyScreenTapWords.spends(l)) throw new AssertionError(l);
        for (Object[] c : new Object[][] {{"Subscribe", "1.2M views Share Download", false}, {"Subscribe", "Premium $9.99 per month", true}, {"Subscribe", "Pro 4,99 € monthly", true}, {"Subscribe", "", true}, {"How to buy a house with no money down in 2026", "12K views", false}, {"Place your order and pay with Visa ending in 1234", "Total $23.45", true}, {"Buy now", "nothing here", true}, {"Confirm", "", true}, {"Accept", "Cookies. Order total $23.45", false}, {"Confirm and place the order", "Your basket, 3 items", true}, {"Are you ready to pay now?", "Delivery Tuesday", true}, {"Complete my purchase", "Review", true}, {"Confirm payment", "Review", true}, {"Proceed to payment", "Review", true}, {"Confirm", "Order total $23.45", true}, {"Confirm", "Delete this alarm?", false}, {"Order", "Total 12 €", true}, {"Place on map", "Orders", false}, {"Why I pay for music", "12K views", false}, {"Place your order and pay using saved card", "Your basket, 3 items", true}, {"I agree to the terms and want to pay now", "Terms", true}, {"Subscribe and pay with your saved card", "Channel", true}, {"Send money to the person you chose just now", "Review", true}, {"Save", "$5.00", false}})
            if (HaleyScreenTapWords.spends((String) c[0], (String) c[1]) != (Boolean) c[2]) throw new AssertionError(c[0] + " / " + c[1]);
        var open = HaleyScreenTapWords.parse("tap reply");
        var labels = java.util.List.of("Reply to Sam", "Reply to Ana");
        for (String w : new String[] {"the second one", "second", "Ana", "reply to Ana", "tap the second one", "two", "number 2"}) {
            var p = HaleyScreenTapWords.pick(w, open, labels);
            if (p == null || p.which() != 2) throw new AssertionError(w + " -> " + p);
        }
        for (String w : new String[] {"reply", "what time is it", "cancel"})
            if (HaleyScreenTapWords.pick(w, open, labels) != null) throw new AssertionError(w);
        System.out.println("tap words ok");
    }
}
