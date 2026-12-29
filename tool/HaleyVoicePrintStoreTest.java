package com.local.haley.agent;

import com.local.haley.agent.memory.SealedMemoryStore;
import java.nio.ByteBuffer;
import java.security.GeneralSecurityException;
import java.util.Arrays;
import java.util.Base64;
import javax.crypto.KeyGenerator;

public final class HaleyVoicePrintStoreTest {
    private static int checked;
    private interface Attempt { void run() throws Exception; }

    private static void check(boolean condition, String message) {
        checked++;
        if (!condition) throw new AssertionError(message);
    }

    private static void refused(Attempt attempt, String message) throws Exception {
        boolean refused = false;
        try { attempt.run(); }
        catch (GeneralSecurityException | IllegalArgumentException expected) { refused = true; }
        check(refused, message);
    }

    private static SealedMemoryStore.Aead key() throws Exception {
        KeyGenerator gen = KeyGenerator.getInstance("AES");
        gen.init(256);
        return new SealedMemoryStore.JcaAesGcm(gen.generateKey());
    }

    public static void main(String[] args) throws Exception {
        SealedMemoryStore.Aead writer = key();
        float[] vector = {0.676f, 0.46f, 0.1234508f};
        byte[] plain = new byte[vector.length * 4];
        ByteBuffer.wrap(plain).asFloatBuffer().put(vector);
        String legacy = Base64.getEncoder().encodeToString(plain);
        HaleyVoicePrint migrated = HaleyVoicePrintStore.legacy(
                (legacy + " ").repeat(HaleyVoicePrint.NEED), true);
        check(migrated.learned && migrated.known.size() == HaleyVoicePrint.NEED, "synthetic legacy voice is preserved");
        byte[] sealed = HaleyVoicePrintStore.seal(writer, migrated);
        check(!Arrays.equals(sealed, HaleyVoicePrintStore.seal(writer, migrated)), "fresh GCM nonce for same profile");
        String encoded = Base64.getEncoder().encodeToString(sealed);
        check(!encoded.contains(legacy), "sealed stream does not contain the plain legacy embedding");
        HaleyVoicePrint opened = HaleyVoicePrintStore.open(writer, sealed);
        check(opened.learned && Arrays.equals(vector, opened.known.get(0)), "authenticated profile round trip");
        byte[] tampered = sealed.clone();
        tampered[tampered.length - 1] ^= 1;
        refused(() -> HaleyVoicePrintStore.open(writer, tampered), "tampered profile is rejected");
        refused(() -> HaleyVoicePrintStore.open(key(), sealed), "rotated key cannot access a stale sealed profile");
        refused(() -> HaleyVoicePrintStore.open(writer, plain), "no fallback from a damaged seal to plain numbers");
        refused(() -> HaleyVoicePrintStore.legacy(legacy, true), "incomplete profile may not claim enrollment");
        String bad = Base64.getEncoder().encodeToString(ByteBuffer.allocate(4).putFloat(Float.NaN).array());
        refused(() -> HaleyVoicePrintStore.legacy(bad, false), "bad legacy values are rejected");
        float[] held = opened.known.get(0);
        HaleyVoicePrintStore.wipe(opened);
        check(opened.known.isEmpty() && !opened.learned && Arrays.equals(held, new float[3]),
                "forget clears RAM and the learned flag");
        System.out.println("Voice profile codec: " + checked + " authenticated-storage checks passed.");
    }
}
