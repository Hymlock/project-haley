package com.local.haley.agent;

import com.local.haley.agent.memory.SealedMemoryStore;

import java.io.File;
import java.io.RandomAccessFile;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

import javax.crypto.KeyGenerator;

/**
 * Host check of the sensor record's store, on the production class with made-up readings
 * (javac, no device): round trip, torn chunk, moved chunk, summaries, keep times, long spans keep
 * the newest, gaps stay per stream, stop and delete beat late writers, crashes in the middle of a
 * delete, one-shot undo, forget defeating undo, and an older copy put back.
 */
public final class HaleySensorStoreTest {
    static int fails = 0, checks = 0;
    static void check(boolean ok, String what) { checks++; if (!ok) { fails++; System.out.println("FAIL " + what); } }
    static void near(double got, double want, String what) { check(Math.abs(got - want) < 1e-6, what + ": got " + got + ", want " + want); }

    static final long D = HaleySensorStore.DAY, Q = HaleySensorStore.QUARTER;
    /** 2026-12-01 00:00 UTC. */
    static final long T0 = 1796083200000L;

    static final class Mem implements HaleySensorStore.Anchor {
        final Map<String, Long> v = new HashMap<>();
        public long get(String id) { return v.getOrDefault(id, 0L); }
        public void set(String id, long g) { v.put(id, g); }
    }

    static SealedMemoryStore.Aead wrap;
    static HaleySensorStore.Kinds kinds() {
        HaleySensorStore.Kinds k = new HaleySensorStore.Kinds();
        k.counters.add("steps_total");
        k.directions.add("heading_deg");
        return k;
    }

    static File fresh(String name) throws Exception {
        File d = Files.createTempDirectory("haley-sensor-" + name).toFile();
        return d;
    }

    static HaleySensorStore open(File dir, Mem anchor) throws Exception {
        HaleySensorStore s = new HaleySensorStore(dir, wrap, anchor, kinds());
        s.open();
        return s;
    }

    static HaleySensorStore.Row row(HaleySensorStore s, long t) { return new HaleySensorStore.Row(t, s.token()); }
    static Set<String> set(String... a) { return new HashSet<>(Arrays.asList(a)); }
    static int count(Map<String, List<HaleySensorStore.Bucket>> q, String stream) {
        int n = 0;
        if (q.get(stream) != null) for (HaleySensorStore.Bucket b : q.get(stream)) n += b.n;
        return n;
    }

    public static void main(String[] a) throws Exception {
        KeyGenerator g = KeyGenerator.getInstance("AES");
        g.init(256);
        wrap = new SealedMemoryStore.JcaAesGcm(g.generateKey());
        check(HaleySensorStore.dayStart("2026-12-01") == T0, "T0 is the first of December");

        roundTrip();
        tornAndMoved();
        summariesAndKeep();
        exactRetentionCutoffs();
        exactExportRanges();
        alignedChartRanges();
        newestAndGaps();
        stopWins();
        deleteWins();
        crashInDelete();
        undoOnce();
        forgetDefeatsUndo();
        findingsRespectDeletion();
        olderCopy();
        wrongKey();
        thinnedSummaryKept();
        broughtInOnce();
        moved();
        forgottenStaysForgotten();
        delayedReadings();
        stepEraseOrigin();
        failedStepOriginKeepsErase();
        failedWholeEraseKeepsOldLedgerAndRows();
        rejectedSelectiveErasePreservesHistory();
        selectiveRestartAndForget();

        System.out.println(fails == 0 ? "PASS " + checks + " checks" : fails + " FAILED of " + checks);
        if (fails != 0) System.exit(1);
    }

    static void roundTrip() throws Exception {
        File dir = fresh("round");
        Mem m = new Mem();
        HaleySensorStore s = open(dir, m);
        List<HaleySensorStore.Row> rows = new ArrayList<>();
        rows.add(row(s, T0 + 1000).put("light_lux", 120.5).put("wifi_fp", "[\"ab12:-60\",\"x=y\ttab\"]"));
        rows.add(row(s, T0 + D + 5).put("light_lux", 7));
        check(s.append(rows) == 3, "three values written");
        HaleySensorStore again = open(dir, m);
        List<HaleySensorStore.Row> got = again.rows(null, T0, T0 + 2 * D, 100);
        check(got.size() == 2, "two rows back after reopening");
        check("[\"ab12:-60\",\"x=y\ttab\"]".equals(got.get(0).values.get("wifi_fp")), "text with tab and equals survives");
        near(got.get(0).number("light_lux"), 120.5, "number back");
        check(again.rawDays().size() == 2, "one file per UTC day");
        // Nothing readable on disk.
        for (File f : new File(dir, "raw").listFiles()) check(!new String(Files.readAllBytes(f.toPath()), "ISO-8859-1").contains("light_lux"), "sealed on disk");
        check(!new String(Files.readAllBytes(new File(dir, "manifest").toPath()), "ISO-8859-1").contains("gen="), "manifest sealed");
    }

    static void tornAndMoved() throws Exception {
        File dir = fresh("torn");
        Mem m = new Mem();
        HaleySensorStore s = open(dir, m);
        s.append(List.of(row(s, T0 + 1).put("a", 1)));
        s.append(List.of(row(s, T0 + 2).put("a", 2)));
        File day = new File(dir, "raw/2026-12-01.chk");
        long whole = day.length();
        try (RandomAccessFile f = new RandomAccessFile(day, "rw")) { f.setLength(whole - 7); }
        check(s.rows(null, T0, T0 + D, 10).size() == 1, "a torn last chunk loses only itself");
        s.append(List.of(row(s, T0 + 3).put("a", 3)));
        List<HaleySensorStore.Row> got = s.rows(null, T0, T0 + D, 10);
        check(got.size() == 2 && got.get(1).number("a") == 3, "writing goes on after the torn tail");
        // A chunk copied into another day's file does not open there.
        s.append(List.of(row(s, T0 + D + 1).put("a", 9)));
        Files.copy(day.toPath(), new File(dir, "raw/2026-12-02.chk").toPath(), java.nio.file.StandardCopyOption.REPLACE_EXISTING);
        check(s.rows(null, T0 + D, T0 + 2 * D, 10).isEmpty(), "a chunk moved to another file is refused");
    }

