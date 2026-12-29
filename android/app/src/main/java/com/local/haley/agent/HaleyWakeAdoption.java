package com.local.haley.agent;

import java.io.File;
import java.io.IOException;

/**
 * What the active word's detector is made of, and the only way it changes (WAKE-LOOP-DESIGN
 * Step C and the owner's rule of Dec 13: only improvements). One checksummed generation record
 * per store, written last and atomically: the layer in use ("base" is the pinned detector with
 * nothing learned), the one before it (for Undo), and at most one challenger in the shadow.
 *
 * Short steps (owner, Dec 13: "Maybe shorter iterations would be better?"). A trained layer is
 * first replayed against the saved wakes it was never trained on (the part of the pool kept
 * apart, and the sealed clips): it goes on only when it is better at catching real wakes or at
 * rejecting false ones and worse at neither, against the one in use. Then a short silent trial
 * on the same live moments as the one in use: about a day, or TRIAL_DIFFERENT moments where
 * the two differ, whichever comes first. It is adopted when the trial shows it worse at
 * neither; anything else is refused and the refusal is kept. The layer in use is watched
 * against the base in the same way afterwards and goes back to the base by itself when it does
 * worse. Plain Java; callers hold the store's lock (HaleyWakeStore.withData).
 */
final class HaleyWakeAdoption {
    static final String FILE = "generation", BASE = "base", NONE = "none";
    /**
     * The silent trial ends at the first of: TRIAL_DIFFERENT moments where the two differ;
     * TRIAL_HOURS of listening both heard (about a day's); or a day gone by with at least
     * TRIAL_LEAST_HOURS of it. A trial held up (the false-wake guard) is given up after MAX_HOURS.
     */
    static final int TRIAL_DIFFERENT = 50;
    static final double TRIAL_HOURS = 8, TRIAL_LEAST_HOURS = 1, MAX_HOURS = 40;
    static final long TRIAL_DAY_HOURS = 24;
    /** A challenger this many moments behind is refused at once; a layer in use this far behind the base is taken back. */
    static final int REFUSE_MARGIN = 3, DEMOTE_MARGIN = 3;
    /** The layer in use is compared with the base over this much listening at a time, then the count starts again. */
    static final double WATCH_HOURS = 100;
    /**
     * After this many layers in a row were taken back, nothing more is tried for QUIET_HOURS
     * (about a month), or until Reset or a new pin. A layer that stays in use through a whole
     * stretch of watching clears the count.
     */
    static final int MAX_DEMOTIONS = 2;
    static final long QUIET_HOURS = 30 * 24;
    /** Promotion pauses while false wakes per eligible hour pass this multiple of the pinned model's measured 0.7. */
    static final double GUARD_RATE = 3 * 0.7;

    /** What happened last (numbers on disk; the Training subsection has the words). */
    static final int NOTHING = 0, SHADOW = 1, ADOPTED = 2, REFUSED_SUCCESS = 3, REFUSED_FALSE = 4, REFUSED_SAME = 5,
            REFUSED_LIVE_SUCCESS = 6, REFUSED_LIVE_FALSE = 7, REFUSED_NO_EVIDENCE = 8, DEMOTED = 9, UNDONE = 10, WAITING = 11;

    /** Paired counts of a newer layer against an older one on the same moments. */
    static final class Pair {
        long gained, lost, avoided, risked, ms;
        double hours() { return ms / 3_600_000.0; }
        String text() { return gained + "," + lost + "," + avoided + "," + risked + "," + ms; }
        static Pair parse(String s) {
            Pair p = new Pair();
            String[] v = s.split(",");
            p.gained = Long.parseLong(v[0]); p.lost = Long.parseLong(v[1]); p.avoided = Long.parseLong(v[2]);
            p.risked = Long.parseLong(v[3]); p.ms = Long.parseLong(v[4]);
            return p;
        }
    }

