package com.local.haley.agent;

import java.util.ArrayList;
import java.util.List;
import java.util.Objects;

/** Bounded, process-local context for completed native wake conversations. */
final class HaleyWakeConversation {
    static final long KEEP_MS = 10 * 60_000L;
    private static final int MAX_PAIRS = 4, MAX_CODE_POINTS = 400;
    private final List<String[]> turns = new ArrayList<>();
    private long epoch, last = -1;
    private String boundary;

    record View(long epoch, List<String[]> turns) {}

    synchronized View snapshot(String sharedBoundary, boolean unlocked, long now) {
        synchronize(sharedBoundary, unlocked, now);
        if (!unlocked || sharedBoundary == null) return new View(-1, List.of());
        // Stream.toList() is Android API 34; the supported test phone can
        // run an older Android release, and our desugaring library lacks it.
        final List<String[]> copy = new ArrayList<>(turns.size());
        for (String[] row : turns) copy.add(row.clone());
        return new View(epoch, java.util.Collections.unmodifiableList(copy));
    }

    synchronized boolean active(View view, String sharedBoundary, boolean unlocked, long now) {
        synchronize(sharedBoundary, unlocked, now);
        return view != null && view.epoch() == epoch && unlocked && sharedBoundary != null;
    }

    synchronized boolean keep(View view, String sharedBoundary, boolean unlocked, long now,
            String heard, String spoken) {
        synchronize(sharedBoundary, unlocked, now);
        if (view == null || view.epoch() != epoch || !unlocked || sharedBoundary == null
                || heard == null || heard.isBlank() || spoken == null || spoken.isBlank()) return false;
        turns.add(new String[]{"user", shortText(heard)});
        turns.add(new String[]{"assistant", shortText(spoken)});
        if (turns.size() > MAX_PAIRS * 2) turns.subList(0, 2).clear();
        last = now;
        return true;
    }

    synchronized void clear() {
        turns.clear();
        last = -1;
        epoch++;
    }

    private void synchronize(String sharedBoundary, boolean unlocked, long now) {
        if (!unlocked || sharedBoundary == null || !Objects.equals(boundary, sharedBoundary)
                || (last >= 0 && (now < last || now - last >= KEEP_MS))) clear();
        boundary = sharedBoundary;
    }

    static String nextBoundary(Object stored, long utcMicros) {
        if (stored instanceof String value) {
            try {
                final long before = Long.parseLong(value);
                if (before >= utcMicros && before < Long.MAX_VALUE) return Long.toString(before + 1);
            } catch (NumberFormatException ignored) { }
        }
        return Long.toString(utcMicros);
    }

    private static String shortText(String words) {
        final String safe = words.trim();
        return safe.codePointCount(0, safe.length()) <= MAX_CODE_POINTS ? safe
                : safe.substring(0, safe.offsetByCodePoints(0, MAX_CODE_POINTS));
    }
}
