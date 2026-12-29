package com.local.haley.agent;

import com.local.haley.agent.memory.SealedMemoryStore;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.util.Arrays;
import java.util.Base64;

/** The private voice profile has its own authenticated format and key. No audio is stored. */
final class HaleyVoicePrintStore {
    private static final byte[] AAD = "haley-voice-profile-v1".getBytes(StandardCharsets.UTF_8);
    private static final int VERSION = 1, HEADER = 13, MAX_DIM = 2048;
    private static final int MAX_BYTES = HEADER + HaleyVoicePrint.KEEP * MAX_DIM * 4;
    static final int MAX_LEGACY_CHARS = HaleyVoicePrint.KEEP * (4 * ((MAX_DIM * 4 + 2) / 3) + 1);
    static final int MAX_SEALED_CHARS = 4 * ((MAX_BYTES + 256 + 2) / 3);
    private HaleyVoicePrintStore() { }

    static byte[] seal(SealedMemoryStore.Aead cipher, HaleyVoicePrint voice) throws GeneralSecurityException {
        int n = voice.known.size(), size = n == 0 ? 0 : voice.known.get(0).length;
        shape(n, size, voice.learned);
        ByteBuffer out = ByteBuffer.allocate(HEADER + n * size * 4);
        try {
            out.putInt(VERSION).put((byte) (voice.learned ? 1 : 0)).putInt(n).putInt(size);
            for (float[] row : voice.known) {
                require(row.length == size);
                valid(row);
                for (float v : row) out.putFloat(v);
            }
            return cipher.seal(out.array(), AAD);
        } finally {
            Arrays.fill(out.array(), (byte) 0);
        }
    }

    static HaleyVoicePrint open(SealedMemoryStore.Aead cipher, byte[] sealed) throws GeneralSecurityException {
        require(sealed.length > 0 && sealed.length <= MAX_BYTES + 256);
        byte[] plain = cipher.open(sealed, AAD);
        HaleyVoicePrint voice = new HaleyVoicePrint();
        boolean keep = false;
        try {
            require(plain.length >= HEADER && plain.length <= MAX_BYTES);
            ByteBuffer in = ByteBuffer.wrap(plain);
            require(in.getInt() == VERSION);
            int state = in.get(), n = in.getInt(), size = in.getInt();
            require(state == 0 || state == 1);
            shape(n, size, state == 1);
            require(in.remaining() == n * size * 4);
            voice.learned = state == 1;
            for (int i = 0; i < n; i++) {
                float[] row = new float[size];
                voice.known.add(row);
                for (int j = 0; j < size; j++) row[j] = in.getFloat();
                valid(row);
            }
            keep = true;
            return voice;
        } finally {
            Arrays.fill(plain, (byte) 0);
            if (!keep) wipe(voice);
        }
    }

    /** The old local format is consumed only for a one-time atomic migration. */
    static HaleyVoicePrint legacy(String old, boolean learned) throws GeneralSecurityException {
        require(old.length() <= MAX_LEGACY_CHARS);
        HaleyVoicePrint voice = new HaleyVoicePrint();
        boolean keep = false;
        try {
            int dimension = 0;
            for (String part : old.split(" ")) {
                if (part.isEmpty()) continue;
                require(voice.known.size() < HaleyVoicePrint.KEEP);
                byte[] bytes = Base64.getDecoder().decode(part);
                try {
                    require(bytes.length >= 4 && bytes.length <= MAX_DIM * 4 && bytes.length % 4 == 0);
                    if (dimension == 0) dimension = bytes.length / 4;
                    require(bytes.length == dimension * 4);
                    float[] row = new float[dimension];
                    voice.known.add(row);
                    ByteBuffer.wrap(bytes).asFloatBuffer().get(row);
                    valid(row);
                } finally {
                    Arrays.fill(bytes, (byte) 0);
                }
            }
            shape(voice.known.size(), dimension, learned);
            voice.learned = learned;
            keep = true;
            return voice;
        } finally {
            if (!keep) wipe(voice);
        }
    }

    static void wipe(HaleyVoicePrint voice) {
        if (voice == null) return;
        for (float[] row : voice.known) Arrays.fill(row, 0f);
        voice.known.clear();
        voice.learned = false;
    }

    private static void shape(int count, int size, boolean learned) throws GeneralSecurityException {
        require(count >= 0 && count <= HaleyVoicePrint.KEEP
                && (count == 0 ? size == 0 : size > 0 && size <= MAX_DIM)
                && (!learned || count >= HaleyVoicePrint.NEED));
    }

    private static void valid(float[] row) throws GeneralSecurityException {
        double total = 0d;
        for (float v : row) total += (double) v * v;
        require(Double.isFinite(total) && total > 0d);
    }

    private static void require(boolean expected) throws GeneralSecurityException {
        if (!expected) throw new GeneralSecurityException("Invalid sealed voice profile");
    }
}
