package com.local.haley.agent;

import com.local.haley.agent.memory.SealedMemoryStore;

import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.EOFException;
import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.RandomAccessFile;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.security.GeneralSecurityException;
import java.security.SecureRandom;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Base64;
import java.util.Collections;
import java.util.Date;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.TimeZone;
import java.util.TreeMap;
import java.util.TreeSet;
import java.util.zip.DataFormatException;
import java.util.zip.Deflater;
import java.util.zip.Inflater;

import javax.crypto.spec.SecretKeySpec;

/**
 * The sensor record's store (sensor suite design, sections 4.3, 17.2, 18.4, 21). Plain Java: no
 * Android class, so the whole of it runs in tool/HaleySensorStoreTest.java.
 *
 * <p>What it holds: raw rows by UTC day, 15-minute summaries by month, daily summaries by year.
 * Every file is a run of sealed chunks. One random data key seals them; the key itself is wrapped
 * by the caller's key (the Android Keystore on the phone), so sealing a chunk costs no Keystore
 * call. A chunk's place (store, tier, file, number) is bound into it, so chunks cannot be moved,
 * reordered or replayed, and a torn last chunk loses only itself.
 *
 * <p>Stop and delete always win. One rising number, the generation, orders everything. A writer
 * takes a token (the generation when it began reading the sensors) and its values are refused for
 * any stream that was switched off, paused or deleted after that. A delete is written to the
 * manifest before any file changes, hides its range at once from every read, and is finished
 * again after a crash. An older copy of the whole store is noticed through the anchor, which the
 * caller keeps outside the store.
 */
public final class HaleySensorStore {
    /** Kept outside the store (a preference on the phone): the newest generation ever written. */
    public interface Anchor {
        /** The newest generation seen for the store with this id; 0 for one never seen. */
        long get(String storeId);
        void set(String storeId, long generation);
    }

    /** One reading round or event: a time and any number of stream values. */
    public static final class Row {
        /** Wall time, UTC milliseconds. */
        public long t;
        /** Milliseconds since the phone started, and which start it was; 0 when unknown. */
        public long elapsed;
        public int boot;
        /** The generation when this row's reading began. */
        public long token;
        public final LinkedHashMap<String, String> values = new LinkedHashMap<>();

        public Row() {}
        public Row(long t, long token) { this.t = t; this.token = token; }
        public Row put(String stream, double v) { values.put(stream, num(v)); return this; }
        public Row put(String stream, String v) { values.put(stream, v); return this; }
        public Double number(String stream) { return parse(values.get(stream)); }
    }

    /** One stream over one period. */
    public static final class Bucket {
        public long start;
        public int n;
        public double min = Double.NaN, max = Double.NaN, sum, first = Double.NaN, last = Double.NaN;
        /** For a counter (steps since the phone started): how much it rose in the period. */
        public double inc;
        /** For a direction in degrees: sums of sine and cosine, so 359 and 1 average to north. */
        public double sin, cos;
        long firstT = Long.MAX_VALUE, lastT = Long.MIN_VALUE;
        /** True when any of it came from a summary, not raw rows. */
        public boolean coarse;

        public double mean() { return n == 0 ? Double.NaN : sum / n; }
        public double direction() {
            if (n == 0 || (Math.abs(sin) < 1e-9 && Math.abs(cos) < 1e-9)) return Double.NaN;
            return (Math.toDegrees(Math.atan2(sin, cos)) + 360) % 360;
        }

        void add(long t, double v) {
            n++;
            sum += v;
            if (Double.isNaN(min) || v < min) min = v;
            if (Double.isNaN(max) || v > max) max = v;
            if (t < firstT) { firstT = t; first = v; }
            if (t >= lastT) { lastT = t; last = v; }
            sin += Math.sin(Math.toRadians(v));
            cos += Math.cos(Math.toRadians(v));
        }

        void merge(Bucket o) {
            if (o.n == 0 && o.inc == 0) return;
            n += o.n;
            sum += o.sum;
            if (!Double.isNaN(o.min) && (Double.isNaN(min) || o.min < min)) min = o.min;
            if (!Double.isNaN(o.max) && (Double.isNaN(max) || o.max > max)) max = o.max;
            long of = o.firstT == Long.MAX_VALUE ? o.start : o.firstT, ol = o.lastT == Long.MIN_VALUE ? o.start : o.lastT;
            if (o.n > 0 && of < firstT) { firstT = of; first = o.first; }
            if (o.n > 0 && ol >= lastT) { lastT = ol; last = o.last; }
            inc += o.inc;
            sin += o.sin;
            cos += o.cos;
            coarse |= o.coarse;
        }
    }

    /** A delete the owner asked for. Kept for good, so nothing older can come back under it. */
    public static final class Deletion {
        public long generation, from, to, at;
        /** Null: every stream. */
        public Set<String> streams;
        /** The removed rows are held for undo. */
        public boolean held;
        public boolean undone;
        /** The files have been rewritten; false after a crash in the middle. */
        boolean done;

        boolean covers(String stream, long t) {
            return !undone && t >= from && t <= to && (streams == null || streams.contains(stream));
        }
        boolean meets(Deletion o) {
            if (to < o.from || o.to < from) return false;
            if (streams == null || o.streams == null) return true;
            for (String s : streams) if (o.streams.contains(s)) return true;
            return false;
        }
    }

    /** Which streams are counters and which are directions (from the catalog). */
    public static final class Kinds {
        public final Set<String> counters = new HashSet<>(), directions = new HashSet<>();
    }

    public static final long QUARTER = 15 * 60_000L, DAY = 86_400_000L;
    static final String RAW = "raw", SUM15 = "sum15", DAILY = "day", HOLD = "hold";
    private static final int FORMAT = 2;
    private static final int MAX_BUCKETS = 5000;

    private final File dir;
    /**
     * One delete as the phone remembers it, outside the store's folder. Whatever is put in the
     * folder's place (an older copy, a moved-in record, day files of the earlier record), a
     * reading this covers that was taken at or before the delete never shows and is removed.
     */
    static final class Mark {
        String key;
        long from, to, at;
        Set<String> streams;
        /** The owner undid it: kept so that an older copy cannot bring the delete back either. */
        boolean undone;

        boolean covers(String stream, long t) {
            return !undone && t >= from && t <= to && t <= at && (streams == null || streams.contains(stream));
        }
        String line(String word) {
            return word + "\t" + key + "\t" + from + "\t" + to + "\t" + at + "\t" + (undone ? 1 : 0) + "\t" + (streams == null ? "*" : String.join(",", new TreeSet<>(streams)));
        }
        static Mark parse(String[] p) {
            Mark m = new Mark();
            m.key = p[1];
            m.from = Long.parseLong(p[2]);
            m.to = Long.parseLong(p[3]);
            m.at = Long.parseLong(p[4]);
            m.undone = p[5].equals("1");
            m.streams = p[6].equals("*") ? null : new HashSet<>(java.util.Arrays.asList(p[6].split(",")));
            return m;
        }
    }

    private final SealedMemoryStore.Aead wrap;
    private final File ledger;
    /** Every delete this phone knows of, by key. */
    private final Map<String, Mark> marks = new LinkedHashMap<>();
    /** Marks that came with a moved-in record; they join the phone's own once this store is the one in use. */
    private final Map<String, Mark> carried = new LinkedHashMap<>();
    /** Marks whose readings have been removed from this store's files. */
    private final Set<String> applied = new HashSet<>();
    /** Being built beside the store in use: it reads what the phone remembers and changes none of it. */
    private boolean staged;
    private final Anchor anchor;
    private final Kinds kinds;
    private SealedMemoryStore.Aead data;
    private String id;
    private volatile long generation;

    // Taking a ticket must not acquire the store lock or open a file on the
    // microphone thread. For a cold store, use the generation at first open,
    // before the first close/forget can advance it. Replacement gets a new Source.
    static final class Source {
        private volatile HaleySensorStore opened;
        private long initial;

        void bind(HaleySensorStore store) {
            initial = store.token();
            opened = store;
        }

        void invalidate() { opened = null; }

        Capture begin() {
            HaleySensorStore s = opened;
            return new Capture(this, s == null ? null : s.generation);
        }
    }

    static final class Capture {
        private final Source source;
        private final Long started;