    static void exactExportRanges() throws Exception {
        HaleySensorStore s = open(fresh("exact-export"), new Mem());
        s.append(Arrays.asList(
            row(s, T0 + 1).put("light_lux", 9),
            row(s, T0 + Q).put("light_lux", 5).put("battery_c", 77),
            row(s, T0 + 2 * Q).put("light_lux", 3)));
        Map<String, List<HaleySensorStore.Bucket>> raw =
                s.query(set("light_lux"), T0 + Q, T0 + 2 * Q, Q, true);
        check(raw.keySet().equals(set("light_lux")), "exact export does not include another sensor");
        check(count(raw, "light_lux") == 1, "exact export starts inclusive and ends exclusive");
        near(raw.get("light_lux").get(0).mean(), 5, "exact export keeps the in-range reading");
        Map<String, Integer> keep = new HashMap<>();
        keep.put("light_lux", 1);
        s.upkeep(T0 + 4 * D, keep);
        check(s.rows(set("light_lux"), T0, T0 + D, 10).isEmpty(), "export fixture uses older summaries");
        Map<String, List<HaleySensorStore.Bucket>> older =
                s.query(set("light_lux"), T0 + 2, T0 + 2 * Q + 1, Q, true);
        check(count(older, "light_lux") == 1, "exact export omits summaries straddling either boundary");
        near(older.get("light_lux").get(0).mean(), 5, "fully contained archived summary is still exported");
    }

    static void alignedChartRanges() throws Exception {
        HaleySensorStore s = open(fresh("aligned-chart"), new Mem());
        final long start = T0 + 120_000L, end = T0 + 2 * Q + 120_000L;
        s.append(List.of(
            row(s, start - 1).put("light_lux", 999),
            row(s, start).put("light_lux", 20).put("battery_c", 22),
            row(s, T0 + Q + 1).put("light_lux", 10),
            row(s, end).put("light_lux", 4000).put("battery_c", 44)));
        check(count(s.query(set("light_lux"), T0, end, Q), "light_lux") == 4,
                "legacy widened query includes both outside fixture readings");
        Map<String, List<HaleySensorStore.Bucket>> raw =
                s.query(set("light_lux", "battery_c"), start, end, Q, false, T0);
        check(count(raw, "light_lux") == 2, "chart ignores samples outside the exact window");
        check(count(raw, "battery_c") == 1, "chart clips each stream independently");
        check(raw.get("light_lux").get(0).start == T0, "first partial chart bucket keeps aligned label");
        check(raw.get("light_lux").get(1).start == T0 + Q, "second chart bucket keeps aligned label");
        near(raw.get("light_lux").get(0).mean(), 20, "first chart bucket excludes earlier brightness");
        near(raw.get("light_lux").get(1).mean(), 10, "second chart bucket keeps real brightness");
        s.upkeep(T0 + 4 * D, Map.of("light_lux", 1, "battery_c", 1));
        Map<String, List<HaleySensorStore.Bucket>> archived =
                s.query(set("light_lux", "battery_c"), start, end, Q, false, T0);
        check(count(archived, "light_lux") == 1, "chart leaves incomplete archived slots empty");
        check(count(archived, "battery_c") == 0, "no whole archived slot for the other stream");
        check(archived.get("light_lux").get(0).coarse, "older whole bucket is still labeled coarse");
        near(archived.get("light_lux").get(0).mean(), 10, "whole archived chart bucket kept");
    }

    static void summariesAndKeep() throws Exception {
        File dir = fresh("sum");
        Mem m = new Mem();
        HaleySensorStore s = open(dir, m);
        List<HaleySensorStore.Row> rows = new ArrayList<>();
        // Day 1: light every 5 minutes rising 0..287; steps counter rising 10 a reading; heading swinging round north.
        for (int i = 0; i < 288; i++) {
            HaleySensorStore.Row r = row(s, T0 + i * 300_000L).put("light_lux", i).put("steps_total", 1000 + i * 10).put("heading_deg", i % 2 == 0 ? 359 : 1);
            r.boot = 1;
            rows.add(r);
        }
        // Day 2: the phone restarted, the counter began again.
        for (int i = 0; i < 4; i++) {
            HaleySensorStore.Row r = row(s, T0 + D + i * 300_000L).put("steps_total", 5 + i * 5);
            r.boot = 2;
            rows.add(r);
        }
        s.append(rows);
        Map<String, List<HaleySensorStore.Bucket>> raw = s.query(null, T0, T0 + D - 1, Q);
        check(raw.get("light_lux").size() == 96, "96 quarter hours from raw");
        near(raw.get("light_lux").get(0).mean(), 1, "first quarter mean 0,1,2");
        check(!raw.get("light_lux").get(0).coarse, "raw is not marked coarse");
        double steps = 0;
        for (HaleySensorStore.Bucket b : raw.get("steps_total")) steps += b.inc;
        near(steps, 2870, "steps rise over day 1");
        double north = raw.get("heading_deg").get(0).direction();
        check(north > 359 || north < 1, "heading 359, 1, 359 averages near north, not south: " + north);
        Map<String, List<HaleySensorStore.Bucket>> two = s.query(set("steps_total"), T0 + D, T0 + 2 * D - 1, D);
        near(two.get("steps_total").get(0).inc, 5 + 15, "after a restart the counter's own value is the rise");

        // Upkeep on day 4: both days summarised; light kept 1 day (gone from raw), steps kept for good.
        Map<String, Integer> keep = new HashMap<>();
        keep.put("*", 0);
        keep.put("light_lux", 1);
        keep.put("heading_deg", 1);
        s.upkeep(T0 + 3 * D + 1000, keep);
        check(s.rows(set("light_lux"), T0, T0 + D, 1000).isEmpty(), "light past its keep time is gone from raw");
        check(s.rows(set("steps_total"), T0, T0 + D - 1, 1000).size() == 288, "steps kept for good are still raw");
        Map<String, List<HaleySensorStore.Bucket>> old = s.query(null, T0, T0 + D - 1, 3_600_000L);
        check(old.get("light_lux").size() == 24 && old.get("light_lux").get(0).coarse, "a stream thinned out of a day is answered from its summaries");
        check(!old.get("steps_total").get(0).coarse, "while a stream still raw that day is answered from raw");
        // Remove the rest of day 1 from raw: the summaries answer.
        keep.put("*", 1);
        s.upkeep(T0 + 3 * D + 2000, keep);
        check(!s.rawDays().contains("2026-12-01"), "day 1 raw file gone");
        old = s.query(null, T0, T0 + D - 1, 3_600_000L);
        check(old.get("light_lux").size() == 24 && old.get("light_lux").get(0).coarse, "hourly from the 15-minute summaries, marked coarse");
        near(old.get("light_lux").get(0).mean(), 5.5, "summary mean of the first hour");
        near(old.get("light_lux").get(23).max, 287, "summary max");
        steps = 0;
        for (HaleySensorStore.Bucket b : old.get("steps_total")) steps += b.inc;
        near(steps, 2870, "steps rise kept in the summaries");
        Map<String, List<HaleySensorStore.Bucket>> daily = s.query(set("light_lux"), T0, T0 + D - 1, D);
        check(daily.get("light_lux").size() == 1 && daily.get("light_lux").get(0).n == 288, "daily summary has the whole day");
        HaleySensorStore again = open(dir, m);
        check(again.query(set("light_lux"), T0, T0 + D - 1, D).get("light_lux").get(0).n == 288, "summaries survive reopening");
        // Summaries are kept thirteen months: an upkeep past that drops them whole.
        again.upkeep(T0 + 500 * D, Map.of("*", 0));
        check(again.query(set("light_lux"), T0, T0 + D - 1, D).getOrDefault("light_lux", List.of()).isEmpty(),
                "summaries older than thirteen months are gone");
    }

