package com.local.haley.agent.reader;

import android.app.KeyguardManager;
import android.content.Context;
import android.media.AudioAttributes;
import android.media.AudioFocusRequest;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioTrack;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import android.os.PowerManager;
import android.os.SystemClock;

import java.util.List;
import java.util.Locale;

/**
 * Haley reads a book or document aloud, start to finish, in the owner's chosen offline voice.
 * The next few pieces are synthesised in the background while one plays ({@link ReadAhead}), so
 * there is no gap while she "thinks". Pause, resume, back a paragraph, next chapter, faster or
 * slower: by voice (app, wake panel, headless), from the media notification and lock screen, and
 * from headset buttons. Her place is saved after every piece ({@link HaleyBookmarks}).
 * A conversation with Haley holds the reading and lets it continue afterwards; a phone call
 * or another app's sound pauses it.
 */
public final class HaleyReader {
    /** The offline voice (the packaged voice bundle provides it). */
    public interface Voice { ReadAhead.Speech make(int index, String text, float speed); }

    public enum State { IDLE, LOADING, PLAYING, PAUSED, FINISHED }

    static final float MIN_SPEED = 0.7f, MAX_SPEED = 1.6f, STEP = 0.15f;
    static final int AHEAD = 4;
    static final long RECENT_MS = 10 * 60_000L;

    private static HaleyReader instance;

    public static synchronized HaleyReader get(Context c) {
        if (instance == null) instance = new HaleyReader(c.getApplicationContext());
        return instance;
    }

    /** Let the current paragraph finish, then remake queued paragraphs in the new voice. */
    public static void selectedVoiceChanged() {
        final HaleyReader active;
        synchronized (HaleyReader.class) { active = instance; }
        if (active == null) return;
        final ReadAhead buffer;
        synchronized (active.lock) { buffer = active.ahead; }
        if (buffer != null) buffer.invalidateVoice();
    }

    private final Context app;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final Object lock = new Object();

    private volatile State state = State.IDLE;
    private List<HaleyBookText.Part> parts;
    private String key, title, uri;
    private int position;
    private float speed = 1f;
    private ReadAhead ahead;
    private int run;
    private boolean rememberCurrent = true;
    private volatile boolean userPaused, heldByTalk, heldByFocus;
    private long touchedAt;
    private AudioTrack track;
    private AudioFocusRequest focus;

    private HaleyReader(Context app) { this.app = app; }

    // ---- state for commands and the notification ------------------------------------------

    public State state() { return state; }
    public String title() { return title; }
    public boolean playing() { return state == State.PLAYING && !heldByTalk && !heldByFocus; }

    /** A book is open, or was read in the last few minutes: control words belong to reading. */
    public boolean active() {
        return state == State.PLAYING || state == State.PAUSED || state == State.LOADING
                || (state != State.IDLE && SystemClock.elapsedRealtime() - touchedAt < RECENT_MS);
    }

    public int percent() {
        synchronized (lock) { return parts == null || parts.isEmpty() ? 0 : Math.round(100f * position / parts.size()); }
    }

    static final String LOCKED = "Unlock your phone to read or hear book details.";
    static final String TEXT_ENDED = "HALEY_TEXT_REQUEST_ENDED";
    static final String NO_VOICE = "Reading aloud needs Haley's offline voice, which isn't in this build.";

    static boolean unlocked(Context app) {
        KeyguardManager guard = app.getSystemService(KeyguardManager.class);
        return guard != null && !guard.isDeviceLocked() && !guard.isKeyguardLocked();
    }

    private boolean privateVisible() {
        PowerManager power = app.getSystemService(PowerManager.class);
        return power != null && power.isInteractive() && unlocked(app);
    }

    /** Redact a worker reply if access changed just before speech/UI delivery. */
    public static String publicReply(String spoken, String answer) {
        if (answer == null) return null;
        HaleyReaderCommands.Command kind = HaleyReaderCommands.parse(spoken, true, false);
        if (kind != null && HaleyReaderCommands.allowedWhileLocked(kind.kind)) {
            return kind.kind == HaleyReaderCommands.Kind.PAUSE ? "Paused." : "Stopped.";
        }
        return LOCKED;
    }

    // ---- opening ----------------------------------------------------------------------------

    /** Reads a file from the start, or from its bookmark. Returns at once; loading runs behind. */
    public String openFile(Uri file, String name) {
        return openFile(file, name, () -> true);
    }

