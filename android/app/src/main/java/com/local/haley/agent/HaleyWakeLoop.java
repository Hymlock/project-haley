package com.local.haley.agent;

import java.io.File;
import java.io.IOException;

/**
 * The wake learning loop for the one active wake word: it watches and labels every wake, keeps
 * the real and the false ones as examples (their numbers, and a sealed recorded clip of each:
 * HaleyWakeClips; no words), and holds the one generation record that says what her detector
 * is made of (HaleyWakeAdoption). "Haley" has its own protected store: a word change never deletes it, it
 * simply pauses while a custom word is active and resumes exactly where it was. Exactly one
 * custom store exists; choosing another custom word (or going back to "Haley") erases it, and
 * the settings screen shows the warning first. Pause keeps everything; Off and Reset erase the
 * active word's store only. Plain Java, so it is tested on the PC.
 */
final class HaleyWakeLoop {
    static final String ACTIVE = "active", CHANGE = "change";

    /** What the Training subsection shows. */
    static final class Status {
        String wordId, stage, mode, state, version, lastChange;
        boolean haley, canUndo;
        /** This store is the one learning now; false for the one that is resting. */
        boolean active;
        /** Recorded clips kept (real wakes, false wakes) and the space they take. */
        int clipsReal, clipsFalse;
        long clipBytes;
        /** Examples kept, and the last training: its hour, what was decided (HaleyWakeAdoption codes) and from how many examples. */
        int samples, trainedCode, trainedCount, lastCode;
        long trainedHour, lastHour;
        double shadowHours;
        /** The committed phrase is not the word learning follows (no confirmed change yet). */
        boolean mismatch;
        long bytes;
        HaleyWakeStats stats;
    }

    final File root;
    final HaleyWakeBudget budget;
    private final Object lock = new Object();
    final HaleyWakeStore haley, custom;
    private final HaleyWakeWatcher watcher = new HaleyWakeWatcher();
    private HaleyWakeStore active;
    private HaleyWakePin pin;
    /** The committed phrase's word ID differs from the active store and no confirmed change says so. */
    private boolean mismatch;
    /** Bumped on every change of what may be collected (word, pin, pause, off, reset). */
    private long collection;
    /** Bumped whenever the layer the live detector should use may have changed. */
    private long generations;
    private long hour = -1, eligibleMs, shadowMs;
    private int hourWakes, hourRepeats, hourFalse;

    HaleyWakeLoop(File root, HaleyWakeBudget budget) {
        this.root = root;
        this.budget = budget;
        haley = new HaleyWakeStore(root, "haley", HaleyWakeWord.HALEY, lock);
        custom = new HaleyWakeStore(root, "custom", "", lock);
        // Construction only reads: unfinished erases are finished by the first write path.
        String saved = HaleyWakeFiles.read(new File(root, ACTIVE));
        String id = saved == null ? HaleyWakeWord.HALEY : saved.trim();
        active = !HaleyWakeWord.isHaley(id) && id.equals(custom.wordId()) ? custom : haley;
        pin = HaleyWakePin.spotter(active.wordId());
        resumeNumbering();
    }

    // ---- the one wake-word change transaction (warning, confirm, preference, activate) ----

    /**
     * True when changing to [phrase] erases learning: leaving a custom word, also for "Haley".
     * Haley's own store is never erased by a change.
     */
    boolean changeErases(String phrase) {
        String id = HaleyWakeWord.id(phrase);
        synchronized (lock) {
            return active == custom && !id.isEmpty() && !id.equals(custom.wordId()) && !custom.wordId().isEmpty();
        }
    }

    /**
     * Step 2 of the change, after the warning: records durably which change the owner
     * confirmed, before the phrase is committed. False (nothing recorded, nothing erased)
     * when this change erases learning and [eraseConfirmed] is not set.
     */
    boolean beginChange(String phrase, boolean eraseConfirmed) {
        String id = HaleyWakeWord.id(phrase);
        if (id.isEmpty()) return false;
        synchronized (lock) {
            if (changeErases(phrase) && !eraseConfirmed) return false;
            String token = Long.toHexString(System.nanoTime()) + "-" + (++changes);
            try {
                HaleyWakeFiles.writeDurably(new File(root, CHANGE), "from=" + active.wordId() + "\nto=" + id + "\ntoken=" + token + "\n");
                liveChange = token;
                return true;
            } catch (IOException unsaved) {
                return false;
            }
        }
    }