        private Capture(Source source, Long started) {
            this.source = source;
            this.started = started;
        }

        boolean belongsTo(HaleySensorStore store) {
            return store != null && source.opened == store;
        }

        long token(HaleySensorStore store) {
            if (source.opened != store || store == null) throw new IllegalStateException("sensor store replaced");
            return started == null ? source.initial : started;
        }
    }

    synchronized boolean accepts(String key, long token) {
        return !refused(key, token);
    }
    private long gateAll;
    private final Map<String, Long> gates = new HashMap<>();
    private final List<Deletion> deletions = new ArrayList<>();
    private final TreeSet<String> rolled = new TreeSet<>();
    private boolean stale;
    /** A store being rebuilt from a moved copy keeps that copy's id and generation. */
    private String bornAs;
    private long bornAt;
    /** Test-only: throws at this named point, to stand in for a crash. */
    String crashStage;

    public HaleySensorStore(File dir, SealedMemoryStore.Aead wrap, Anchor anchor, Kinds kinds) {
        this(dir, new File(dir.getAbsoluteFile().getParentFile(), dir.getName() + ".forgotten"), wrap, anchor, kinds);
    }

    /** [ledger] is the file of deletes; it must not be inside [dir], and one phone has one. */
    public HaleySensorStore(File dir, File ledger, SealedMemoryStore.Aead wrap, Anchor anchor, Kinds kinds) {
        this.ledger = ledger;
        this.dir = dir;
        this.wrap = wrap;
        this.anchor = anchor;
        this.kinds = kinds == null ? new Kinds() : kinds;
    }

    // ---- opening ---------------------------------------------------------------------------

    /**
     * Opens or creates the store. Finishes any delete a crash interrupted. If the manifest is older
     * than the anchor says it should be, this is an older copy put back: {@link #stale()} is true
     * and nothing is read or written until {@link #acceptStale} or {@link #destroy}.
     */
    public synchronized void open() throws IOException, GeneralSecurityException {
        if (data != null) return;
        mk(dir);
        loadLedger();
        File keyFile = new File(dir, "store.key");
        if (!keyFile.isFile()) {
            byte[] key = new byte[32];
            new SecureRandom().nextBytes(key);
            byte[] idBytes = new byte[8];
            new SecureRandom().nextBytes(idBytes);
            StringBuilder s = new StringBuilder();
            for (byte b : idBytes) s.append(String.format("%02x", b));
            id = bornAs == null ? s.toString() : bornAs;
            String text = "haley-sensor-store " + FORMAT + " " + id + "\n"
                    + Base64.getEncoder().encodeToString(wrap.seal(key, ("key|" + id).getBytes(StandardCharsets.UTF_8))) + "\n";
            writeWhole(keyFile, text.getBytes(StandardCharsets.UTF_8));
            data = new SealedMemoryStore.JcaAesGcm(new SecretKeySpec(key, "AES"));
            // A new store begins after everything the anchor has seen, so the anchor never goes back.
            generation = bornAs == null ? anchor.get(id) + 1 : bornAt;
            applied.addAll(marks.keySet()); // nothing is in it yet; what arrives later is checked on its way in
            saveManifest();
            return;
        }
        String[] lines = new String(Files.readAllBytes(keyFile.toPath()), StandardCharsets.UTF_8).split("\n");
        String[] head = lines[0].trim().split(" ");
        if (head.length != 3 || !head[0].equals("haley-sensor-store") || !head[1].equals("" + FORMAT)) throw new IOException("not a sensor store");
        id = head[2];
        byte[] key = wrap.open(Base64.getDecoder().decode(lines[1].trim()), ("key|" + id).getBytes(StandardCharsets.UTF_8));
        data = new SealedMemoryStore.JcaAesGcm(new SecretKeySpec(key, "AES"));
        loadManifest();
        if (generation < anchor.get(id)) {
            stale = true;
            return;
        }
        settle();
    }

    /** This store is the one in use: what it knows of deletes joins the phone's, and the phone's are carried out on it. */
    private void settle() throws IOException, GeneralSecurityException {
        boolean learned = false;
        for (Mark m : carried.values()) if (!marks.containsKey(m.key)) {
            marks.put(m.key, m);
            if (hasStepErase(m)) stepOrigin = -1.0;
            learned = true;
        }
        for (Deletion d : deletions) {
            String key = id + ":" + d.generation;
            if (d.undone || marks.containsKey(key)) continue;
            marks.put(key, mark(d));
            learned = true;
        }
        if (learned) saveLedger();
        if (generation > anchor.get(id)) anchor.set(id, generation);
        finishDeletes();
        applyMarks();
    }

    private Mark mark(Deletion d) {
        Mark m = new Mark();
        m.key = id + ":" + d.generation;
        m.from = d.from;
        m.to = d.to;
        m.at = d.at;
        m.streams = d.streams == null ? null : new HashSet<>(d.streams);
        return m;
    }

    private static final byte[] LEDGER_AAD = "haley-sensor-forgotten|1".getBytes(StandardCharsets.UTF_8);

    // Device-local filtered lifetime count at erase. A negative origin awaits a fresh
    // observation. Never export the origin with a Move or a chart.
    private Double stepOrigin;

    synchronized boolean waitingForStepOrigin() {
        return stepOrigin != null && stepOrigin < 0;
    }

    synchronized Double historySteps(Double lifetime) throws IOException, GeneralSecurityException {
        need();
        if (stepOrigin == null) return lifetime;
        if (lifetime == null) return waitingForStepOrigin() ? 0.0 : null;
        if (!Double.isFinite(lifetime) || lifetime < 0) return null;
        if (waitingForStepOrigin()) {
            stepOrigin = lifetime;
            try {
                saveLedger();
            } catch (IOException | GeneralSecurityException failure) {
                stepOrigin = -1.0;
                throw failure;
            }
        }
        return Math.max(0.0, lifetime - stepOrigin);
    }

    private void loadLedger() throws IOException, GeneralSecurityException {
        marks.clear();
        stepOrigin = null;
        if (!ledger.isFile()) return;
        // Unreadable means the deletes are unknown: nothing is opened on a guess. Forgetting everything starts it afresh.
        String text = new String(wrap.open(Files.readAllBytes(ledger.toPath()), LEDGER_AAD), StandardCharsets.UTF_8);
        for (String line : text.split("\n")) {
            String[] p = line.split("\t");
            if (p[0].equals("stepOrigin") && p.length == 2) stepOrigin = Double.valueOf(p[1]);
            if (p[0].equals("mark") && p.length == 7) { Mark m = Mark.parse(p); marks.put(m.key, m); }
        }
        if (stepOrigin == null && marks.values().stream().anyMatch(this::hasStepErase)) stepOrigin = -1.0;
    }

    private boolean hasStepErase(Mark m) {
        return !m.undone && (m.key.startsWith("all:") || (m.key.startsWith("sensor:")
                && m.streams != null && m.streams.contains("steps_total")));
    }

    private void saveLedger() throws IOException, GeneralSecurityException {
        if (staged) return;
        StringBuilder s = new StringBuilder();
        if (stepOrigin != null) s.append("stepOrigin\t").append(stepOrigin).append('\n');
        for (Mark m : marks.values()) s.append(m.line("mark")).append('\n');
        mk(ledger.getAbsoluteFile().getParentFile());
        writeWhole(ledger, wrap.seal(s.toString().getBytes(StandardCharsets.UTF_8), LEDGER_AAD));
    }

    private boolean ownDone(String key) {
        for (Deletion d : deletions) if (d.done && key.equals(id + ":" + d.generation)) return true;
        return false;
    }

    private List<Mark> unapplied() {
        List<Mark> out = new ArrayList<>();
        for (Mark m : marks.values()) if (!m.undone && !applied.contains(m.key) && !ownDone(m.key)) out.add(m);
        for (Mark m : carried.values()) if (!m.undone && !applied.contains(m.key) && (staged || !marks.containsKey(m.key))) out.add(m);
        return out;
    }

