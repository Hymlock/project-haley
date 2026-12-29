package com.local.haley.agent;

import android.content.Context;
import android.media.AudioManager;
import android.os.SystemClock;
import java.io.File;
import java.lang.reflect.Method;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;

/**
 * Android side of the wake learning loop, and the one place every signal enters it: the
 * detector's frame scores and its pin, listening time, each wake and its ring, the words said
 * after it, how its panel or conversation ended, and the shadow moments. The audio thread only
 * copies samples into RAM rings, reads the layer in use (a small head) and posts events;
 * the checker, the extractor and every file write run on one worker thread. Any failure here
 * is swallowed: learning can spoil its own labels, never wake itself. State lives in
 * no-backup storage. The only audio kept is the recorded clip of a wake that got a label
 * (owner, Dec 13): the 2.5 s up to the wake, sealed (HaleyWakeClips), in the same no-backup
 * folder, never exported or sent; everything else heard stays in RAM and is wiped.
 *
 * One wake phrase, ever: the phrase committed in HaleyWakePreference (what the detector uses)
 * is the only source of truth. Status only reads. The learned word changes only inside the
 * change transaction (warning, confirm, beginChange, the preference committed, commitChange),
 * run in that order on the wake trial's own thread.
 */
final class HaleyWakeLearning {
    private static final ScheduledExecutorService worker = Executors.newSingleThreadScheduledExecutor(r -> {
        Thread t = new Thread(r, "haley-wake-learning");
        t.setPriority(Thread.MIN_PRIORITY);
        return t;
    });
    private static final Object change = new Object();
    private static final HaleyWakeFeatures features = new HaleyWakeFeatures();
    private static volatile HaleyWakeLoop loop;
    private static volatile int focus;
    /** collectionKey() of the loop as last seen by the worker; -1: collect nothing. */
    private static volatile long collecting = -1;
    private static volatile long wakeGeneration;
    private static volatile boolean reconciled;
    /** Guards the feature ring against pause, off or a word change: no stale step after a clear. */
    private static final Object ring = new Object();
    /** The wake that is opening the panel, until that panel claims it. */
    private static volatile long panelGeneration, panelAt;
    /** A wake older than this when a panel opens did not open that panel. */
    static final long PANEL_CLAIM_MS = 10_000;
    private static long focusAt, heardMs;
    /** When the detector last took a wake (elapsed ms; 0: none yet). Training yields to it. */
    private static volatile long lastWakeAt;

    static final int RATE = 16000;
    static final int RING_SAMPLES = HaleyWakeChecker.RING_MS * RATE / 1000, TAIL_SAMPLES = HaleyWakeChecker.TAIL_MS * RATE / 1000;
    /** A shadow moment is put to the checker this long after it, unless a wake came (then it was the same word). */
    static final long SHADOW_WAIT_MS = 1000, SHADOW_APART_MS = 1500;
    /** A wake panel closed sooner than this with nothing said was put away by hand (a swipe), later it timed out (silence). */
    static final long SWIPE_MS = 5000;
    /** A request the owner stops this soon after the wake is not proof the wake was real (HaleyWakeWatcher.Episode.cutOff). */
    static final long CUT_OFF_MS = 15_000;
    /** Words reach said() about this long after they were spoken (recognition); denials count from when they were spoken. */
    static final long RECOGNITION_MS = 1500;
    /** The loop's own audio ring (RAM only): the ring before each wake plus its tail, and a little room. */
    private static final HaleyWakeTape tape = new HaleyWakeTape(RING_SAMPLES + TAIL_SAMPLES + RATE);
    /** The newest frame scores (session, sequence, score, time), handed to the loop at each wake. */
    private static final int FRAMES = 64;
    private static final long[] frameSession = new long[FRAMES], frameSeq = new long[FRAMES], frameAt = new long[FRAMES];
    private static final float[] frameScore = new float[FRAMES];
    private static int frameHead, frameCount;
    /** What the live detector uses now (the layer in use and the challenger), as last read by the worker. */
    private static volatile HaleyWakeLoop.Live live;
    private static long liveStamp = Long.MIN_VALUE;
    /** A wake whose ring is taken when the recorder lets go (after its tail). */
    private static final class Wake {
        final long generation;
        final float base;
        Wake(long generation, float base) { this.generation = generation; this.base = base; }
    }
    private static volatile Wake pendingWake;
    private static volatile int tailLeft;
    /** A moment she did not wake on but the base or the challenger would have, waiting for the checker. */
    private static volatile long shadowAt, lastShadowAt;
    private static volatile float shadowBase;
    private static volatile float[] shadowX;
    /** The custom word's challenger runs as a stream on the worker, only while charging. */
    private static HaleyWakeExtractor shadowStream;
    private static volatile long streamFrom = -1;
    private static long streamQuietUntil;
    /** The wake whose words were last heard, and when its panel or conversation opened. */
    private static volatile long saidFor, claimedGeneration, claimedAt, falseFor;

