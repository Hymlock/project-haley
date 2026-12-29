package com.local.haley.agent;

import android.content.Context;
import android.content.SharedPreferences;

/**
 * Which model turns the owner's speech into words. The owner picks it on the model selection
 * screen: Nemotron Speech (the large recogniser), Gemma (the chat model listening itself, no
 * extra model in memory), a connected service (HaleyOnlineEars) or the small recogniser, which is also the fallback when the pick is
 * not on the phone. AUTO takes the first of those that is there.
 */
public final class HaleyListener {
    private HaleyListener() {}

    public static final String NEMOTRON = "nemotron", GEMMA = "gemma", SMALL = "small", ONLINE = HaleyModelCatalog.ONLINE;
    private static final String PREFS = "haley_models", COMPARE = "speech.compare";

    private static SharedPreferences prefs(Context c) {
        return c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }

    /**
     * The order when the owner has picked none. [best] is the model recommended for this phone,
     * [here] the ones on it that run. A strong listener working on the phone always comes first,
     * so connecting a service never moves its listening there. With none here, a connected service
     * goes before the small recogniser (owner, Dec 8: a connected online model leads where it is
     * better, the phone's own answers offline) until a strong one is downloaded.
     */
    static java.util.List<String> order(String best, java.util.Set<String> here, boolean online) {
        java.util.List<String> out = new java.util.ArrayList<>();
        boolean needs = ONLINE.equals(best);
        if (!needs) out.add(best);
        for (String strong : new String[] {NEMOTRON, GEMMA}) if (!out.contains(strong) && (!needs || here.contains(strong))) out.add(strong);
        if (online) out.add(ONLINE);
        if (!out.contains(SMALL)) out.add(SMALL);
        for (String strong : new String[] {NEMOTRON, GEMMA}) if (!out.contains(strong)) out.add(strong);
        return out;
    }

    /** The speech model to use now: the first of the owner's picks that is on the phone. */
    public static String choice(Context c) {
        String id = HaleyModelCatalog.first(c, HaleyModelCatalog.SPEECH);
        return id.isEmpty() ? SMALL : id;
    }

    /** The phone's own listener next in the owner's order: it hears the same words beside an online one and stands in for it. */
    public static String here(Context c) {
        String id = HaleyModelCatalog.firstHere(c, HaleyModelCatalog.SPEECH);
        return id.isEmpty() ? SMALL : id;
    }

    /**
     * While the owner is deciding between the two: every utterance is also given to the other
     * listener afterwards and both readings and times are written to the diagnostics log.
     * On until the owner decides (Dec 6); the selection screen switches it.
     */
    public static boolean compare(Context c) { return prefs(c).getBoolean(COMPARE, true); }

    public static void setCompare(Context c, boolean on) { prefs(c).edit().putBoolean(COMPARE, on).apply(); }
}