    /** Removes from the files every reading a not-yet-applied mark covers. Safe to run again. */
    private void applyMarks() throws IOException, GeneralSecurityException {
        List<Mark> todo = unapplied();
        if (todo.isEmpty()) return;
        for (Mark m : todo) {
            for (String day : files(RAW)) {
                long start = dayStart(day);
                if (start + DAY <= m.from || start > m.to || start > m.at) continue;
                List<Row> kept = new ArrayList<>();
                boolean changed = false;
                for (Row r : readRows(day)) {
                    Row k = copy(r);
                    k.values.clear();
                    for (Map.Entry<String, String> v : r.values.entrySet()) {
                        if (m.covers(v.getKey(), r.t)) changed = true;
                        else k.values.put(v.getKey(), v.getValue());
                    }
                    if (!k.values.isEmpty()) kept.add(k);
                }
                if (!changed) continue;
                if (kept.isEmpty()) rm(file(RAW, day));
                else replace(RAW, day, encodeRows(kept));
                rolled.remove(day); // summarised again from what is left, at the next upkeep
            }
            for (String tier : new String[]{SUM15, DAILY}) {
                long width = tier.equals(SUM15) ? QUARTER : DAY;
                for (String name : files(tier)) {
                    List<Summary> all = readSummaries(tier, name), kept = new ArrayList<>();
                    for (Summary s : all) if (!touches(m, s.stream, s.b.start, width)) kept.add(s);
                    if (kept.size() == all.size()) continue;
                    if (kept.isEmpty()) rm(file(tier, name));
                    else replace(tier, name, encodeSummaries(kept));
                }
            }
            for (String held : files(HOLD)) {
                List<Row> kept = new ArrayList<>();
                boolean changed = false;
                for (Row r : readHold(Long.parseLong(held))) {
                    Row k = copy(r);
                    k.values.clear();
                    for (Map.Entry<String, String> v : r.values.entrySet()) {
                        if (m.covers(v.getKey(), r.t) && !m.key.equals(id + ":" + held)) changed = true;
                        else k.values.put(v.getKey(), v.getValue());
                    }
                    if (!k.values.isEmpty()) kept.add(k);
                }
                if (changed) replace(HOLD, held, encodeRows(kept));
            }
            applied.add(m.key);
        }
        saveManifest();
    }

    private static boolean touches(Mark m, String stream, long start, long width) {
        return !m.undone && start <= m.to && start + width > m.from && start <= m.at && (m.streams == null || m.streams.contains(stream));
    }

    /**
     * Permanently forgets only the selected streams. Unlike an undoable range
     * delete, this scrubs matching cells from mixed undo records without
     * disposing of unrelated cells. The ledger is persisted before cleanup.
     */
    public synchronized void forgetStreams(Set<String> streams, long now) throws IOException, GeneralSecurityException {
        if (streams == null || streams.isEmpty() || streams.stream().anyMatch(s ->
                s == null || !s.matches("[a-z0-9_]+(?:[.][0-9a-f]+)?"))) {
            throw new IllegalArgumentException("exact sensor streams required");
        }
        need();
        Mark m = new Mark();
        m.key = "sensor:" + id + ":" + java.util.UUID.randomUUID();
        m.from = Long.MIN_VALUE;
        m.to = now;
        m.at = now;
        m.streams = new HashSet<>(streams);
        Double priorOrigin = stepOrigin;
        if (streams.contains("steps_total")) stepOrigin = -1.0;
        marks.put(m.key, m);
        try {
            saveLedger();
        } catch (IOException | GeneralSecurityException | RuntimeException failure) {
            stepOrigin = priorOrigin;
            marks.remove(m.key);
            throw failure;
        }
        crash("selective-forget-recorded");
        close(streams);
        applyMarks();
    }

    /**
     * Forgets everything for good, whether or not the store can be opened: the phone remembers
     * that all readings up to now are gone, then the store and its key are destroyed.
     */
    public synchronized void forgetAll(long now) throws IOException, GeneralSecurityException {
        final Map<String, Mark> prior = new LinkedHashMap<>(marks);
        final Double priorOrigin = stepOrigin;
        try { loadLedger(); } catch (IOException | GeneralSecurityException unreadable) { marks.clear(); }
        Mark all = new Mark();
        all.key = "all:" + now;
        all.from = Long.MIN_VALUE;
        all.to = Long.MAX_VALUE;
        all.at = now;
        // Everything before it is covered by it, so the earlier marks are no longer needed.
        marks.clear();
        stepOrigin = -1.0;
        marks.put(all.key, all);
        try {
            saveLedger();
        } catch (IOException | GeneralSecurityException | RuntimeException failure) {
            marks.clear();
            marks.putAll(prior);
            stepOrigin = priorOrigin;
            throw failure;
        }
        destroy();
    }

    public synchronized boolean stale() { return stale; }

    /** The owner chose to keep the older copy as it is: its generation moves up to the anchor. */
    public synchronized void acceptStale() throws IOException, GeneralSecurityException {
        if (!stale) return;
        generation = anchor.get(id) + 1;
        // Everything in it counts as written before now; later deletes still hide it.
        stale = false;
        saveManifest();
        // What was deleted since this copy was made stays deleted: the phone's marks are carried out on it.
        settle();
    }

    public synchronized String id() { return id; }

    private void need() throws IOException {
        if (data == null) throw new IOException("sensor store is not open");
        if (stale) throw new IOException("sensor store is an older copy");
    }

    // ---- the manifest ------------------------------------------------------------------------

    private void saveManifest() throws IOException, GeneralSecurityException {
        StringBuilder s = new StringBuilder();
        s.append("v=").append(FORMAT).append('\n').append("id=").append(id).append('\n');
        s.append("gen=").append(generation).append('\n').append("gateall=").append(gateAll).append('\n');
        for (Map.Entry<String, Long> g : new TreeMap<>(gates).entrySet()) s.append("gate\t").append(g.getKey()).append('\t').append(g.getValue()).append('\n');
        for (Deletion d : deletions) {
            s.append("del\t").append(d.generation).append('\t').append(d.from).append('\t').append(d.to).append('\t').append(d.at).append('\t')
                    .append(d.held ? 1 : 0).append('\t').append(d.undone ? 1 : 0).append('\t').append(d.done ? 1 : 0).append('\t')
                    .append(d.streams == null ? "*" : String.join(",", new TreeSet<>(d.streams))).append('\n');
        }
        for (String day : rolled) s.append("rolled\t").append(day).append('\n');
        for (String key : new TreeSet<>(applied)) s.append("applied\t").append(key).append('\n');
        for (Mark m : carried.values()) s.append(m.line("carry")).append('\n');
        byte[] sealed = data.seal(s.toString().getBytes(StandardCharsets.UTF_8), ("manifest|" + id).getBytes(StandardCharsets.UTF_8));
        writeWhole(new File(dir, "manifest"), sealed);
        if (!staged && generation > anchor.get(id)) anchor.set(id, generation);
    }

    private void loadManifest() throws IOException, GeneralSecurityException {
        File f = new File(dir, "manifest");
        if (!f.isFile()) throw new IOException("sensor store has no manifest");
        String text = new String(data.open(Files.readAllBytes(f.toPath()), ("manifest|" + id).getBytes(StandardCharsets.UTF_8)), StandardCharsets.UTF_8);
        gates.clear();
        deletions.clear();
        rolled.clear();
        applied.clear();
        carried.clear();
        for (String line : text.split("\n")) {
            if (line.startsWith("applied\t")) applied.add(line.substring(8));
            else if (line.startsWith("carry\t")) { String[] p = line.split("\t"); if (p.length == 7) { Mark m = Mark.parse(p); carried.put(m.key, m); } }
            else if (line.startsWith("gen=")) generation = Long.parseLong(line.substring(4));
            else if (line.startsWith("gateall=")) gateAll = Long.parseLong(line.substring(8));
            else if (line.startsWith("id=")) { if (!line.substring(3).equals(id)) throw new IOException("manifest of another store"); }
            else if (line.startsWith("gate\t")) { String[] p = line.split("\t"); gates.put(p[1], Long.parseLong(p[2])); }
            else if (line.startsWith("rolled\t")) rolled.add(line.substring(7));
            else if (line.startsWith("del\t")) {
                String[] p = line.split("\t");
                Deletion d = new Deletion();
                d.generation = Long.parseLong(p[1]);
                d.from = Long.parseLong(p[2]);
                d.to = Long.parseLong(p[3]);
                d.at = Long.parseLong(p[4]);
                d.held = p[5].equals("1");
                d.undone = p[6].equals("1");
                d.done = p[7].equals("1");
                d.streams = p[8].equals("*") ? null : new HashSet<>(java.util.Arrays.asList(p[8].split(",")));
                deletions.add(d);
            }
        }
    }

