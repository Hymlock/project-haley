package com.local.haley.agent;

import com.local.haley.agent.memory.SealedMemoryStore;

import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.security.GeneralSecurityException;

/** The phone-local notification digest. Legacy plaintext is read only for a one-time migration. */
public final class HaleyDigestStorage {
    private static final byte[] AAD = "haley.notification.digest.v1".getBytes(StandardCharsets.UTF_8);
    private static final int MAX_BYTES = 2 * 1024 * 1024;
    private final Path sealed, next, legacy, legacyNext;
    private final SealedMemoryStore.Aead aead;

    public HaleyDigestStorage(Path sealed, Path legacy, SealedMemoryStore.Aead aead) {
        this.sealed = sealed;
        this.legacy = legacy;
        this.next = sealed.resolveSibling(sealed.getFileName() + ".next");
        this.legacyNext = legacy.resolveSibling(legacy.getFileName() + ".tmp");
        this.aead = aead;
    }

    public boolean needsMigration() {
        return Files.notExists(sealed) && Files.exists(legacy);
    }

    /** Never falls back to plaintext when an authenticated copy exists but cannot be read. */
    public byte[] read() throws IOException, GeneralSecurityException {
        if (!Files.notExists(sealed)) {
            byte[] clear = aead.open(bounded(sealed, MAX_BYTES + 256), AAD);
            if (clear.length > MAX_BYTES) {
                java.util.Arrays.fill(clear, (byte) 0);
                throw new IOException("Digest too large");
            }
            return clear;
        }
        if (Files.exists(legacy)) return bounded(legacy, MAX_BYTES);
        return null;
    }

    public void write(byte[] clear) throws IOException, GeneralSecurityException {
        if (clear.length > MAX_BYTES) throw new IOException("Digest too large");
        byte[] ciphertext = aead.seal(clear, AAD);
        try (FileOutputStream out = new FileOutputStream(next.toFile())) {
            out.write(ciphertext);
            out.getFD().sync();
        }
        Files.move(next, sealed, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
        // If deletion fails, report it. The successfully committed encrypted
        // file remains authoritative and no plaintext fallback is enabled.
        removeLegacy();
    }

    public void removeLegacy() throws IOException {
        Files.deleteIfExists(legacy);
        Files.deleteIfExists(legacyNext);
    }

    public boolean erase() {
        boolean cleared = true;
        for (Path path : new Path[]{sealed, next, legacy, legacyNext}) {
            try {
                Files.deleteIfExists(path);
            } catch (IOException | SecurityException unavailable) {
                cleared = false;
            }
        }
        return cleared;
    }

    private static byte[] bounded(Path path, int max) throws IOException {
        long size = Files.size(path);
        if (size > max) throw new IOException("Digest too large");
        byte[] bytes = new byte[(int) size];
        boolean complete = false;
        try (var in = Files.newInputStream(path)) {
            int at = 0;
            while (at < bytes.length) {
                int n = in.read(bytes, at, bytes.length - at);
                if (n <= 0) throw new IOException("Digest changed while reading");
                at += n;
            }
            if (in.read() >= 0) throw new IOException("Digest changed while reading");
            complete = true;
            return bytes;
        } finally {
            if (!complete) java.util.Arrays.fill(bytes, (byte) 0);
        }
    }
}