    String pin = "", current = BASE, previous = NONE, challenger = NONE;
    int attempts, demotions, lastCode, trainedCode, trainedCount = -1, rescueTries, rescueWins, suppressTries, suppressWins;
    long lastHour, trainedHour;
    /** The newest wake the last training had seen, and the hour the silent trial began. */
    long trainedUpTo = -1, shadowHour = -1, demotedHour = -1;
    /** Challenger against the layer in use; the layer in use against the base. */
    Pair shadow = new Pair(), reference = new Pair();

    /**
     * The record in [data] for the detector pinned as [pinTag] (null: read as it is, for showing
     * only). Missing, damaged or another pin: the base, nothing learned. Only reads.
     */
    static HaleyWakeAdoption load(File data, String pinTag) {
        HaleyWakeAdoption fresh = new HaleyWakeAdoption();
        fresh.pin = pinTag;
        String text = HaleyWakeFiles.read(new File(data, FILE));
        if (text == null) return fresh;
        int cut = text.lastIndexOf("sum=");
        if (cut < 0 || !text.substring(cut + 4).trim().equals(HaleyWakeWord.sha256(text.substring(0, cut)))) return fresh;
        HaleyWakeAdoption a = new HaleyWakeAdoption();
        try {
            for (String line : text.substring(0, cut).split("\n")) {
                int eq = line.indexOf('=');
                if (eq < 0) continue;
                String k = line.substring(0, eq), v = line.substring(eq + 1).trim();
                switch (k) {
                    case "pin": a.pin = v; break;
                    case "current": a.current = v; break;
                    case "previous": a.previous = v; break;
                    case "challenger": a.challenger = v; break;
                    case "attempts": a.attempts = Integer.parseInt(v); break;
                    case "demotions": a.demotions = Integer.parseInt(v); break;
                    case "last": a.lastCode = Integer.parseInt(v.split(",")[0]); a.lastHour = Long.parseLong(v.split(",")[1]); break;
                    case "trained": { String[] t = v.split(","); a.trainedCode = Integer.parseInt(t[0]); a.trainedHour = Long.parseLong(t[1]); a.trainedCount = Integer.parseInt(t[2]); break; }
                    case "arms": { String[] t = v.split(","); a.rescueTries = Integer.parseInt(t[0]); a.rescueWins = Integer.parseInt(t[1]); a.suppressTries = Integer.parseInt(t[2]); a.suppressWins = Integer.parseInt(t[3]); break; }
                    case "upto": { String[] t = v.split(","); a.trainedUpTo = Long.parseLong(t[0]); a.shadowHour = Long.parseLong(t[1]); if (t.length > 2) a.demotedHour = Long.parseLong(t[2]); break; }
                    case "shadow": a.shadow = Pair.parse(v); break;
                    case "reference": a.reference = Pair.parse(v); break;
                    default: break;
                }
            }
        } catch (RuntimeException damaged) {
            return fresh;
        }
        // Layers learned on another detector are dropped at once and never used again.
        if (pinTag != null && !a.pin.equals(pinTag)) return fresh;
        // A layer whose file is gone or does not match its ID is never used: back to the base.
        if (!BASE.equals(a.current) && HaleyWakeLayer.load(data, a.current) == null) { a.current = BASE; a.previous = NONE; a.reference = new Pair(); }
        if (!NONE.equals(a.challenger) && HaleyWakeLayer.load(data, a.challenger) == null) { a.challenger = NONE; a.shadow = new Pair(); }
        return a;
    }

