package com.local.haley.agent.memory;

import java.security.GeneralSecurityException;
import java.util.Arrays;
import javax.crypto.KeyGenerator;

/** Host portion of the shadow check. Android transactions need the device runtime. */
final class Check {
    public static void main(String[] args) throws Exception {
        String store = "0".repeat(32), epoch = "1".repeat(32), op = "2".repeat(32);
        String other = "3".repeat(32);
        byte[] input = {1, 2, 3};
        var envelope = new SqliteMemoryShadow.Envelope(op, input);
        input[0] = 8;
        envelope.canonical()[0] = 9;
        require(envelope.canonical()[0] == 1, "envelope must own an immutable copy");
        require(Arrays.equals(SqliteMemoryShadow.binding(store, epoch, op),
                SqliteMemoryShadow.binding(store, epoch, op)), "identical row identity");
        var k = KeyGenerator.getInstance("AES");
        k.init(256);
        var aead = new SealedMemoryStore.JcaAesGcm(k.generateKey());
        var ciphertext = aead.seal(envelope.canonical(), SqliteMemoryShadow.binding(store, epoch, op));
        require(Arrays.equals(envelope.canonical(),
                aead.open(ciphertext, SqliteMemoryShadow.binding(store, epoch, op))), "same row opens");
        rejects(aead, ciphertext, other, epoch, op);
        rejects(aead, ciphertext, store, other, op);
        rejects(aead, ciphertext, store, epoch, other);
        try {
            SqliteMemoryShadow.binding(store, epoch, "not-an-id");
            throw new AssertionError("reject malformed id");
        } catch (IllegalArgumentException expected) {}
        var batch = SqliteMemoryShadow.describe(store, epoch, java.util.List.of(envelope));
        require(batch.operations().get(0).sha256().equals(
                "039058c6f2c0cb492c533b0a4d14ef77cc0f78abccced5287d84a1a2011cfb81"),
                "receipt covers exact bytes with the full SHA-256");
        require(!batch.equals(SqliteMemoryShadow.describe(store, other, java.util.List.of(envelope))),
                "receipt explicitly names the trusted era");
        try {
            SqliteMemoryShadow.describe(store, epoch, java.util.List.of(envelope, envelope));
            throw new AssertionError("reject duplicate envelope IDs in the receipt");
        } catch (IllegalArgumentException expected) {}
        System.out.println("10 shadow envelope/AEAD/receipt checks passed; Android transactions not executed");
    }

    private static void rejects(SealedMemoryStore.Aead aead, byte[] ciphertext,
                                String store, String epoch, String op) throws Exception {
        try {
            aead.open(ciphertext, SqliteMemoryShadow.binding(store, epoch, op));
            throw new AssertionError("different identity must not open");
        } catch (GeneralSecurityException expected) {}
    }

    private static void require(boolean value, String why) {
        if (!value) throw new AssertionError(why);
    }
}