    /** The trial did not commit a phrase: the confirmed change is dropped, nothing erased. */
    void abortChange() {
        synchronized (lock) {
            liveChange = null;
            HaleyWakeFiles.deleteTree(new File(root, CHANGE));
        }
    }

    /**
     * The token of the change begun in this process whose trial is still underway (null: none).
     * reconcile() leaves that change alone: it is not a crash left behind.
     */
    private String liveChange;
    private long changes;

    /** True while a change begun here waits for its trial (tests and status). */
    boolean changePending() {
        synchronized (lock) { return readChange() != null; }
    }

    /**
     * Step 4, after the preference committed [committedPhrase]: learning follows it. Only a
     * change begun (and, where it erases, confirmed) for exactly this word is carried out.
     */
    boolean commitChange(String committedPhrase) {
        String id = HaleyWakeWord.id(committedPhrase);
        synchronized (lock) {
            // The trial is over either way. If this does not finish, the change file stays and
            // the next reconcile() finishes it (learning recovery pending, nothing erased early).
            liveChange = null;
            String[] change = readChange();
            if (change == null || !change[1].equals(id)) return false;
            boolean ok = switchTo(id);
            if (ok) HaleyWakeFiles.deleteTree(new File(root, CHANGE));
            return ok;
        }
    }

    /**
     * At start of watching: the committed phrase is the truth. A confirmed change cut short by
     * a crash is finished; anything else that would erase is never done here: learning then
     * waits (not watching) until a confirmed change.
     */
    void reconcile(String committedPhrase) {
        String id = HaleyWakeWord.id(committedPhrase);
        if (id.isEmpty()) return;
        synchronized (lock) {
            String[] change = readChange();
            if (change != null) {
                // A change whose trial is running right now in this process is not crash
                // recovery: the preference may not be committed yet. It is left for commitChange
                // or abortChange.
                if (liveChange != null && liveChange.equals(change[2])) {
                    mismatch = !id.equals(active.wordId());
                    return;
                }
                if (change[1].equals(id)) { commitChange(committedPhrase); return; }
                HaleyWakeFiles.deleteTree(new File(root, CHANGE));
            }
            if (id.equals(active.wordId())) { mismatch = false; return; }
            if (HaleyWakeWord.isHaley(id)) {
                // Haley never erases anything: the custom store waits for a confirmed change.
                mismatch = !custom.wordId().isEmpty();
                if (!mismatch) adopt(haley, id);
                return;
            }
            if (custom.wordId().isEmpty() && !custom.data.exists()) {
                // Nothing learned for any custom word: taking this one up erases nothing.
                if (custom.erase(carried(custom), id)) { adopt(custom, id); mismatch = false; }
                return;
            }
            mismatch = true;
        }
    }

    private String[] readChange() {
        String text = HaleyWakeFiles.read(new File(root, CHANGE));
        if (text == null) return null;
        String from = null, to = null, token = "";
        for (String line : text.split("\n")) {
            if (line.startsWith("from=")) from = line.substring(5).trim();
            if (line.startsWith("to=")) to = line.substring(3).trim();
            if (line.startsWith("token=")) token = line.substring(6).trim();
        }
        return from == null || to == null || to.isEmpty() ? null : new String[]{from, to, token};
    }

    /** Learning now follows word [id]; a different custom word's store is erased (confirmed). */
    private boolean switchTo(String id) {
        flush();
        forget();
        boolean ok = true;
        if (HaleyWakeWord.isHaley(id)) {
            if (!custom.wordId().isEmpty() || custom.mode() == HaleyWakeStore.Mode.ERASING) {
                ok = custom.erase(carried(custom), "");
            }
            adopt(haley, id);
        } else {
            if (!id.equals(custom.wordId()) || custom.mode() == HaleyWakeStore.Mode.ERASING) {
                ok = custom.erase(carried(custom), id);
            }
            adopt(custom, id);
        }
        mismatch = false;
        return ok;
    }