    static void exactRetentionCutoffs() throws Exception {
        File dir = fresh("retention-cutoff");
        Mem anchor = new Mem();
        try {
            HaleySensorStore s = open(dir, anchor);
            long firstOfNextDay = T0 + D;
            s.append(List.of(row(s, T0 + Q).put("light_lux", 25).put("lat", 10).put("lon", 20)
                    .put("wifi_fp", "fixture-wifi").put("ble_fp", "fixture-ble")));
            Map<String, Integer> keep = Map.of("*", 90, "lat", 14, "lon", 14, "wifi_fp", 14, "ble_fp", 14);
            Set<String> sensitive = set("lat", "lon", "wifi_fp", "ble_fp");
            long shortCut = firstOfNextDay + 14 * D;
            s.upkeep(shortCut - 1, keep);
            for (String k : sensitive) {
                check(s.rows(set(k), T0, firstOfNextDay - 1, 10).size() == 1, k + " kept immediately before its UTC raw cutoff");
            }
            s.upkeep(shortCut, keep);
            s = open(dir, anchor);
            for (String k : sensitive) {
                check(s.rows(set(k), T0, firstOfNextDay - 1, 10).isEmpty(), k + " gone at its exact UTC raw cutoff after reopen");
            }
            check(s.rows(set("light_lux"), T0, firstOfNextDay - 1, 10).size() == 1,
                    "short raw retention leaves unrelated normal streams intact");
            long normalCut = firstOfNextDay + 90 * D;
            s.upkeep(normalCut - 1, keep);
            check(s.rows(set("light_lux"), T0, firstOfNextDay - 1, 10).size() == 1, "90-day raw data is kept just before UTC cutoff");
            s.upkeep(normalCut, keep);
            check(s.rows(set("light_lux"), T0, firstOfNextDay - 1, 10).isEmpty(), "90-day raw data is gone at UTC cutoff");
            long summaryCut = firstOfNextDay + 395 * D;
            s.upkeep(summaryCut - 1, keep);
            check(count(s.query(set("light_lux"), T0, firstOfNextDay - 1, Q), "light_lux") == 1, "quarter summary survives just before UTC cutoff");
            check(count(s.query(set("light_lux"), T0, firstOfNextDay - 1, D), "light_lux") == 1, "daily summary survives just before UTC cutoff");
            s.upkeep(summaryCut, keep);
            s = open(dir, anchor);
            check(count(s.query(set("light_lux"), T0, firstOfNextDay - 1, Q), "light_lux") == 0, "quarter summary expires at UTC cutoff after reopen");
            check(count(s.query(set("light_lux"), T0, firstOfNextDay - 1, D), "light_lux") == 0, "daily summary expires at UTC cutoff after reopen");
        } finally { wipe(dir); }
    }


    static void newestAndGaps() throws Exception {
        File dir = fresh("new");
        Mem m = new Mem();
        HaleySensorStore s = open(dir, m);
        List<HaleySensorStore.Row> rows = new ArrayList<>();
        for (int d = 0; d < 40; d++) for (int i = 0; i < 96; i++) {
            HaleySensorStore.Row r = row(s, T0 + d * D + i * Q).put("battery_pct", 50);
            if (i % 2 == 0) r.put("light_lux", 10); // light only every other round
            rows.add(r);
        }
        s.append(rows);
        List<HaleySensorStore.Row> last = s.rows(null, T0, T0 + 40 * D, 500);
        check(last.size() == 500 && last.get(499).t == T0 + 39 * D + 95 * Q, "a long span keeps the newest rows");
        check(last.get(0).t < last.get(499).t, "oldest first");
        Map<String, List<HaleySensorStore.Bucket>> q = s.query(set("battery_pct", "light_lux"), T0, T0 + D - 1, Q);
        check(q.get("battery_pct").size() == 96 && q.get("light_lux").size() == 48, "a gap in one stream leaves the other whole");
        Map<String, List<HaleySensorStore.Bucket>> wide = s.query(set("battery_pct"), T0, T0 + 40 * D, 1000);
        check(wide.get("battery_pct").size() <= 5001 && count(wide, "battery_pct") == 3840, "a huge request widens its periods and loses nothing");
    }

    static void stopWins() throws Exception {
        File dir = fresh("stop");
        Mem m = new Mem();
        HaleySensorStore s = open(dir, m);
        long before = s.token();
        HaleySensorStore.Row late = new HaleySensorStore.Row(T0 + 10, before).put("lat", 1.5).put("light_lux", 3);
        s.close(set("lat"));
        check(s.append(List.of(late)) == 1, "a value read before its stream was switched off is refused; the rest is written");
        check(s.rows(set("lat"), T0, T0 + D, 10).isEmpty(), "nothing of the closed stream");
        check(s.append(List.of(row(s, T0 + 20).put("lat", 2))) == 1, "after switching on again a fresh reading is taken");
        s.close(null);
        check(s.append(List.of(new HaleySensorStore.Row(T0 + 30, before).put("light_lux", 4))) == 0, "pause closes every stream to older writers");
    }

