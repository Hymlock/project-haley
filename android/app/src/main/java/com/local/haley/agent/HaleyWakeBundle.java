package com.local.haley.agent;

import java.io.BufferedInputStream;
import java.io.DataInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.util.ArrayList;
import java.util.List;

/**
 * The bundled wake learning set (WAKE-LOOP-DESIGN Part 2 item 3 and Step C), made on the PC with
 * the same frozen extractor and shipped as numbers only: ordinary speech and near names to train
 * against, starter "Haley" takes, and the sealed "Haley" clip set (held-out voices, near names,
 * continuous speech) that every change is checked on. Each row has its source (a speaker or a
 * recording), the pinned model's score at that moment and the features. A file made with another
 * model or feature version is refused. Plain Java.
 */
final class HaleyWakeBundle implements HaleyWakeNegatives {
    static final String ASSET = "wake-learning.bin";
    static final int MAGIC = 0x48574231; // "HWB1"
    /** Row kinds. */
    static final int NEGATIVE = 0, HALEY = 1, SEALED_HALEY = 2, SEALED_NEAR = 3, SEALED_SPEECH = 4;
    static final int MAX_ROWS = 20_000, MAX_DIMS = 4096;

    final int version, dims;
    /** SHA-256 of the model the features came from: the extractor's pin. */
    final String modelHash;
    final int[] kind, source;
    final float[] base;
    final float[][] x;

    private HaleyWakeBundle(int version, int dims, String modelHash, int[] kind, int[] source, float[] base, float[][] x) {
        this.version = version; this.dims = dims; this.modelHash = modelHash;
        this.kind = kind; this.source = source; this.base = base; this.x = x;
    }

    /** The set in [in], or null when it is not a well-formed set. */
    static HaleyWakeBundle read(InputStream in) {
        try (DataInputStream d = new DataInputStream(new BufferedInputStream(in))) {
            if (d.readInt() != MAGIC) return null;
            int version = d.readInt(), dims = d.readInt();
            String hash = d.readUTF();
            int n = d.readInt();
            if (version <= 0 || dims <= 0 || dims > MAX_DIMS || n <= 0 || n > MAX_ROWS || !hash.matches("[0-9a-f]{64}")) return null;
            int[] kind = new int[n], source = new int[n];
            float[] base = new float[n];
            float[][] x = new float[n][dims];
            for (int i = 0; i < n; i++) {
                kind[i] = d.readByte(); source[i] = d.readInt(); base[i] = d.readFloat();
                if (kind[i] < NEGATIVE || kind[i] > SEALED_SPEECH || !Float.isFinite(base[i])) return null;
                for (int j = 0; j < dims; j++) {
                    x[i][j] = d.readFloat();
                    if (!Float.isFinite(x[i][j])) return null;
                }
            }
            if (d.read() != -1) return null;
            return new HaleyWakeBundle(version, dims, hash, kind, source, base, x);
        } catch (IOException | RuntimeException bad) {
            return null;
        }
    }

    // For a custom word every row is "not the wake word", "Haley" included.
    @Override public int version() { return version; }
    @Override public int dimensions() { return dims; }
    @Override public int count() { return x.length; }
    @Override public float[] features(int i) { return x[i]; }
    @Override public int source(int i) { return source[i]; }

    /** Rows of [wanted] kind, each with its model score as one more feature (HaleyWakeLayer.with). */
    List<float[]> scored(int wanted) {
        List<float[]> out = new ArrayList<>();
        for (int i = 0; i < x.length; i++) if (kind[i] == wanted) out.add(HaleyWakeLayer.with(x[i], base[i]));
        return out;
    }

    int count(int wanted) {
        int n = 0;
        for (int k : kind) if (k == wanted) n++;
        return n;
    }
}