    /** Exact owner-selected file, with its caller's scoped read guard before and after loading. */
    public String openFile(Uri file, String name, java.util.function.BooleanSupplier allowed) {
        return openFile(file, name, allowed, true);
    }

    /** An ephemeral shared inbox copy has no lasting bookmark or URI. */
    public String openFile(Uri file, String name, java.util.function.BooleanSupplier allowed, boolean remember) {
        final java.util.function.BooleanSupplier canRead =
                () -> (remember ? unlocked(app) : privateVisible()) && allowed.getAsBoolean();
        if (!unlocked(app)) return LOCKED;
        if (!canRead.getAsBoolean()) return "This document is not available to read. Check folder access.";
        // Check for the packaged reader before replacing a current book, not after
        // claiming playback already started. Constructing this wrapper does not synthesize.
        final Voice readerVoice = voice();
        if (readerVoice == null) return unlocked(app) ? NO_VOICE : LOCKED;
        String k = HaleyBookmarks.keyFor(file.toString(), null);
        HaleyBookmarks.Book saved = null;
        if (remember) for (HaleyBookmarks.Book b : HaleyBookmarks.all(app)) if (b.key.equals(k)) saved = b;
        final int from = saved != null && !saved.finished() ? saved.part : 0;
        final float s = saved != null ? saved.speed : speed;
        String t = HaleyBookText.title(name);
        final int loadRun;
        synchronized (lock) {
            if (!canRead.getAsBoolean()) return unlocked(app)
                    ? "This document is not available to read. Check folder access." : LOCKED;
            begin(k, t, remember ? file.toString() : null, remember);
            loadRun = run;
        }
        new Thread(() -> {
            String text = null;
            String problem = null;
            try {
                if (canRead.getAsBoolean()) {
                    text = HaleyBookText.extract(app, file, HaleyBookText.ext(name), HaleyBookText.MAX_CHARS);
                }
                if (text == null && "pdf".equals(HaleyBookText.ext(name)))
                    problem = "This phone's Android version can't read the words in a PDF. Android 15 can.";
            } catch (Exception | OutOfMemoryError e) {
                problem = "I couldn't open " + t + ".";
            }
            if (!canRead.getAsBoolean()) {
                text = null;
                problem = "This document is not available to read. Check folder access.";
            }
            load(k, text, from, s, problem, loadRun, canRead, readerVoice);
        }, "haley-reader-open").start();
        return unlocked(app) ? "Opening " + t + " to read aloud." : LOCKED;
    }

    long beginSelectedRead() {
        synchronized (lock) {
            return privateVisible() ? HaleyReaderChannel.issueSelectedRead() : 0;
        }
    }

    /** A selected source can finish only if its exact shared request is still live.
     * Claim and enter playback under the same lock as native stop/pause. */
    String openSelectedText(long ticket, String text, String name) {
        synchronized (lock) {
            if (!privateVisible()) return LOCKED;
            if (!HaleyReaderChannel.claimSelectedRead(ticket)) return TEXT_ENDED;
            return text == null || text.isBlank() ? null : openText(text, name);
        }
    }

    /** Null means the selected document was stopped or replaced before its verified lookup finished. */
    public String openSelectedFile(long ticket, Uri file, String name, java.util.function.BooleanSupplier allowed) {
        synchronized (lock) {
            if (!privateVisible() || !HaleyReaderChannel.claimSelectedRead(ticket)) return null;
            return openFile(file, name, allowed);
        }
    }

    /** Reads text that has no file (the screen, the clipboard, a scanned page). */
    public String openText(String text, String name) {
        if (!privateVisible()) return LOCKED;
        final Voice readerVoice = voice();
        if (readerVoice == null) return privateVisible() ? NO_VOICE : LOCKED;
        String k = HaleyBookmarks.keyFor(null, text);
        final String label = name == null || name.isBlank() ? "that" : name;
        final int loadRun;
        synchronized (lock) {
            if (!privateVisible()) return LOCKED;
            // A read request is not consent to save screen or clipboard text.
            // The open session still supports pause and resume.
            begin(k, label, null, false);
            loadRun = run;
        }
        load(k, text, 0, speed, null, loadRun, this::privateVisible, readerVoice);
        return privateVisible() ? "Reading " + label + "." : LOCKED;
    }