    private void adopt(HaleyWakeStore store, String id) {
        active = store;
        try { HaleyWakeFiles.writeDurably(new File(root, ACTIVE), id + "\n"); }
        catch (IOException unsaved) { /* the change file stays and finishes it next start */ }
        pin = HaleyWakePin.spotter(id);
        collection++;
        resumeNumbering();
    }

    /** The owner's Off is kept for the next custom word; anything else starts on (the default). */
    private static HaleyWakeStore.Mode carried(HaleyWakeStore store) {
        return store.mode() == HaleyWakeStore.Mode.OFF ? HaleyWakeStore.Mode.OFF : HaleyWakeStore.Mode.ON;
    }

    /** The detector now waking her for the active word. A mismatched word is ignored. */
    boolean setPin(HaleyWakePin next) {
        synchronized (lock) {
            if (next == null || !next.valid() || !next.wordId.equals(active.wordId())) return false;
            if (!next.equals(pin)) {
                // Records under the old pin keep their tag and are never counted or trained on again.
                flush();
                forget();
                pin = next;
                collection++;
            }
            return true;
        }
    }

    HaleyWakePin pin() { synchronized (lock) { return pin; } }
    HaleyWakeStore activeStore() { synchronized (lock) { return active; } }

    /** What the live detector uses for the active word now. */
    static final class Live {
        /** The layer in use (null: the pinned detector alone) and the challenger in the shadow (null: none). */
        HaleyWakeLayer current, challenger;
        float line = Float.NaN;
        boolean scored;
    }

    /** Changes whenever live() may answer differently; cheap, so the live detector can ask often. */
    long liveStamp() { synchronized (lock) { return collection * 1_000_003L + generations; } }

    /** The training job or the owner changed the generation record. */
    void changed() { synchronized (lock) { generations++; } }

    /**
     * The layer in use stays in use while learning is paused; the challenger runs only while it
     * is on. Off, erasing or a word waiting for its change: the pinned detector alone.
     */
    Live live() {
        synchronized (lock) {
            final Live l = new Live();
            l.line = pin.threshold;
            l.scored = pin.scored();
            if (mismatch || !active.settle()) return l;
            final boolean on = active.mode() == HaleyWakeStore.Mode.ON;
            final String tag = pin.tag();
            active.withData(active.epoch(), true, data -> {
                if (!data.isDirectory()) return;
                HaleyWakeAdoption a = HaleyWakeAdoption.load(data, tag);
                l.current = a.currentLayer(data);
                if (on) l.challenger = a.challengerLayer(data);
            });
            return l;
        }
    }
    String activeWord() { synchronized (lock) { return active.wordId(); } }

    private boolean watching() { return !mismatch && active.settle() && active.mode() == HaleyWakeStore.Mode.ON; }

    /**
     * What features may be collected for: changes on every word, pin, pause, off and reset.
     * Features captured under another key are dropped, never kept as examples.
     */
    long collectionKey() { synchronized (lock) { return watching() ? collection : -1; } }

    private void resumeNumbering() {
        final long[] last = {0};
        active.withData(active.epoch(), true, data -> {
            for (String[] r : new HaleyWakeLedger(data, budget).rows(HaleyWakeLedger.EPISODES)) {
                try { last[0] = Math.max(last[0], Long.parseLong(r[1])); } catch (RuntimeException damaged) { /* skipped */ }
            }
        });
        watcher.startAt(last[0] + 1);
        hour = -1; eligibleMs = shadowMs = 0; hourWakes = hourRepeats = hourFalse = 0;
    }

    // ---- watching (cheap; called from the wake service's own worker, never the audio thread) ----

    void frame(long session, long seq, float score, long now) {
        synchronized (lock) { if (watching() && pin.scored()) watcher.frame(session, seq, score, now); }
    }

    void rearm() { synchronized (lock) { watcher.rearm(); } }

    /** Listening time: eligible only when nothing was playing, ducked or muted and no frames were missed. */
    void listened(long ms, int focus, boolean gap, long hourIndex) { listened(ms, focus, gap, hourIndex, true); }