    // ---- writers -----------------------------------------------------------------------------

    /** What a writer takes before it starts reading sensors. */
    public synchronized long token() { return generation; }

    /**
     * A stream was switched off or paused: nothing a writer began before now is taken for it.
     * Null closes every stream. What is already stored stays.
     */
    public synchronized void close(Set<String> streams) throws IOException, GeneralSecurityException {
        need();
        generation++;
        if (streams == null) gateAll = generation;
        else for (String s : streams) gates.put(s, generation);
        saveManifest();
    }

    private boolean refused(String stream, long token) {
        Long g = gates.get(stream);
        return token < gateAll || (g != null && token < g);
    }

    /** Writes rows as one chunk per day. Values a stop or delete has overtaken are left out. Returns how many values were written. */
    public synchronized int append(List<Row> rows) throws IOException, GeneralSecurityException {
        need();
        Map<String, List<Row>> byDay = new TreeMap<>();
        int written = 0;
        for (Row r : rows) {
            Row keep = new Row(r.t, r.token);
            keep.elapsed = r.elapsed;
            keep.boot = r.boot;
            for (Map.Entry<String, String> v : r.values.entrySet()) {
                if (v.getValue() == null || refused(v.getKey(), r.token) || hidden(v.getKey(), r.t, r.token)) continue;
                keep.values.put(v.getKey(), v.getValue());
            }
            if (keep.values.isEmpty()) continue;
            written += keep.values.size();
            byDay.computeIfAbsent(day(keep.t), k -> new ArrayList<>()).add(keep);
        }
        for (Map.Entry<String, List<Row>> e : byDay.entrySet()) {
            appendChunk(RAW, e.getKey(), encodeRows(e.getValue()));
            // A day already summarised gets new rows (undo, a late batch): summarise it again later.
            if (rolled.remove(e.getKey())) saveManifest();
        }
        return written;
    }

    private boolean hidden(String stream, long t, long token) {
        for (Deletion d : deletions) if (d.generation > token && d.covers(stream, t)) return true;
        // Whatever the writer's token says: a reading taken at or before a delete that covers it is gone.
        for (Mark m : marks.values()) if (m.covers(stream, t)) return true;
        for (Mark m : carried.values()) if (m.covers(stream, t)) return true;
        return false;
    }

    // ---- deleting ----------------------------------------------------------------------------

    /**
     * Deletes [from, to] of the streams (null: all). From this call on no read shows it. With
     * [hold] the removed rows are kept, sealed, for one undo; without it they are destroyed, and so
     * is every earlier hold this range touches. Returns the delete's generation.
     */
    public synchronized long delete(Set<String> streams, long from, long to, boolean hold, long now) throws IOException, GeneralSecurityException {
        need();
        Deletion d = new Deletion();
        d.generation = ++generation;
        d.from = from;
        d.to = to;
        d.at = now;
        d.streams = streams == null ? null : new HashSet<>(streams);
        d.held = hold;
        // A later delete or forget defeats earlier undos it touches.
        for (Deletion old : deletions) {
            if (old.held && !old.undone && old.meets(d)) {
                old.held = false;
                rm(file(HOLD, "" + old.generation));
            }
        }
        if (streams == null) gateAll = generation;
        else for (String s : streams) gates.put(s, generation);
        deletions.add(d);
        // The phone remembers it first: a crash from here on still ends with the readings gone.
        marks.put(id + ":" + d.generation, mark(d));
        saveLedger();
        saveManifest();
        crash("delete-recorded");
        carryOut(d);
        return d.generation;
    }

    private void finishDeletes() throws IOException, GeneralSecurityException {
        for (Deletion d : new ArrayList<>(deletions)) if (!d.done && !d.undone) carryOut(d);
    }

    /** Rewrites the files a delete touches. Safe to run again. */
    private void carryOut(Deletion d) throws IOException, GeneralSecurityException {
        List<Row> removed = new ArrayList<>();
        Set<String> touchedDays = new TreeSet<>();
        for (String day : files(RAW)) {
            long start = dayStart(day);
            if (start + DAY <= d.from || start > d.to) continue;
            List<Row> rows = readRows(day), kept = new ArrayList<>();
            boolean changed = false;
            for (Row r : rows) {
                Row k = copy(r), gone = copy(r);
                k.values.clear();
                gone.values.clear();
                for (Map.Entry<String, String> v : r.values.entrySet()) {
                    if ((d.generation > r.token || r.t <= d.at) && d.covers(v.getKey(), r.t)) gone.values.put(v.getKey(), v.getValue());
                    else k.values.put(v.getKey(), v.getValue());
                }
                if (!gone.values.isEmpty()) { removed.add(gone); changed = true; }
                if (!k.values.isEmpty()) kept.add(k);
            }
            if (!changed) continue;
            touchedDays.add(day);
            if (d.held) {
                // Held first, then removed: a crash between leaves both, and the run after it skips rows already held.
                List<Row> fresh = new ArrayList<>();
                Set<String> have = new HashSet<>();
                for (Row h : readHold(d.generation)) have.add(h.t + "|" + h.values.keySet());
                for (Row g : removed) if (start <= g.t && g.t < start + DAY && !have.contains(g.t + "|" + g.values.keySet())) fresh.add(g);
                if (!fresh.isEmpty()) appendChunk(HOLD, "" + d.generation, encodeRows(fresh));
            }
            crash("delete-held");
            if (kept.isEmpty()) rm(file(RAW, day));
            else replace(RAW, day, encodeRows(kept));
            crash("delete-raw-rewritten");
        }
        // Summaries: built again from the raw rows that are left; where no raw rows remain for a
        // day, every summary bucket the delete touches is dropped whole.
        Set<String> rawDays = new HashSet<>(files(RAW));
        long first = Math.max(d.from, 0), last = d.to;
        dropSummaries(d, rawDays);
        for (String day : touchedDays) {
            rolled.remove(day);
            if (rawDays.contains(day) && dayStart(day) + DAY <= d.at - (d.at % DAY)) summarise(day);
        }
        d.done = true;
        saveManifest();
    }

    private void dropSummaries(Deletion d, Set<String> rawDays) throws IOException, GeneralSecurityException {
        for (String tier : new String[]{SUM15, DAILY}) {
            long width = tier.equals(SUM15) ? QUARTER : DAY;
            for (String name : files(tier)) {
                List<Summary> all = readSummaries(tier, name), kept = new ArrayList<>();
                for (Summary s : all) {
                    boolean overlaps = s.b.start <= d.to && s.b.start + width > d.from && (d.streams == null || d.streams.contains(s.stream));
                    if (!overlaps) kept.add(s);
                }
                if (kept.size() == all.size()) continue;
                if (kept.isEmpty()) rm(file(tier, name));
                else replace(tier, name, encodeSummaries(kept));
            }
        }
    }

    /**
     * Puts back what one delete removed. Works once, only for a held delete nothing later has
     * touched. The rows come back as a fresh act of the owner's, so no stale copy can do the same.
     */
    public synchronized boolean undo(long deletion) throws IOException, GeneralSecurityException {
        need();
        Deletion d = null;
        for (Deletion x : deletions) if (x.generation == deletion) d = x;
        if (d == null || !d.held || d.undone || !file(HOLD, "" + deletion).isFile()) return false;
        List<Row> held = readHold(deletion);
        d.undone = true;
        d.held = false;
        generation++;
        Mark own = marks.get(id + ":" + deletion);
        if (own != null) { own.undone = true; saveLedger(); }
        // Only this delete is lifted: what another delete covers stays gone.
        List<Row> rows = new ArrayList<>();
        for (Row r : held) {
            Row k = copy(r);
            k.values.clear();
            for (Map.Entry<String, String> v : r.values.entrySet()) if (!hidden(v.getKey(), r.t, r.token)) k.values.put(v.getKey(), v.getValue());
            if (!k.values.isEmpty()) rows.add(k);
        }
        // The rows return under their old tokens: only this delete is lifted, and every other
        // delete, stop and gate still applies to them as it did.
        saveManifest();
        Map<String, List<Row>> byDay = new TreeMap<>();
        for (Row r : rows) byDay.computeIfAbsent(day(r.t), k -> new ArrayList<>()).add(r);
        for (Map.Entry<String, List<Row>> e : byDay.entrySet()) {
            appendChunk(RAW, e.getKey(), encodeRows(e.getValue()));
            rolled.remove(e.getKey());
        }
        rm(file(HOLD, "" + deletion));
        saveManifest();
        return true;
    }

