package com.local.haley.agent;

import android.content.Context;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Public entry to the Studio MiniLM encoder for the app module. Scores only the
 * texts the caller passes (live owner-memory entries, and the skill book's own lines);
 * nothing is stored on disk. Vectors are kept in RAM, keyed by the caller's id+version:
 * at most 64 memory entries, and the skill lines apart so neither pushes the other out.
 * Call on a worker thread.
 */
public final class HaleySemanticBridge {
    private static final int CACHE_LIMIT = 64;
    /** Keys of the skill book's lines. They hold nothing of the owner's. */
    private static final String SKILL = "skill:";
    /** Photo captions can be scored locally without ever entering memory's cache. */
    private static final String EPHEMERAL_PHOTO = "photo-ephemeral:";
    private static HaleySemanticEncoder encoder;
    private static final Map<String, float[]> skills = new java.util.HashMap<>();
    private static final LinkedHashMap<String, float[]> cache = new LinkedHashMap<>(32, .75f, true) {
        @Override protected boolean removeEldestEntry(Map.Entry<String, float[]> e) { return size() > CACHE_LIMIT; }
    };

    private HaleySemanticBridge() {}

    /** Cosine of the query against each text; keys[i] identifies texts[i] for the cache. */
    public static synchronized double[] score(Context context, String query, String[] keys, String[] texts) throws Exception {
        return scoreWithin(context, query, keys, texts, Long.MAX_VALUE);
    }

    /** Optional conversation recall stops starting new embeddings once its budget is over. */
    public static synchronized double[] scoreWithin(Context context, String query, String[] keys, String[] texts,
                                                     long until) throws Exception {
        timeLeft(until);
        if (query == null || query.isBlank() || query.length() > 900) return new double[texts.length];
        if (keys.length != texts.length || texts.length > 500) throw new IllegalArgumentException("Bad memory batch.");
        if (encoder == null) encoder = new HaleySemanticEncoder(context.getApplicationContext());
        timeLeft(until);
        float[] q = encoder.encode(query);
        double[] out = new double[texts.length];
        for (int i = 0; i < texts.length; i++) {
            timeLeft(until);
            if (keys[i].startsWith(EPHEMERAL_PHOTO)) {
                out[i] = HaleySemanticEncoder.cosine(q, encoder.encode(texts[i]));
                continue;
            }
            Map<String, float[]> kept = keys[i].startsWith(SKILL) ? skills : cache;
            float[] v = kept.get(keys[i]);
            if (v == null) { v = encoder.encode(texts[i]); kept.put(keys[i], v); }
            out[i] = HaleySemanticEncoder.cosine(q, v);
        }
        timeLeft(until);
        return out;
    }

    static void timeLeft(long until) {
        if (until != Long.MAX_VALUE && until - System.nanoTime() <= 0) {
            throw new IllegalStateException("Optional semantic budget elapsed.");
        }
    }

    /** Drops every vector of the owner's (memory forgotten, locked or wiped). */
    public static synchronized void clear() { cache.clear(); }
}
