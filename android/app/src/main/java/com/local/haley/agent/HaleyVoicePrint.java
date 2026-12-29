package com.local.haley.agent;

import java.util.ArrayList;
import java.util.List;

/**
 * What the owner's voice is like, from voice measurements of their own requests, each a list of
 * numbers of length one. Pure arithmetic, so it can be tried on a PC.
 */
public final class HaleyVoicePrint {
    static final int NEED = 6, KEEP = 24;
    /** At and above: the owner. Below the second: somebody else. Between them nothing is claimed. */
    static final float SAME = 0.45f, OTHER = 0.28f, NEAR = 0.2f;

    final List<float[]> known = new ArrayList<>();
    boolean learned;

    static float[] unit(float[] v) {
        double n = 0;
        for (float x : v) n += x * x;
        n = Math.sqrt(n);
        float[] out = new float[v.length];
        if (n > 0) for (int i = 0; i < v.length; i++) out[i] = (float) (v[i] / n);
        return out;
    }

    static float alike(float[] a, float[] b) {
        if (a.length != b.length) return 0;
        float s = 0;
        for (int i = 0; i < a.length; i++) s += a[i] * b[i];
        return s;
    }

    /** How much [v] is like the middle of what is known. */
    float score(float[] v) {
        if (known.isEmpty()) return 0;
        float[] mid = new float[v.length];
        for (float[] k : known) if (k.length == v.length) for (int i = 0; i < mid.length; i++) mid[i] += k[i];
        return alike(unit(mid), v);
    }

    /** "learning", "owner", "other" or "unsure" for one request; it teaches only when [teach]. */
    String hear(float[] raw, boolean teach) {
        float[] v = unit(raw);
        if (!learned) {
            if (teach) {
                known.add(v);
                if (known.size() >= NEED) settle();
                while (known.size() > KEEP) known.remove(0);
            }
            return "learning";
        }
        float s = score(v);
        // Only a request that is plainly the owner's keeps the memory of their voice fresh.
        if (teach && s >= 0.6f) add(v);
        return s >= SAME ? "owner" : s < OTHER ? "other" : "unsure";
    }

    /**
     * The owner unlocked for this request: a voice close to theirs is theirs too (a cold, a car).
     * One far from it is somebody they let through this once, and is not learned.
     */
    void confirm(float[] raw) {
        float[] v = unit(raw);
        if (learned && score(v) >= NEAR) add(v);
    }

    private void add(float[] v) {
        known.add(v);
        while (known.size() > KEEP) known.remove(0);
    }

    /** Learned once enough requests are one person; a visitor's or the television's drop out. */
    private void settle() {
        List<float[]> best = new ArrayList<>();
        for (float[] a : known) {
            List<float[]> near = new ArrayList<>();
            for (float[] b : known) if (a == b || alike(a, b) >= SAME) near.add(b);
            if (near.size() > best.size()) best = near;
        }
        if (best.size() < NEED || best.size() * 3 < known.size() * 2) return;
        known.clear();
        known.addAll(best);
        learned = true;
    }
}