    /** "Continue my book": the named or most recent bookmark. */
    public String resumeBook(String named) {
        if (!unlocked(app)) return LOCKED;
        HaleyBookmarks.Book b = named == null || named.isBlank() ? HaleyBookmarks.latest(app) : HaleyBookmarks.named(app, named);
        if (b == null) {
            if (named != null && !named.isBlank()) {
                HaleyBookText.Found f = HaleyBookText.find(app, named);
                if (f != null) return openFile(f.uri, f.name);
                return "I don't have a book called " + named + ". Put it in the folder you gave me in Documents, or share it to me.";
            }
            return "You haven't started a book with me yet. Say \"read\" and the book's name, or open a document and say \"read it to me\".";
        }
        if (b.key.equals(key) && (state == State.PAUSED || state == State.PLAYING)) {
            if (!unlocked(app)) return LOCKED;
            resume();
            return "Going on with " + b.title + ".";
        }
        if (b.uri != null) {
            Uri u = Uri.parse(b.uri);
            String name = b.title + "." + extOf(u);
            return openFile(u, name);
        }
        final Voice readerVoice = voice();
        if (readerVoice == null) return unlocked(app) ? NO_VOICE : LOCKED;
        String text = HaleyBookmarks.readText(app, b.key);
        if (text == null) return "I no longer have the words of " + b.title + ".";
        final int loadRun;
        synchronized (lock) {
            if (!unlocked(app)) return LOCKED;
            begin(b.key, b.title, null);
            loadRun = run;
        }
        load(b.key, text, b.part, b.speed, null, loadRun, () -> unlocked(app), readerVoice);
        return "Picking up " + b.title + " where you left off.";
    }

    private String extOf(Uri u) {
        String last = u.getLastPathSegment();
        String e = last == null ? "" : HaleyBookText.ext(last);
        return e.isEmpty() ? "txt" : e;
    }

    private void begin(String k, String t, String u) { begin(k, t, u, true); }

    private void begin(String k, String t, String u, boolean remember) {
        HaleyReaderChannel.cancelSelectedRead();
        stopPlayback();
        synchronized (lock) {
            key = k; title = t; uri = u; parts = null; position = 0; rememberCurrent = remember;
            state = State.LOADING;
            userPaused = false;
            touchedAt = SystemClock.elapsedRealtime();
        }
        HaleyReaderService.update(app);
    }

    private void load(String k, String text, int from, float s, String problem, int loadRun,
                      java.util.function.BooleanSupplier canRead, Voice readerVoice) {
        List<HaleyBookText.Part> list = text == null ? null : HaleyBookText.parts(text);
        synchronized (lock) {
            if (!k.equals(key) || loadRun != run) return;
            if (!canRead.getAsBoolean()) {
                state = State.IDLE;
                key = title = uri = null;
                HaleyReaderService.update(app);
                return;
            }
            if (list == null || list.isEmpty()) {
                state = State.IDLE;
                announce(problem != null ? problem : "I couldn't find any words to read in " + title + ".");
                HaleyReaderService.update(app);
                return;
            }
            parts = list;
            position = Math.max(0, Math.min(from, list.size() - 1));
            speed = clampSpeed(s);
        }
        start(loadRun, canRead, readerVoice);
    }

    // ---- playback ---------------------------------------------------------------------------

    private Voice voice() {
        try {
            return (Voice) Class.forName("com.local.haley.agent.PackagedReaderVoice")
                    .getConstructor(Context.class).newInstance(app);
        } catch (ReflectiveOperationException | RuntimeException | LinkageError e) {
            return null;
        }
    }

    private void start() { start(null, () -> true, voice()); }