    /** [shadowed]: the challenger and the base saw these moments too (their paired time counts only then). */
    void listened(long ms, int focus, boolean gap, long hourIndex, boolean shadowed) {
        synchronized (lock) {
            if (!watching() || ms <= 0) return;
            if (hourIndex != hour) { flush(); hour = hourIndex; }
            if (focus == HaleyWakeWatcher.FOCUS_NONE && !gap) {
                eligibleMs += ms;
                if (shadowed) shadowMs += ms;
            }
            if (pendingAt >= 0 && (pendingMs += ms) > HaleyWakeWatcher.REPEAT_MS + 1000) expire(hourIndex);
            if (held != null && (heldMs += ms) > HaleyWakeWatcher.AGAIN_MS) settleHeld();
        }
    }

    /** A wake. Returns its attempt ID (0 when not watching). */
    long woke(long now, int focus, float[] features, long hourIndex) {
        return woke(now, focus, features, hourIndex, 0, collection);
    }

    /**
     * A wake from the wake service: [wakeGeneration] names this wake for its panel (its end
     * is bound to it); [featureKey] is the collectionKey() the features were captured under.
     */
    long woke(long now, int focus, float[] features, long hourIndex, long wakeGeneration, long featureKey) {
        synchronized (lock) {
            if (!watching()) return 0;
            if (hourIndex != hour) { flush(); hour = hourIndex; }
            float[] kept = featureKey == collection ? features : null;
            HaleyWakeWatcher.Episode previous = watcher.wake(now, focus, pin.scored() ? pin.threshold : Float.NaN, kept);
            if (previous != null) close(previous);
            if (pendingAt >= 0) {
                if (now >= pendingAt && now - pendingAt <= HaleyWakeWatcher.REPEAT_MS) {
                    pendingAt = -1; openHeldBack = pendingHeldBack; openTaken = pendingTaken;
                    watcher.afterShadow(watcher.openAttempt());
                }
                else expire(hourIndex);
            }
            if (held != null) {
                if (heldMs <= HaleyWakeWatcher.AGAIN_MS) { linked = held; linkedAttempt = watcher.openAttempt(); held = null; }
                else settleHeld();
            }
            openGeneration = wakeGeneration;
            return watcher.openAttempt();
        }
    }

    private long openGeneration;

    /** The panel of wake [wakeGeneration] closed: ends that attempt only, never a newer one. */
    void endedFor(long wakeGeneration) {
        synchronized (lock) {
            if (wakeGeneration != openGeneration) return;
            ended(watcher.openAttempt());
        }
    }

    long openAttempt() { synchronized (lock) { return watcher.openAttempt(); } }
    /** The attempt of wake [wakeGeneration] while it is still the open one, else 0. */
    long attemptOf(long wakeGeneration) { synchronized (lock) { return wakeGeneration != 0 && wakeGeneration == openGeneration ? watcher.openAttempt() : 0; } }
    void carriedOut(long attempt) { synchronized (lock) { watcher.carriedOut(attempt); } }
    void dismissed(long attempt, int proxy) { synchronized (lock) { watcher.dismissed(attempt, proxy); } }
    void falseWake(long attempt) { synchronized (lock) { watcher.falseWake(attempt); } }
    void cutOff(long attempt) { synchronized (lock) { watcher.cutOff(attempt); } }
    void heard(long attempt, String words, long msAfterWake) { synchronized (lock) { watcher.heard(attempt, words, msAfterWake); } }
    void checker(long attempt, int result) { synchronized (lock) { watcher.checker(attempt, result); } }
    /** The wake's example: the detector's score then and the frozen extractor's features of the loop's ring. */
    void example(long attempt, float base, float[] x, int version) { synchronized (lock) { watcher.example(attempt, base, x, version); } }
    /** With the wake's recorded clip, already sealed (HaleyWakeClips.make); it is kept only when the wake gets a label. */
    void example(long attempt, float base, float[] x, int version, byte[] clip) { synchronized (lock) { watcher.example(attempt, base, x, version, clip); } }
    /** Nothing could be heard after this wake for a technical reason: it is not a false wake, it is not known. */
    void technical(long attempt) { synchronized (lock) { watcher.technical(attempt); } }

    /**
     * A moment she did not wake on, but the base or the challenger would have (seen in the
     * shadow, on the same frames): counted for Step C and for the base reference, never a wake.
     */
    void shadowed(float base, float[] x, int checker, long hourIndex) { shadowed(base, x, checker, hourIndex, -1); }

