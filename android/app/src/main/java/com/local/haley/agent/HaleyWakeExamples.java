package com.local.haley.agent;

import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.List;

/**
 * The first, small record of labelled wakes (Step A): this file holds numbers only (the
 * detector's score and a few sound measurements of that moment) and is never written to a log.
 * The recorded clips learning keeps since Dec 13 are elsewhere, sealed (HaleyWakeClips).
 * One private file of fixed-size records, capped in count and by {@link HaleyWakeBudget};
 * the oldest go first. Plain Java, so it is tested on the PC.
 */
final class HaleyWakeExamples {
    /** Numbers kept per example; see HaleyWakeFeatures for what each one is. */
    static final int FEATURES = 6;
    /** Labels from use. A missed or repeated wake is a real "Haley" the detector did not take at once. */
    static final int FALSE_SILENT = 0, FALSE_DISMISSED = 1, CONFIRMED = 2, MISSED = 3, REPEATED = 4;
    static final int COUNT_CAP = 20_000;
    private static final int MAGIC = 0x48574531; // "HWE1"
    static final int HEADER = 4;
    /** kind, fired, seq, at, features. */
    static final int RECORD = 1 + 1 + 4 + 8 + 4 * FEATURES;
    static final String FILE = "examples.bin";

    static final class Example {
        final int kind, seq;
        /** True when the detector alone took this moment as a wake. */
        final boolean fired;
        final long at;
        final float[] x;
        Example(int kind, boolean fired, int seq, long at, float[] x) {
            this.kind = kind; this.fired = fired; this.seq = seq; this.at = at; this.x = x;
        }
        boolean positive() { return isPositive(kind); }
    }

    static boolean isPositive(int kind) { return kind >= CONFIRMED; }

    private final File dir, file;
    private final HaleyWakeBudget budget;
    final int cap;

    HaleyWakeExamples(File dir) { this(dir, new HaleyWakeBudget(), COUNT_CAP); }

    HaleyWakeExamples(File dir, HaleyWakeBudget budget, int countCap) {
        this.dir = dir;
        this.file = new File(dir, FILE);
        this.budget = budget;
        this.cap = budget.records(RECORD, countCap);
    }

    /**
     * Keeps one labelled example. False when it is not valid or the folder cannot take it
     * without passing the hard maximum even after the oldest half is dropped.
     */
    synchronized boolean add(int kind, boolean fired, long at, float[] x) {
        if (kind < FALSE_SILENT || kind > REPEATED || x == null || x.length != FEATURES) return false;
        for (float v : x) if (!Float.isFinite(v)) return false;
        try {
            List<Example> all = all();
            int seq = all.isEmpty() ? 0 : all.get(all.size() - 1).seq + 1;
            long adding = RECORD + (file.isFile() ? 0 : HEADER);
            if (!budget.fits(HaleyWakeBudget.used(dir), adding)) {
                keepNewest(all, all.size() / 2);
                all = all();
                if (!budget.fits(HaleyWakeBudget.used(dir), adding)) return false;
            }
            if (!dir.isDirectory() && !dir.mkdirs()) return false;
            boolean fresh = !file.isFile() || file.length() < HEADER;
            try (DataOutputStream out = new DataOutputStream(new FileOutputStream(file, !fresh))) {
                if (fresh) out.writeInt(MAGIC);
                write(out, new Example(kind, fired, seq, at, x.clone()));
            }
            int count = all.size() + 1;
            if (count > cap || budget.overTarget(HaleyWakeBudget.used(dir))) {
                keepNewest(all(), Math.max(1, Math.min(cap, count) * 9 / 10));
            }
            return true;
        } catch (IOException failed) {
            return false;
        }
    }

    /** Every kept example, oldest first. A damaged file reads as empty. */
    synchronized List<Example> all() {
        if (!file.isFile()) return new ArrayList<>();
        try (DataInputStream in = new DataInputStream(new java.io.BufferedInputStream(Files.newInputStream(file.toPath())))) {
            if (file.length() < HEADER || in.readInt() != MAGIC) return new ArrayList<>();
            long whole = (file.length() - HEADER) / RECORD;
            List<Example> out = new ArrayList<>((int) Math.min(whole, cap + 1L));
            for (long i = 0; i < whole; i++) {
                int kind = in.readUnsignedByte();
                boolean fired = in.readUnsignedByte() != 0;
                int seq = in.readInt();
                long at = in.readLong();
                float[] x = new float[FEATURES];
                for (int j = 0; j < FEATURES; j++) x[j] = in.readFloat();
                if (kind <= REPEATED) out.add(new Example(kind, fired, seq, at, x));
            }
            return out;
        } catch (IOException damaged) {
            return new ArrayList<>();
        }
    }

    synchronized int count() { return all().size(); }

    /** Drops every example (the loop was switched off or reset). */
    synchronized void clear() {
        //noinspection ResultOfMethodCallIgnored
        file.delete();
        //noinspection ResultOfMethodCallIgnored
        new File(dir, FILE + ".tmp").delete();
    }

    private void keepNewest(List<Example> all, int keep) throws IOException {
        List<Example> kept = all.subList(Math.max(0, all.size() - keep), all.size());
        ByteArrayOutputStream bytes = new ByteArrayOutputStream(HEADER + kept.size() * RECORD);
        try (DataOutputStream out = new DataOutputStream(bytes)) {
            out.writeInt(MAGIC);
            for (Example e : kept) write(out, e);
        }
        File tmp = new File(dir, FILE + ".tmp");
        Files.write(tmp.toPath(), bytes.toByteArray());
        try {
            Files.move(tmp.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
        } catch (java.nio.file.AtomicMoveNotSupportedException noAtomic) {
            Files.move(tmp.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING);
        }
    }

    private static void write(DataOutputStream out, Example e) throws IOException {
        out.writeByte(e.kind);
        out.writeByte(e.fired ? 1 : 0);
        out.writeInt(e.seq);
        out.writeLong(e.at);
        for (float v : e.x) out.writeFloat(v);
    }

}