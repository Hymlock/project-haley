package com.local.haley.agent;

import com.local.haley.agent.memory.SealedMemoryStore;
import com.local.haley.agent.move.MovePolicy;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.GeneralSecurityException;
import java.util.Arrays;
import javax.crypto.KeyGenerator;

public final class HaleyDigestStorageTest {
    private static void check(boolean passed, String message) {
        if (!passed) throw new AssertionError(message);
    }

    public static void main(String[] args) throws Exception {
        Path root = Files.createTempDirectory("haley-digest-fixture");
        Path sealed = root.resolve("digest.v1");
        Path old = root.resolve("old-digest.json");
        Path pending = root.resolve("old-digest.json.tmp");
        KeyGenerator gen = KeyGenerator.getInstance("AES");
        gen.init(256);
        var storage = new HaleyDigestStorage(sealed, old, new SealedMemoryStore.JcaAesGcm(gen.generateKey()));
        byte[] fixture = "[\"generated digest test marker\"]".getBytes(StandardCharsets.UTF_8);
        Files.write(old, fixture);
        Files.write(pending, fixture);
        check(storage.needsMigration() && Arrays.equals(fixture, storage.read()), "existing approved fixture can migrate");
        storage.write(fixture);
        check(!Files.exists(old) && !Files.exists(pending), "old plaintext is removed after authenticated commit");
        check(!new String(Files.readAllBytes(sealed), StandardCharsets.ISO_8859_1)
                .contains("generated digest test marker"), "on-disk file contains no readable preview");
        check(Arrays.equals(fixture, storage.read()), "authenticated readback");
        byte[] damaged = Files.readAllBytes(sealed);
        damaged[damaged.length - 1] ^= 1;
        Files.write(sealed, damaged);
        Files.write(old, fixture);
        try {
            storage.read();
            throw new AssertionError("damaged encrypted file fell back to plaintext");
        } catch (GeneralSecurityException expected) { /* correct */ }
        check(storage.erase() && storage.read() == null, "erase removes encrypted and legacy copies");
        try {
            storage.write(new byte[2 * 1024 * 1024 + 1]);
            throw new AssertionError("unbounded digest write");
        } catch (IOException expected) { /* correct */ }
        check(!Files.exists(sealed), "refused write publishes no file");
        for (String name : new String[]{"haley-digest.v1", "haley-digest.v1.next", "haley-digest.json", "haley-digest.json.tmp"}) {
            check(MovePolicy.placeOf("no_backup/" + name) == null && MovePolicy.placeOf("files/" + name) == null,
                    "private digest files must not cross devices");
        }
        System.out.println("Twelve authenticated digest storage and phone-local policy checks passed.");
    }
}
