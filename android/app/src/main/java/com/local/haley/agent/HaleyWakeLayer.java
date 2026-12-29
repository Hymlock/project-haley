package com.local.haley.agent;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.util.Arrays;

/**
 * One learned layer on top of the pinned detector (WAKE-LOOP-DESIGN Step B): a small head on the
 * frozen extractor's features, and the detector score a moment must pass before the head is
 * asked. "Suppress" keeps the detector's own line, so it can only hold back a wake the detector
 * would make. "Rescue" asks the head from a lower score, so it may also take a wake just under
 * the line. "Detector" is a custom word's head: the spotter gives no score, so the head decides
 * alone. A file that does not match its ID (its hash) is never used. Plain Java.
 */
final class HaleyWakeLayer {
    static final int SUPPRESS = 0, RESCUE = 1, DETECTOR = 2;
    /** A rescue layer asks the head from this share of the detector's line. */
    static final float RESCUE_FLOOR = 0.6f;
    private static final int MAGIC = 0x48574c31; // "HWL1"

    final int kind;
    /** The detector score a moment must be over (NaN for a custom word's head). */
    final float floor;
    final HaleyWakeHead head;

    HaleyWakeLayer(int kind, float floor, HaleyWakeHead head) {
        if (kind < SUPPRESS || kind > DETECTOR || head == null || (kind == DETECTOR) != Float.isNaN(floor)) throw new IllegalArgumentException("bad layer");
        this.kind = kind; this.floor = floor; this.head = head;
    }

    /** The score a moment must be over for a layer of [kind] on a detector whose line is [line]. */
    static float floor(int kind, float line) {
        return kind == DETECTOR ? Float.NaN : kind == RESCUE ? line * RESCUE_FLOOR : line;
    }

    /**
     * True when this layer wakes on a moment with detector score [base] and extractor features
     * [x]. On a scored detector the head also sees that score (so it starts from all the pinned
     * model knows and adds what the owner's own use shows); a custom word's head decides alone.
     */
    boolean wakes(float base, float[] x) {
        if (kind == DETECTOR) return head.wakes(x);
        // One-sided by construction: a rescue layer only ever adds wakes under the detector's
        // line, and a layer that holds back only ever takes wakes away. Neither can do both.
        boolean detector = base > line();
        if (x == null) return detector;
        if (kind == RESCUE) return detector || (base > floor && head.wakes(with(x, base)));
        return detector && head.wakes(with(x, base));
    }

    /** The pinned detector's own line this layer sits on. */
    float line() { return kind == RESCUE ? floor / RESCUE_FLOOR : floor; }

    static float logit(float score) {
        double c = Math.max(1e-4, Math.min(1 - 1e-4, score));
        return (float) Math.log(c / (1 - c));
    }

    /** [x] with the detector's score as one more feature: what a head on a scored detector is given. */
    static float[] with(float[] x, float base) {
        float[] y = Arrays.copyOf(x, x.length + 1);
        y[x.length] = logit(base);
        return y;
    }

    byte[] bytes() {
        try {
            ByteArrayOutputStream b = new ByteArrayOutputStream();
            DataOutputStream out = new DataOutputStream(b);
            byte[] h = head.bytes();
            out.writeInt(MAGIC); out.writeByte(kind); out.writeFloat(floor); out.writeInt(h.length); out.write(h);
            out.flush();
            return b.toByteArray();
        } catch (IOException impossible) {
            throw new IllegalStateException(impossible);
        }
    }

    /** The layer's ID: the first 16 hex digits of its file's hash. */
    String id() { return HaleyWakeHead.hash(bytes()).substring(0, 16); }

    static String file(String id) { return "layer-" + id + ".bin"; }

    static HaleyWakeLayer parse(byte[] bytes) {
        try (DataInputStream in = new DataInputStream(new ByteArrayInputStream(bytes))) {
            if (in.readInt() != MAGIC) return null;
            int kind = in.readByte();
            float floor = in.readFloat();
            int n = in.readInt();
            if (n <= 0 || n > 1 << 20) return null;
            byte[] h = new byte[n];
            in.readFully(h);
            if (in.read() != -1) return null;
            HaleyWakeHead head = HaleyWakeHead.parse(h);
            return head == null ? null : new HaleyWakeLayer(kind, floor, head);
        } catch (IOException | IllegalArgumentException bad) {
            return null;
        }
    }

    /** The layer kept in [data] under [id], or null when it is missing or is not that layer. */
    static HaleyWakeLayer load(File data, String id) {
        if (id == null || !id.matches("[0-9a-f]{16}")) return null;
        File f = new File(data, file(id));
        if (!f.isFile() || f.length() > 1 << 20) return null;
        try {
            HaleyWakeLayer layer = parse(Files.readAllBytes(f.toPath()));
            return layer != null && layer.id().equals(id) ? layer : null;
        } catch (IOException unreadable) {
            return null;
        }
    }

    @Override public boolean equals(Object o) { return o instanceof HaleyWakeLayer && Arrays.equals(((HaleyWakeLayer) o).bytes(), bytes()); }
    @Override public int hashCode() { return Arrays.hashCode(bytes()); }
}
