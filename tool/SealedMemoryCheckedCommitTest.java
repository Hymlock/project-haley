package com.local.haley.agent.memory;

import java.nio.file.Files;
import javax.crypto.KeyGenerator;

/** Host-only synthetic proofs for checked sealed writes. */
final class SealedMemoryCheckedCommitTest {
    public static void main(String[] args) throws Exception {
        var root = Files.createTempDirectory("haley-checked-commit-");
        try {
            var generator = KeyGenerator.getInstance("AES");
            generator.init(256);
            var crypto = new SealedMemoryStore.JcaAesGcm(generator.generateKey());
            var a = new SealedMemoryStore(root.toFile(), "owner_memory", crypto);
            var b = new SealedMemoryStore(root.toFile(), "owner_memory", crypto);
            String first = "{\"value\":\"synthetic\"}";
            String restore = "{\"value\":\"backup\"}";

            var empty = a.loadChecked();
            require(empty.status == SealedMemoryStore.Status.EMPTY && empty.stamp != null, "empty anchor");
            require(empty.stamp.equals(b.loadChecked().stamp), "empty anchor stable across workers");
            require(b.reset().status == SealedMemoryStore.Status.EMPTY, "reset empty");
            require(a.commitChecked(empty.version, empty.stamp, restore).status
                    == SealedMemoryStore.Status.CONFLICT, "reset invalidates prior empty preview");

            var available = a.loadChecked();
            require(a.commitChecked(available.version, available.stamp, first).status
                    == SealedMemoryStore.Status.OK, "matching empty preview may create memory");
            var preview = a.loadChecked();
            require(preview.stamp.equals(b.loadChecked().stamp), "same ciphertext, same stamp");
            require(b.reset().status == SealedMemoryStore.Status.EMPTY, "reset populated store");
            require(b.commit(0, first).version == preview.version, "numeric revision reused with same text");
            require(a.commitChecked(preview.version, preview.stamp, restore).status
                    == SealedMemoryStore.Status.CONFLICT, "old full preview cannot replace recreated memory");
            require(first.equals(a.load().payload), "conflict leaves today's memory untouched");
            var present = a.loadChecked();
            require(a.commitChecked(present.version, null, restore).status
                    == SealedMemoryStore.Status.BAD_REQUEST, "no silent fallback without stamp");
            require(a.commitChecked(present.version, present.stamp, restore).status
                    == SealedMemoryStore.Status.OK, "same locked identity can restore");
            require(a.load().stamp == null, "unconditional loads do not compute or expose stamps");
            System.out.println("13 checked sealed-write assertions passed");
        } finally {
            try (var entries = Files.newDirectoryStream(root)) {
                for (var file : entries) Files.delete(file);
            }
            Files.delete(root);
        }
    }

    private static void require(boolean value, String why) {
        if (!value) throw new AssertionError(why);
    }
}
