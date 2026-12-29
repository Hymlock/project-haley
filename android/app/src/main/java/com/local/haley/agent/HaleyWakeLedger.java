package com.local.haley.agent;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.regex.Pattern;

/**
 * The separate ledgers of one store, never mixed: wake episodes, interaction proxies,
 * wake-directed denials, checker-confirmed positives and hourly listening totals. Numbers and
 * hex tags only (anything else is refused), within {@link HaleyWakeBudget}: the oldest rows go
 * first. Callers hold the store's lock (HaleyWakeStore.withData). Plain Java.
 */
final class HaleyWakeLedger {
    static final String EPISODES = "episodes.csv", PROXIES = "proxies.csv", DENIALS = "denials.csv",
            POSITIVES = "positives.csv", HOURS = "hours.csv";
    static final String[] FILES = {EPISODES, PROXIES, DENIALS, POSITIVES, HOURS};
    /** Only numbers and hex tags may be written: no words, no text. */
    private static final Pattern ROW = Pattern.compile("[0-9a-f.,\\-]{1,512}");

    private final File dir;
    private final HaleyWakeBudget budget;

    HaleyWakeLedger(File dir, HaleyWakeBudget budget) { this.dir = dir; this.budget = budget; }

    static boolean known(String file) {
        for (String f : FILES) if (f.equals(file)) return true;
        return false;
    }

    /** Adds one row. False when the row is not numbers only or the hard maximum would be passed. */
    boolean append(String file, String row) throws IOException {
        if (!known(file) || row == null || !ROW.matcher(row).matches()) return false;
        byte[] bytes = (row + "\n").getBytes(StandardCharsets.US_ASCII);
        if (!budget.fits(HaleyWakeBudget.used(dir), bytes.length)) {
            trim(2);
            if (!budget.fits(HaleyWakeBudget.used(dir), bytes.length)) return false;
        }
        if (!dir.isDirectory() && !dir.mkdirs()) throw new IOException("no folder");
        try (FileOutputStream out = new FileOutputStream(new File(dir, file), true)) {
            out.write(bytes);
        }
        if (budget.overTarget(HaleyWakeBudget.used(dir))) trim(10);
        return true;
    }

    /** Every row of [file], oldest first, split on commas. */
    List<String[]> rows(String file) {
        List<String[]> out = new ArrayList<>();
        String text = HaleyWakeFiles.read(new File(dir, file));
        if (text == null) return out;
        for (String line : text.split("\n")) if (!line.isEmpty()) out.add(line.split(",", -1));
        return out;
    }

    /** Drops the oldest 1/[part] of every ledger (at least one row each when it has any). */
    void trim(int part) throws IOException {
        for (String f : FILES) {
            File file = new File(dir, f);
            String text = HaleyWakeFiles.read(file);
            if (text == null) continue;
            String[] lines = text.split("\n");
            int drop = Math.max(1, lines.length / Math.max(1, part));
            StringBuilder kept = new StringBuilder();
            for (int i = drop; i < lines.length; i++) if (!lines[i].isEmpty()) kept.append(lines[i]).append('\n');
            HaleyWakeFiles.writeDurably(file, kept.toString());
        }
    }
}
