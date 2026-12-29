package com.local.haley.agent.memory;

import android.content.ContentValues;
import android.database.Cursor;
import android.database.sqlite.SQLiteDatabase;

import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.function.BooleanSupplier;
import java.util.regex.Pattern;

/**
 * S1 laboratory adapter. Not registered with any channel and not a memory
 * authority. An encrypted envelope is its own exact replay receipt; no clear
 * text, timestamps, digests derived from owner text, or embeddings enter SQL.
 * A generation is supplied by the trusted sealed source, never discovered by
 * asking this database. This slice cannot trim the source outbox.
 */
final class SqliteMemoryShadow implements AutoCloseable {
    private static final Pattern OPAQUE = Pattern.compile("[a-f0-9]{32}");
    private static final int MAX_ENVELOPE = 1 << 20;
    private static final int MAX_BATCH = 32;
    private static final int MAX_BATCH_BYTES = 4 << 20;
    private static final String TABLE = "shadow_op_v1";
    private final SQLiteDatabase db;
    private final String storeId;
    private final SealedMemoryStore.Aead aead;
    private final BooleanSupplier locked;

    record Envelope(String id, byte[] canonical) {
        Envelope {
            requireId(id);
            if (canonical == null || canonical.length == 0 || canonical.length > MAX_ENVELOPE) {
                throw new IllegalArgumentException("shadow envelope size");
            }
            canonical = canonical.clone();
        }

        @Override public byte[] canonical() { return canonical.clone(); }
    }

    record ExactOpReceipt(String id, String sha256) {}

    /** Only staging evidence. A source CAS must verify the same era and bytes. */
    record StagedBatch(String storeId, String epoch, List<ExactOpReceipt> operations) {
        StagedBatch { operations = List.copyOf(operations); }
    }

    SqliteMemoryShadow(File file, String storeId, SealedMemoryStore.Aead aead,
                       BooleanSupplier locked) throws IOException {
        requireId(storeId);
        this.storeId = storeId;
        this.aead = java.util.Objects.requireNonNull(aead);
        this.locked = java.util.Objects.requireNonNull(locked);
        checkUnlocked();
        // Do not use Android's default corruption handler, which can delete the
        // evidence. An unreadable shadow leaves the sealed source available.
        db = SQLiteDatabase.openDatabase(file.getAbsolutePath(), null,
                SQLiteDatabase.CREATE_IF_NECESSARY | SQLiteDatabase.NO_LOCALIZED_COLLATORS,
                ignored -> { });
        boolean ready = false;
        try {
            db.disableWriteAheadLogging();
            if (!"delete".equalsIgnoreCase(pragma("PRAGMA journal_mode=DELETE"))) {
                throw new IOException("shadow journal mode not available");
            }
            db.execSQL("PRAGMA synchronous=FULL");
            if (!"2".equals(pragma("PRAGMA synchronous"))) {
                throw new IOException("shadow full synchronization not available");
            }
            db.execSQL("CREATE TABLE IF NOT EXISTS " + TABLE + " ("
                    + "epoch TEXT NOT NULL, op TEXT NOT NULL, envelope BLOB NOT NULL,"
                    + " PRIMARY KEY (epoch, op))");
            ready = true;
        } finally {
            if (!ready) db.close();
        }
    }

    /** Stages one bounded group atomically; exact retries are no-ops. */
    synchronized StagedBatch stage(String epoch, List<Envelope> input)
            throws IOException, GeneralSecurityException {
        requireId(epoch);
        List<Envelope> batch = List.copyOf(input);
        if (batch.isEmpty() || batch.size() > MAX_BATCH) {
            throw new IllegalArgumentException("shadow batch size");
        }
        final StagedBatch receipt = describe(storeId, epoch, batch);
        checkUnlocked();
        db.beginTransaction();
        try {
            if (!"2".equals(pragma("PRAGMA synchronous"))) {
                throw new IOException("unsafe shadow writer configuration");
            }
            for (Envelope envelope : batch) {
                byte[] aad = binding(storeId, epoch, envelope.id());
                try (Cursor c = db.query(TABLE, new String[]{"envelope"}, "epoch=? AND op=?",
                        new String[]{epoch, envelope.id()}, null, null, null)) {
                    if (c.moveToFirst()) {
                        if (!MessageDigest.isEqual(aead.open(c.getBlob(0), aad), envelope.canonical)) {
                            throw new IOException("different shadow envelope for the same id");
                        }
                        continue;
                    }
                }
                ContentValues row = new ContentValues();
                row.put("epoch", epoch);
                row.put("op", envelope.id());
                row.put("envelope", aead.seal(envelope.canonical, aad));
                db.insertOrThrow(TABLE, null, row);
            }
            checkUnlocked();
            db.setTransactionSuccessful();
        } finally {
            db.endTransaction();
        }
        // A change may be staged if the device locked while committing, but
        // do not hand off an acknowledgment while it is locked.
        checkUnlocked();
        return receipt;
    }

    static StagedBatch describe(String storeId, String epoch, List<Envelope> batch)
            throws GeneralSecurityException {
        requireId(storeId);
        requireId(epoch);
        int bytes = 0;
        var ids = new HashSet<String>();
        var exact = new ArrayList<ExactOpReceipt>();
        MessageDigest sha256 = MessageDigest.getInstance("SHA-256");
        for (Envelope envelope : batch) {
            bytes += envelope.canonical.length;
            if (bytes > MAX_BATCH_BYTES || !ids.add(envelope.id())) {
                throw new IllegalArgumentException("invalid shadow batch");
            }
            exact.add(new ExactOpReceipt(envelope.id(), asciiHex(sha256.digest(envelope.canonical))));
        }
        return new StagedBatch(storeId, epoch, exact);
    }

    private static String asciiHex(byte[] bytes) {
        final char[] alphabet = "0123456789abcdef".toCharArray();
        final char[] hex = new char[bytes.length * 2];
        for (int i = 0; i < bytes.length; i++) {
            final int b = bytes[i] & 255;
            hex[i * 2] = alphabet[b >>> 4];
            hex[i * 2 + 1] = alphabet[b & 15];
        }
        return new String(hex);
    }

    private String pragma(String sql) {
        try (Cursor c = db.rawQuery(sql, null)) {
            return c.moveToFirst() ? c.getString(0) : null;
        }
    }

    private void checkUnlocked() throws IOException {
        if (locked.getAsBoolean()) throw new IOException("shadow locked");
    }

    static byte[] binding(String storeId, String epoch, String op) {
        requireId(storeId);
        requireId(epoch);
        requireId(op);
        return ("haley:shadow-op:v1:" + storeId + ":" + epoch + ":" + op)
                .getBytes(StandardCharsets.US_ASCII);
    }

    private static void requireId(String id) {
        if (id == null || !OPAQUE.matcher(id).matches()) throw new IllegalArgumentException("shadow id");
    }

    @Override public synchronized void close() {
        db.close();
    }
}