    static void deleteWins() throws Exception {
        File dir = fresh("del");
        Mem m = new Mem();
        HaleySensorStore s = open(dir, m);
        List<HaleySensorStore.Row> rows = new ArrayList<>();
        for (int d = 0; d < 3; d++) for (int i = 0; i < 96; i++) rows.add(row(s, T0 + d * D + i * Q).put("lat", 40 + d).put("light_lux", i));
        s.append(rows);
        s.upkeep(T0 + 3 * D + 1, Map.of("*", 0));
        long old = s.token();
        // Delete location on day 2 only.
        s.delete(set("lat"), T0 + D, T0 + 2 * D - 1, false, T0 + 3 * D + 5);
        check(count(s.query(set("lat"), T0, T0 + 3 * D, Q), "lat") == 192, "the deleted day is gone, the others stay");
        check(count(s.query(set("light_lux"), T0, T0 + 3 * D, Q), "light_lux") == 288, "other streams untouched");
        check(s.rows(set("lat"), T0 + D, T0 + 2 * D - 1, 1000).isEmpty(), "no raw rows in the deleted range");
        // A writer that began before the delete, with data inside the range and outside it.
        HaleySensorStore.Row stale = new HaleySensorStore.Row(T0 + D + 60_000, old).put("lat", 99);
        HaleySensorStore.Row staleOutside = new HaleySensorStore.Row(T0 + 60_000, old).put("lat", 98);
        check(s.append(List.of(stale, staleOutside)) == 0, "a late batch from before the delete is refused for that stream");
        // A reading stamped inside the range and before the delete is refused whatever token it carries:
        // that is what a day file of the earlier record or an older copy would bring.
        check(s.append(List.of(row(s, T0 + D + 120_000).put("lat", 41))) == 0, "a reading from before the delete does not come back under a fresh token");
        // A delete whose range runs past now: what is read after it is the owner's new data.
        s.delete(set("lat"), T0 + 3 * D, T0 + 5 * D, false, T0 + 3 * D + 6);
        check(s.append(List.of(row(s, T0 + 3 * D + 120_000).put("lat", 41))) == 1, "a reading taken after the delete is kept");
        check(s.rows(set("lat"), T0 + 3 * D, T0 + 5 * D, 10).size() == 1, "only the fresh reading shows");
        // Summaries: remove raw, then delete a range that only summaries hold.
        s.upkeep(T0 + 10 * D, Map.of("*", 1));
        check(s.rawDays().isEmpty(), "all raw past keep time");
        int before = count(s.query(set("light_lux"), T0, T0 + D - 1, Q), "light_lux");
        check(before == 96, "day 1 light from summaries");
        s.delete(set("light_lux"), T0 + 20 * 60_000, T0 + 40 * 60_000, false, T0 + 10 * D);
        Map<String, List<HaleySensorStore.Bucket>> q = s.query(set("light_lux"), T0, T0 + D - 1, Q);
        check(count(q, "light_lux") == 94, "with no raw left, every summary period the delete touches is dropped whole");
        Map<String, List<HaleySensorStore.Bucket>> day = s.query(set("light_lux"), T0, T0 + D - 1, D);
        check(day.get("light_lux").size() == 1 && day.get("light_lux").get(0).n == 94 && day.get("light_lux").get(0).coarse, "the daily figure that held deleted readings is dropped; the day is answered from what is left");
        HaleySensorStore again = open(dir, m);
        check(count(again.query(set("lat"), T0 + D, T0 + 2 * D - 1, Q), "lat") == 0, "still deleted after reopening");
        check(again.append(List.of(new HaleySensorStore.Row(T0 + D + 5, old).put("lat", 7))) == 0, "the refusal survives a restart");
    }

    static void crashInDelete() throws Exception {
        for (String stage : new String[]{"delete-recorded", "delete-held", "delete-raw-rewritten"}) {
            File dir = fresh("crash");
            Mem m = new Mem();
            HaleySensorStore s = open(dir, m);
            List<HaleySensorStore.Row> rows = new ArrayList<>();
            for (int d = 0; d < 2; d++) for (int i = 0; i < 96; i++) rows.add(row(s, T0 + d * D + i * Q).put("lat", 1).put("light_lux", 2));
            s.append(rows);
            s.upkeep(T0 + 2 * D + 1, Map.of("*", 0));
            s.crashStage = stage;
            boolean crashed = false;
            try {
                s.delete(set("lat"), T0, T0 + 2 * D, true, T0 + 2 * D + 2);
            } catch (IllegalStateException e) {
                crashed = true;
            }
            check(crashed, "crash injected at " + stage);
            // The process dies; a new one opens the same files.
            HaleySensorStore again = open(dir, m);
            check(count(again.query(set("lat"), T0, T0 + 2 * D, Q), "lat") == 0, stage + ": nothing of the deleted stream in any period");
            check(again.rows(set("lat"), T0, T0 + 2 * D, 1000).isEmpty(), stage + ": nothing raw");
            check(count(again.query(set("light_lux"), T0, T0 + 2 * D, Q), "light_lux") == 192, stage + ": the other stream is whole");
            long del = again.deletions().get(0).generation;
            check(again.undo(del), stage + ": the held rows can still be put back once");
            check(again.rows(set("lat"), T0, T0 + 2 * D, 1000).size() == 192, stage + ": all 192 back, none doubled");
        }
    }

    static void undoOnce() throws Exception {
        File dir = fresh("undo");
        Mem m = new Mem();
        HaleySensorStore s = open(dir, m);
        List<HaleySensorStore.Row> rows = new ArrayList<>();
        for (int i = 0; i < 96; i++) rows.add(row(s, T0 + i * Q).put("light_lux", i).put("lat", 5));
        s.append(rows);
        long old = s.token();
        long del = s.delete(set("light_lux"), T0, T0 + D, true, T0 + D + 1);
        check(s.rows(set("light_lux"), T0, T0 + D, 1000).isEmpty(), "deleted");
        File hold = new File(dir, "hold/" + del + ".chk");
        check(hold.isFile() && !new String(Files.readAllBytes(hold.toPath()), "ISO-8859-1").contains("light_lux"), "held rows are sealed");
        check(s.undo(del), "undo works");
        check(s.rows(set("light_lux"), T0, T0 + D, 1000).size() == 96, "everything back");
        check(!s.undo(del), "undo works once only");
        check(!hold.exists(), "the hold is gone after undo");
        check(s.append(List.of(new HaleySensorStore.Row(T0 + 5, old).put("light_lux", 1))) == 0, "undo does not reopen the door to writers from before the delete");
        // Time runs out on a hold.
        long del2 = s.delete(set("lat"), T0, T0 + D, true, T0 + D + 2);
        check(s.expireHolds(T0 + D + 3) == 1 && !s.undo(del2), "after its time a hold is destroyed and undo is refused");
    }

    static void forgetDefeatsUndo() throws Exception {
        File dir = fresh("forget");
        Mem m = new Mem();
        HaleySensorStore s = open(dir, m);
        List<HaleySensorStore.Row> rows = new ArrayList<>();
        for (int i = 0; i < 96; i++) rows.add(row(s, T0 + i * Q).put("lat", 5).put("light_lux", 1));
        s.append(rows);
        long soft = s.delete(set("lat"), T0, T0 + D, true, T0 + D + 1);
        // Forget for good, everything, later.
        s.delete(null, 0, Long.MAX_VALUE, false, T0 + D + 2);
        check(!new File(dir, "hold/" + soft + ".chk").exists(), "forget destroys an earlier hold it touches");
        check(!s.undo(soft), "a stale undo after forget is refused");
        check(s.rows(null, 0, Long.MAX_VALUE, 1000).isEmpty() && s.rawDays().isEmpty(), "nothing left");
        // A delete of another stream does not disturb an unrelated hold.
        s.append(List.of(row(s, T0 + D + 10).put("lat", 1).put("light_lux", 2)));
        long a2 = s.delete(set("lat"), T0, T0 + 2 * D, true, T0 + D + 20);
        s.delete(set("light_lux"), T0, T0 + 2 * D, false, T0 + D + 30);
        check(s.undo(a2), "a delete of a different stream leaves the hold usable");
    }

