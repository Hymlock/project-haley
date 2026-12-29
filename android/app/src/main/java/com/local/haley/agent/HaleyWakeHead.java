package com.local.haley.agent;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Locale;

/**
 * The active custom word's small head on top of the frozen extractor (WAKE-LOOP-DESIGN Part 2
 * items 2 and 4): standardized features, one logistic layer, a score in [0, 1] and its exact
 * threshold. Pinned by word ID, file hash, threshold and feature version like any detector;
 * a file that does not match its pin is never used. CPU only, a few hundred numbers. Plain Java.
 */
final class HaleyWakeHead {
    static final String FILE = "head.bin";
    private static final int MAGIC = 0x48574831; // "HWH1"
    private static final int FORMAT = 1;

    final int featureVersion;
    final float[] mean, scale, weights;
    final float bias, threshold;

    HaleyWakeHead(int featureVersion, float[] mean, float[] scale, float[] weights, float bias, float threshold) {
        if (featureVersion <= 0 || mean.length != weights.length || scale.length != weights.length || weights.length == 0
                || !(threshold > 0f && threshold <= 1f) || !Float.isFinite(bias)) {
            throw new IllegalArgumentException("bad head");
        }
        for (int j = 0; j < weights.length; j++) {
            if (!Float.isFinite(mean[j]) || !(scale[j] > 0f) || !Float.isFinite(scale[j]) || !Float.isFinite(weights[j])) {
                throw new IllegalArgumentException("bad head");
            }
        }
        this.featureVersion = featureVersion;
        this.mean = mean.clone(); this.scale = scale.clone(); this.weights = weights.clone();
        this.bias = bias; this.threshold = threshold;
    }

    int dimensions() { return weights.length; }

    /** The head's score for [x] (from the same extractor version), or NaN when it cannot score it. */
    float score(float[] x) {
        if (x == null || x.length != weights.length) return Float.NaN;
        double z = bias;
        for (int j = 0; j < weights.length; j++) {
            if (!Float.isFinite(x[j])) return Float.NaN;
            z += weights[j] * ((x[j] - mean[j]) / scale[j]);
        }
        return (float) (1.0 / (1.0 + Math.exp(-z)));
    }

    /** True when the head would wake on [x]. */
    boolean wakes(float[] x) {
        float s = score(x);
        return Float.isFinite(s) && s >= threshold;
    }

    byte[] bytes() {
        try {
            ByteArrayOutputStream b = new ByteArrayOutputStream();
            DataOutputStream out = new DataOutputStream(b);
            out.writeInt(MAGIC); out.writeInt(FORMAT); out.writeInt(featureVersion); out.writeInt(weights.length);
            for (float v : mean) out.writeFloat(v);
            for (float v : scale) out.writeFloat(v);
            for (float v : weights) out.writeFloat(v);
            out.writeFloat(bias); out.writeFloat(threshold);
            out.flush();
            return b.toByteArray();
        } catch (IOException impossible) {
            throw new IllegalStateException(impossible);
        }
    }

    /** The head file's hash, as pinned. */
    String hash() { return hash(bytes()); }

    /** The head's pin for [wordId]. */
    HaleyWakePin pin(String wordId) { return new HaleyWakePin(HaleyWakePin.HEAD, wordId, hash(), threshold, featureVersion); }

    /** The head in [bytes], or null when it is not a well-formed head. */
    static HaleyWakeHead parse(byte[] bytes) {
        try (DataInputStream in = new DataInputStream(new ByteArrayInputStream(bytes))) {
            if (in.readInt() != MAGIC || in.readInt() != FORMAT) return null;
            int version = in.readInt(), dims = in.readInt();
            if (dims <= 0 || dims > 4096) return null;
            float[] mean = new float[dims], scale = new float[dims], w = new float[dims];
            for (int j = 0; j < dims; j++) mean[j] = in.readFloat();
            for (int j = 0; j < dims; j++) scale[j] = in.readFloat();
            for (int j = 0; j < dims; j++) w[j] = in.readFloat();
            float bias = in.readFloat(), threshold = in.readFloat();
            if (in.read() != -1) return null;
            return new HaleyWakeHead(version, mean, scale, w, bias, threshold);
        } catch (IOException | IllegalArgumentException bad) {
            return null;
        }
    }

    /**
     * The head kept in [data] when it matches [pin] exactly (kind, word, hash, threshold and
     * feature version), else null: no pin, no use.
     */
    static HaleyWakeHead load(File data, HaleyWakePin pin) {
        if (pin == null || !pin.valid() || !HaleyWakePin.HEAD.equals(pin.detector)) return null;
        File f = new File(data, FILE);
        if (!f.isFile() || f.length() > 1 << 20) return null;
        byte[] b;
        try { b = Files.readAllBytes(f.toPath()); } catch (IOException unreadable) { return null; }
        if (!hash(b).equals(pin.modelHash)) return null;
        HaleyWakeHead head = parse(b);
        if (head == null || head.featureVersion != pin.featureVersion
                || Float.floatToIntBits(head.threshold) != Float.floatToIntBits(pin.threshold)) return null;
        return head;
    }

    static String hash(byte[] b) {
        try {
            byte[] h = MessageDigest.getInstance("SHA-256").digest(b);
            StringBuilder hex = new StringBuilder(h.length * 2);
            for (byte x : h) hex.append(String.format(Locale.ROOT, "%02x", x & 0xff));
            return hex.toString();
        } catch (NoSuchAlgorithmException impossible) {
            throw new IllegalStateException(impossible);
        }
    }
}