    /** [now]: when the moment was (elapsed ms), so a wake soon after can be told as the owner saying it again; -1 not known. */
    void shadowed(float base, float[] x, int checker, long hourIndex, long now) {
        synchronized (lock) {
            if (!watching() || x == null) return;
            expire(hourIndex);
            final HaleyWakePin p = pin;
            active.withData(active.epoch(), false, data -> {
                HaleyWakeAdoption a = HaleyWakeAdoption.load(data, p.tag());
                HaleyWakeLayer cur = a.currentLayer(data), ch = a.challengerLayer(data);
                boolean baseWakes = p.scored() && base > p.threshold;
                if (cur == null ? baseWakes : cur.wakes(base, x)) return; // she would have woken: not a shadow moment
                boolean counted = false;
                boolean waits = checker != HaleyWakeWatcher.CHECKER_AGREE && now >= 0 && HaleyWakeWatcher.REPEAT_CONFIRMS;
                boolean heldBack = cur != null && baseWakes, taken = ch != null && ch.wakes(base, x);
                if (waits && (heldBack || taken)) {
                    // Not counted yet: a real wake within REPEAT_MS (the owner saying it again) makes it a real one,
                    // anything else a moment that was probably not her name.
                    pendingAt = now; pendingMs = 0; pendingHeldBack = heldBack; pendingTaken = taken;
                } else {
                    if (heldBack && checker == HaleyWakeWatcher.CHECKER_AGREE) { a.reference.lost++; counted = true; }
                    if (taken) { HaleyWakeAdoption.pair(a.shadow, true, false, checker, HaleyWakeWatcher.LABEL_UNKNOWN); counted = true; }
                }
                if (counted) { a.save(data); settle(a, data, hourIndex); }
            });
        }
    }

    /** A moment only the challenger would have taken, waiting for the owner's repeat: when it was, and listening since. */
    private long pendingAt = -1, pendingMs;
    /** What the waiting moment was: one the layer in use held back that the base would have taken, one only the challenger would take. */
    private boolean pendingHeldBack, pendingTaken, openHeldBack, openTaken;

    /**
     * No wake followed in time: it was probably not her name. Against the challenger that is a
     * possible false wake; for the layer in use it is a false wake it kept her from.
     */
    private void expire(long hourIndex) {
        if (pendingAt < 0) return;
        pendingAt = -1;
        final HaleyWakePin p = pin;
        final boolean heldBack = pendingHeldBack, taken = pendingTaken;
        active.withData(active.epoch(), false, data -> {
            HaleyWakeAdoption a = HaleyWakeAdoption.load(data, p.tag());
            boolean counted = false;
            if (taken && !HaleyWakeAdoption.NONE.equals(a.challenger)) { a.shadow.risked++; counted = true; }
            if (heldBack && !HaleyWakeAdoption.BASE.equals(a.current)) { a.reference.avoided++; counted = true; }
            if (!counted) return;
            a.save(data);
            settle(a, data, hourIndex);
        });
    }

    /** Step C and the base reference, after new evidence. */
    private void settle(HaleyWakeAdoption a, File data, long hourIndex) throws IOException {
        double rate = HaleyWakeStats.from(new HaleyWakeLedger(data, budget), pin.tag(), eligibleMs).rate();
        int verdict = a.judge(data, hourIndex, rate);
        boolean demoted = a.demote(data, hourIndex);
        if (demoted || (verdict != HaleyWakeAdoption.NOTHING && verdict != HaleyWakeAdoption.WAITING)) generations++;
    }

    /** The attempt ended (the panel closed). Its labels go to the ledgers. */
    void ended(long attempt) {
        synchronized (lock) {
            HaleyWakeWatcher.Episode e = watcher.end(attempt);
            if (e != null && watching()) close(e);
        }
    }

    /** A wake is over (its panel closed, or the next wake came first): its label is written, or waits a few seconds. */
    private void close(HaleyWakeWatcher.Episode e) {
        if (linked != null) {
            // She was woken again right after an unanswered wake: a request now makes that first wake real.
            HaleyWakeWatcher.Episode first = linked;
            linked = null;
            if (e.attempt == linkedAttempt && e.proxy == HaleyWakeWatcher.PROXY_CARRIED_OUT && !e.denied) first.confirmed = true;
            record(first);
        }
        if (e.eligible && (e.explicitFalseWake || (!e.technical && !e.denied
                && e.checker != HaleyWakeWatcher.CHECKER_AGREE && HaleyWakeWatcher.SILENCE_IS_FALSE
                && (e.proxy == HaleyWakeWatcher.PROXY_SILENCE || e.proxy == HaleyWakeWatcher.PROXY_STOPPED)))) {
            // Give an explicit false wake or unanswered wake a short window for a successful re-wake.
            settleHeld();
            held = e; heldMs = 0;
            return;
        }
        record(e);
    }