    private void start(Integer loadRun, java.util.function.BooleanSupplier canRead, Voice v) {
        if (dropLockedTransient()) return;
        if (v == null) {
            state = State.IDLE;
            announce(NO_VOICE);
            HaleyReaderService.update(app);
            return;
        }
        final int myRun;
        final ReadAhead buffer;
        synchronized (lock) {
            if (parts == null || (loadRun != null && loadRun != run)) return;
            if (!canRead.getAsBoolean()) {
                state = State.IDLE;
                key = title = uri = null;
                parts = null;
                HaleyReaderService.update(app);
                return;
            }
            myRun = ++run;
            final List<HaleyBookText.Part> list = parts;
            buffer = new ReadAhead(list.size(), AHEAD, speed, (i, s) -> {
                if (!mayPlay(myRun)) return null;
                String words = com.local.haley.agent.HaleySpeechClean.forSpeech(list.get(i).text);
                if (words == null || words.isBlank()) return null;
                var speech = v.make(i, words, s);
                return mayPlay(myRun) ? speech : null;
            });
            buffer.seek(position);
            ahead = buffer;
            state = userPaused ? State.PAUSED : State.PLAYING;
            touchedAt = SystemClock.elapsedRealtime();
        }
        synchronized (lock) {
            if (myRun != run) { buffer.close(); return; }
            requestFocus();
        }
        Thread worker = new Thread(() -> {
            try { while (buffer.work()) { /* keeps a few pieces ready */ } }
            catch (InterruptedException ignored) { }
        }, "haley-reader-voice");
        worker.setPriority(Thread.NORM_PRIORITY - 1);
        worker.start();
        new Thread(() -> play(myRun, buffer), "haley-reader-play").start();
        HaleyReaderService.update(app);
    }

    private boolean current(int myRun) { synchronized (lock) { return myRun == run; } }

    /** Only an explicitly opened, remembered book can keep playing in the background. */
    private boolean mayPlay(int myRun) {
        synchronized (lock) {
            if (myRun != run) return false;
            if (rememberCurrent) return true;
        }
        if (privateVisible()) return current(myRun);
        discardTransient(myRun);
        return false;
    }

    private boolean dropLockedTransient() {
        final int exact;
        synchronized (lock) {
            if (rememberCurrent || key == null) return false;
            exact = run;
        }
        return !privateVisible() && discardTransient(exact);
    }

    void screenOff() {
        synchronized (lock) {
            HaleyReaderChannel.cancelSelectedRead();
            discardTransient(null);
        }
    }

    /** Clear the selected private source, not merely its controls. Old work cannot
     * clear a newer reader; named books retain their established lock-screen behavior. */
    private boolean discardTransient(Integer exact) {
        synchronized (lock) {
            if (rememberCurrent || key == null || (exact != null && exact != run)) return false;
            stopPlayback();
            if (ahead != null) ahead.close();
            ahead = null;
            parts = null;
            key = title = uri = null;
            position = 0;
            userPaused = false;
            state = State.IDLE;
            touchedAt = SystemClock.elapsedRealtime();
            abandonFocus();
        }
        HaleyReaderService.update(app);
        return true;
    }

    private void play(int myRun, ReadAhead buffer) {
        AudioTrack t = null;
        int rate = 0;
        try {
            while (mayPlay(myRun)) {
                if (userPaused || heldByTalk || heldByFocus) {
                    if (t != null && t.getPlayState() == AudioTrack.PLAYSTATE_PLAYING) t.pause();
                    SystemClock.sleep(60);
                    continue;
                }
                int index;
                int total;
                synchronized (lock) {
                    if (myRun != run || parts == null) return;
                    index = position;
                    total = parts.size();
                }
                if (index >= total) {
                    finish(myRun, t);
                    return;
                }
                ReadAhead.Speech s = buffer.take(index, 250);
                if (s == null) {
                    if (buffer.failedAt(index)) advance(myRun, index, buffer);
                    continue; // still being made: wait (pause and stop are still heard)
                }
                if (t == null || s.rate != rate) {
                    if (t != null) { t.stop(); t.release(); }
                    rate = s.rate;
                    t = newTrack(rate);
                    synchronized (lock) {
                        if (myRun != run) return;
                        track = t;
                    }
                }
                int off = 0;
                while (off < s.pcm.length && mayPlay(myRun)) {
                    if (userPaused || heldByTalk || heldByFocus) {
                        if (t.getPlayState() == AudioTrack.PLAYSTATE_PLAYING) t.pause();
                        SystemClock.sleep(60);
                        continue;
                    }
                    final int n;
                    synchronized (lock) {
                        if (myRun != run) return;
                        if (t.getPlayState() != AudioTrack.PLAYSTATE_PLAYING) t.play();
                        n = t.write(s.pcm, off, Math.min(2048, s.pcm.length - off), AudioTrack.WRITE_NON_BLOCKING);
                    }
                    if (n < 0) throw new IllegalStateException("audio write " + n);
                    if (n == 0) SystemClock.sleep(15);
                    off += n;
                }
                if (off >= s.pcm.length) advance(myRun, index, buffer);
            }
        } catch (Exception | LinkageError | OutOfMemoryError e) {
            if (current(myRun)) {
                synchronized (lock) { state = State.PAUSED; userPaused = true; }
                announce("Reading stopped because the voice failed. Say \"keep reading\" to try again.");
                HaleyReaderService.update(app);
            }
        } finally {
            buffer.close();
            if (t != null) {
                try { t.pause(); t.flush(); } catch (IllegalStateException ignored) { }
                t.release();
            }
            synchronized (lock) { if (track == t) track = null; }
        }
    }

