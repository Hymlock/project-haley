package com.local.haley.agent;

import java.util.ArrayList;
import java.util.List;

/** Join exact overlapping viewports; a changed page or unseen gap is not invented. */
final class HaleyPageReadBuffer {
    private static final int LIMIT = 48_000;
    enum Step { APPENDED, SAME, NO_OVERLAP, LIMIT }
    private final StringBuilder text = new StringBuilder();
    private List<String> previous = List.of();

    Step append(List<String> candidates) {
        List<String> lines = new ArrayList<>();
        for (String line : candidates) {
            String clean = line.strip();
            if (!clean.isEmpty() && (lines.isEmpty() || !lines.get(lines.size() - 1).equals(clean))) {
                lines.add(clean);
            }
        }
        if (lines.isEmpty()) return Step.NO_OVERLAP;
        if (lines.equals(previous)) return Step.SAME;
        int matched = 0;
        if (!previous.isEmpty()) {
            for (int size = Math.min(previous.size(), lines.size()); size > 0; size--) {
                List<String> prefix = lines.subList(0, size);
                if (previous.subList(previous.size() - size, previous.size()).equals(prefix)
                        && prefix.stream().anyMatch(s -> s.length() >= 28 && unique(s, lines) && unique(s, previous))) {
                    matched = size;
                    break;
                }
            }
            if (matched == 0) return Step.NO_OVERLAP;
            if (matched == lines.size()) return Step.SAME;
        }
        for (int i = matched; i < lines.size(); i++) {
            String next = lines.get(i);
            if (next.length() > LIMIT - text.length() - 1) return Step.LIMIT;
            if (text.length() > 0) text.append('\n');
            text.append(next);
        }
        previous = List.copyOf(lines);
        return Step.APPENDED;
    }

    private static boolean unique(String line, List<String> in) {
        return in.indexOf(line) == in.lastIndexOf(line);
    }

    String words() { return text.toString(); }
}