    /** Written last, synced and moved into place: a crash before this keeps the old generation. */
    void save(File data) throws IOException {
        String body = "pin=" + pin + "\ncurrent=" + current + "\nprevious=" + previous + "\nchallenger=" + challenger
                + "\nattempts=" + attempts + "\ndemotions=" + demotions + "\nlast=" + lastCode + "," + lastHour
                + "\ntrained=" + trainedCode + "," + trainedHour + "," + trainedCount
                + "\narms=" + rescueTries + "," + rescueWins + "," + suppressTries + "," + suppressWins
                + "\nupto=" + trainedUpTo + "," + shadowHour + "," + demotedHour
                + "\nshadow=" + shadow.text() + "\nreference=" + reference.text() + "\n";
        HaleyWakeFiles.writeDurably(new File(data, FILE), body + "sum=" + HaleyWakeWord.sha256(body) + "\n");
        // Layer files no generation names any more are removed (old generations count against the budget).
        File[] files = data.listFiles();
        if (files != null) for (File f : files) {
            String n = f.getName();
            if (n.startsWith("layer-") && !n.equals(HaleyWakeLayer.file(current)) && !n.equals(HaleyWakeLayer.file(previous))
                    && !n.equals(HaleyWakeLayer.file(challenger))) f.delete();
        }
    }

    HaleyWakeLayer currentLayer(File data) { return BASE.equals(current) ? null : HaleyWakeLayer.load(data, current); }
    HaleyWakeLayer challengerLayer(File data) { return NONE.equals(challenger) ? null : HaleyWakeLayer.load(data, challenger); }
    boolean quarantined() { return demotions >= MAX_DEMOTIONS; }
    /** At [hour]: the quiet month after two layers in a row were taken back is over, so learning tries again. */
    boolean quarantined(long hour) {
        if (demotions < MAX_DEMOTIONS) return false;
        if (demotedHour >= 0 && hour - demotedHour >= QUIET_HOURS) { demotions = 0; return false; }
        return true;
    }

    /** The kind tried next for a scored detector: the one that has won more often, the less tried one on a tie. */
    int nextKind() {
        double r = (rescueWins + 1.0) / (rescueTries + 2.0), s = (suppressWins + 1.0) / (suppressTries + 2.0);
        if (r != s) return r > s ? HaleyWakeLayer.RESCUE : HaleyWakeLayer.SUPPRESS;
        return rescueTries <= suppressTries ? HaleyWakeLayer.RESCUE : HaleyWakeLayer.SUPPRESS;
    }

    /**
     * The held-out check (owner, Dec 13: only improvements). [now] and [then] are {real wakes
     * caught, false wakes rejected} of the layer in use and of the new one on the same held-out
     * rows. SHADOW when the new one is better on one and lower on neither; otherwise why not.
     */
    static int heldOut(int[] now, int[] then) {
        if (then[0] < now[0]) return REFUSED_SUCCESS;
        if (then[1] < now[1]) return REFUSED_FALSE;
        return then[0] > now[0] || then[1] > now[1] ? SHADOW : REFUSED_SAME;
    }

    /** A layer trained from [count] examples was checked on the held-out rows: kept as the challenger, or refused and recorded. */
    int propose(File data, HaleyWakeLayer layer, int[] now, int[] then, long hour, int count) throws IOException {
        return propose(data, layer, now, then, hour, count, trainedUpTo);
    }

    /** [upTo]: the newest wake that training had seen (the next step waits for new ones after it). */
    int propose(File data, HaleyWakeLayer layer, int[] now, int[] then, long hour, int count, long upTo) throws IOException {
        trainedUpTo = upTo;
        int verdict = NONE.equals(challenger) && !quarantined(hour) ? heldOut(now, then) : REFUSED_SAME;
        if (layer.kind == HaleyWakeLayer.RESCUE) rescueTries++;
        if (layer.kind == HaleyWakeLayer.SUPPRESS) suppressTries++;
        trainedCode = verdict; trainedHour = hour; trainedCount = count;
        if (verdict == SHADOW) {
            // The layer file first, the record naming it last.
            HaleyWakeStarter.writeDurably(new File(data, HaleyWakeLayer.file(layer.id())), layer.bytes());
            challenger = layer.id();
            shadow = new Pair();
            shadowHour = hour;
            attempts++;
        }
        save(data);
        return verdict;
    }