    private HaleyWakeLearning() { }

    static HaleyWakeLoop loop(Context c) {
        HaleyWakeLoop l = loop;
        if (l != null) return l;
        synchronized (HaleyWakeLearning.class) {
            if (loop == null) {
                File root = new File(c.getApplicationContext().getNoBackupFilesDir(), "wake-learning");
                loop = new HaleyWakeLoop(root, new HaleyWakeBudget());
            }
            return loop;
        }
    }

    /** The committed wake phrase (HaleyWakePreference in the voice build; "Haley" otherwise). */
    static String committedPhrase(Context c) {
        try {
            Class<?> type = Class.forName("com.local.haley.agent.HaleyWakePreference");
            Object preference = type.getDeclaredConstructor(Context.class).newInstance(c.getApplicationContext());
            Method active = type.getDeclaredMethod("active");
            active.setAccessible(true);
            Object candidate = active.invoke(preference);
            Method label = candidate.getClass().getDeclaredMethod("label");
            label.setAccessible(true);
            Object text = label.invoke(candidate);
            return text instanceof String s && !s.isBlank() ? s : "Haley";
        } catch (ReflectiveOperationException | RuntimeException | LinkageError none) {
            return "Haley";
        }
    }

    private static long hour() { return System.currentTimeMillis() / 3_600_000L; }

    private static void post(Context c, Runnable work) {
        final Context app = c.getApplicationContext();
        try {
            worker.execute(() -> {
                try {
                    HaleyWakeLoop l = loop(app);
                    if (!reconciled) {
                        // Follows the committed phrase; never erases unless a confirmed change says so.
                        synchronized (change) { l.reconcile(committedPhrase(app)); }
                        reconciled = true;
                    }
                    work.run();
                    collectUnder(l.collectionKey());
                    long stamp = l.liveStamp();
                    if (stamp != liveStamp || live == null) { live = l.live(); liveStamp = stamp; }
                } catch (RuntimeException ignored) { /* never touches wake */ }
            });
        } catch (RuntimeException rejected) { /* worker gone: nothing noted */ }
    }

    /** Audio thread: one chunk of listened audio (16 kHz mono). Cheap; audio is never kept. */
    static void listened(Context c, float[] pcm, int n) {
        try {
            long now = SystemClock.elapsedRealtime();
            synchronized (ring) { if (collecting >= 0) features.add(pcm, n, Float.NaN, now); }
            if (collecting >= 0) tape.write(pcm, n);
            if (now - focusAt > 1000) { focusAt = now; focus = focusNow(c); }
            final long moment = shadowAt;
            if (moment != 0 && now - moment >= SHADOW_WAIT_MS) {
                // The checker hears the moment with its tail; the ring is copied here and worked on elsewhere.
                final float[] heard = tape.last(RING_SAMPLES + TAIL_SAMPLES);
                final float base = shadowBase;
                final float[] x = shadowX;
                shadowAt = 0; shadowX = null; lastShadowAt = now;
                final Context app = c.getApplicationContext();
                post(c, () -> shadowMoment(app, base, x, heard, moment));
            }
            heardMs += n * 1000L / 16000L;
            if (heardMs >= 1000) {
                final long ms = heardMs;
                final int f = focus;
                heardMs = 0;
                final HaleyWakeLoop.Live l = live;
                final boolean streaming = l != null && l.current == null && l.challenger != null
                        && l.challenger.kind == HaleyWakeLayer.DETECTOR;
                final float[] chunk = streaming ? tape.since(streamFrom) : null;
                streamFrom = streaming ? tape.written() : -1;
                final Context app = c.getApplicationContext();
                post(c, () -> {
                    boolean seen = l != null && (l.scored || l.current != null);
                    if (streaming) seen = shadowStream(app, l.challenger, chunk);
                    else closeStream();
                    loop.listened(ms, f, false, hour(), seen);
                });
            }
        } catch (RuntimeException ignored) { /* never touches wake */ }
    }