    /** An unanswered wake waiting to see whether she is woken again at once, and the one that then followed it. */
    private HaleyWakeWatcher.Episode held, linked;
    private long heldMs, linkedAttempt;

    /**
     * Pause, Off, Reset, another word or another detector: the open wake and every wake or
     * moment still waiting for its label are dropped, so nothing is ever written under a word
     * or a detector it did not belong to.
     */
    private void forget() {
        watcher.reset();
        held = null; linked = null;
        pendingAt = -1; pendingHeldBack = pendingTaken = openHeldBack = openTaken = false;
    }

    private void settleHeld() {
        HaleyWakeWatcher.Episode e = held;
        held = null;
        if (e != null) record(e);
    }

    private void record(HaleyWakeWatcher.Episode e) {
        final HaleyWakePin p = pin;
        final String tag = p.tag();
        final int label = e.label();
        final long at = hour;
        boolean kept = active.withData(active.epoch(), false, data -> {
            HaleyWakeLedger ledger = new HaleyWakeLedger(data, budget);
            ledger.append(HaleyWakeLedger.EPISODES, HaleyWakeWatcher.row(tag, e));
            ledger.append(HaleyWakeLedger.PROXIES, tag + "," + e.attempt + "," + e.proxy);
            if (e.denied) ledger.append(HaleyWakeLedger.DENIALS, tag + "," + e.attempt + "," + (label == HaleyWakeWatcher.LABEL_FALSE ? 1 : 0));
            if (label == HaleyWakeWatcher.LABEL_POSITIVE) {
                ledger.append(HaleyWakeLedger.POSITIVES, tag + "," + e.attempt + "," + HaleyWakeWatcher.features(e.features));
            }
            if (e.x == null) return;
            // The example itself: a real wake or a false one, as numbers and as its recorded clip.
            // A wake nothing certain is known about teaches nothing and its clip is dropped here.
            if (label != HaleyWakeWatcher.LABEL_UNKNOWN) {
                HaleyWakeUse.add(data, budget, tag, e.version, label == HaleyWakeWatcher.LABEL_POSITIVE, e.attempt, e.base, e.x);
                HaleyWakeClips.add(data, budget, label == HaleyWakeWatcher.LABEL_POSITIVE, e.attempt, e.clip);
            }
            // She woke on this moment. Would the base have, and would the challenger?
            HaleyWakeAdoption a = HaleyWakeAdoption.load(data, tag);
            HaleyWakeLayer cur = a.currentLayer(data), ch = a.challengerLayer(data);
            boolean counted = false;
            if (cur != null) {
                // She woke where the base alone would not have: a real wake it gained, or a false one it let in.
                boolean baseWakes = p.scored() ? e.base > p.threshold : e.checker == HaleyWakeWatcher.CHECKER_AGREE;
                if (!baseWakes && label == HaleyWakeWatcher.LABEL_FALSE) { a.reference.risked++; counted = true; }
                else if (!baseWakes && label == HaleyWakeWatcher.LABEL_POSITIVE) { a.reference.gained++; counted = true; }
            }
            if (ch != null && e.eligible) {
                long before = a.shadow.lost + a.shadow.avoided;
                HaleyWakeAdoption.pair(a.shadow, ch.wakes(e.base, e.x), true, e.checker, label);
                counted |= a.shadow.lost + a.shadow.avoided != before;
            }
            if (e.afterShadow) {
                // The moment just before this wake that she did not wake on: the owner saying it
                // again and being answered makes it a real wake (the challenger gains it; the layer
                // in use lost it). A false wake makes it a false one; a wake nothing certain is
                // known about leaves it uncounted.
                if (ch != null && openTaken) {
                    if (label == HaleyWakeWatcher.LABEL_POSITIVE) { a.shadow.gained++; counted = true; }
                    else if (label == HaleyWakeWatcher.LABEL_FALSE) { a.shadow.risked++; counted = true; }
                }
                if (cur != null && openHeldBack) {
                    if (label == HaleyWakeWatcher.LABEL_POSITIVE) { a.reference.lost++; counted = true; }
                    else if (label == HaleyWakeWatcher.LABEL_FALSE) { a.reference.avoided++; counted = true; }
                }
            }
            if (counted) { a.save(data); settle(a, data, at); }
        });
        if (kept && e.eligible) {
            hourWakes++;
            if (e.repeat == 1) hourRepeats++;
            if (label == HaleyWakeWatcher.LABEL_FALSE) hourFalse++;
        }
    }

