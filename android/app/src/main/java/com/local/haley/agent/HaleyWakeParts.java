package com.local.haley.agent;

import android.content.Context;

/**
 * Where wake learning finds its parts: the frozen feature extractor (HaleyWakeFrontEnd), the
 * checker (HaleyWakeSpotCheck) and Kokoro (HaleyWakeKokoroVoice) are the voice build's own and
 * are found by name; the bundled learning set is read from the app's files. provide() replaces
 * the extractor and the negatives in tests. A part that fails to load is
 * simply absent: learning never touches wake itself.
 */
final class HaleyWakeParts {
    interface Source<T> { T get(Context context); }

    private static volatile Source<HaleyWakeExtractor> extractors;
    private static volatile Source<HaleyWakeNegatives> negatives;

    private HaleyWakeParts() { }

    /** Replaces the extractor and the negatives (tests). */
    static void provide(Source<HaleyWakeExtractor> extractor, Source<HaleyWakeNegatives> bundled) {
        extractors = extractor;
        negatives = bundled;
    }

    private static Object byName(Context c, String name) {
        try {
            return Class.forName("com.local.haley.agent." + name).getDeclaredConstructor(Context.class).newInstance(c.getApplicationContext());
        } catch (ReflectiveOperationException | RuntimeException | LinkageError none) {
            return null;
        }
    }

    /** The frozen extractor: the built-in "Haley" model's front end (voice build). The caller closes it. */
    static HaleyWakeExtractor extractor(Context c) {
        Source<HaleyWakeExtractor> s = extractors;
        try { return s == null ? (HaleyWakeExtractor) byName(c, "HaleyWakeFrontEnd") : s.get(c.getApplicationContext()); }
        catch (RuntimeException | LinkageError unavailable) { return null; }
    }

    private static volatile HaleyWakeBundle bundle;

    /** The bundled learning set from the app's own files (voice/kws/wake-learning.bin), read once; null when it is missing or damaged. */
    static HaleyWakeBundle bundle(Context c) {
        HaleyWakeBundle b = bundle;
        if (b != null) return b;
        synchronized (HaleyWakeParts.class) {
            if (bundle == null) {
                try (java.io.InputStream in = c.getApplicationContext().getAssets().open("voice/kws/" + HaleyWakeBundle.ASSET)) {
                    bundle = HaleyWakeBundle.read(in);
                } catch (java.io.IOException | RuntimeException | OutOfMemoryError missing) {
                    return null;
                }
            }
            return bundle;
        }
    }

    static HaleyWakeNegatives negatives(Context c) {
        Source<HaleyWakeNegatives> s = negatives;
        try { return s == null ? bundle(c) : s.get(c.getApplicationContext()); }
        catch (RuntimeException | LinkageError unavailable) { return null; }
    }

    /** The checker: its own copy of the spotter for the committed word (voice build); null without it. */
    static HaleyWakeChecker checker(Context c) { return (HaleyWakeChecker) byName(c, "HaleyWakeSpotCheck"); }

    /** The app's Kokoro, silent and to memory; null in builds without the voice bundle. */
    static HaleyWakeKokoro kokoro(Context c) {
        try {
            Class<?> type = Class.forName("com.local.haley.agent.HaleyWakeKokoroVoice");
            return (HaleyWakeKokoro) type.getDeclaredConstructor(Context.class).newInstance(c.getApplicationContext());
        } catch (ReflectiveOperationException | RuntimeException | LinkageError none) {
            return null;
        }
    }
}