    /** Audio thread: the detector took a wake. Returns this wake's generation for its panel. */
    static long woke(Context c) {
        try {
            final long now = SystemClock.elapsedRealtime();
            lastWakeAt = now;
            final int f = focusNow(c);
            final long key;
            final float[] x;
            synchronized (ring) {
                key = collecting;
                x = key >= 0 ? features.latest() : null;
            }
            final long generation = ++wakeGeneration;
            panelAt = now;
            panelGeneration = generation;
            // The frame scores before this wake go with it (the loop's "wakes you had to repeat"), then start afresh.
            final int count;
            final long[] sessions = new long[FRAMES], seqs = new long[FRAMES], ats = new long[FRAMES];
            final float[] scores = new float[FRAMES];
            synchronized (frameScore) {
                count = frameCount;
                for (int i = 0; i < count; i++) {
                    int at = (frameHead - count + i + FRAMES) % FRAMES;
                    sessions[i] = frameSession[at]; seqs[i] = frameSeq[at]; ats[i] = frameAt[at]; scores[i] = frameScore[at];
                }
                frameCount = 0;
            }
            shadowAt = 0; shadowX = null; // the same word, not a moment of its own
            tailLeft = TAIL_SAMPLES;
            pendingWake = new Wake(generation, count == 0 ? Float.NaN : scores[count - 1]);
            post(c, () -> {
                for (int i = 0; i < count; i++) loop.frame(sessions[i], seqs[i], scores[i], ats[i]);
                loop.woke(now, f, x, hour(), generation, key);
            });
            return generation;
        } catch (RuntimeException ignored) {
            return 0;
        }
    }

    /** True when a wake was taken in the last [ms] (HaleyWakeSchedule: training yields to the owner). */
    static boolean wokeWithin(long ms) {
        long at = lastWakeAt;
        return at != 0 && SystemClock.elapsedRealtime() - at < ms;
    }

    /** The recorder ended or re-armed: scores and the feature ring start afresh. */
    static void rearm(Context c) {
        synchronized (ring) { features.clear(); }
        synchronized (frameScore) { frameCount = 0; }
        final Wake wake = pendingWake;
        pendingWake = null;
        // The wake's ring (2.5 s before it and its tail) is copied for the worker; the tape is wiped at handoff.
        final int tail = TAIL_SAMPLES - Math.max(0, tailLeft);
        final float[] heard = wake == null ? null : tape.last(RING_SAMPLES + tail);
        tailLeft = 0;
        tape.wipe();
        streamFrom = -1;
        shadowAt = 0; shadowX = null;
        final Context app = c.getApplicationContext();
        post(c, () -> loop.rearm());
        if (wake != null && heard != null) post(c, () -> wakeRing(app, wake, heard, heard.length - tail));
    }

    /** Audio thread: the detector's score for one completed frame (kept in RAM only). */
    static void frame(long session, long seq, float score) {
        synchronized (frameScore) {
            frameSession[frameHead] = session; frameSeq[frameHead] = seq; frameScore[frameHead] = score;
            frameAt[frameHead] = SystemClock.elapsedRealtime();
            frameHead = (frameHead + 1) % FRAMES;
            if (frameCount < FRAMES) frameCount++;
        }
    }

    /** Audio thread: what the recorder heard just after a wake, up to the checker's tail. */
    static void after(short[] pcm, int n) {
        try {
            int take = Math.min(n, tailLeft);
            if (take <= 0 || pendingWake == null) return;
            tape.write(take == n ? pcm : java.util.Arrays.copyOf(pcm, take), take);
            tailLeft -= take;
        } catch (RuntimeException ignored) { /* never touches wake */ }
    }

    /** The detector now listening for the committed word: its kind (HaleyWakePin.SPOTTER or TRAINED), model hash and exact line. */
    static void detector(Context c, String kind, String modelHash, float line) {
        post(c, () -> {
            HaleyWakeLoop l = loop;
            String word = l.activeWord();
            l.setPin(HaleyWakePin.SPOTTER.equals(kind) ? HaleyWakePin.spotter(word)
                    : new HaleyWakePin(HaleyWakePin.TRAINED, word, modelHash, line, 1));
        });
    }