    /** Writes the current hour's totals (on hour change, pause, word change and stop). */
    void flush() {
        synchronized (lock) {
            if (hour >= 0 && (eligibleMs > 0 || hourWakes > 0)) {
                final String row = hour + "," + pin.tag() + "," + eligibleMs + "," + hourWakes + "," + hourRepeats + "," + hourFalse;
                final long paired = shadowMs, at = hour;
                active.withData(active.epoch(), true, data -> {
                    new HaleyWakeLedger(data, budget).append(HaleyWakeLedger.HOURS, row);
                    if (paired <= 0 || active.mode() != HaleyWakeStore.Mode.ON) return;
                    HaleyWakeAdoption a = HaleyWakeAdoption.load(data, pin.tag());
                    if (HaleyWakeAdoption.NONE.equals(a.challenger) && HaleyWakeAdoption.BASE.equals(a.current)) return;
                    if (!HaleyWakeAdoption.NONE.equals(a.challenger)) a.shadow.ms += paired;
                    if (!HaleyWakeAdoption.BASE.equals(a.current)) a.reference.ms += paired;
                    a.save(data);
                    settle(a, data, at);
                });
            }
            eligibleMs = shadowMs = 0; hourWakes = hourRepeats = hourFalse = 0;
        }
    }

    // ---- the owner's controls (Training subsection), always on the active word ----

    /**
     * The clear button for the recorded clips of Haley's own learning ([ofHaley]) or the custom
     * word's: the clips are deleted, what was learned from them stays. Nothing else is touched.
     */
    /** The kept clips of both words, for the owner's own export; nothing else reads them out. */
    java.util.List<java.util.Map<String, Object>> clips() {
        java.util.List<java.util.Map<String, Object>> out = new java.util.ArrayList<>();
        synchronized (lock) {
            for (HaleyWakeStore store : new HaleyWakeStore[] {haley, custom})
                for (HaleyWakeClips.Entry e : HaleyWakeClips.list(store.data))
                    out.add(java.util.Map.of("id", (store == haley ? "haley/" : "custom/") + e.file.getName(),
                            "haley", store == haley, "real", e.real, "at", e.file.lastModified()));
        }
        return out;
    }

    /** One of those as an ordinary WAV, or null when it is gone or cannot be opened. */
    byte[] clipWav(String id, HaleyWakeClips.Seal seal) {
        synchronized (lock) {
            for (HaleyWakeStore store : new HaleyWakeStore[] {haley, custom})
                for (HaleyWakeClips.Entry e : HaleyWakeClips.list(store.data))
                    if (id.equals((store == haley ? "haley/" : "custom/") + e.file.getName()))
                        return HaleyWakeClips.wav(HaleyWakeClips.sound(seal, e.file));
        }
        return null;
    }

    boolean clearClips(boolean ofHaley) {
        synchronized (lock) {
            HaleyWakeStore store = ofHaley ? haley : custom;
            // Wakes still waiting for their label keep the label and lose the clip.
            if (store == active) { if (held != null) held.clip = null; if (linked != null) linked.clip = null; }
            if (!store.data.isDirectory()) return true;
            return store.withData(store.epoch(), true, HaleyWakeClips::clear);
        }
    }

    boolean pause() {
        synchronized (lock) { flush(); forget(); collection++; return active.setMode(HaleyWakeStore.Mode.PAUSED); }
    }

    boolean resume() { synchronized (lock) { generations++; return active.setMode(HaleyWakeStore.Mode.ON); } }