    /**
     * The silent trial of the challenger: ADOPTED, a refusal, or WAITING (the trial is still
     * running). It was already better on the saved wakes; here it must be worse at neither on
     * the live ones. [falseRate] is the active word's false wakes per eligible hour (NaN: not known yet).
     */
    int judge(File data, long hour, double falseRate) throws IOException {
        if (NONE.equals(challenger)) return NOTHING;
        Pair p = shadow;
        int verdict = WAITING;
        if (p.lost >= p.gained + REFUSE_MARGIN) verdict = REFUSED_LIVE_SUCCESS;
        else if (p.risked >= p.avoided + REFUSE_MARGIN) verdict = REFUSED_LIVE_FALSE;
        else {
            long differ = p.gained + p.lost + p.avoided + p.risked;
            boolean over = differ >= TRIAL_DIFFERENT || p.hours() >= TRIAL_HOURS
                    || (shadowHour >= 0 && hour - shadowHour >= TRIAL_DAY_HOURS && p.hours() >= TRIAL_LEAST_HOURS);
            if (over) {
                if (p.lost > p.gained) verdict = REFUSED_LIVE_SUCCESS;
                else if (p.risked > p.avoided) verdict = REFUSED_LIVE_FALSE;
                else if (!(falseRate > GUARD_RATE)) verdict = ADOPTED;
                else if (p.hours() >= MAX_HOURS) verdict = REFUSED_NO_EVIDENCE;
            }
        }
        if (verdict == WAITING) return verdict;
        HaleyWakeLayer layer = challengerLayer(data);
        if (verdict == ADOPTED && layer != null) {
            if (layer.kind == HaleyWakeLayer.RESCUE) rescueWins++;
            if (layer.kind == HaleyWakeLayer.SUPPRESS) suppressWins++;
            previous = current;
            current = challenger;
            // Counted against the base from here; a layer that replaced another starts with what the pair showed.
            reference = new Pair();
        }
        challenger = NONE;
        shadow = new Pair();
        shadowHour = -1;
        lastCode = verdict; lastHour = hour;
        save(data);
        return verdict;
    }

    /** The layer in use does worse than the base: back to the base by itself (kept as the one before, so Undo can bring it back). */
    boolean demote(File data, long hour) throws IOException {
        if (BASE.equals(current)) return false;
        Pair p = reference;
        if (p.lost < p.gained + DEMOTE_MARGIN && p.risked < p.avoided + DEMOTE_MARGIN) {
            // Not worse over this stretch of listening: the next stretch is counted afresh.
            if (p.hours() >= WATCH_HOURS) { reference = new Pair(); demotions = 0; save(data); }
            return false;
        }
        previous = current;
        current = BASE;
        reference = new Pair();
        demotions++;
        demotedHour = hour;
        lastCode = DEMOTED; lastHour = hour;
        save(data);
        return true;
    }

    boolean canUndo() { return !NONE.equals(previous) && !previous.equals(current); }

    /** The owner's Undo: the one before is in use again, and this one becomes the one before. */
    boolean undo(File data, long hour) throws IOException {
        if (!canUndo() || (!BASE.equals(previous) && HaleyWakeLayer.load(data, previous) == null)) return false;
        String was = current;
        current = previous;
        previous = was;
        reference = new Pair();
        challenger = NONE;
        shadow = new Pair();
        lastCode = UNDONE; lastHour = hour;
        save(data);
        return true;
    }

    /**
     * One moment both layers saw. [newer] and [older] say which would wake; [checker] is the
     * checker's verdict on the ring and [label] the episode's label (unknown when no panel
     * opened). A wake only the newer one makes is a gain when the checker agrees and otherwise
     * counts against it as a possible false wake; one only the older one makes is a loss when it
     * was a real wake and a false wake avoided when it was a false one.
     */
    static void pair(Pair p, boolean newer, boolean older, int checker, int label) {
        if (newer == older) return;
        if (newer) {
            if (checker == HaleyWakeWatcher.CHECKER_AGREE && label != HaleyWakeWatcher.LABEL_FALSE) p.gained++;
            else p.risked++;
        } else if (label == HaleyWakeWatcher.LABEL_POSITIVE) p.lost++;
        else if (label == HaleyWakeWatcher.LABEL_FALSE) p.avoided++;
    }
}