    /** Destroys holds older than [before]: their undo time is over. */
    public synchronized int expireHolds(long before) throws IOException, GeneralSecurityException {
        need();
        int n = 0;
        for (Deletion d : deletions) {
            if (d.held && !d.undone && d.at < before) {
                d.held = false;
                rm(file(HOLD, "" + d.generation));
                n++;
            }
        }
        if (n > 0) saveManifest();
        return n;
    }

    public synchronized List<Deletion> deletions() { return new ArrayList<>(deletions); }

    /** Destroys the whole store, key included. */
    public synchronized void destroy() {
        wipe(dir);
        data = null;
        stale = false;
        gates.clear();
        deletions.clear();
        rolled.clear();
        applied.clear();
        carried.clear();
    }

    // ---- summaries and upkeep ---------------------------------------------------------------

    private static final class Summary {
        String stream;
        Bucket b;
    }

    /** Builds one past day's 15-minute and daily summaries from its raw rows. */
    private void summarise(String day) throws IOException, GeneralSecurityException {
        long start = dayStart(day);
        List<Row> rows = visible(readRows(day));
        Map<String, Double> before = lastCounters(start);
        Map<String, TreeMap<Long, Bucket>> quarter = bucketRows(rows, start, start + DAY, QUARTER, before);
        Map<String, TreeMap<Long, Bucket>> whole = bucketRows(rows, start, start + DAY, DAY, before);
        putSummaries(SUM15, day.substring(0, 7), start, quarter);
        putSummaries(DAILY, day.substring(0, 4), start, whole);
        rolled.add(day);
    }

    private void putSummaries(String tier, String name, long dayStart, Map<String, TreeMap<Long, Bucket>> fresh) throws IOException, GeneralSecurityException {
        List<Summary> kept = new ArrayList<>();
        // A stream already thinned out of this day's raw rows keeps the summary it has.
        for (Summary s : readSummaries(tier, name)) {
            if (s.b.start < dayStart || s.b.start >= dayStart + DAY || !fresh.containsKey(s.stream)) kept.add(s);
        }
        for (Map.Entry<String, TreeMap<Long, Bucket>> e : fresh.entrySet()) {
            for (Bucket b : e.getValue().values()) {
                Summary s = new Summary();
                s.stream = e.getKey();
                s.b = b;
                kept.add(s);
            }
        }
        if (kept.isEmpty()) rm(file(tier, name));
        else replace(tier, name, encodeSummaries(kept));
    }

    /** The last counter values before [t], for the rise across midnight. */
    private Map<String, Double> lastCounters(long t) throws IOException, GeneralSecurityException {
        Map<String, Double> out = new HashMap<>();
        if (kinds.counters.isEmpty()) return out;
        String prev = day(t - 1);
        if (!file(RAW, prev).isFile()) return out;
        for (Row r : visible(readRows(prev))) {
            for (String c : kinds.counters) {
                Double v = r.number(c);
                if (v != null) out.put(c, v);
            }
        }
        return out;
    }

    /**
     * Upkeep, run now and then (after midnight, while charging): summarises finished days, joins
     * each finished day's chunks into one, and drops raw values older than each stream's keep
     * time ([keepDays], with "*" as the default; 0 or less keeps for good). A day is only thinned
     * after it has been summarised.
     */
    public synchronized void upkeep(long now, Map<String, Integer> keepDays) throws IOException, GeneralSecurityException {
        need();
        long today = now - (now % DAY);
        int fallback = keepDays.getOrDefault("*", 0);
        for (String day : files(RAW)) {
            long start = dayStart(day);
            if (start >= today) continue;
            if (!rolled.contains(day)) summarise(day);
            List<Row> rows = visible(readRows(day)), kept = new ArrayList<>();
            for (Row r : rows) {
                Row k = copy(r);
                k.values.clear();
                for (Map.Entry<String, String> v : r.values.entrySet()) {
                    int keep = keepDays.getOrDefault(v.getKey(), fallback);
                    if (keep <= 0 || start + DAY > today - keep * DAY) k.values.put(v.getKey(), v.getValue());
                }
                if (!k.values.isEmpty()) kept.add(k);
            }
            if (kept.isEmpty()) {
                rm(file(RAW, day));
                rolled.remove(day);
                // Its summaries stay: they are the record of that day now.
            } else {
                replace(RAW, day, encodeRows(kept));
            }
        }
        // Summaries are kept thirteen months (design step 2): after that a bucket
        // is dropped whole, never thinned inside its span.
        long summaryCut = today - 395L * DAY;
        for (String tier : new String[]{SUM15, DAILY}) {
            long width = tier.equals(SUM15) ? QUARTER : DAY;
            for (String name : files(tier)) {
                List<Summary> all = readSummaries(tier, name), kept = new ArrayList<>();
                for (Summary s : all) if (s.b.start + width > summaryCut) kept.add(s);
                if (kept.size() == all.size()) continue;
                if (kept.isEmpty()) rm(file(tier, name));
                else replace(tier, name, encodeSummaries(kept));
            }
        }
        saveManifest();
    }

    // ---- reading -----------------------------------------------------------------------------

    private List<Row> visible(List<Row> rows) {
        List<Row> out = new ArrayList<>();
        for (Row r : rows) {
            Row k = copy(r);
            k.values.clear();
            for (Map.Entry<String, String> v : r.values.entrySet()) if (!hidden(v.getKey(), r.t, r.token)) k.values.put(v.getKey(), v.getValue());
            if (!k.values.isEmpty()) out.add(k);
        }
        return out;
    }

    /**
     * Raw rows in [from, to], oldest first. With more than [limit], the newest [limit] are the
     * ones returned. Only values of [streams] (null: all).
     */
    public synchronized List<Row> rows(Set<String> streams, long from, long to, int limit) throws IOException, GeneralSecurityException {
        need();
        List<Row> out = new ArrayList<>();
        List<String> days = files(RAW);
        Collections.reverse(days);
        for (String day : days) {
            long start = dayStart(day);
            if (start + DAY <= from || start > to) continue;
            List<Row> some = new ArrayList<>();
            for (Row r : visible(readRows(day))) {
                if (r.t < from || r.t > to) continue;
                if (streams != null) r.values.keySet().retainAll(streams);
                if (!r.values.isEmpty()) some.add(r);
            }
            some.sort((a, b) -> Long.compare(a.t, b.t));
            out.addAll(0, some);
            if (out.size() >= limit) break;
        }
        return out.size() > limit ? new ArrayList<>(out.subList(out.size() - limit, out.size())) : out;
    }

    /**
     * Each stream in periods of [bucketMs] from [from] to [to]. Raw rows are used for the days that
     * still have them; older days come from the 15-minute or daily summaries and are marked coarse.
     * A period with no reading for a stream is simply absent for that stream; other streams keep
     * theirs. Very long spans widen the period so there are never more than 5,000.
     */
    public synchronized Map<String, List<Bucket>> query(Set<String> streams, long from, long to, long bucketMs) throws IOException, GeneralSecurityException {
        return query(streams, from, to, bucketMs, false);
    }

    /** Exact exports omit older aggregates that straddle either requested boundary. */
    public synchronized Map<String, List<Bucket>> query(Set<String> streams, long from, long to, long bucketMs, boolean exact) throws IOException, GeneralSecurityException {
        return query(streams, from, to, bucketMs, exact, null);
    }

