package com.local.haley.agent.memory;

import android.content.Context;
import android.database.Cursor;
import android.database.sqlite.SQLiteDatabase;

import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.util.List;
import java.util.concurrent.atomic.AtomicBoolean;
import javax.crypto.KeyGenerator;

/**
 * Run only from an authorized Android QA harness. Uses a disposable directory,
 * synthetic envelopes, and a temporary in-process key, never the live store.
 */
public final class DeviceCheck {
    public record Report(String sqliteVersion, int checks) {}

    public static Report run(Context context) throws Exception {
        return runIn(context.getNoBackupFilesDir());
    }

    // Standalone shell probe; it never touches an installed application's files.
    public static void main(String[] args) throws Exception {
        if (args.length != 1) throw new IllegalArgumentException("expected a scratch directory");
        File root = new File(args[0]).getCanonicalFile();
        if (!"/data/local/tmp".equals(root.getParent())
                || !root.getName().matches("haley-shadow-[a-f0-9]{16}")
                || !root.isDirectory()) throw new IOException("invalid synthetic scratch directory");
        Report report = runIn(root);
        AndroidShadowHandoffCheck.runIn(root);
        System.out.println("PASS sqlite=" + report.sqliteVersion()
                + " rollback-journal=DELETE writer-sync=FULL engine-checks=" + report.checks()
                + " sealed-handoff=PASS");
    }

    static Report runIn(File root) throws Exception {
        File dir = Files.createTempDirectory(root.toPath(), "haley-shadow-qa-").toFile();
        File file = new File(dir, "test.db");
        String store = opaque("0"), epoch = opaque("1"), later = opaque("2");
        String initial = opaque("3"), fresh = opaque("4"), lockedId = opaque("5");
        var key = KeyGenerator.getInstance("AES");
        key.init(256);
        var aead = new SealedMemoryStore.JcaAesGcm(key.generateKey());
        var locked = new AtomicBoolean(false);
        try {
            SqliteMemoryShadow.StagedBatch first;
            try (var db = new SqliteMemoryShadow(file, store, aead, locked::get)) {
                first = db.stage(epoch, List.of(op(initial, 11)));
            }
            try (var db = new SqliteMemoryShadow(file, store, aead, locked::get)) {
                if (!first.equals(db.stage(epoch, List.of(op(initial, 11))))) {
                    throw new AssertionError("reopened receipt differs");
                }
                try {
                    db.stage(epoch, List.of(op(fresh, 21), op(initial, 22)));
                    throw new AssertionError("conflicting replay was accepted");
                } catch (IOException e) {
                    if (!"different shadow envelope for the same id".equals(e.getMessage())) throw e;
                }
                // The first row from the failed transaction cannot remain.
                db.stage(epoch, List.of(op(fresh, 23)));
                db.stage(later, List.of(op(initial, 31)));
                locked.set(true);
                try {
                    db.stage(epoch, List.of(op(lockedId, 41)));
                    throw new AssertionError("locked writer accepted a batch");
                } catch (IOException e) {
                    if (!"shadow locked".equals(e.getMessage())) throw e;
                } finally {
                    locked.set(false);
                }
                db.stage(epoch, List.of(op(lockedId, 42)));
            }
            try (var db = SQLiteDatabase.openDatabase(file.getAbsolutePath(), null,
                    SQLiteDatabase.OPEN_READONLY, ignored -> { });
                 Cursor version = db.rawQuery("SELECT sqlite_version()", null)) {
                if (!version.moveToFirst()) throw new AssertionError("unknown SQLite version");
                try (Cursor journal = db.rawQuery("PRAGMA journal_mode", null);
                     Cursor rows = db.rawQuery("SELECT count(*) FROM shadow_op_v1", null)) {
                    if (!journal.moveToFirst() || !"delete".equalsIgnoreCase(journal.getString(0))) {
                        throw new AssertionError("unexpected journal mode after reopen");
                    }
                    if (!rows.moveToFirst() || rows.getInt(0) != 4) {
                        throw new AssertionError("unexpected number of durable receipts");
                    }
                }
                return new Report(version.getString(0), 7);
            }
        } finally {
            SQLiteDatabase.deleteDatabase(file);
            if (!dir.delete()) throw new IOException("synthetic shadow scratch directory remains");
        }
    }

    static String opaque(String digit) {
        return String.join("", java.util.Collections.nCopies(32, digit));
    }

    private static SqliteMemoryShadow.Envelope op(String id, int value) {
        return new SqliteMemoryShadow.Envelope(id, new byte[]{(byte) value});
    }
}