    static void olderCopy() throws Exception {
        File dir = fresh("copy"), backup = fresh("copy-backup");
        Mem m = new Mem();
        HaleySensorStore s = open(dir, m);
        s.append(List.of(row(s, T0 + 1).put("lat", 5)));
        // Someone copies the whole store away, then the owner deletes.
        copyTree(dir, backup);
        s.delete(null, 0, Long.MAX_VALUE, false, T0 + 2);
        // The old copy is put back over the store.
        copyTree(backup, dir);
        HaleySensorStore back = new HaleySensorStore(dir, wrap, m, kinds());
        back.open();
        check(back.stale(), "an older copy of the whole store is noticed");
        boolean refused = false;
        try { back.rows(null, 0, Long.MAX_VALUE, 10); } catch (java.io.IOException e) { refused = true; }
        check(refused, "nothing is read from it");
        back.destroy();
        HaleySensorStore clean = open(dir, m);
        check(!clean.stale() && clean.rows(null, 0, Long.MAX_VALUE, 10).isEmpty(), "after destroying it a new, empty store opens");
    }

    static void wrongKey() throws Exception {
        File dir = fresh("key");
        Mem m = new Mem();
        HaleySensorStore s = open(dir, m);
        s.append(List.of(row(s, T0 + 1).put("lat", 5)));
        KeyGenerator g = KeyGenerator.getInstance("AES");
        g.init(256);
        HaleySensorStore other = new HaleySensorStore(dir, new SealedMemoryStore.JcaAesGcm(g.generateKey()), m, kinds());
        boolean refused = false;
        try { other.open(); } catch (java.security.GeneralSecurityException e) { refused = true; }
        check(refused, "another key cannot open the store");
    }

    static void thinnedSummaryKept() throws Exception {
        File dir = fresh("thin");
        Mem m = new Mem();
        HaleySensorStore s = open(dir, m);
        List<HaleySensorStore.Row> rows = new ArrayList<>();
        for (int i = 0; i < 96; i++) rows.add(row(s, T0 + i * Q).put("light_lux", i).put("battery_pct", 50));
        s.append(rows);
        Map<String, Integer> keep = new HashMap<>();
        keep.put("*", 0);
        keep.put("light_lux", 1);
        s.upkeep(T0 + 3 * D, keep);
        // A late row for that day arrives; the day is summarised again from raw rows that no longer hold light.
        s.append(List.of(row(s, T0 + 100).put("battery_pct", 60)));
        s.upkeep(T0 + 3 * D + 1, keep);
        check(count(s.query(set("light_lux"), T0, T0 + D - 1, Q), "light_lux") == 96, "summarising a day again keeps the summary of a stream already thinned out");
        check(count(s.query(set("battery_pct"), T0, T0 + D - 1, D), "battery_pct") == 97, "and takes in the late row");
    }

    static void broughtInOnce() throws Exception {
        File dir = fresh("once");
        Mem m = new Mem();
        HaleySensorStore s = open(dir, m);
        List<HaleySensorStore.Row> old = new ArrayList<>();
        for (int i = 0; i < 50; i++) old.add(row(s, T0 + i * Q).put("light_lux", i).put("wifi_fp", "[\"a:" + i + "\"]"));
        check(s.appendNew(old.subList(0, 20)) == 40, "first part brought in");
        check(!s.holds(old), "not all there yet");
        check(s.appendNew(old) == 60, "running again brings only what is missing");
        check(s.appendNew(old) == 0 && s.rows(null, T0, T0 + D, 1000).size() == 50, "a third run doubles nothing");
        check(s.holds(old), "every value is there as written");
        s.putBlob("places", "[{\"name\":\"kitchen\"}]".getBytes("UTF-8"));
        check(new String(open(dir, m).getBlob("places"), "UTF-8").contains("kitchen"), "a small sealed thing comes back");
        check(!new String(Files.readAllBytes(new File(dir, "blob/places.chk").toPath()), "ISO-8859-1").contains("kitchen"), "and is sealed on disk");
    }

    static void moved() throws Exception {
        File dir = fresh("move-from"), to = fresh("move-to");
        Mem m = new Mem();
        HaleySensorStore s = open(dir, m);
        List<HaleySensorStore.Row> rows = new ArrayList<>();
        for (int d = 0; d < 3; d++) for (int i = 0; i < 96; i++) rows.add(row(s, T0 + d * D + i * Q).put("lat", 40).put("light_lux", i));
        s.append(rows);
        s.upkeep(T0 + 3 * D + 1, Map.of("*", 2));
        long held = s.delete(set("lat"), T0 + D, T0 + 2 * D - 1, true, T0 + 3 * D + 2);
        s.putBlob("places", "home".getBytes("UTF-8"));
        Map<String, byte[]> archive = s.exportPlain();
        int latRows = 0;
        for (Map.Entry<String, byte[]> e : archive.entrySet()) if (e.getKey().equals("raw/2026-12-02")) latRows += new String(e.getValue(), "UTF-8").split("lat=", -1).length - 1;
        check(latRows == 0, "held deleted rows are not in the move");
        check(!archive.containsKey("hold/" + held), "no hold in the move");
        // The new copy: another key, another anchor.
        KeyGenerator g = KeyGenerator.getInstance("AES");
        g.init(256);
        SealedMemoryStore.Aead otherKey = new SealedMemoryStore.JcaAesGcm(g.generateKey());
        Mem there = new Mem();
        HaleySensorStore n = new HaleySensorStore(to, otherKey, there, kinds());
        n.importPlain(archive);
        HaleySensorStore opened = new HaleySensorStore(to, otherKey, there, kinds());
        opened.open();
        check(!opened.stale() && opened.id().equals(s.id()), "the moved store opens under its own id");
        check(count(opened.query(set("light_lux"), T0, T0 + 3 * D, Q), "light_lux") == 288, "everything visible came across, raw and summaries");
        check(count(opened.query(set("lat"), T0, T0 + 3 * D, Q), "lat") == 192, "the deleted day did not");
        check(new String(opened.getBlob("places"), "UTF-8").equals("home"), "small things came across");
        check(opened.append(List.of(new HaleySensorStore.Row(T0 + D + 5, 0).put("lat", 1))) == 0, "delete markers came across: an old writer is still refused");
        // An older export of the same store, brought to that copy later, is recognised as older.
        long seen = there.get(s.id());
        opened.delete(set("light_lux"), T0, T0 + D, false, T0 + 4 * D);
        String[] head = HaleySensorStore.headOf(archive.get("head"));
        check(head[0].equals(s.id()) && Long.parseLong(head[1]) < there.get(head[0]) && there.get(head[0]) > seen, "an older export is known by its id and generation before anything is brought in");
    }