    /** True when the active custom word's own trained head is the detector (the spotter is then its checker and fallback). */
    static boolean headDetects() {
        HaleyWakeLoop.Live l = live;
        return l != null && !l.scored && l.current != null && l.current.kind == HaleyWakeLayer.DETECTOR;
    }

    /** Features of the frame being judged, read only when a layer needs them. */
    interface Frame { float[] features(); }

    /**
     * Audio thread: is this completed frame a wake? [heard] is the pinned model's own answer for
     * "Haley" (false for a custom word, whose head decides). With nothing learned this is
     * [heard], untouched. The layer in use may hold a wake back or take one from its floor up;
     * the challenger never wakes her: a moment only it (or only the base) would take is noted
     * for the checker.
     */
    static boolean judge(float score, boolean heard, Frame frame) {
        HaleyWakeLoop.Live l = live;
        if (l == null) return heard;
        HaleyWakeLayer cur = l.current, ch = l.challenger;
        if (cur != null && cur.kind == HaleyWakeLayer.DETECTOR) {
            if (l.scored) return heard;
            float[] x = frame.features();
            return x != null && cur.wakes(Float.NaN, x);
        }
        if (!l.scored || (cur == null && ch == null)) return heard;
        float floor = Float.POSITIVE_INFINITY;
        if (cur != null) floor = Math.min(floor, cur.floor);
        if (ch != null && ch.kind != HaleyWakeLayer.DETECTOR) floor = Math.min(floor, ch.floor);
        if (!(score > floor)) return cur == null && heard;
        float[] x = frame.features();
        if (x == null) return heard;
        boolean wake = cur == null ? heard : cur.wakes(score, x);
        if (!wake && shadowAt == 0) {
            long now = SystemClock.elapsedRealtime();
            boolean baseOnly = heard, challengerOnly = ch != null && ch.kind != HaleyWakeLayer.DETECTOR && ch.wakes(score, x);
            if ((baseOnly || challengerOnly) && now - lastShadowAt >= SHADOW_APART_MS) { shadowBase = score; shadowX = x; shadowAt = now; }
        }
        return wake;
    }

    /**
     * Worker: a wake's ring goes to the checker and the frozen extractor. Its numbers and its
     * sealed clip wait with the wake until it has a label (a wake nothing is known about keeps
     * neither); the ring in RAM is wiped.
     */
    private static void wakeRing(Context app, Wake wake, float[] heard, int upToWake) {
        try {
            long attempt = loop.attemptOf(wake.generation);
            if (attempt == 0) return;
            HaleyWakeChecker checker = HaleyWakeParts.checker(app);
            loop.checker(attempt, checker == null ? HaleyWakeWatcher.CHECKER_NOT_RUN : checker.check(heard, heard.length));
            HaleyWakeExtractor extractor = HaleyWakeParts.extractor(app);
            if (extractor == null) return;
            try {
                int upTo = Math.max(1, upToWake);
                loop.example(attempt, wake.base, extractor.features(heard, upTo), extractor.version(), HaleyWakeClips.make(HaleyWakeClipKey.seal(), heard, upTo));
            } finally { extractor.close(); }
        } catch (RuntimeException | LinkageError | OutOfMemoryError ignored) {
            // no label for this wake
        } finally {
            java.util.Arrays.fill(heard, 0f);
        }
    }

    /** Worker: a moment only the base or only the challenger would have taken; the checker says whether it was the word. */
    private static void shadowMoment(Context app, float base, float[] x, float[] heard, long at) {
        try {
            if (x == null || heard == null) return;
            HaleyWakeChecker checker = HaleyWakeParts.checker(app);
            loop.shadowed(base, x, checker == null ? HaleyWakeWatcher.CHECKER_NOT_RUN : checker.check(heard, heard.length), hour(), at);
        } catch (RuntimeException | LinkageError | OutOfMemoryError ignored) {
            // not counted
        } finally {
            if (heard != null) java.util.Arrays.fill(heard, 0f);
        }
    }