    /** Aligned chart slots can start before [from]; their input samples cannot. */
    public synchronized Map<String, List<Bucket>> query(
            Set<String> streams, long from, long to, long bucketMs, boolean exact, Long chartOrigin)
            throws IOException, GeneralSecurityException {
        need();
        boolean strict = exact || chartOrigin != null;
        if (strict && to <= from) return new HashMap<>();
        if (to < from) { long x = to; to = from; from = x; }
        bucketMs = Math.max(1000, bucketMs);
        final long origin = chartOrigin == null ? from : chartOrigin;
        if (chartOrigin != null && (origin > from || from - origin < 0 || from - origin >= bucketMs)) {
            throw new IllegalArgumentException("Chart slot is outside the requested sensor window");
        }
        while ((to - from) / bucketMs > MAX_BUCKETS) bucketMs *= 2;
        Map<String, TreeMap<Long, Bucket>> out = new HashMap<>();
        // Raw days. Which stream has raw values on which day decides where summaries fill in: a
        // stream thinned out of a day by its keep time is answered from its summaries there.
        Set<String> rawHas = new HashSet<>();
        List<Row> rows = new ArrayList<>();
        Map<String, Double> before = null;
        for (String day : files(RAW)) {
            long start = dayStart(day);
            if (start + DAY <= from || start > to) continue;
            if (before == null) before = lastCounters(Math.max(start, from));
            for (Row r : visible(readRows(day))) {
                rows.add(r);
                for (String k : r.values.keySet()) rawHas.add(k + "|" + day);
            }
        }
        final long stop = strict || to == Long.MAX_VALUE ? to : to + 1;
        merge(out, bucketRows(rows, from, stop, bucketMs, before == null ? new HashMap<>() : before, origin), origin, bucketMs, streams, false);
        // Where a stream has no raw rows for a day: its 15-minute summaries, and where those are
        // gone too, its daily summary.
        Set<String> quarterHas = new HashSet<>();
        for (String t : new String[]{SUM15, DAILY}) {
            long width = t.equals(SUM15) ? QUARTER : DAY;
            for (String name : files(t)) {
                for (Summary s : readSummaries(t, name)) {
                    if (s.b.start + width <= from || s.b.start > to) continue;
                    if (strict && (s.b.start < from || s.b.start + width > to)) continue;
                    String at = s.stream + "|" + day(s.b.start);
                    if (rawHas.contains(at)) continue;
                    if (t.equals(SUM15)) quarterHas.add(at);
                    else if (quarterHas.contains(at)) continue;
                    if (streams != null && !streams.contains(s.stream)) continue;
                    if (pending(s.stream, s.b.start, width)) continue;
                    s.b.coarse = true;
                    long slot = s.b.start < origin ? origin : origin + ((s.b.start - origin) / bucketMs) * bucketMs;
                    Bucket into = out.computeIfAbsent(s.stream, k -> new TreeMap<>()).computeIfAbsent(slot, k -> { Bucket b = new Bucket(); b.start = k; return b; });
                    s.b.firstT = s.b.start;
                    s.b.lastT = s.b.start + width - 1;
                    into.merge(s.b);
                }
            }
        }
        Map<String, List<Bucket>> result = new HashMap<>();
        for (Map.Entry<String, TreeMap<Long, Bucket>> e : out.entrySet()) result.put(e.getKey(), new ArrayList<>(e.getValue().values()));
        return result;
    }

    /** A delete whose files are not rewritten yet still hides the summaries it touches. */
    private boolean pending(String stream, long start, long width) {
        for (Deletion d : deletions) {
            if (!d.done && !d.undone && start <= d.to && start + width > d.from && (d.streams == null || d.streams.contains(stream))) return true;
        }
        for (Mark m : unapplied()) if (touches(m, stream, start, width)) return true;
        return false;
    }

    private void merge(Map<String, TreeMap<Long, Bucket>> out, Map<String, TreeMap<Long, Bucket>> in, long from, long bucketMs, Set<String> streams, boolean coarse) {
        for (Map.Entry<String, TreeMap<Long, Bucket>> e : in.entrySet()) {
            if (streams != null && !streams.contains(e.getKey())) continue;
            TreeMap<Long, Bucket> to = out.computeIfAbsent(e.getKey(), k -> new TreeMap<>());
            for (Map.Entry<Long, Bucket> b : e.getValue().entrySet()) {
                Bucket into = to.computeIfAbsent(b.getKey(), k -> { Bucket n = new Bucket(); n.start = k; return n; });
                into.merge(b.getValue());
            }
        }
    }

    /** Numeric values of rows in [from, to) put into periods. Counters also get their rise. */
    private Map<String, TreeMap<Long, Bucket>> bucketRows(List<Row> rows, long from, long to, long width, Map<String, Double> counterBefore) {
        return bucketRows(rows, from, to, width, counterBefore, from);
    }

    private Map<String, TreeMap<Long, Bucket>> bucketRows(List<Row> rows, long from, long to, long width,
                                                         Map<String, Double> counterBefore, long origin) {
        List<Row> sorted = new ArrayList<>(rows);
        sorted.sort((a, b) -> Long.compare(a.t, b.t));
        Map<String, TreeMap<Long, Bucket>> out = new HashMap<>();
        Map<String, Double> lastCounter = new HashMap<>(counterBefore);
        Map<String, Integer> lastBoot = new HashMap<>();
        for (Row r : sorted) {
            for (Map.Entry<String, String> v : r.values.entrySet()) {
                Double x = parse(v.getValue());
                if (x == null) continue;
                String s = v.getKey();
                boolean counter = kinds.counters.contains(s);
                double rise = 0;
                if (counter) {
                    Double was = lastCounter.get(s);
                    Integer boot = lastBoot.get(s);
                    // A restart begins the counter again: what it shows since then is the rise.
                    if (was != null) rise = (x >= was && (boot == null || r.boot == 0 || boot == r.boot)) ? x - was : x;
                    lastCounter.put(s, x);
                    lastBoot.put(s, r.boot);
                }
                if (r.t < from || r.t >= to) continue;
                long slot = origin + ((r.t - origin) / width) * width;
                Bucket b = out.computeIfAbsent(s, k -> new TreeMap<>()).computeIfAbsent(slot, k -> { Bucket n = new Bucket(); n.start = k; return n; });
                b.add(r.t, x);
                b.inc += rise;
            }
        }
        return out;
    }

    /** How much is stored, per tier, in bytes. */
    public synchronized Map<String, Long> sizes() {
        Map<String, Long> out = new HashMap<>();
        for (String tier : new String[]{RAW, SUM15, DAILY, HOLD}) {
            long n = 0;
            File[] fs = new File(dir, tier).listFiles();
            if (fs != null) for (File f : fs) n += f.length();
            out.put(tier, n);
        }
        return out;
    }

    public synchronized List<String> rawDays() { return files(RAW); }

    // ---- small sealed things kept beside the record (named places, calibration) --------------

    public synchronized void putBlob(String name, byte[] bytes) throws IOException, GeneralSecurityException {
        need();
        if (bytes == null) rm(file("blob", name));
        else replace("blob", name, bytes);
    }

    public synchronized byte[] getBlob(String name) throws IOException {
        if (data == null || stale) return null;
        List<byte[]> c = readChunks("blob", name, null);
        return c.isEmpty() ? null : c.get(0);
    }

    // ---- bringing rows in once (the earlier record's files) ---------------------------------

    /** Writes the rows that are not there yet; running it again after a crash doubles nothing. */
    public synchronized int appendNew(List<Row> rows) throws IOException, GeneralSecurityException {
        need();
        List<Row> missing = new ArrayList<>();
        Map<String, Set<String>> have = new HashMap<>();
        for (Row r : rows) {
            String d = day(r.t);
            if (!have.containsKey(d)) {
                Set<String> set = new HashSet<>();
                for (Row x : readRows(d)) for (Map.Entry<String, String> v : x.values.entrySet()) set.add(x.t + "|" + v.getKey() + "|" + v.getValue());
                have.put(d, set);
            }
            Row k = copy(r);
            k.values.clear();
            for (Map.Entry<String, String> v : r.values.entrySet()) if (!have.get(d).contains(r.t + "|" + v.getKey() + "|" + v.getValue())) k.values.put(v.getKey(), v.getValue());
            if (!k.values.isEmpty()) missing.add(k);
        }
        return missing.isEmpty() ? 0 : append(missing);
    }

    /** True when every value of every row is in the store as written. */
    public synchronized boolean holds(List<Row> rows) throws IOException, GeneralSecurityException {
        need();
        Map<String, Set<String>> have = new HashMap<>();
        for (Row r : rows) {
            String d = day(r.t);
            if (!have.containsKey(d)) {
                Set<String> set = new HashSet<>();
                for (Row x : visible(readRows(d))) for (Map.Entry<String, String> v : x.values.entrySet()) set.add(x.t + "|" + v.getKey() + "|" + v.getValue());
                have.put(d, set);
            }
            for (Map.Entry<String, String> v : r.values.entrySet()) {
                // A value a delete covers is rightly absent; it is not asked for.
                if (hidden(v.getKey(), r.t, r.token)) continue;
                if (!have.get(d).contains(r.t + "|" + v.getKey() + "|" + v.getValue())) return false;
            }
        }
        return true;
    }

