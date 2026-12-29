package com.privateagent.private_agent;

import java.util.Locale;

/** Custom player labels are not a repeat/shuffle state API. Select a command
 * only when the visible label makes its direction and specific mode clear. */
public final class HaleyMediaButtonProof {
    private HaleyMediaButtonProof() {}

    public enum Decision { DIRECTION_UNKNOWN, ASK, ALREADY }

    private static final String ON = "(?:turn on|enable|switch on) ";
    private static final String OFF = "(?:turn off|disable|switch off|stop) ";
    private static final String REPEAT = "(?:repeat|loop)";
    private static final String ONE = REPEAT + " (?:one|current (?:song|track)|this (?:song|track)|single (?:song|track))";
    private static final String ALL = REPEAT + " (?:all|playlist|album|queue)";

    private static boolean matches(String text, String regex) { return text.matches(regex); }

    public static Decision decide(String name, boolean on, String label) {
        String text = label == null ? "" : label.toLowerCase(Locale.ROOT).replaceAll("[^a-z0-9]+", " ").trim();
        if ("shuffle".equals(name)) {
            boolean canOn = matches(text, ON + "shuffle(?: mode)?");
            boolean canOff = matches(text, OFF + "shuffle(?: mode)?");
            if (on ? canOn : canOff) return Decision.ASK;
            if (matches(text, on ? "shuffle (?:is on|enabled)" : "shuffle (?:is off|disabled)")) return Decision.ALREADY;
            return Decision.DIRECTION_UNKNOWN;
        }
        if (!name.equals("repeat") && !name.equals("repeat_one") && !name.equals("repeat_all"))
            return Decision.DIRECTION_UNKNOWN;

        final String target = switch (name) { case "repeat_one" -> ONE; case "repeat_all" -> ALL; default -> REPEAT; };
        boolean set = matches(text, ON + target + "(?: mode)?|set " + target + "(?: mode)?");
        boolean clear = matches(text, OFF + target + "(?: mode)?");
        if ("repeat".equals(name) && !on) {
            clear |= matches(text, OFF + "(?:" + ONE + "|" + ALL + ")(?: mode)?");
        }
        if (on) {
            if (set) return Decision.ASK;
            if (matches(text, target + " (?:is on|enabled)")) return Decision.ALREADY;
        } else {
            if (clear) return Decision.ASK;
            // An offer to enable repeat-one can also mean repeat-all is active.
            // Only the whole repeat feature's clearly off state proves generic Off.
            if (matches(text, target + " (?:is off|disabled)")) return Decision.ALREADY;
        }
        return Decision.DIRECTION_UNKNOWN;
    }
}