    /**
     * Worker: a custom word's challenger head hears the same audio as the spotter, one second
     * at a time, only while the phone is charging (so it costs no battery). A moment it would
     * wake on is put to the checker a second later unless the spotter woke her meanwhile.
     * False when this second was not seen (not charging, a gap, no extractor): it then does
     * not count as shadow time.
     */
    private static boolean shadowStream(Context app, HaleyWakeLayer challenger, float[] chunk) {
        try {
            android.os.BatteryManager battery = app.getSystemService(android.os.BatteryManager.class);
            if (battery == null || !battery.isCharging()) { closeStream(); return false; }
            if (shadowStream == null) {
                shadowStream = HaleyWakeParts.extractor(app);
                if (shadowStream == null) return false;
                shadowStream.restart();
                return false; // starts with the next second
            }
            if (chunk == null) { shadowStream.restart(); return false; }
            final float[][] hit = {null};
            final long now = SystemClock.elapsedRealtime();
            boolean ran = shadowStream.stream(chunk, chunk.length, x -> {
                if (hit[0] == null && now >= streamQuietUntil && challenger.wakes(Float.NaN, x)) hit[0] = x;
            });
            java.util.Arrays.fill(chunk, 0f);
            if (!ran) { closeStream(); return false; }
            if (hit[0] != null) {
                streamQuietUntil = now + SHADOW_APART_MS;
                final float[] x = hit[0];
                worker.schedule(() -> {
                    try {
                        // The spotter took it too (or she is in a conversation): the same word, no moment of its own.
                        if (lastWakeAt >= now - SHADOW_APART_MS) return;
                        shadowMoment(app, Float.NaN, x, tape.last(RING_SAMPLES + TAIL_SAMPLES), now);
                    } catch (RuntimeException ignored) { /* not counted */ }
                }, SHADOW_WAIT_MS, TimeUnit.MILLISECONDS);
            }
            return true;
        } catch (RuntimeException | LinkageError | OutOfMemoryError failed) {
            closeStream();
            return false;
        }
    }

    private static void closeStream() {
        HaleyWakeExtractor s = shadowStream;
        shadowStream = null;
        if (s != null) try { s.close(); } catch (RuntimeException ignored) { /* gone either way */ }
    }

    /**
     * A panel just opened: it claims the wake that opened it, once (0 when no recent wake opened
     * it). The panel keeps this and gives it back to sessionEnded.
     */
    static long claimPanel() {
        long g = panelGeneration;
        panelGeneration = 0;
        g = g != 0 && SystemClock.elapsedRealtime() - panelAt <= PANEL_CLAIM_MS ? g : 0;
        if (g != 0) { claimedGeneration = g; claimedAt = SystemClock.elapsedRealtime(); }
        return g;
    }

    /**
     * The owner's words in the conversation wake [generation] opened (the wake panel and Haley's
     * own screen both call this for every final transcript, before any route sees it, so no
     * request can be carried out from a wake without passing here). The first words may be a
     * denial ("not you") or a cancel; anything else is a request a route takes up. Words are
     * looked at once and never kept.
     */
    static void said(Context c, long generation, String words) {
        if (generation <= 0 || words == null || words.trim().isEmpty()) return;
        // "False wake" (owner, Dec 19): the wake was a mistake, said so in words. It counts as no
        // request at all, like Stop listening with nothing asked, never as a request carried out.
        if (isFalseWake(words)) {
            falseFor = generation;
            final String at = new java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ssZ", java.util.Locale.ROOT).format(new java.util.Date());
            post(c, () -> {
                long attempt = loop.attemptOf(generation);
                if (attempt != 0) loop.falseWake(attempt);
                // One fixed marker so a log reader knows for certain this wake was false.
                HaleyDiagnosticsBridge.line(c, "FALSE_WAKE at=" + at + " wake=" + generation + " clip=" + attempt);
            });
            return;
        }
        final boolean first = saidFor != generation;
        saidFor = generation;
        final long spoken = Math.max(0, SystemClock.elapsedRealtime() - lastWakeAt - RECOGNITION_MS);
        post(c, () -> {
            long attempt = loop.attemptOf(generation);
            if (attempt == 0) return;
            if (first) loop.heard(attempt, words, generation == wakeGeneration ? spoken : Long.MAX_VALUE);
            loop.carriedOut(attempt);
        });
    }

    /** True for the owner's spoken "false wake": the wake panel and her screen close silently on it. */
    static boolean isFalseWake(String words) { return HaleyFalseWake.matches(words); }

    /** How a wake's panel or conversation ended. */
    static final int END_TIMED_OUT = 0, END_CLOSED = 1, END_TECHNICAL = 2, END_CONVERSATION = 3;
    /** Stop listening pressed with nothing asked (owner, Dec 14: "normally all I do is hit the stop
     *  listening button. And it should be registering those"). */
    static final int END_OWNER_STOPPED = 4;
    private static volatile long listeningFor;