    /** The three ways a review found that a forgotten reading could come back, and the general rule that closes them. */
    static void forgottenStaysForgotten() throws Exception {
        long at = T0 + 2 * D;
        // 1. A day file of the earlier record brought in after the reading was forgotten.
        File dir = fresh("forgot-legacy");
        Mem m = new Mem();
        HaleySensorStore s = open(dir, m);
        s.append(List.of(row(s, T0 + 100).put("lat", 40).put("light_lux", 7)));
        s.delete(set("lat"), T0, T0 + D, false, at);
        List<HaleySensorStore.Row> legacy = new ArrayList<>();
        legacy.add(row(s, T0 + 200).put("lat", 40).put("light_lux", 8));
        legacy.add(row(s, T0 + D + 300).put("lat", 41));
        check(s.appendNew(legacy) == 2, "bringing in the earlier record leaves out what was forgotten");
        check(s.rows(set("lat"), T0, T0 + D, 100).isEmpty(), "1: the forgotten reading is not visible after migration");
        check(s.holds(legacy), "the day counts as brought in: only what may be there is asked for");
        check(s.rows(set("lat", "light_lux"), T0, T0 + 3 * D, 100).size() == 3, "and everything else of it is there");
        // The same after forgetting everything: the store is new, the phone still remembers.
        s.forgetAll(at + 1);
        HaleySensorStore born = open(dir, m);
        check(born.appendNew(legacy) == 0 && born.rows(null, 0, Long.MAX_VALUE, 100).isEmpty(), "after forgetting everything, no earlier day file brings anything back");
        check(born.append(List.of(row(born, at + 5000).put("lat", 42))) == 1, "and what is read from then on is kept");

        // 2. An older copy of the folder put back, then accepted.
        dir = fresh("forgot-stale");
        File copy = fresh("forgot-stale-copy");
        m = new Mem();
        s = open(dir, m);
        List<HaleySensorStore.Row> rows = new ArrayList<>();
        for (int i = 0; i < 96; i++) rows.add(row(s, T0 + i * Q).put("lat", 40).put("light_lux", i));
        s.append(rows);
        s.upkeep(T0 + D + 1, Map.of("*", 0));
        long keptHold = s.delete(set("light_lux"), T0, T0 + Q, true, T0 + D + 2);
        copyTree(dir, copy);
        s.delete(set("lat"), T0, T0 + D, false, at);
        wipe(dir);
        copyTree(copy, dir);
        HaleySensorStore back = open(dir, m);
        check(back.stale(), "the older copy is noticed");
        back.acceptStale();
        check(back.rows(set("lat"), T0, T0 + D, 1000).isEmpty(), "2: accepting an older copy does not bring the forgotten readings back");
        check(count(back.query(set("lat"), T0, T0 + D, Q), "lat") == 0 && count(back.query(set("lat"), T0, T0 + D, D), "lat") == 0, "nor their summaries");
        check(count(back.query(set("light_lux"), T0, T0 + D - 1, Q), "light_lux") == 94, "what was not forgotten is all there");
        check(!new String(String.valueOf(open(dir, m).exportPlain().keySet())).isEmpty() && open(dir, m).rows(set("lat"), 0, Long.MAX_VALUE, 10).isEmpty(), "and it stays so after reopening");
        check(back.undo(keptHold) && count(back.query(set("light_lux"), T0, T0 + D - 1, Q), "light_lux") == 96, "an undo the older copy still held works, for what no delete covers");

        // 3. An older move file brought in over a store that has since forgotten something.
        dir = fresh("forgot-move");
        File stage = fresh("forgot-move-stage");
        File book = new File(dir.getParentFile(), dir.getName() + ".book");
        m = new Mem();
        s = new HaleySensorStore(dir, book, wrap, m, kinds());
        s.open();
        s.append(rows);
        s.upkeep(T0 + D + 1, Map.of("*", 0));
        Map<String, byte[]> older = s.exportPlain();
        s.delete(set("lat"), T0, T0 + D, false, at);
        long anchorBefore = m.get(s.id());
        HaleySensorStore in = new HaleySensorStore(stage, book, wrap, m, kinds());
        in.importPlain(older);
        check(m.get(s.id()) == anchorBefore, "building the arriving store beside the one in use moves no anchor");
        check(open(dir, m, book).rows(set("light_lux"), T0, T0 + D, 1000).size() == 96 && !open(dir, m, book).stale(), "and the store in use is as it was, so a declined move costs nothing");
        boolean refused = false;
        try { in.rows(null, 0, Long.MAX_VALUE, 10); } catch (java.io.IOException e) { refused = true; }
        check(refused, "the object that built it answers nothing");
        wipe(dir);
        copyTree(stage, dir);
        HaleySensorStore arrived = open(dir, m, book);
        check(arrived.stale(), "the older move is noticed when it is opened in place");
        arrived.acceptStale();
        check(arrived.rows(set("lat"), 0, Long.MAX_VALUE, 1000).isEmpty() && count(arrived.query(set("lat"), T0, T0 + D, Q), "lat") == 0, "3: an older move does not bring the forgotten readings back");
        check(count(arrived.query(set("light_lux"), T0, T0 + D - 1, Q), "light_lux") == 96, "and carries everything else");
        int inFiles = 0;
        for (File f : new File(stage, "raw").listFiles()) inFiles += new String(Files.readAllBytes(f.toPath()), "ISO-8859-1").length();
        check(inFiles > 0, "the staged store holds rows");

        // A new phone: the sender's deletes arrive with the move and keep holding there.
        File far = fresh("forgot-far"), farStage = fresh("forgot-far-stage");
        Mem there = new Mem();
        File farBook = new File(far.getParentFile(), far.getName() + ".book");
        Map<String, byte[]> newer = arrived.exportPlain();
        new HaleySensorStore(farStage, farBook, wrap, there, kinds()).importPlain(newer);
        check(!farBook.exists(), "staging writes nothing to the phone's own list of deletes");
        wipe(far);
        copyTree(farStage, far);
        HaleySensorStore landed = open(far, there, farBook);
        check(!landed.stale() && farBook.isFile(), "opened in place, the sender's deletes join the phone's");
        check(landed.appendNew(List.of(row(landed, T0 + 500).put("lat", 40))) == 0, "so an earlier day file found on the new phone brings nothing back either");
    }

    static void delayedReadings() throws Exception {
        for (String key : List.of("health_steps", "camera_bpm", "sound_dog")) {
            HaleySensorStore.Source source = new HaleySensorStore.Source();
            HaleySensorStore.Capture cold = source.begin();
            Mem anchor = new Mem();
            File dir = fresh("late-" + key);
            HaleySensorStore s = open(dir, anchor);
            source.bind(s);
            int value = key.equals("health_steps") ? 3191 : 72;
            HaleySensorStore.Capture warm = source.begin();
            s.close(set(key));
            for (HaleySensorStore.Capture old : List.of(cold, warm)) {
                check(s.append(List.of(new HaleySensorStore.Row(T0 + 1, old.token(s))
                        .put(key, value).put("room_c", 23))) == 1, "only unrelated cell accepted " + key);
                check(s.rows(set(key), 0, Long.MAX_VALUE, 10).isEmpty(), "restart blocks old " + key);
            }
            HaleySensorStore.Capture beforeForget = source.begin();
            check(s.append(List.of(new HaleySensorStore.Row(T0 + 2, beforeForget.token(s))
                    .put(key, value))) == 1, "fresh request allowed after Keep " + key);
            s.forgetStreams(set(key), T0 + 3);
            check(s.append(List.of(new HaleySensorStore.Row(T0 + 4, beforeForget.token(s))
                    .put(key, value))) == 0, "late result after erase refused " + key);
            check(s.rows(set(key), 0, Long.MAX_VALUE, 10).isEmpty(), "erased stays empty " + key);
            check(s.append(List.of(new HaleySensorStore.Row(T0 + 5, source.begin().token(s))
                    .put(key, value))) == 1, "fresh identical snapshot allowed " + key);
            source.invalidate();
            check(!beforeForget.belongsTo(s), "detached store rejected " + key);
            HaleySensorStore replacement = open(dir, anchor);
            check(replacement.rows(set(key), 0, Long.MAX_VALUE, 10).size() == 1, "one new reading on reopen " + key);
            boolean rejected = false;
            try { beforeForget.token(replacement); } catch (IllegalStateException expected) { rejected = true; }
            check(rejected, "old ticket cannot cross store replacement " + key);
        }
    }