    // ---- moving to another copy of Haley ----------------------------------------------------

    /**
     * Everything the owner can still see, as plain bytes by name, for the move's own sealed
     * archive: raw rows, summaries, small things, and the delete markers. Held deleted rows are
     * never included.
     */
    public synchronized Map<String, byte[]> exportPlain() throws IOException, GeneralSecurityException {
        need();
        Map<String, byte[]> out = new TreeMap<>();
        StringBuilder head = new StringBuilder();
        head.append("id\t").append(id).append('\n').append("gen\t").append(generation).append('\n');
        for (Deletion d : deletions) {
            if (d.undone) continue;
            head.append("del\t").append(d.generation).append('\t').append(d.from).append('\t').append(d.to).append('\t').append(d.at).append('\t')
                    .append(d.streams == null ? "*" : String.join(",", new TreeSet<>(d.streams))).append('\n');
        }
        for (String day : rolled) head.append("rolled\t").append(day).append('\n');
        for (Mark m : marks.values()) if (!m.undone) head.append(m.line("mark")).append('\n');
        out.put("head", head.toString().getBytes(StandardCharsets.UTF_8));
        for (String day : files(RAW)) {
            List<Row> rows = visible(readRows(day));
            if (!rows.isEmpty()) out.put(RAW + "/" + day, encodeRows(rows));
        }
        for (String tier : new String[]{SUM15, DAILY}) {
            long width = tier.equals(SUM15) ? QUARTER : DAY;
            for (String name : files(tier)) {
                List<Summary> kept = new ArrayList<>();
                for (Summary x : readSummaries(tier, name)) if (!pending(x.stream, x.b.start, width)) kept.add(x);
                if (!kept.isEmpty()) out.put(tier + "/" + name, encodeSummaries(kept));
            }
        }
        for (String name : files("blob")) out.put("blob/" + name, getBlob(name));
        return out;
    }

    /** Last selective Forget cutoff per exact source, including one carried by a Move. */
    /** Invalidate derived summaries made before a still-effective deletion.
     * The summary describes a whole window, so even a partial range deletion
     * can invalidate it without erasing any other sensor's readings. */
    public synchronized Map<String, Long> sensorFindingCutoffs() {
        Map<String, Long> out = new HashMap<>();
        for (Map<String, Mark> book : java.util.Arrays.asList(marks, carried)) {
            for (Mark m : book.values()) {
                if (m.undone) continue;
                if (m.streams == null) out.merge("*", m.at, Math::max);
                else for (String key : m.streams) out.merge(key, m.at, Math::max);
            }
        }
        return out;
    }

    /** The id and generation in an exported head, to compare with the anchor before bringing it in. */
    public static String[] headOf(byte[] head) {
        String id = null, gen = "0";
        for (String line : new String(head, StandardCharsets.UTF_8).split("\n")) {
            if (line.startsWith("id\t")) id = line.substring(3);
            else if (line.startsWith("gen\t")) gen = line.substring(4);
        }
        return new String[]{id, gen};
    }

    /**
     * Builds a store in an empty folder from an export, sealed with this copy's own key. It keeps
     * the export's id and generation, so an older copy brought back later is still noticed.
     * Nothing in it is switched on or started by this.
     */
    public synchronized void importPlain(Map<String, byte[]> parts) throws IOException, GeneralSecurityException {
        if (data != null || new File(dir, "store.key").isFile()) throw new IOException("the folder already holds a store");
        byte[] head = parts.get("head");
        if (head == null) throw new IOException("no head");
        String[] h = headOf(head);
        if (h[0] == null || !h[0].matches("[0-9a-f]{16}")) throw new IOException("bad head");
        bornAs = h[0];
        bornAt = Long.parseLong(h[1]);
        // Built beside the store in use: the phone's anchor and its deletes are read, never changed, until this one is opened in its place.
        staged = true;
        open();
        applied.clear();
        for (String line : new String(head, StandardCharsets.UTF_8).split("\n")) {
            String[] p = line.split("\t");
            if (p[0].equals("del") && p.length == 6) {
                Deletion d = new Deletion();
                d.generation = Long.parseLong(p[1]);
                d.from = Long.parseLong(p[2]);
                d.to = Long.parseLong(p[3]);
                d.at = Long.parseLong(p[4]);
                d.streams = p[5].equals("*") ? null : new HashSet<>(java.util.Arrays.asList(p[5].split(",")));
                d.done = true;
                deletions.add(d);
                if (d.streams == null) gateAll = Math.max(gateAll, d.generation);
                else for (String s : d.streams) gates.merge(s, d.generation, Math::max);
            } else if (p[0].equals("rolled") && p.length == 2) {
                rolled.add(p[1]);
            } else if (p[0].equals("mark") && p.length == 7) {
                Mark m = Mark.parse(p);
                if (!m.undone) carried.put(m.key, m);
            }
        }
        for (Map.Entry<String, byte[]> e : parts.entrySet()) {
            int slash = e.getKey().indexOf('/');
            if (slash < 0) continue;
            String tier = e.getKey().substring(0, slash), name = e.getKey().substring(slash + 1);
            if (!name.matches("[A-Za-z0-9_.-]{1,64}") || !(tier.equals(RAW) || tier.equals(SUM15) || tier.equals(DAILY) || tier.equals("blob"))) continue;
            replace(tier, name, e.getValue());
        }
        for (Deletion d : deletions) { Mark m = mark(d); carried.put(m.key, m); }
        // Whatever arrived that this phone or the sender had deleted is removed before anything can read it.
        applyMarks();
        saveManifest();
        // This object built it; it is read only by opening it afresh where it will be used.
        data = null;
    }

    // ---- chunks ------------------------------------------------------------------------------

    private File file(String tier, String name) { return new File(new File(dir, tier), name + ".chk"); }

    private List<String> files(String tier) {
        List<String> out = new ArrayList<>();
        File[] fs = new File(dir, tier).listFiles((d, n) -> n.endsWith(".chk"));
        if (fs != null) for (File f : fs) out.add(f.getName().substring(0, f.getName().length() - 4));
        Collections.sort(out);
        return out;
    }

    private byte[] aad(String tier, String name, int seq) {
        return (id + "|" + FORMAT + "|" + tier + "|" + name + "|" + seq).getBytes(StandardCharsets.UTF_8);
    }

    /** The whole chunks of a file, in order. A torn or foreign tail ends the list; its offset is in [validEnd]. */
    private List<byte[]> readChunks(String tier, String name, long[] validEnd) throws IOException {
        List<byte[]> out = new ArrayList<>();
        File f = file(tier, name);
        if (validEnd != null) validEnd[0] = 0;
        if (!f.isFile()) return out;
        long at = 0, size = f.length();
        try (DataInputStream in = new DataInputStream(new java.io.BufferedInputStream(new FileInputStream(f)))) {
            while (at + 4 <= size) {
                int len = in.readInt();
                if (len <= 0 || at + 4 + len > size) break;
                byte[] sealed = new byte[len];
                in.readFully(sealed);
                byte[] plain;
                try {
                    plain = inflate(data.open(sealed, aad(tier, name, out.size())));
                } catch (GeneralSecurityException | DataFormatException bad) {
                    break;
                }
                out.add(plain);
                at += 4 + len;
                if (validEnd != null) validEnd[0] = at;
            }
        } catch (EOFException torn) {
            // The tail was cut off: what was read whole stands.
        }
        return out;
    }

    private void appendChunk(String tier, String name, byte[] plain) throws IOException, GeneralSecurityException {
        File f = file(tier, name);
        mk(f.getParentFile());
        long[] end = new long[1];
        int seq = readChunks(tier, name, end).size();
        byte[] sealed = data.seal(deflate(plain), aad(tier, name, seq));
        try (RandomAccessFile out = new RandomAccessFile(f, "rw")) {
            out.setLength(end[0]); // a torn tail goes
            out.seek(end[0]);
            out.writeInt(sealed.length);
            out.write(sealed);
            out.getFD().sync();
        }
    }

