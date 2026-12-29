package com.local.haley.agent.memory;

import android.content.Context;
import android.database.sqlite.SQLiteDatabase;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.List;
import javax.crypto.KeyGenerator;

/**
 * Run only from an authorized Android QA harness, never from the installed
 * app. Exact native SQLite + encrypted sealed CAS with synthetic data. This
 * closes/reopens instances, not the device; it is not a power-loss trial.
 */
public final class AndroidShadowHandoffCheck {
    public static void run(Context context) throws Exception {
        runIn(context.getNoBackupFilesDir());
    }

    static void runIn(File root) throws Exception {
        final File dir = Files.createTempDirectory(root.toPath(), "haley-shadow-handoff-").toFile();
        final File file = new File(dir, "shadow.db");
        final String id = DeviceCheck.opaque("4"), era = DeviceCheck.opaque("5"), store = DeviceCheck.opaque("6");
        final String initial = "{\"accepted\":\"synthetic fact\",\"pending\":true}";
        final String acknowledged = "{\"accepted\":\"synthetic fact\",\"pending\":false}";
        final String concurrent = "{\"accepted\":\"new test fact\",\"pending\":true}";
        final var key = KeyGenerator.getInstance("AES");
        key.init(256);
        final var sourceKey = new SealedMemoryStore.JcaAesGcm(key.generateKey());
        final var shadowKey = new SealedMemoryStore.JcaAesGcm(key.generateKey());
        final byte[] bytes = "opaque synthetic envelope".getBytes(StandardCharsets.UTF_8);
        final var envelope = new SqliteMemoryShadow.Envelope(id, bytes);
        try {
            var source = new SealedMemoryStore(dir, "fake_authority", sourceKey);
            require(source.commit(0, initial).status == SealedMemoryStore.Status.OK, "seed source");
            var before = source.loadChecked();
            SqliteMemoryShadow.StagedBatch staged;
            try (var shadow = new SqliteMemoryShadow(file, store, shadowKey, () -> false)) {
                staged = shadow.stage(era, List.of(envelope));
            }
            for (File part : dir.listFiles()) {
                if (!part.getName().startsWith("shadow.db")) continue;
                String onDisk = new String(Files.readAllBytes(part.toPath()), StandardCharsets.ISO_8859_1);
                require(!onDisk.contains(new String(bytes, StandardCharsets.UTF_8)),
                        "readable envelope in SQLite data or journal");
            }
            // Lost intermediate handoff: new Java objects, still no source ACK.
            source = new SealedMemoryStore(dir, "fake_authority", sourceKey);
            require(source.loadChecked().stamp.equals(before.stamp), "source was not trimmed on staging");
            try (var shadow = new SqliteMemoryShadow(file, store, shadowKey, () -> false)) {
                require(staged.equals(shadow.stage(era, List.of(envelope))), "exact SQLite replay");
                require(source.commitChecked(before.version, before.stamp, acknowledged).status
                        == SealedMemoryStore.Status.OK, "checked synthetic acknowledgment");
                var prior = source.loadChecked();
                require(source.commit(prior.version, concurrent).status
                        == SealedMemoryStore.Status.OK, "competing accepted synthetic write");
                require(source.commitChecked(prior.version, prior.stamp, acknowledged).status
                        == SealedMemoryStore.Status.CONFLICT, "an old receipt cannot replace accepted work");
                require(concurrent.equals(source.load().payload), "new accepted work remains");
            }
        } finally {
            SQLiteDatabase.deleteDatabase(file);
            for (String name : List.of("fake_authority.sealed", "fake_authority.sealed.tmp",
                    "fake_authority.sealed.damaged", "fake_authority.lock")) {
                Files.deleteIfExists(new File(dir, name).toPath());
            }
            if (!dir.delete()) throw new java.io.IOException("synthetic QA scratch directory remains");
        }
    }

    private static void require(boolean value, String why) {
        if (!value) throw new AssertionError(why);
    }
}