    static void stepEraseOrigin() throws Exception {
        File dir = fresh("step-origin");
        Mem anchor = new Mem();
        HaleySensorStore s = open(dir, anchor);
        near(s.historySteps(9200.0), 9200, "legacy history keeps continuous total");
        s.close(set("steps_total"));
        near(s.historySteps(9202.0), 9202, "keep preserves continuous history");
        s.forgetStreams(set("steps_total"), T0);
        s = open(dir, anchor);
        near(s.historySteps(null), 0, "paused erase survives reopen while sensor is silent");
        near(s.historySteps(9205.0), 0, "first eligible observation establishes origin");
        s = open(dir, anchor);
        near(s.historySteps(9208.0), 3, "fresh batch retains first known new steps");
        s.close(set("steps_total"));
        s.forgetStreams(set("light_lux"), T0 + 1);
        near(s.historySteps(9210.0), 5, "other erase and keep preserve relative history");
        s.forgetStreams(set("steps_total"), T0 + 2);
        near(s.historySteps(9212.0), 0, "second erase replaces prior origin");
        s.append(List.of(row(s, T0 + 3).put("steps_total", s.historySteps(9216.0))
                .put("health_steps", 9216)));
        s.append(List.of(row(s, T0 + Q + 3).put("steps_total", s.historySteps(9219.0))));
        near(s.rows(set("steps_total"), T0, T0 + 5, 5).get(0).number("steps_total"), 4,
                "fresh chart row contains only post-erase steps");
        near(s.rows(set("health_steps"), T0, T0 + 5, 5).get(0).number("health_steps"), 9216,
                "the linked provider retains its separate count for the same walk");
        Map<String, List<HaleySensorStore.Bucket>> export =
                s.query(set("steps_total"), T0, T0 + 2 * Q, Q, true);
        check(export.keySet().equals(set("steps_total")), "exact Steps export excludes linked steps");
        near(export.get("steps_total").get(1).inc, 3, "export computes the new local delta only");
        s.forgetStreams(set("health_steps"), T0 + Q + 5);
        near(s.historySteps(9220.0), 8, "erasing linked steps does not change the hardware origin");
    }

    static void rejectedSelectiveErasePreservesHistory() throws Exception {
        File dir = fresh("selective-provider-failure");
        Mem anchor = new Mem();
        boolean[] failNext = {false};
        SealedMemoryStore.Aead fault = new SealedMemoryStore.Aead() {
            public byte[] seal(byte[] plain, byte[] aad) throws java.security.GeneralSecurityException {
                if (failNext[0]) {
                    failNext[0] = false;
                    throw new java.security.ProviderException("synthetic keystore provider rejected the seal");
                }
                return wrap.seal(plain, aad);
            }
            public byte[] open(byte[] sealed, byte[] aad) throws java.security.GeneralSecurityException {
                return wrap.open(sealed, aad);
            }
        };
        HaleySensorStore s = new HaleySensorStore(dir, fault, anchor, kinds());
        s.open();
        s.forgetStreams(set("steps_total"), T0);
        near(s.historySteps(6000.0), 0, "fixture establishes a settled local Steps baseline");
        s.append(List.of(row(s, T0 + 1).put("steps_total", s.historySteps(6004.0))
                .put("pressure_hpa", 1010).put("light_lux", 70)));
        s.forgetStreams(set("light_lux"), T0 + 2);
        final Map<String, Long> before = s.sensorFindingCutoffs();
        failNext[0] = true;
        boolean refused = false;
        try { s.forgetStreams(set("steps_total"), T0 + 3); }
        catch (java.security.ProviderException expected) { refused = true; }
        check(refused, "selective erase reports the transient sealing failure");
        check(s.sensorFindingCutoffs().equals(before), "failed selective erase does not advance the durable Steps cutoff in memory");
        check(s.rows(set("steps_total"), T0, T0 + 4, 5).size() == 1, "failed selective erase retains the existing Steps row immediately");
        check(!s.waitingForStepOrigin(), "failed selective erase retains the previous Steps baseline");
        near(s.historySteps(6006.0), 6, "old Steps baseline still measures the new total");
        check(s.rows(set("pressure_hpa"), T0, T0 + 4, 5).size() == 1, "another sensor is unaffected");
        check(s.rows(set("light_lux"), T0, T0 + 4, 5).isEmpty(), "the earlier Light erase is not reversed");
        s = open(dir, anchor);
        check(s.sensorFindingCutoffs().equals(before), "reopened ledger agrees about the accepted cutoffs");
        near(s.historySteps(6006.0), 6, "reopen retains the same settled Steps baseline");
        check(s.rows(set("steps_total"), T0, T0 + 4, 5).size() == 1, "reopen retains the same Steps row");
    }

    static void failedWholeEraseKeepsOldLedgerAndRows() throws Exception {
        File dir = fresh("whole-erase-ledger-failure");
        Mem anchor = new Mem();
        boolean[] failNext = {false};
        SealedMemoryStore.Aead fault = new SealedMemoryStore.Aead() {
            public byte[] seal(byte[] plain, byte[] aad) throws java.security.GeneralSecurityException {
                if (failNext[0]) {
                    failNext[0] = false;
                    throw new java.security.GeneralSecurityException("synthetic whole erase ledger failure");
                }
                return wrap.seal(plain, aad);
            }
            public byte[] open(byte[] sealed, byte[] aad) throws java.security.GeneralSecurityException {
                return wrap.open(sealed, aad);
            }
        };
        HaleySensorStore s = new HaleySensorStore(dir, fault, anchor, kinds());
        s.open();
        s.append(List.of(row(s, T0).put("steps_total", 40).put("pressure_hpa", 1010).put("light_lux", 70)));
        s.forgetStreams(set("light_lux"), T0 + 1);
        final Map<String, Long> before = s.sensorFindingCutoffs();
        check(before.containsKey("light_lux") && !before.containsKey("*"), "fixture has only the earlier selective mark");
        failNext[0] = true;
        boolean failed = false;
        try { s.forgetAll(T0 + 2); }
        catch (java.security.GeneralSecurityException expected) { failed = true; }
        check(failed, "failed whole erase reports its ledger error");
        check(s.sensorFindingCutoffs().equals(before), "failed whole erase does not publish a full-delete mark or lose earlier selective marks");
        check(s.rows(set("steps_total"), T0, T0 + 4, 6).size() == 1, "failed whole erase keeps existing Steps");
        check(s.rows(set("pressure_hpa"), T0, T0 + 4, 6).size() == 1, "failed whole erase keeps existing Pressure");
        check(s.rows(set("light_lux"), T0, T0 + 4, 6).isEmpty(), "failed whole erase keeps the earlier Light erase effective");
        s = open(dir, anchor);
        check(s.sensorFindingCutoffs().equals(before), "reopened ledger agrees with the prior durable erase state");
        check(s.rows(set("steps_total"), T0, T0 + 4, 6).size() == 1, "failed whole erase does not destroy retained files");
    }