    /** Replaces a file with one chunk, all or nothing. */
    private void replace(String tier, String name, byte[] plain) throws IOException, GeneralSecurityException {
        File f = file(tier, name);
        mk(f.getParentFile());
        byte[] sealed = data.seal(deflate(plain), aad(tier, name, 0));
        ByteArrayOutputStream out = new ByteArrayOutputStream(sealed.length + 4);
        out.write(new byte[]{(byte) (sealed.length >>> 24), (byte) (sealed.length >>> 16), (byte) (sealed.length >>> 8), (byte) sealed.length});
        out.write(sealed);
        writeWhole(f, out.toByteArray());
    }

    private static void writeWhole(File f, byte[] bytes) throws IOException {
        File tmp = new File(f.getParentFile(), f.getName() + ".tmp");
        try (RandomAccessFile out = new RandomAccessFile(tmp, "rw")) {
            out.setLength(0);
            out.write(bytes);
            out.getFD().sync();
        }
        try {
            Files.move(tmp.toPath(), f.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
        } catch (java.nio.file.AtomicMoveNotSupportedException e) {
            Files.move(tmp.toPath(), f.toPath(), StandardCopyOption.REPLACE_EXISTING);
        }
    }

    private List<Row> readRows(String day) throws IOException { return decodeRows(readChunks(RAW, day, null)); }

    private List<Row> readHold(long deletion) throws IOException { return decodeRows(readChunks(HOLD, "" + deletion, null)); }

    private List<Summary> readSummaries(String tier, String name) throws IOException {
        List<Summary> out = new ArrayList<>();
        for (byte[] chunk : readChunks(tier, name, null)) {
            for (String line : new String(chunk, StandardCharsets.UTF_8).split("\n")) {
                String[] p = line.split("\t");
                if (p.length < 11) continue;
                Summary s = new Summary();
                s.b = new Bucket();
                s.b.start = Long.parseLong(p[0]);
                s.stream = p[1];
                s.b.n = Integer.parseInt(p[2]);
                s.b.min = Double.parseDouble(p[3]);
                s.b.max = Double.parseDouble(p[4]);
                s.b.sum = Double.parseDouble(p[5]);
                s.b.first = Double.parseDouble(p[6]);
                s.b.last = Double.parseDouble(p[7]);
                s.b.inc = Double.parseDouble(p[8]);
                s.b.sin = Double.parseDouble(p[9]);
                s.b.cos = Double.parseDouble(p[10]);
                out.add(s);
            }
        }
        return out;
    }

    private static byte[] encodeSummaries(List<Summary> list) {
        StringBuilder s = new StringBuilder();
        for (Summary x : list) {
            Bucket b = x.b;
            s.append(b.start).append('\t').append(x.stream).append('\t').append(b.n).append('\t').append(b.min).append('\t').append(b.max).append('\t')
                    .append(b.sum).append('\t').append(b.first).append('\t').append(b.last).append('\t').append(b.inc).append('\t').append(b.sin).append('\t').append(b.cos).append('\n');
        }
        return s.toString().getBytes(StandardCharsets.UTF_8);
    }

    // ---- rows as text --------------------------------------------------------------------------

    private static byte[] encodeRows(List<Row> rows) {
        StringBuilder s = new StringBuilder();
        for (Row r : rows) {
            s.append(r.t).append('\t').append(r.elapsed).append('\t').append(r.boot).append('\t').append(r.token);
            for (Map.Entry<String, String> v : r.values.entrySet()) s.append('\t').append(esc(v.getKey())).append('=').append(esc(v.getValue()));
            s.append('\n');
        }
        return s.toString().getBytes(StandardCharsets.UTF_8);
    }

    private static List<Row> decodeRows(List<byte[]> chunks) {
        List<Row> out = new ArrayList<>();
        for (byte[] chunk : chunks) {
            for (String line : new String(chunk, StandardCharsets.UTF_8).split("\n")) {
                String[] p = line.split("\t");
                if (p.length < 5) continue;
                try {
                    Row r = new Row(Long.parseLong(p[0]), Long.parseLong(p[3]));
                    r.elapsed = Long.parseLong(p[1]);
                    r.boot = Integer.parseInt(p[2]);
                    for (int i = 4; i < p.length; i++) {
                        int eq = p[i].indexOf('=');
                        if (eq > 0) r.values.put(unesc(p[i].substring(0, eq)), unesc(p[i].substring(eq + 1)));
                    }
                    out.add(r);
                } catch (NumberFormatException skip) {
                    // A line that does not read is left out.
                }
            }
        }
        return out;
    }

    private static String esc(String s) {
        if (s.indexOf('%') < 0 && s.indexOf('\t') < 0 && s.indexOf('\n') < 0 && s.indexOf('=') < 0 && s.indexOf('\r') < 0) return s;
        return s.replace("%", "%25").replace("\t", "%09").replace("\n", "%0A").replace("\r", "%0D").replace("=", "%3D");
    }

    private static String unesc(String s) {
        if (s.indexOf('%') < 0) return s;
        return s.replace("%3D", "=").replace("%0D", "\r").replace("%0A", "\n").replace("%09", "\t").replace("%25", "%");
    }

    static String num(double v) {
        if (v == Math.rint(v) && Math.abs(v) < 1e15) return Long.toString((long) v);
        return Double.toString(v);
    }

    static Double parse(String s) {
        if (s == null || s.isEmpty()) return null;
        char c = s.charAt(0);
        if (!(c == '-' || c == '.' || (c >= '0' && c <= '9'))) return null;
        try {
            double v = Double.parseDouble(s);
            return Double.isNaN(v) || Double.isInfinite(v) ? null : v;
        } catch (NumberFormatException e) {
            return null;
        }
    }

    private static Row copy(Row r) {
        Row k = new Row(r.t, r.token);
        k.elapsed = r.elapsed;
        k.boot = r.boot;
        k.values.putAll(r.values);
        return k;
    }

    // ---- days, in UTC so a clock change or summer time never splits or doubles one -------------

    static String day(long t) {
        SimpleDateFormat f = new SimpleDateFormat("yyyy-MM-dd", Locale.US);
        f.setTimeZone(TimeZone.getTimeZone("UTC"));
        return f.format(new Date(t));
    }

    static long dayStart(String day) {
        try {
            SimpleDateFormat f = new SimpleDateFormat("yyyy-MM-dd", Locale.US);
            f.setTimeZone(TimeZone.getTimeZone("UTC"));
            return f.parse(day).getTime();
        } catch (java.text.ParseException e) {
            return 0;
        }
    }

    // ---- small things --------------------------------------------------------------------------

    private static byte[] deflate(byte[] plain) {
        Deflater d = new Deflater(Deflater.BEST_SPEED);
        d.setInput(plain);
        d.finish();
        ByteArrayOutputStream out = new ByteArrayOutputStream(plain.length / 2 + 16);
        byte[] buf = new byte[8192];
        while (!d.finished()) out.write(buf, 0, d.deflate(buf));
        d.end();
        return out.toByteArray();
    }

    private static byte[] inflate(byte[] packed) throws DataFormatException {
        Inflater i = new Inflater();
        i.setInput(packed);
        ByteArrayOutputStream out = new ByteArrayOutputStream(packed.length * 3 + 16);
        byte[] buf = new byte[8192];
        while (!i.finished()) {
            int n = i.inflate(buf);
            if (n == 0 && (i.needsInput() || i.needsDictionary())) throw new DataFormatException("cut short");
            out.write(buf, 0, n);
        }
        i.end();
        return out.toByteArray();
    }

    private static void mk(File d) throws IOException {
        if (!d.isDirectory() && !d.mkdirs() && !d.isDirectory()) throw new IOException("cannot make " + d);
    }

    private static void rm(File f) {
        //noinspection ResultOfMethodCallIgnored
        f.delete();
    }

    private static void wipe(File d) {
        File[] fs = d.listFiles();
        if (fs != null) for (File f : fs) { if (f.isDirectory()) wipe(f); rm(f); }
    }

    private void crash(String stage) {
        if (stage.equals(crashStage)) {
            crashStage = null;
            throw new IllegalStateException("crash at " + stage);
        }
    }
}
