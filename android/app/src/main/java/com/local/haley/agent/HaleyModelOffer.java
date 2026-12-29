package com.local.haley.agent;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/**
 * The words of {@link HaleyModelNeed}, with no Android in them so the PC can test them
 * (tool/HaleyModelOfferTest.java). Offers only; never switches, enables, downloads or retries.
 */
final class HaleyModelOffer {
    private HaleyModelOffer() {}

    /** Why the model did not run. */
    enum Kind { MISSING, CHECKING, LOW_MEMORY, UNSUPPORTED, BUSY }

    /** The job as the owner says it, matching HaleyModelPickVoice's job words. */
    static final Map<String, String> SAID = Map.ofEntries(
        Map.entry("speech", "hearing you"), Map.entry("chat", "conversation"),
        Map.entry("agent", "tools and steps"), Map.entry("route", "understanding requests"),
        Map.entry("picture", "pictures"), Map.entry("vision", "photo understanding"),
        Map.entry("sound", "sounds"), Map.entry("song", "songs"),
        Map.entry("translate", "translation"), Map.entry("languages", "other languages"),
        Map.entry("search", "memory search"));

    /** What a model needs to do its job, as seen now: present, runnable, and not being set up. */
    record Option(String id, String name, boolean online, boolean present, String blocked, boolean settling, long bytes) {}

    /** The phone's state, read once; tests build it by hand. */
    record State(List<Option> options, boolean onlineAllowed, boolean privacy) {}

    static String words(State s, String job, String id, Kind kind, String detail) {
        Option failed = null;
        for (Option o : s.options) if (o.id.equals(id)) failed = o;
        String name = failed == null ? "The model for " + SAID.getOrDefault(job, job) : failed.name;
        String why = switch (kind) {
            case MISSING -> name + " is not installed on this phone.";
            case CHECKING -> name + " is still being set up; its files are being checked.";
            case LOW_MEMORY -> name + " needs more free memory than the phone has right now.";
            case UNSUPPORTED -> name + " cannot run on this phone"
                + (failed != null && !failed.blocked.isEmpty() ? ": " + lower(failed.blocked) : detail.isEmpty() ? "." : ": " + lower(detail));
            case BUSY -> name + " is waiting: another model is working right now. Ask again when it finishes.";
        };
        return why + " " + offer(s, job, id);
    }

    /** What else can do [job], best first, without changing anything. */
    static String offer(State s, String job, String except) {
        String said = SAID.getOrDefault(job, job);
        List<String> ready = new ArrayList<>(), here = new ArrayList<>();
        Option online = null;
        for (Option o : s.options) {
            if (o.id.equals(except)) continue;
            if (o.online) { online = o; continue; }
            if (!o.blocked.isEmpty()) continue;
            if (o.present && !o.settling) ready.add(o.name);
            else if (!o.settling) here.add(o.name + (o.bytes > 0 ? " (" + size(o.bytes) + ")" : ""));
        }
        if (!ready.isEmpty()) {
            return "On this phone, " + list(ready) + " can do it. Say \"use " + ready.get(0) + " for " + said + "\" to choose it.";
        }
        StringBuilder b = new StringBuilder();
        if (!here.isEmpty()) b.append(list(here)).append(here.size() == 1 ? " runs" : " run").append(" on this phone but ")
            .append(here.size() == 1 ? "is" : "are").append(" not installed yet; it is in Model Vault. ");
        if (online != null && s.onlineAllowed && !s.privacy) {
            b.append(online.present
                ? "Your online model can do it if you choose it; nothing is sent until you do. Say \"use the online model for " + said + "\"."
                : "An online model could do it once one is connected in Model selection.");
        } else if (online != null && here.isEmpty()) {
            b.append(s.privacy ? "Privacy mode keeps this on the phone, so nothing goes online."
                : "Online features are off, so nothing goes online.");
        }
        if (here.isEmpty() && (online == null || !s.onlineAllowed || s.privacy)) {
            b.append(b.length() == 0 ? "" : " ").append("No other model can do it here. Everything that needs no model still works.");
        }
        return b.toString().trim();
    }

    private static String lower(String s) {
        String t = s.trim().replaceFirst("[.]+$", "");
        return (t.isEmpty() ? t : Character.toLowerCase(t.charAt(0)) + t.substring(1)) + ".";
    }

    private static String list(List<String> names) {
        if (names.size() == 1) return names.get(0);
        return String.join(", ", names.subList(0, names.size() - 1)) + " or " + names.get(names.size() - 1);
    }

    private static String size(long bytes) {
        return bytes >= 1L << 30 ? String.format(java.util.Locale.ROOT, "%.1f GB", bytes / (double) (1L << 30)) : (bytes >> 20) + " MB";
    }
}