    static void failedStepOriginKeepsErase() throws Exception {
        File dir = fresh("step-origin-retry");
        Mem anchor = new Mem();
        boolean[] failNext = {false};
        SealedMemoryStore.Aead fault = new SealedMemoryStore.Aead() {
            public byte[] seal(byte[] plain, byte[] aad) throws java.security.GeneralSecurityException {
                if (failNext[0]) {
                    failNext[0] = false;
                    throw new java.security.GeneralSecurityException("synthetic origin write failure");
                }
                return wrap.seal(plain, aad);
            }
            public byte[] open(byte[] sealed, byte[] aad) throws java.security.GeneralSecurityException {
                return wrap.open(sealed, aad);
            }
        };
        HaleySensorStore s = new HaleySensorStore(dir, fault, anchor, kinds());
        s.open();
        s.append(List.of(row(s, T0).put("steps_total", 8100).put("light_lux", 30)));
        s.forgetStreams(set("steps_total"), T0 + 1);
        failNext[0] = true;
        boolean failed = false;
        try { s.historySteps(8110.0); }
        catch (java.security.GeneralSecurityException expected) { failed = true; }
        check(failed && s.waitingForStepOrigin(), "an origin write failure preserves pending erase");
        s.append(List.of(row(s, T0 + 2).put("light_lux", 31)));
        s = open(dir, anchor);
        check(s.waitingForStepOrigin(), "pending origin survives a new process after write failure");
        check(s.rows(set("steps_total"), T0, T0 + 3, 5).isEmpty(), "failure never resurrects erased steps");
        check(s.rows(set("light_lux"), T0, T0 + 3, 5).size() == 2, "unrelated readings keep recording");
        near(s.historySteps(8112.0), 0, "next filtered sample can durably anchor");
        near(s.historySteps(8115.0), 3, "new steps record after retry");
    }

    static void findingsRespectDeletion() throws Exception {
        File dir = fresh("finding-cuts");
        Mem anchor = new Mem();
        HaleySensorStore s = open(dir, anchor);
        s.append(List.of(row(s, T0 + 1).put("light_lux", 10).put("battery_c", 20)));
        long selected = s.delete(set("light_lux"), T0, T0 + Q, true, T0 + Q + 1);
        check(s.sensorFindingCutoffs().equals(Map.of("light_lux", T0 + Q + 1)),
                "partial deletion invalidates only affected findings");
        check(s.undo(selected) && s.sensorFindingCutoffs().isEmpty(),
                "undo of the date-window removal restores the right to recompute");
        s.delete(null, T0, T0 + Q, true, T0 + Q + 2);
        s = open(dir, anchor);
        check(s.sensorFindingCutoffs().equals(Map.of("*", T0 + Q + 2)),
                "all-stream date deletion invalidates previous findings across reopening");
        s.forgetAll(T0 + Q + 3);
        s = open(dir, anchor);
        check(s.sensorFindingCutoffs().equals(Map.of("*", T0 + Q + 3)),
                "full forget cannot restore old derived findings in a new store");
    }

    static void selectiveRestartAndForget() throws Exception {
        File dir = fresh("selective-restart-forget");
        Mem m = new Mem();
        HaleySensorStore s = open(dir, m);
        long oldToken = s.token();
        s.append(List.of(row(s, T0 + 1).put("light_lux", 20).put("room_c", 21)
                .put("gatt_bpm.0101", 71).put("gatt_bpm.0202", 82)));
        s.close(set("light_lux"));
        check(s.append(List.of(new HaleySensorStore.Row(T0 + 2, oldToken)
                .put("light_lux", 100).put("room_c", 23))) == 1, "restart fences only the selected in-flight stream");
        check(s.rows(set("light_lux"), 0, Long.MAX_VALUE, 10).size() == 1, "restart keeps recorded history");
        long held = s.delete(set("light_lux", "room_c"), T0, T0 + 3, true, T0 + 4);
        s.forgetStreams(set("light_lux", "gatt_bpm.0101"), T0 + 5);
        s = open(dir, m);
        check(s.undo(held), "forget preserves undo for unrelated cells in a mixed record");
        check(s.rows(set("light_lux", "gatt_bpm.0101"), 0, Long.MAX_VALUE, 10).isEmpty(),
                "forget cannot be undone for the selected sensor or paired source");
        check(s.rows(set("room_c"), 0, Long.MAX_VALUE, 10).size() == 2, "unrelated cells are restored");
        check(s.rows(set("gatt_bpm.0202"), 0, Long.MAX_VALUE, 10).size() == 1, "other paired source stays");
        check(s.append(List.of(row(s, T0 + 3).put("light_lux", 10))) == 0, "a replay cannot restore a past reading");
        check(s.append(List.of(row(s, T0 + 6).put("light_lux", 30))) == 1, "a fresh reading can record again");
        try {
            s.forgetStreams(java.util.Collections.emptySet(), T0 + 7);
            check(false, "empty selection must be rejected");
        } catch (IllegalArgumentException ok) {
            check(s.rows(null, 0, Long.MAX_VALUE, 20).size() > 0, "empty selection never becomes erase all");
        }
    }

    static HaleySensorStore open(File dir, Mem m, File book) throws Exception {
        HaleySensorStore s = new HaleySensorStore(dir, book, wrap, m, kinds());
        s.open();
        return s;
    }

    static void wipe(File d) {
        File[] fs = d.listFiles();
        if (fs != null) for (File f : fs) { if (f.isDirectory()) wipe(f); f.delete(); }
    }

    static void copyTree(File from, File to) throws Exception {
        wipe(to);
        to.mkdirs();
        for (File f : from.listFiles()) {
            File t = new File(to, f.getName());
            if (f.isDirectory()) copyTree(f, t);
            else Files.copy(f.toPath(), t.toPath(), java.nio.file.StandardCopyOption.REPLACE_EXISTING);
        }
    }
}