    private void advance(int myRun, int index, ReadAhead buffer) {
        synchronized (lock) {
            if (myRun != run || position != index) return;
            position = index + 1;
            touchedAt = SystemClock.elapsedRealtime();
        }
        buffer.seek(index + 1);
        saveMark();
    }

    private void finish(int myRun, AudioTrack t) {
        // Let what is already in the speaker finish.
        long until = SystemClock.elapsedRealtime() + 15_000;
        while (t != null && mayPlay(myRun) && SystemClock.elapsedRealtime() < until
                && t.getPlayState() == AudioTrack.PLAYSTATE_PLAYING) {
            int head = t.getPlaybackHeadPosition();
            SystemClock.sleep(200);
            if (t.getPlaybackHeadPosition() == head) break;
        }
        final String completion;
        synchronized (lock) {
            if (myRun != run) return;
            run++;
            state = State.FINISHED;
            touchedAt = SystemClock.elapsedRealtime();
            completion = rememberCurrent ? "That's the end of " + title + "." : null;
        }
        saveMark();
        abandonFocus();
        if (completion != null) announce(completion);
        HaleyReaderService.update(app);
    }

    private AudioTrack newTrack(int rate) {
        int min = AudioTrack.getMinBufferSize(rate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT);
        return new AudioTrack.Builder()
                .setAudioAttributes(new AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
                .setAudioFormat(new AudioFormat.Builder().setSampleRate(rate)
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
                .setBufferSizeInBytes(Math.max(min * 2, rate / 2 * 2)) // about half a second
                .setTransferMode(AudioTrack.MODE_STREAM).build();
    }

    private void stopPlayback() {
        synchronized (lock) {
            run++;
            AudioTrack t = track;
            if (t != null) {
                try { t.pause(); t.flush(); } catch (IllegalStateException ignored) { }
            }
        }
    }

    /** Jumps to piece [index] and keeps playing (or stays paused). */
    private void jump(int index) {
        if (dropLockedTransient()) return;
        synchronized (lock) {
            if (parts == null) return;
            position = Math.max(0, Math.min(index, parts.size() - 1));
            touchedAt = SystemClock.elapsedRealtime();
        }
        stopPlayback();
        saveMark();
        start();
    }

    private void saveMark() {
        String k, t, u;
        int p, n, ch;
        float s;
        boolean remember;
        synchronized (lock) {
            if (key == null || parts == null) return;
            remember = rememberCurrent;
            k = key; t = title; u = uri; p = position; n = parts.size(); s = speed;
            ch = parts.get(Math.min(position, parts.size() - 1)).chapter;
        }
        if (remember) HaleyBookmarks.save(app, new HaleyBookmarks.Book(k, t, u, p, n, ch, System.currentTimeMillis(), s));
        HaleyReaderService.update(app);
    }

    // ---- controls ---------------------------------------------------------------------------

    public void pause() {
        synchronized (lock) {
            HaleyReaderChannel.cancelSelectedRead();
            if (state != State.PLAYING && state != State.LOADING) return;
            userPaused = true;
            if (state == State.PLAYING) state = State.PAUSED;
            touchedAt = SystemClock.elapsedRealtime();
        }
        saveMark();
        HaleyReaderService.update(app);
    }

    public void resume() {
        if (dropLockedTransient()) return;
        boolean restart;
        synchronized (lock) {
            if (parts == null) return;
            userPaused = false;
            heldByFocus = false;
            restart = state == State.FINISHED || state == State.IDLE || run == 0 || ahead == null;
            if (state == State.FINISHED) position = 0;
            state = State.PLAYING;
            touchedAt = SystemClock.elapsedRealtime();
        }
        requestFocus();
        if (restart) start();
        HaleyReaderService.update(app);
    }

    public void stop() {
        synchronized (lock) {
            HaleyReaderChannel.cancelSelectedRead();
            if (discardTransient(null)) return;
            saveMark();
            stopPlayback();
            state = State.IDLE;
            touchedAt = SystemClock.elapsedRealtime();
            abandonFocus();
        }
        HaleyReaderService.update(app);
    }

    public void nextParagraph() { move(+1, false); }
    public void previousParagraph() { move(-1, false); }
    public void nextChapter() { move(+1, true); }
    public void previousChapter() { move(-1, true); }

    public void repeat() {
        int at;
        synchronized (lock) { if (parts == null) return; at = Math.min(position, parts.size() - 1); } // the piece playing now
        jump(at);
    }

    /** Paragraph or chapter steps. Back goes to the start of the previous one. */
    private void move(int dir, boolean chapter) {
        int target;
        synchronized (lock) {
            if (parts == null) return;
            target = step(parts, position, dir, chapter);
        }
        jump(target);
    }

    static int step(List<HaleyBookText.Part> parts, int position, int dir, boolean chapter) {
        int at = Math.min(position, parts.size() - 1);
        int unit = chapter ? parts.get(at).chapter : parts.get(at).paragraph;
        if (dir > 0) {
            int i = at;
            while (i < parts.size() && (chapter ? parts.get(i).chapter : parts.get(i).paragraph) == unit) i++;
            return Math.min(i, parts.size() - 1);
        }
        int want = unit - 1;
        if (want < 0) return 0;
        int i = at;
        while (i > 0 && (chapter ? parts.get(i - 1).chapter : parts.get(i - 1).paragraph) >= want) i--;
        return i;
    }

    public float faster() { return setSpeed(speed + STEP); }
    public float slower() { return setSpeed(speed - STEP); }
    public float normalSpeed() { return setSpeed(1f); }

    private float setSpeed(float s) {
        float v = clampSpeed(s);
        ReadAhead a;
        synchronized (lock) { speed = v; a = ahead; }
        if (a != null) {
            // The piece playing now finishes at its old speed; the next ones are remade.
            a.speed(v);
        }
        saveMark();
        return v;
    }

    static float clampSpeed(float s) {
        return Math.round(Math.max(MIN_SPEED, Math.min(MAX_SPEED, s)) * 100f) / 100f;
    }

    /** Haley is talking or listening: hold the reading, then go on when she is done. */
    public void hold(boolean on) {
        heldByTalk = on;
        if (!on) touchedAt = SystemClock.elapsedRealtime();
    }

    public String where() {
        synchronized (lock) {
            if (parts == null || title == null) return "I'm not reading anything right now.";
            HaleyBookText.Part p = parts.get(Math.min(position, parts.size() - 1));
            int chapters = parts.get(parts.size() - 1).chapter + 1;
            String ch = chapters > 1 ? "chapter " + (p.chapter + 1) + " of " + chapters + ", " : "";
            return "You're in " + ch + "about " + percent() + " percent through " + title + ".";
        }
    }

    public float speed() { synchronized (lock) { return speed; } }

    // ---- audio focus: calls and other apps pause the book -------------------------------------

    private final AudioManager.OnAudioFocusChangeListener focusChange = this::onFocus;

    private void onFocus(int change) {
        switch (change) {
            case AudioManager.AUDIOFOCUS_LOSS:
                pause();
                break;
            case AudioManager.AUDIOFOCUS_LOSS_TRANSIENT:
            case AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK:
                heldByFocus = true; // speech is never ducked: a word under other sound is lost
                break;
            case AudioManager.AUDIOFOCUS_GAIN:
                heldByFocus = false;
                break;
            default:
        }
        HaleyReaderService.update(app);
    }

    private void requestFocus() {
        AudioManager am = app.getSystemService(AudioManager.class);
        if (am == null) return;
        if (focus == null) {
            focus = new AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                    .setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
                    .setWillPauseWhenDucked(true)
                    .setOnAudioFocusChangeListener(focusChange, main).build();
        }
        am.requestAudioFocus(focus);
    }

    private void abandonFocus() {
        AudioManager am = app.getSystemService(AudioManager.class);
        if (am != null && focus != null) am.abandonAudioFocusRequest(focus);
    }

    // ---- telling the owner ------------------------------------------------------------------

    /** Things the reader says on its own (end of book, a failure): shown in the notification. */
    private volatile String lastNote;
    public String lastNote() { return lastNote; }
    private void announce(String note) { lastNote = note; HaleyReaderService.note(app, title, note); HaleyReaderService.update(app); }

    // ---- the one entry point for spoken commands ----------------------------------------------

    /** Handles [said] when it is about reading; returns what to say, or null. */
    public String handle(String said) {
        HaleyReaderCommands.Command c = HaleyReaderCommands.parse(said, active(),
                unlocked(app) && !HaleyBookmarks.all(app).isEmpty());
        if (c == null) {
            if (!HaleyReaderChannel.hasSelectedRead()) return null;
            var control = HaleyReaderCommands.parse(said, true, false);
            if (control == null || !HaleyReaderCommands.allowedWhileLocked(control.kind)) return null;
            synchronized (lock) {
                if (!HaleyReaderChannel.cancelSelectedRead()) return null;
            }
            lastWasAnswer = true;
            return "Stopped before reading began.";
        }
        final boolean privateCommand = !HaleyReaderCommands.allowedWhileLocked(c.kind);
        if (privateCommand && !unlocked(app)) { lastWasAnswer = true; return LOCKED; }
        String reply = answer(c);
        if (privateCommand && !unlocked(app)) { lastWasAnswer = true; return LOCKED; }
        // Answers and refusals are said aloud; a control just happens (the book is the reply).
        lastWasAnswer = reply != null && (c.kind == HaleyReaderCommands.Kind.LIST || c.kind == HaleyReaderCommands.Kind.WHERE
                || state == State.IDLE || state == State.FINISHED || NO_VOICE.equals(reply)
                || HaleyReaderCommands.MISSING_BOOK.equals(reply));
        return reply;
    }

    private volatile boolean lastWasAnswer;
    /** True when the last handled command's reply should be spoken rather than just shown. */
    public boolean lastWasAnswer() { return lastWasAnswer; }

    private String answer(HaleyReaderCommands.Command c) {
        switch (c.kind) {
            case CONTINUE: return resumeBook(c.title);
            case OPEN: {
                HaleyBookmarks.Book b = HaleyReaderCommands.explicitFileName(c.title) ? null : HaleyBookmarks.named(app, c.title);
                if (b != null) return resumeBook(c.title);
                HaleyBookText.Found f = HaleyBookText.find(app, c.title);
                return f == null ? c.missingSourceReply() : openFile(f.uri, f.name);
            }
            case LIST: {
                List<HaleyBookmarks.Book> books = HaleyBookmarks.all(app);
                if (books.isEmpty()) return "You haven't started any books with me yet.";
                StringBuilder sb = new StringBuilder("You're reading ");
                for (int i = 0; i < Math.min(5, books.size()); i++) {
                    HaleyBookmarks.Book b = books.get(i);
                    if (i > 0) sb.append(i == Math.min(5, books.size()) - 1 ? ", and " : ", ");
                    sb.append(b.title).append(b.finished() ? ", finished" : ", " + b.percent() + " percent in");
                }
                return sb.append('.').toString();
            }
            case WHERE: {
                if (title == null) {
                    HaleyBookmarks.Book b = HaleyBookmarks.latest(app);
                    return b == null ? "I'm not reading anything right now." : "You stopped about " + b.percent() + " percent through " + b.title + ".";
                }
                return where();
            }
            case PAUSE: pause(); return "Paused. Say \"keep reading\" when you're ready.";
            case RESUME: resume(); return "Going on.";
            case STOP: {
                final boolean remembered;
                synchronized (lock) { remembered = rememberCurrent && key != null && parts != null; }
                stop();
                return remembered ? "Stopped. I'll remember where you were." : "Stopped.";
            }
            case BACK_PARAGRAPH: previousParagraph(); return "Back a paragraph.";
            case REPEAT: repeat(); return "Again.";
            case NEXT_PARAGRAPH: nextParagraph(); return "Skipping ahead.";
            case NEXT_CHAPTER: nextChapter(); return "Next chapter.";
            case PREVIOUS_CHAPTER: previousChapter(); return "Back a chapter.";
            case FASTER: return "Reading faster, at " + speedWords(faster()) + ".";
            case SLOWER: return "Reading slower, at " + speedWords(slower()) + ".";
            case NORMAL_SPEED: normalSpeed(); return "Back to normal speed.";
            case RESTART: jump(0); return "From the beginning.";
            default: return null;
        }
    }

    static String speedWords(float s) {
        if (Math.abs(s - 1f) < 0.01f) return "normal speed";
        return String.format(Locale.ROOT, "%.2f", s).replaceAll("0+$", "").replaceAll("\\.$", "") + " times normal speed";
    }
}
