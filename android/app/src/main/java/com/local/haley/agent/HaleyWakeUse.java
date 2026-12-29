package com.local.haley.agent;

import java.io.ByteArrayOutputStream;
import java.io.DataOutputStream;
import java.io.File;
import java.io.IOException;
import java.util.ArrayList;
import java.util.List;

/**
 * The examples the active word learns from in real use: the features of a real wake (a request
 * followed, or the checker also heard her name) and of a false one ("not you", or no input at
 * all), with the detector's score at that moment. This file holds the numbers, in the starter
 * set's record format, and no words; the recorded clip of each of these wakes is kept beside
 * it, sealed (HaleyWakeClips). A rolling pool like the clips: the newest HaleyWakeClips.CAP
 * real and the newest CAP false. One in HOLD_OUT is never trained on: it is the part of the
 * pool kept apart, on which a newly trained layer has to prove itself. Callers hold the store's lock (HaleyWakeStore.withData). Plain Java.
 */
final class HaleyWakeUse {
    static final String FILE = "use.bin";
    static final int POSITIVE = 4, FALSE = 5;
    static final int CAP = 3000, HOLD_OUT = 5;

    static final class Sample {
        final boolean positive, held;
        /** The detector's score at the wake (NaN for the spotter). */
        final float base;
        final float[] x;
        /** The wake it came from (its number in this store). */
        long attempt;
        Sample(boolean positive, boolean held, float base, float[] x) { this.positive = positive; this.held = held; this.base = base; this.x = x; }
    }

    private HaleyWakeUse() { }

    private static byte[] header(int version, int dims, String tag) throws IOException {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        DataOutputStream out = new DataOutputStream(bytes);
        HaleyWakeStarter.header(out, version, dims, 0, 0, tag);
        out.flush();
        return bytes.toByteArray();
    }

    /** Keeps one example under pin [tag]. Examples kept under another pin or extractor are dropped first. */
    static void add(File data, HaleyWakeBudget budget, String tag, int version, boolean positive, long attempt, float base, float[] x) throws IOException {
        if (!HaleyWakeStarter.valid(x, x == null ? 0 : x.length) || version <= 0) return;
        File f = new File(data, FILE);
        HaleyWakeStarter.Header h = HaleyWakeStarter.readHeader(f);
        List<HaleyWakeStarter.Clip> old = h == null || h.version != version || h.dims != x.length || !h.fingerprint.equals(tag)
                ? null : HaleyWakeStarter.readClips(f, x.length);
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        DataOutputStream out = new DataOutputStream(bytes);
        int score = Float.isFinite(base) ? Math.round(Math.max(0f, Math.min(1f, base)) * 10000) : -1;
        HaleyWakeStarter.record(out, positive ? POSITIVE : FALSE, score, (int) attempt, x);
        out.flush();
        int same = 0;
        if (old != null) for (HaleyWakeStarter.Clip c : old) if (c.kind == (positive ? POSITIVE : FALSE)) same++;
        if (old == null || same >= HaleyWakeClips.CAP || f.length() != HaleyWakeStarter.headerBytes(tag) + (long) old.size() * HaleyWakeStarter.recordBytes(x.length)) {
            // A new pin, a full pool of this kind or a torn record: written afresh, the oldest of this kind dropped
            // (the same rolling pool as the recorded clips: the newest real wakes and the newest false ones).
            ByteArrayOutputStream all = new ByteArrayOutputStream();
            all.write(header(version, x.length, tag));
            DataOutputStream o = new DataOutputStream(all);
            int drop = Math.max(0, same - HaleyWakeClips.CAP + 1);
            if (old != null) for (HaleyWakeStarter.Clip c : old) {
                if (drop > 0 && c.kind == (positive ? POSITIVE : FALSE)) { drop--; continue; }
                HaleyWakeStarter.record(o, c.kind, c.voice, c.item, c.x);
            }
            o.flush();
            all.write(bytes.toByteArray());
            if (!budget.fits(HaleyWakeBudget.used(data.getParentFile()), all.size())) throw new IOException("over budget");
            HaleyWakeStarter.writeDurably(f, all.toByteArray());
            return;
        }
        if (!budget.fits(HaleyWakeBudget.used(data.getParentFile()), bytes.size())) throw new IOException("over budget");
        HaleyWakeStarter.append(f, bytes.toByteArray());
    }

    /** The examples kept under pin [tag] for this extractor; empty when there are none. */
    static List<Sample> read(File data, String tag, int version, int dims) {
        List<Sample> out = new ArrayList<>();
        File f = new File(data, FILE);
        HaleyWakeStarter.Header h = HaleyWakeStarter.readHeader(f);
        if (h == null || h.version != version || h.dims != dims || !h.fingerprint.equals(tag)) return out;
        for (HaleyWakeStarter.Clip c : HaleyWakeStarter.readClips(f, dims)) {
            if (c.kind != POSITIVE && c.kind != FALSE) continue;
            Sample s = new Sample(c.kind == POSITIVE, Math.floorMod(c.item, HOLD_OUT) == 0, c.voice < 0 ? Float.NaN : c.voice / 10000f, c.x);
            s.attempt = c.item;
            out.add(s);
        }
        return out;
    }

    /** How many examples are kept, whatever their pin (for the Training subsection; read-only). */
    static int count(File data) {
        File f = new File(data, FILE);
        HaleyWakeStarter.Header h = HaleyWakeStarter.readHeader(f);
        if (h == null || h.dims <= 0) return 0;
        return (int) Math.max(0, (f.length() - HaleyWakeStarter.headerBytes(h.fingerprint)) / HaleyWakeStarter.recordBytes(h.dims));
    }
}
