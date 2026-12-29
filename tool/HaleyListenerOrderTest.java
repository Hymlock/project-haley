package com.local.haley.agent;

import java.util.List;
import java.util.Set;

/** When what the owner says may go to a connected service without being picked. Run on the PC against the compiled app classes. */
public final class HaleyListenerOrderTest {
    /** The listener used: the first in the order that is there. */
    private static void uses(String want, String best, Set<String> here, boolean online) {
        for (String id : HaleyListener.order(best, here, online)) {
            if (!id.equals("online") && !here.contains(id)) continue;
            if (!id.equals(want)) throw new AssertionError(best + " " + here + " online=" + online + ": wanted " + want + ", got " + id);
            return;
        }
        throw new AssertionError("none");
    }
    public static void main(String[] a) {
        // A strong listener on the phone: connecting a service changes nothing.
        for (boolean online : new boolean[] {false, true}) {
            uses("nemotron", "nemotron", Set.of("nemotron", "gemma", "small"), online);
            uses("gemma", "nemotron", Set.of("gemma", "small"), online);
            uses("gemma", "gemma", Set.of("gemma", "small"), online);
        }
        // None downloaded yet: the service before the small one, which stays for offline.
        for (String best : new String[] {"nemotron", "gemma"}) {
            uses("online", best, Set.of("small"), true);
            uses("small", best, Set.of("small"), false);
        }
        // Too weak for one: the service, the small one without it, and a strong one that works there first.
        uses("online", "online", Set.of("small"), true);
        uses("small", "online", Set.of("small"), false);
        uses("nemotron", "online", Set.of("nemotron", "small"), true);
        List<String> weak = HaleyListener.order("online", Set.of("small"), true);
        if (!weak.get(1).equals("small")) throw new AssertionError("the small one must follow: " + weak);
        System.out.println("HaleyListenerOrderTest passed");
    }
}