    /** The microphone opened for the conversation wake [generation] started: from here she could have heard a request. */
    static void listening(long generation) { if (generation > 0) listeningFor = generation; }

    /** Listening after wake [generation] failed for a technical reason (the microphone, the recogniser): nothing is known about that wake. */
    static void technical(Context c, long generation) {
        if (generation <= 0) return;
        post(c, () -> loop.technical(loop.attemptOf(generation)));
    }

    /**
     * The wake panel or conversation is over: ends the attempt of the wake that opened it
     * ([generation] from claimPanel), never a newer one, even if this arrives late.
     * With nothing said, [how] decides what the wake was (owner, Dec 13: "A false wake is also
     * waking with no input at all"): no input at all only when she really listened and her own
     * wait ran out (END_TIMED_OUT), or her own screen's conversation was ended after at least
     * SWIPE_MS of listening (END_CONVERSATION). A microphone that never opened or a technical
     * end (END_TECHNICAL) says nothing about the wake; neither does a panel put away by hand or
     * closed by the system (END_CLOSED).
     */
    static void sessionEnded(Context c, long generation, int how) {
        if (generation <= 0) return;
        final boolean owned = falseFor == generation;
        final boolean wordless = saidFor != generation || owned, listened = listeningFor == generation || owned;
        final int ended = owned ? END_OWNER_STOPPED : how;
        final long open = generation == claimedGeneration ? SystemClock.elapsedRealtime() - claimedAt : Long.MAX_VALUE;
        post(c, () -> {
            long attempt = loop.attemptOf(generation);
            if (wordless) {
                if (ended == END_OWNER_STOPPED) loop.dismissed(attempt, HaleyWakeWatcher.PROXY_STOPPED);
                else if (ended == END_TECHNICAL || !listened) loop.technical(attempt);
                else if (ended == END_TIMED_OUT || (ended == END_CONVERSATION && open >= SWIPE_MS)) loop.dismissed(attempt, HaleyWakeWatcher.PROXY_SILENCE);
                else loop.dismissed(attempt, HaleyWakeWatcher.PROXY_SWIPE);
            } else if (ended == END_OWNER_STOPPED && open < CUT_OFF_MS) loop.cutOff(attempt);
            loop.endedFor(generation);
        });
    }

    /** Collects under [key] from now on; any change of key starts from an empty ring. */
    private static void collectUnder(long key) {
        synchronized (ring) {
            if (collecting != key) { features.clear(); tape.wipe(); }
            collecting = key;
        }
    }

    private static void stopCollecting() {
        synchronized (ring) {
            collecting = -1;
            features.clear();
        }
        tape.wipe();
        streamFrom = -1;
        shadowAt = 0; shadowX = null;
    }

    /** Learning follows the committed phrase (never erasing without a confirmed change). False while it waits for one. */
    static boolean reconcile(Context c) {
        synchronized (change) {
            HaleyWakeLoop l = loop(c);
            String phrase = committedPhrase(c);
            l.reconcile(phrase);
            return HaleyWakeWord.id(phrase).equals(l.activeWord());
        }
    }

    /** True when changing to [phrase] erases learning, so the owner must confirm the warning. */
    static boolean changeErases(Context c, String phrase) {
        synchronized (change) {
            HaleyWakeLoop l = loop(c);
            l.reconcile(committedPhrase(c));
            return l.changeErases(phrase);
        }
    }

    /** The change transaction, step 2 (after the warning and confirm), on the trial thread. */
    static boolean beginChange(Context c, String phrase, boolean eraseConfirmed) {
        synchronized (change) {
            try { return loop(c).beginChange(phrase, eraseConfirmed); }
            catch (RuntimeException failed) { return false; }
        }
    }

    /** Step 4: the preference committed [phrase]; learning follows it now. Same thread. */
    static void commitChange(Context c, String phrase) {
        synchronized (change) {
            boolean done = false;
            try {
                stopCollecting();
                done = loop(c).commitChange(phrase);
            } catch (RuntimeException ignored) { /* finished from the change file */ }
            // Not finished: the change file stays and the next worker event reconciles again.
            if (!done) reconciled = false;
        }
    }

    /** The trial did not commit a phrase. */
    static void abortChange(Context c) {
        synchronized (change) {
            try { loop(c).abortChange(); } catch (RuntimeException ignored) { /* nothing recorded */ }
        }
    }