    /** Off: stops and erases what she learned for the active word. */
    boolean off() { synchronized (lock) { drop(); return active.erase(HaleyWakeStore.Mode.OFF, null); } }

    /** Reset: erases what she learned for the active word and keeps learning on. */
    boolean reset() { synchronized (lock) { drop(); return active.erase(HaleyWakeStore.Mode.ON, null); } }

    /** Undo last change: the layer in use before this one (or the pinned detector alone) is in use again. */
    boolean undo() { return undo(Math.max(0, hour)); }

    boolean undo(long hourIndex) {
        synchronized (lock) {
            final boolean[] done = {false};
            final String tag = pin.tag();
            active.withData(active.epoch(), true, data -> done[0] = HaleyWakeAdoption.load(data, tag).undo(data, hourIndex));
            if (done[0]) generations++;
            return done[0];
        }
    }

    private void drop() {
        forget();
        collection++;
        hour = -1; eligibleMs = shadowMs = 0; hourWakes = hourRepeats = hourFalse = 0;
    }

    /** Strictly read-only: never switches words, settles, erases or writes anything. */
    Status status(String committedPhrase) {
        synchronized (lock) { return status(active == haley, committedPhrase); }
    }

    /**
     * What the Training subsection shows for Haley's own store ([ofHaley]) or the custom word's,
     * whichever is learning now. Strictly read-only: a store that is resting or paused is only
     * read, never settled, resumed or written.
     */
    Status status(boolean ofHaley, String committedPhrase) {
        synchronized (lock) {
            HaleyWakeStore store = ofHaley ? haley : custom;
            Status s = new Status();
            s.active = store == active;
            String committed = HaleyWakeWord.id(committedPhrase);
            s.mismatch = s.active && (mismatch || (!committed.isEmpty() && !committed.equals(active.wordId())));
            s.wordId = store.wordId();
            s.haley = ofHaley;
            HaleyWakeStore.Mode m = store.mode();
            s.mode = m.name().toLowerCase(java.util.Locale.ROOT);
            boolean readable = m != HaleyWakeStore.Mode.ERASING && store.data.isDirectory();
            // The generation record is read as it is: the pin is checked only for the store that is learning now.
            HaleyWakeAdoption a = readable ? HaleyWakeAdoption.load(store.data, s.active ? pin.tag() : null) : new HaleyWakeAdoption();
            boolean layer = !HaleyWakeAdoption.BASE.equals(a.current), shadow = !HaleyWakeAdoption.NONE.equals(a.challenger);
            s.stage = layer ? (ofHaley ? "trained model with what she learned" : "trained head in use")
                    : shadow || a.trainedCount >= 0 ? "training"
                    : !s.active ? "" : HaleyWakePin.SPOTTER.equals(pin.detector) ? "spotter only" : "trained model";
            s.state = m == HaleyWakeStore.Mode.ERASING ? "erasing" : m == HaleyWakeStore.Mode.OFF ? "off"
                    : !s.active ? "resting" : m == HaleyWakeStore.Mode.PAUSED ? "paused" : s.mismatch ? "waiting for word change"
                    : a.quarantined() ? "quarantined" : shadow ? "waiting for evidence" : a.trainedCount >= 0 || layer ? "learning" : "watching";
            s.version = s.active ? pin.version() + (layer ? " + learned " + a.current.substring(0, 6) : "") : "";
            s.lastChange = "";
            s.lastCode = a.lastCode; s.lastHour = a.lastHour;
            s.trainedCode = a.trainedCode; s.trainedHour = a.trainedHour; s.trainedCount = a.trainedCount;
            s.shadowHours = a.shadow.hours();
            s.canUndo = s.active && a.canUndo();
            s.bytes = HaleyWakeBudget.used(store.data);
            s.samples = readable ? HaleyWakeUse.count(store.data) : 0;
            if (readable) {
                s.clipsReal = HaleyWakeClips.count(store.data, true);
                s.clipsFalse = HaleyWakeClips.count(store.data, false);
                s.clipBytes = HaleyWakeClips.bytes(store.data);
            }
            s.stats = readable ? HaleyWakeStats.from(new HaleyWakeLedger(store.data, budget), s.active ? pin.tag() : null, s.active ? eligibleMs : 0)
                    : new HaleyWakeStats(0, 0, 0, 0);
            return s;
        }
    }
}