    private static int focusNow(Context c) {
        AudioManager audio = c.getSystemService(AudioManager.class);
        if (audio == null) return HaleyWakeWatcher.FOCUS_NONE;
        int f = HaleyWakeWatcher.FOCUS_NONE;
        // Any playback (media, or her own voice saying the word) means no verified positive.
        if (HaleyMediaPlaying.now(c)) f |= HaleyWakeWatcher.FOCUS_MEDIA;
        if (audio.isMicrophoneMute()) f |= HaleyWakeWatcher.FOCUS_MUTED;
        return f;
    }

    /**
     * What the Training subsection shows: the active word's numbers at the top level (as before)
     * and, under "stores", both Haley's own learning and the custom word's, whichever is active.
     * Strictly read-only (called off the main thread): the store that is resting or paused is
     * only read, never resumed or written.
     */
    static Map<String, Object> status(Context c) {
        Map<String, Object> out = new HashMap<>();
        try {
            HaleyWakeLoop l = loop(c);
            String phrase = committedPhrase(c);
            out.putAll(shown(l.status(phrase)));
            java.util.List<Map<String, Object>> stores = new java.util.ArrayList<>();
            stores.add(shown(l.status(true, phrase)));
            stores.add(shown(l.status(false, phrase)));
            out.put("stores", stores);
            out.put("hour", hour());
        } catch (RuntimeException failed) {
            out.put("state", "failed");
        }
        return out;
    }

    private static Map<String, Object> shown(HaleyWakeLoop.Status s) {
        Map<String, Object> out = new HashMap<>();
        out.put("haley", s.haley);
        out.put("active", s.active);
        out.put("present", s.haley || !s.wordId.isEmpty());
        out.put("stage", s.stage);
        out.put("mode", s.mode);
        out.put("state", s.state);
        out.put("version", s.version);
        out.put("lastChange", s.lastChange);
        out.put("lastCode", s.lastCode);
        out.put("lastHour", s.lastHour);
        out.put("trainedCode", s.trainedCode);
        out.put("trainedHour", s.trainedHour);
        out.put("trainedCount", s.trainedCount);
        out.put("shadowHours", s.shadowHours);
        out.put("samples", s.samples);
        out.put("clipsReal", s.clipsReal);
        out.put("clipsFalse", s.clipsFalse);
        out.put("clipBytes", s.clipBytes);
        out.put("canUndo", s.canUndo);
        out.put("bytes", s.bytes);
        out.put("wakes", s.stats.wakes);
        out.put("allWakes", s.stats.all);
        out.put("real", s.stats.real);
        out.put("unknown", s.stats.unknown);
        out.put("repeats", s.stats.repeats);
        out.put("falseWakes", s.stats.falseWakes);
        out.put("eligibleHours", s.stats.eligibleHours);
        if (s.stats.successKnown()) out.put("success", s.stats.success());
        if (s.stats.rateKnown()) {
            out.put("rate", s.stats.rate());
            out.put("rateUpper", s.stats.rateUpper());
        }
        return out;
    }

    /** The recorded clips for the owner's confirmed export (called off the main thread, phone unlocked). */
    static java.util.List<Map<String, Object>> clips(Context c) {
        return locked(c) ? java.util.List.of() : loop(c).clips();
    }

    static byte[] clipWav(Context c, String id) {
        return locked(c) ? null : loop(c).clipWav(id, HaleyWakeClipKey.seal());
    }

    private static boolean locked(Context c) {
        android.app.KeyguardManager guard = c.getSystemService(android.app.KeyguardManager.class);
        return guard == null || guard.isDeviceLocked();
    }

    /**
     * Pause, resume, on, off, reset or undo, on the active word; or the clear button for the
     * recorded clips of Haley's own learning or of the custom word's (called off the main thread).
     */
    static boolean act(Context c, String action) {
        try {
            HaleyWakeLoop l = loop(c);
            if ("clearHaleyClips".equals(action) || "clearCustomClips".equals(action)) return l.clearClips("clearHaleyClips".equals(action));
            stopCollecting();
            boolean done;
            switch (action) {
                case "pause": done = l.pause(); break;
                case "resume": case "on": done = l.resume(); break;
                case "off": done = l.off(); break;
                case "reset": done = l.reset(); break;
                case "undo": done = l.undo(hour()); break;
                default: done = false; break;
            }
            collectUnder(l.collectionKey());
            live = l.live();
            return done;
        } catch (RuntimeException failed) {
            return false;
        }
    }
}
