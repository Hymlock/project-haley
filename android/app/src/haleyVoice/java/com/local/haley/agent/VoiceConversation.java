package com.local.haley.agent;

import android.Manifest;
import android.app.KeyguardManager;
import android.content.Context;
import android.content.pm.PackageManager;
import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioRecord;
import android.media.AudioRecordingConfiguration;
import android.media.AudioTrack;
import android.media.MediaRecorder;
import android.media.audiofx.AcousticEchoCanceler;
import android.media.audiofx.AudioEffect;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.PowerManager;
import android.os.SystemClock;
import com.k2fsa.sherpa.onnx.GeneratedAudio;
import com.k2fsa.sherpa.onnx.OnlineModelConfig;
import com.k2fsa.sherpa.onnx.OnlineRecognizer;
import com.k2fsa.sherpa.onnx.OnlineRecognizerConfig;
import com.k2fsa.sherpa.onnx.OnlineStream;
import com.k2fsa.sherpa.onnx.Vad;
import com.k2fsa.sherpa.onnx.VadModelConfig;
import com.local.haley.agent.voice.SpeechLedger;
import com.local.haley.agent.voice.VoiceStartupWindow;
import java.io.IOException;
import java.text.Normalizer;
import java.util.ArrayDeque;
import java.util.Arrays;
import java.util.Locale;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.atomic.AtomicReference;

/** One explicit unlocked assistant session. No background recorder, retained audio, or network. */
final class VoiceConversation {
    interface Callbacks {
        default void onState(String state) {}
        void onTranscript(String text);
        default void onBands(boolean output, String levels) {}
        default void onCaptureOpened() {}
        default void onCaptureEnd() {}
        default void onPlaybackRequested(String id) {}
        default void onBargeIn() {}
        /** The wake phrase was said while hearing was closed: hearing is open again. */
        default void onWakeAgain() {}
        /** Playback head reached the end of utterance {@code id}, unmuted and still allowed. Not proof of audibility. */
        default void onSpeechComplete(String id) {}
        /** Utterance {@code id} ended without completion: cancelled, failed or muted. Exactly one end per id. */
        default void onSpeechEnded(String id, String end) {}
        /** Precedes each transcript: clean, overlap (heard over our own reply) or truncated (hit the utterance cap). */
        default void onCapture(String quality) {}
        /** Before the transcript it belongs to: the number of its {@link HaleySecondReading}. */
        default void onSecondReading(String id) {}
        default void onStopped(String reason) {}
    }

    private static final int RATE = 16000, FRAME = 512;
    /** The other listener's reading of the utterance being finished now (capture thread only). */
    private HaleySecondReading secondReading;
    /**
     * 1.2 seconds from before she was sure someone spoke. 0.4 was too short: a soft or quick first
     * word was over before that, and was lost or bent (owner's phone, Dec 12).
     */
    private static final int LEAD_FRAMES = 38;
    /** When the last owner utterance ended, for the speaking-delay line in the diagnostics log. */
    private volatile long lastHeardAt;
    /*
     * Microphone timing, in line with common assistant practice (Dec 7): the request ends after
     * END_SILENCE_MS of quiet (0.5 to 1 s is usual); one request is capped at UTTERANCE_MS; with
     * nothing said the session ends after IDLE_MS (5 to 8 s is usual; it was 30 s and left the
     * microphone open long after a request). Once a request is taken the owner's side is closed
     * (hearing(false)): only the wake phrase is listened for until she asks for more.
     */
    private static final long SESSION_MS = 3 * 60_000L, IDLE_MS = 9_000L, UTTERANCE_MS = 15_000L;
    /** Speech this long that gives no words was missed, not a cough or a clink. */
    private static final long MISSED_MS = 450L;
    private static final long END_SILENCE_MS = 750L, PLAYBACK_TAIL_MS = 300L;
    private static final long BARGE_MS = 350L, CANDIDATE_CHECK_MS = 115L;
    private static final String ASR = "voice/asr/";
    private final Context app;
    private final Callbacks callbacks;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final AtomicBoolean used = new AtomicBoolean();
    private final AtomicBoolean alive = new AtomicBoolean();
    private final AtomicBoolean stoppedCallback = new AtomicBoolean();
    private final AtomicBoolean recordingRunning = new AtomicBoolean();
    private final AtomicReference<String> endReason = new AtomicReference<>();
    private final AtomicBoolean userSpeaking = new AtomicBoolean();
    private final AtomicLong touched = new AtomicLong();
    private final AtomicLong suppressUntil = new AtomicLong();
    private final AtomicReference<Playback> requested = new AtomicReference<>();
    private final AtomicReference<Playback> playing = new AtomicReference<>();
    private final ExecutorService playbackThread = Executors.newSingleThreadExecutor(worker ->
        new Thread(worker, "Haley-Foreground-Speech"));
    private final KeyguardManager keyguard;
    private final PowerManager power;
    private final AudioManager audioManager;
    private volatile boolean fullDuplex;
    /** The software echo canceller and noise suppressor (owner's switch), while the mic is open. */
    private volatile HaleyApm softEcho;
    /**
     * "Haley" always gets through while she speaks (owner, Dec 12), whatever the switch for talking
     * over her says. With that switch off this canceller cleans the microphone only while she
     * speaks, and only for the wake detector; words for the recogniser never pass through it.
     */
    private volatile HaleyApm nameEcho;
    /** Her own voice last sounded like the wake phrase at this time: the microphone heard her, not the owner. */
    private volatile long ownNameAt = Long.MIN_VALUE / 2;
    private static final long OWN_NAME_MS = 1200L, AFTER_NAME_MS = 600L;
    private HaleyOwnEar ownEar; // the playback thread's alone
    private volatile boolean micOpen;
    private java.util.function.BooleanSupplier playbackOnlyAllowed;
    // One terminal outcome per utterance id; reported on the main thread while the session is alive.
    private final SpeechLedger ledger;

    private static final class Playback {
        final String text;
        final String id;
        final AtomicBoolean canceled = new AtomicBoolean();
        volatile LocalVoice voice;
        volatile boolean echoSafe;
        /** Words still to come while the reply is being written (guarded by this). */
        private final StringBuilder coming = new StringBuilder();
        private boolean open;
        Playback(String text, String id, boolean open) { this.text = text; this.id = id; this.open = open; }
        synchronized void more(String words, boolean last) {
            if (!open) return;
            if (!words.isBlank()) coming.append(coming.length() == 0 ? "" : " ").append(words.trim());
            if (last) open = false;
        }
        /** What came since the last time, cut at its sentence ends. */
        synchronized java.util.List<String> take() {
            java.util.List<String> out = coming.length() == 0 ? java.util.List.of() : HaleySpeechParts.split(coming.toString());
            coming.setLength(0);
            return out;
        }
        synchronized boolean writing() { return open; }
        void cancel() {
            canceled.set(true);
            LocalVoice synth = voice;
            if (synth != null) synth.stop();
        }
    }

    VoiceConversation(Context context, Callbacks callbacks) {
        this.app = context.getApplicationContext();
        this.callbacks = callbacks;
        keyguard = app.getSystemService(KeyguardManager.class);
        power = app.getSystemService(PowerManager.class);
        audioManager = app.getSystemService(AudioManager.class);
        ledger = new SpeechLedger(this::speechEnded);
    }

    private void speechEnded(String id, SpeechLedger.End end) {
        if (end == SpeechLedger.End.COMPLETED) emit(() -> callbacks.onSpeechComplete(id));
        else emit(() -> callbacks.onSpeechEnded(id, end.name().toLowerCase(Locale.ROOT)));
    }

    /** Create a fresh controller per visible assistant session. */
    boolean start() {
        LocalVoice.warm(app);
        if (!used.compareAndSet(false, true)) return alive.get();
        if (!mayUseMic()) {
            end("Unlock your phone and allow the microphone to start a conversation.");
            return false;
        }
        recordingRunning.set(true);
        alive.set(true);
        touched.set(SystemClock.elapsedRealtime());
        state("Getting the microphone ready…");
        new Thread(this::record, "Haley-Foreground-Conversation").start();
        try {
            playbackThread.execute(() -> {
                if (!alive.get()) return;
                try { ownEar = new HaleyOwnEar(new PackagedBackgroundWake(app)); }
                catch (IOException | RuntimeException | LinkageError none) { ownEar = null; }
            });
        } catch (RejectedExecutionException over) { }
        return true;
    }

    /** Output-only mode reuses Amy synthesis and playback without opening AudioRecord. */
    boolean startPlaybackOnly(java.util.function.BooleanSupplier allowed) {
        if (!allowed.getAsBoolean() || !used.compareAndSet(false, true)) return false;
        playbackOnlyAllowed = allowed;
        alive.set(true);
        return true;
    }

    private boolean mayPlay() {
        return playbackOnlyAllowed == null ? mayUseMic() : playbackOnlyAllowed.getAsBoolean();
    }

    /** Extend idle time while responding to the user's ongoing command; not the session cap. */
    void keepAlive() { if (alive.get()) touched.set(SystemClock.elapsedRealtime()); }

    /** False while a request is being worked on: speech is not taken as a request, only the wake phrase. */
    private final AtomicBoolean hearing = new AtomicBoolean(true);
    private PackagedBackgroundWake wakeAgain;
    private boolean noWakeAgain;
    /** The wake phrase in this microphone frame. The recording thread's alone. */
    private boolean nameHeard(short[] pcm) {
        if (wakeAgain == null) {
            if (noWakeAgain) return false;
            try { wakeAgain = new PackagedBackgroundWake(app); }
            catch (IOException | RuntimeException | LinkageError none) {
                // No wake detector here: she is simply not called by name until hearing opens again.
                noWakeAgain = true;
                return false;
            }
        }
        float[] frame = new float[FRAME];
        for (int i = 0; i < FRAME; i++) frame[i] = pcm[i] / 32768f;
        if (!wakeAgain.accept(frame)) return false;
        wakeAgain.rearm();
        return true;
    }
    void hearing(boolean on) {
        hearing.set(on);
        keepAlive();
        if (on && micOpen) state("Listening...");
    }
    boolean hearing() { return hearing.get(); }
    /** Set while a follow-up is listened for: other people's talk never reaches the log. */
    private volatile boolean unnamed;
    /** Speech captured while unnamed may finish recognising after the window closes: it stays local. */
    private volatile long unnamedUntil;
    void unnamed(boolean on) { if (unnamed && !on) unnamedUntil = SystemClock.elapsedRealtime() + 15_000; unnamed = on; }
    private boolean keepLocal() { return unnamed || SystemClock.elapsedRealtime() < unnamedUntil; }
    /** Quiet does not end the talk before this: the card's own listening window decides. */
    private volatile long waitUntil;
    void waitFor(long ms) { waitUntil = SystemClock.elapsedRealtime() + ms; }
    boolean isActive() { return alive.get(); }
    boolean supportsBargeIn() { return alive.get() && fullDuplex; }

    /** Returns the utterance id that its single end event will carry, or null when refused. */
    String speak(String raw) { return speak(raw, false); }

    /** A reply that is still being written: more() adds to it until its last words. */
    String speakOpen(String first) { return speak(first, true); }

    void more(String id, String words, boolean last) {
        Playback job = requested.get();
        if (job != null && job.id.equals(id)) job.more(words, last);
    }

    private String speak(String raw, boolean open) {
        if (!alive.get() || !mayPlay() || raw == null || raw.isBlank()) return null;
        String text = raw.trim();
        Playback next = new Playback(text, ledger.begin(), open); // settles the previous utterance as cancelled
        Playback previous = requested.getAndSet(next);
        if (previous != null) previous.cancel();
        keepAlive();
        try { playbackThread.execute(() -> play(next)); }
        catch (RejectedExecutionException ignored) {
            requested.compareAndSet(next, null);
            ledger.settle(next.id, SpeechLedger.End.FAILED);
            return null;
        }
        return next.id;
    }

    /** Cancels the current response or synthesis without closing the mic. */
    boolean cancelSpeech() {
        Playback active = requested.getAndSet(null);
        if (active == null) return false;
        active.cancel();
        ledger.settle(active.id, SpeechLedger.End.CANCELLED);
        return true;
    }

    /** Mandatory on the assistant's onHide/onDestroy so nothing follows its visible session. */
    void stop() { used.set(true); end("Conversation ended."); }

    private boolean mayUseMic() {
        return app.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
            // Locked or screen off only when the owner turned on listening while locked.
            && (HaleyBackgroundWakeService.lockedWake(app) || (keyguard != null && !keyguard.isKeyguardLocked()
                && !keyguard.isDeviceLocked() && power != null && power.isInteractive()))
            && (audioManager == null || audioManager.getMode() != AudioManager.MODE_IN_CALL);
    }

    volatile boolean visualize;

    private void emit(Runnable operation) {
        main.post(() -> { if (alive.get()) operation.run(); });
    }
    private void state(String message) { emit(() -> callbacks.onState(message)); }

    private void end(String reason) {
        alive.set(false);
        cancelSpeech();
        try {
            playbackThread.execute(() -> {
                HaleyOwnEar ear = ownEar;
                ownEar = null;
                if (ear != null) try { ear.close(); } catch (RuntimeException ignored) { }
            });
        } catch (RejectedExecutionException over) { }
        ahead.shutdown();
        playbackThread.shutdown(); // what is still queued sees that the talk is over and returns
        restoreCallVolume();
        endReason.compareAndSet(null, reason);
        // The microphone closes now, not when the speech models have finished loading: on a slow
        // phone that was 18 s later, and the wake listener waits for it. Once the models are
        // there the recording thread is the one that closes it.
        synchronized (micGate) { if (loadingModels) closeMic(); }
        if (!recordingRunning.get() && stoppedCallback.compareAndSet(false, true))
            main.post(() -> callbacks.onStopped(endReason.get()));
    }

    /**
     * The sound of her last reply, kept as one file in Haley's own diagnostics folder (the
     * next reply replaces it), so a reply that came out wrong can be listened to afterwards.
     */
    private void keepLast(java.util.List<short[]> parts, int sampleRate) {
        try {
            int length = 0;
            for (short[] part : parts) length += part.length;
            short[] pcm = new short[length];
            int at = 0;
            for (short[] part : parts) { System.arraycopy(part, 0, pcm, at, part.length); at += part.length; }
            java.io.File dir = new java.io.File(app.getFilesDir(), "diagnostics");
            if (!dir.isDirectory() && !dir.mkdirs()) return;
            java.nio.ByteBuffer out = java.nio.ByteBuffer.allocate(44 + pcm.length * 2).order(java.nio.ByteOrder.LITTLE_ENDIAN);
            out.put("RIFF".getBytes(java.nio.charset.StandardCharsets.US_ASCII)).putInt(36 + pcm.length * 2)
                .put("WAVEfmt ".getBytes(java.nio.charset.StandardCharsets.US_ASCII)).putInt(16).putShort((short) 1).putShort((short) 1)
                .putInt(sampleRate).putInt(sampleRate * 2).putShort((short) 2).putShort((short) 16)
                .put("data".getBytes(java.nio.charset.StandardCharsets.US_ASCII)).putInt(pcm.length * 2);
            out.asShortBuffer().put(pcm);
            java.nio.file.Files.write(new java.io.File(dir, "voice-last.wav").toPath(), out.array());
        } catch (java.io.IOException | RuntimeException ignored) { }
    }

    /** Works out the next part of a reply while the one before it is heard. */
    private final java.util.concurrent.ExecutorService ahead = java.util.concurrent.Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "haley-voice-ahead");
        t.setDaemon(true);
        return t;
    });

    /** Sentence by sentence: she starts talking once the first one is ready, not the whole reply. */
    private void play(Playback job) {
        boolean finished = false, failed = false;
        muted = false;
        try {
            if (!playAllowed(job)) return;
            state("Preparing my reply...");
            LocalVoice producer = new LocalVoice(app);
            final float replyPace = HaleyVoicePace.factor(app);
            job.voice = producer;
            java.util.List<String> parts = new java.util.ArrayList<>(HaleySpeechParts.split(job.text));
            java.util.List<short[]> said = new java.util.ArrayList<>();
            // Numbers only, per part: when its words came, when its voice was ready, when it played.
            final long began = SystemClock.elapsedRealtime();
            java.util.List<Long> came = new java.util.ArrayList<>();
            while (came.size() < parts.size()) came.add(0L);
            java.util.concurrent.Future<GeneratedAudio> next = null;
            for (int i = 0; ; i++) {
                // Said faster than it is written: wait for the next sentence, a minute and a half at most.
                long waited = SystemClock.elapsedRealtime() + 90_000L;
                while (true) {
                    boolean writing = job.writing(); // asked before the words are taken, so the last are never missed
                    parts.addAll(job.take());
                    while (came.size() < parts.size()) came.add(SystemClock.elapsedRealtime() - began);
                    if (i < parts.size() || !writing || SystemClock.elapsedRealtime() > waited || !playAllowed(job)) break;
                    keepAlive();
                    SystemClock.sleep(40);
                }
                if (!playAllowed(job)) return;
                if (i >= parts.size()) break;
                GeneratedAudio speech = null;
                if (next == null) speech = producer.synth(parts.get(i), replyPace);
                while (speech == null) {
                    try { speech = next.get(50, java.util.concurrent.TimeUnit.MILLISECONDS); if (speech == null) break; }
                    catch (java.util.concurrent.TimeoutException working) { if (!playAllowed(job)) return; }
                }
                if (!playAllowed(job)) return;
                final long ready = SystemClock.elapsedRealtime() - began;
                final String then = i + 1 < parts.size() ? parts.get(i + 1) : null;
                next = then == null ? null : ahead.submit(() -> playAllowed(job) ? producer.synth(then, replyPace) : null);
                // A long reply is never ended by the talk's own clock while she is still speaking.
                if (speech != null && speech.getSampleRate() > 0 && speech.getSamples() != null)
                    waitUntil = Math.max(waitUntil, SystemClock.elapsedRealtime() + 1000L * speech.getSamples().length / speech.getSampleRate() + 5_000L);
                final long start = SystemClock.elapsedRealtime() - began;
                boolean heard = playPart(job, speech, i == 0, said);
                android.util.Log.i("flutter", "[HaleyChatTiming] voice part=" + i + " chars=" + parts.get(i).length()
                    + " textMs=" + came.get(i) + " readyMs=" + ready + " playMs=" + start
                    + " endMs=" + (SystemClock.elapsedRealtime() - began));
                if (!heard) return;
            }
            finished = !parts.isEmpty();
        } catch (Exception | LinkageError | OutOfMemoryError e) {
            failed = true;
            if (playAllowed(job)) state("I could not play that reply. I'm still listening.");
        } finally {
            if (playing.get() == job) suppressUntil.set(SystemClock.elapsedRealtime() + PLAYBACK_TAIL_MS);
            playing.compareAndSet(job, null);
            requested.compareAndSet(job, null);
            keepAlive();
            SpeechLedger.End end = SpeechLedger.outcome(finished, playAllowed(job),
                job.canceled.get(), failed, muted);
            if (ledger.settle(job.id, end) && end == SpeechLedger.End.COMPLETED && micOpen && hearing.get()) state("Listening...");
        }
    }

    /** Some of the reply under way played to a silent stream. Only the playback thread touches it. */
    private boolean muted;

    /** Plays one part; true when it was heard to its end. [said] collects the reply for the diagnostics file. */
    private boolean playPart(Playback job, GeneratedAudio speech, boolean first, java.util.List<short[]> said) throws IOException {
        AudioTrack track = null;
        try {
            if (speech == null) throw new IOException("No voice for that part.");
            int sampleRate = speech.getSampleRate();
            float[] samples = speech.getSamples();
            if (sampleRate < 8000 || sampleRate > 48000 || samples == null || samples.length == 0
                || samples.length > sampleRate * 65)
                throw new IOException("No bounded voice reply.");
            // One loudness for every reply: the voice model's level varies from sentence to sentence.
            float peak = 0f;
            for (float sample : samples) peak = Math.max(peak, Math.abs(sample));
            float gain = peak > 0.02f ? Math.min(4f, 0.89f / peak) : 1f;
            short[] pcm = new short[samples.length];
            for (int i = 0; i < pcm.length; i++)
                pcm[i] = (short)(Math.max(-1, Math.min(1, samples[i] * gain)) * 32767);

            // The beginning is enough to judge a reply by; a story is not written out again at every sentence.
            if (said.size() < 8) { said.add(pcm); keepLast(said, sampleRate); }
            // Do not begin a delayed reply on top of a new utterance.
            if (first && userSpeaking.get()) { job.cancel(); return false; }
            job.echoSafe = fullDuplex;
            if (job.echoSafe) alignCallVolume(); // the call path has its own slider: hers stays the media one
            track = new AudioTrack.Builder()
                .setAudioAttributes(new AudioAttributes.Builder()
                    // The media path by default: the call path is narrow-band (it made her voice
                    // flat next to the same voice played as media) and has its own volume slider.
                    // Only when the owner has asked to talk over her does her voice go on the
                    // call path, because the phone's echo canceller removes nothing else from
                    // the microphone (media playback is not its reference on most phones).
                    .setUsage(fullDuplex ? AudioAttributes.USAGE_VOICE_COMMUNICATION : AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
                .setAudioFormat(new AudioFormat.Builder().setSampleRate(sampleRate)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
                .setBufferSizeInBytes(pcm.length * 2)
                .setTransferMode(AudioTrack.MODE_STATIC).build();
            if (track.write(pcm, 0, pcm.length) != pcm.length)
                throw new IOException("Could not buffer my voice.");
            if (!playAllowed(job)) return false;

            // A muted or zero-volume stream can not count as delivered (still played for the screen).
            muted |= !audible(false);
            playing.set(job);
            long deadline = SystemClock.elapsedRealtime() + (1000L * pcm.length / sampleRate) + 750L;
            int fed = 0;
            HaleyOwnEar ear = micOpen ? ownEar : null;
            if (ear != null && first) ear.begin();
            track.play();
            long heardAt = lastHeardAt;
            if (heardAt > 0) {
                lastHeardAt = 0;
                HaleyDiagnostics.init(app);
                HaleyDiagnostics.line("voice reply-start ms-after-speech-end=" + (SystemClock.elapsedRealtime() - heardAt));
            }
            if (first) emit(() -> callbacks.onPlaybackRequested(job.id));
            state(job.echoSafe ? "Speaking. You can interrupt." : "Speaking. Listening resumes after the reply.");
            // Stop promptly from the audio-owning thread; playback never pulls in more PCM here.
            int nextMeter = 0;
            while (playAllowed(job) && SystemClock.elapsedRealtime() < deadline
                && track.getPlaybackHeadPosition() < pcm.length) {
                // Her own speech is the software canceller's only reference: handed over as the
                // speaker plays it, a little ahead (AEC3 finds the exact delay).
                HaleyApm cleaner = softEcho != null ? softEcho : nameEcho;
                int head = track.getPlaybackHeadPosition();
                if (visualize && head >= nextMeter && head < pcm.length) {
                    nextMeter = head + sampleRate / 15;
                    String levels = HaleyBands.measure(pcm, head, pcm.length - head, sampleRate);
                    emit(() -> callbacks.onBands(true, levels));
                }
                int upTo = Math.min(pcm.length, head + sampleRate / 25);
                if (upTo > fed) {
                    if (cleaner != null) cleaner.render(pcm, fed, upTo - fed, sampleRate);
                    if (ear != null) {
                        try { if (ear.hear(pcm, fed, upTo - fed, sampleRate)) ownNameAt = SystemClock.elapsedRealtime(); }
                        catch (RuntimeException broken) { ear = null; }
                    }
                    fed = upTo;
                }
                SystemClock.sleep(10);
            }
            // Head at the last frame = handed to the mixer, not proof the owner heard it.
            boolean heard = track.getPlaybackHeadPosition() >= pcm.length;
            muted |= !audible(false);
            return heard;
        } finally {
            if (track != null) {
                try { if (track.getPlayState() == AudioTrack.PLAYSTATE_PLAYING) track.stop(); }
                catch (IllegalStateException ignored) {}
                track.release();
            }
        }
    }

    /**
     * While she can be interrupted her voice plays on the phone's call stream (echo cancelling
     * needs that), which has its own volume slider; otherwise it plays on the media stream. The
     * two sliders rarely match, so her voice jumped in loudness between procedures. The media
     * slider is the one the owner sets: the call stream follows it for the conversation and gets
     * its old level back at the end.
     */
    private int callVolumeBefore = -1;
    private void alignCallVolume() {
        if (audioManager == null) return;
        try {
            int mediaMax = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC);
            int callMax = audioManager.getStreamMaxVolume(AudioManager.STREAM_VOICE_CALL);
            if (mediaMax <= 0 || callMax <= 0) return;
            int media = audioManager.getStreamVolume(AudioManager.STREAM_MUSIC);
            int wanted = media == 0 ? 0 : Math.max(1, Math.round(media * (float) callMax / mediaMax));
            int now = audioManager.getStreamVolume(AudioManager.STREAM_VOICE_CALL);
            if (now == wanted) return;
            if (callVolumeBefore < 0) callVolumeBefore = now;
            audioManager.setStreamVolume(AudioManager.STREAM_VOICE_CALL, wanted, 0);
        } catch (RuntimeException refused) { /* Do Not Disturb or the maker's policy: leave it */ }
    }
    private void restoreCallVolume() {
        int before = callVolumeBefore;
        callVolumeBefore = -1;
        if (before < 0 || audioManager == null) return;
        try { audioManager.setStreamVolume(AudioManager.STREAM_VOICE_CALL, before, 0); }
        catch (RuntimeException refused) { }
    }

    /** Nonzero, unmuted volume on the stream this usage plays on. Not proof of audibility. */
    private boolean audible(boolean voiceCall) {
        if (audioManager == null) return false;
        int stream = voiceCall ? AudioManager.STREAM_VOICE_CALL : AudioManager.STREAM_MUSIC;
        try { return audioManager.getStreamVolume(stream) > 0 && !audioManager.isStreamMute(stream); }
        catch (RuntimeException unknown) { return false; }
    }

    private boolean playAllowed(Playback job) {
        return alive.get() && !job.canceled.get() && mayPlay();
    }

    /** Which recogniser is turning commands into words (for the diagnostics line). */
    private volatile String listener = "zipformer-small";

    /**
     * The strong recogniser for commands: Nemotron Speech Streaming 0.6B (sherpa-onnx export),
     * read from the phone's models folder when the owner has put it there. It is about nine
     * times the size of the bundled one, which was trained on read-aloud books and mishears
     * everyday request words. The wake word keeps its own tiny model. Null when the files are
     * not all there, when this build of the engine refuses them, or when the last try to load
     * them ended the app (a marker file is left while loading, so that is tried once only).
     */
    /**
     * Needs speech engine library 1.13.0 or newer (the build uses 2.0.3). Version 1.12.39 writes at most one
     * word-piece per audio step for this model, so pieces are dropped ("picture of a deer" came
     * out as "pict of a de", on the phone and on the PC alike, Dec 6). Fixed upstream in 1.13.0.
     */
    private static final boolean STRONG_ENGINE_READY = true;

    /**
     * The big listener stays loaded between conversations (owner, Dec 7: every "Haley" felt
     * like starting her up again; loading it took 2.4 to 3 seconds each time and words said in
     * that gap were lost). One copy, used by one conversation at a time, let go after a quiet
     * spell or when Android is short of memory.
     */
    private static final Object KEEP = new Object();
    private static final long KEEP_IDLE_MS = 15 * 60_000L;
    private static OnlineRecognizer kept;
    /** A listener that takes this long to load is never let go to save memory or time: it would not be ready for the next words. */
    private static final long SLOW_LOAD_MS = 5000;
    private static boolean keptSmall, keptSlow;
    private static boolean keptInUse;
    private static int keptTurn;
    private static boolean watchingMemory;
    private static final android.os.Handler KEEPER = new android.os.Handler(android.os.Looper.getMainLooper());

    /** Gives the listener back after a conversation: the kept one stays loaded, any other is released. */
    private static void giveBack(OnlineRecognizer asr) {
        synchronized (KEEP) {
            if (asr != kept) { asr.release(); return; }
            keptInUse = false;
            final int turn = ++keptTurn;
            KEEPER.postDelayed(() -> { synchronized (KEEP) { if (turn == keptTurn) dropKeptLocked("quiet"); } }, KEEP_IDLE_MS);
        }
    }

    private static void dropKeptLocked(String why) {
        if (kept == null || keptInUse || keptSlow && !"replaced".equals(why)) return;
        kept.release();
        kept = null;
        HaleyDiagnostics.line("hearing listener let go (" + why + ")");
    }

    /** Android is short of memory: the kept listener is let go unless a conversation is using it. */
    public static void lowMemory() { synchronized (KEEP) { dropKeptLocked("low memory"); } }

    /** This install's stamp: a mark left by an older install says nothing about this one. */
    private long installStamp() {
        try { return app.getPackageManager().getPackageInfo(app.getPackageName(), 0).lastUpdateTime; }
        catch (PackageManager.NameNotFoundException | RuntimeException unknown) { return 0L; }
    }

    private static String readMark(java.io.File mark) {
        if (!mark.exists()) return null;
        try { return new String(java.nio.file.Files.readAllBytes(mark.toPath()), java.nio.charset.StandardCharsets.US_ASCII); }
        catch (java.io.IOException unreadable) { return ""; }
    }

    private OnlineRecognizer strongRecognizer() {
        if (!STRONG_ENGINE_READY || !HaleyListener.NEMOTRON.equals(HaleyListener.here(app))) return null;
        synchronized (KEEP) {
            if (kept != null && !keptSmall && !keptInUse) {
                keptInUse = true;
                keptTurn++;
                listener = "nemotron-speech-0.6b";
                HaleyDiagnostics.init(app);
                HaleyDiagnostics.line("hearing listener nemotron-speech-0.6b on loadMs=0 (kept loaded)");
                return kept;
            }
        }
        java.io.File base = app.getExternalFilesDir(null);
        if (base == null) return null;
        java.io.File dir = new java.io.File(base, "models/nemotron-speech-0.6b");
        java.io.File enc = new java.io.File(dir, "encoder.int8.onnx"), dec = new java.io.File(dir, "decoder.int8.onnx"),
            join = new java.io.File(dir, "joiner.int8.onnx"), tokens = new java.io.File(dir, "tokens.txt");
        if (enc.length() != 652916849L || dec.length() != 7257753L || join.length() != 1735862L || tokens.length() != 8952L) return null;
        HaleyDiagnostics.init(app);
        java.io.File trying = new java.io.File(app.getNoBackupFilesDir(), "nemotron-speech.loading");
        // The mark says a load began and the app died before it ended. One cut-short load on Dec 19
        // used to keep the strong listener off for good. Now it is never off for good: a new install
        // starts fresh, one cut short is retried at once, then it rests 1 h, 2 h ... at most a day
        // between tries (HaleyLoadRetry). The file sizes above are its integrity check.
        // Not while the chat model's processor copy (about 5 GB) is in memory or the phone is short:
        // this listen uses the small one and the strong one is tried next time, with nothing counted.
        android.app.ActivityManager.MemoryInfo free = new android.app.ActivityManager.MemoryInfo();
        android.app.ActivityManager am = app.getSystemService(android.app.ActivityManager.class);
        if (am != null) am.getMemoryInfo(free);
        if (LocalChat.cpuCopyLoaded() || am != null && (free.lowMemory || free.availMem < 2L * 1024 * 1024 * 1024)) {
            HaleyDiagnostics.line("hearing listener nemotron-speech waits: memory is busy; small one this time");
            return null;
        }
        String was = readMark(trying);
        long stamp = installStamp(), now = System.currentTimeMillis();
        int cutShort = HaleyLoadRetry.cutShort(was, stamp);
        long wait = HaleyLoadRetry.waitMs(was, stamp, now);
        if (wait > 0) {
            HaleyDiagnostics.line("hearing listener nemotron-speech resting: " + cutShort
                    + " loads did not finish; small one for now, next try in min=" + (wait / 60_000));
            return null;
        }
        if (cutShort > 0) HaleyDiagnostics.line("hearing listener nemotron-speech: " + cutShort + " loads did not finish; trying again");
        long begin = SystemClock.elapsedRealtime();
        try {
            java.nio.file.Files.write(trying.toPath(), HaleyLoadRetry.mark(stamp, cutShort + 1, now)
                    .getBytes(java.nio.charset.StandardCharsets.US_ASCII));
            OnlineModelConfig model = new OnlineModelConfig();
            model.getTransducer().setEncoder(enc.getPath());
            model.getTransducer().setDecoder(dec.getPath());
            model.getTransducer().setJoiner(join.getPath());
            model.setTokens(tokens.getPath());
            model.setNumThreads(4);
            model.setProvider("cpu");
            OnlineRecognizerConfig config = new OnlineRecognizerConfig();
            config.setEnableEndpoint(false);
            config.setModelConfig(model);
            config.setDecodingMethod("greedy_search");
            OnlineRecognizer strong = new OnlineRecognizer(null, config);
            trying.delete();
            listener = "nemotron-speech-0.6b";
            HaleyDiagnostics.line("hearing listener nemotron-speech-0.6b on loadMs=" + (SystemClock.elapsedRealtime() - begin));
            synchronized (KEEP) {
                dropKeptLocked("replaced"); // the small one, when the strong one has just arrived
                if (kept == null) { kept = strong; keptSmall = keptSlow = false; keptInUse = true; keptTurn++; }
                if (!watchingMemory) {
                    watchingMemory = true;
                    app.getApplicationContext().registerComponentCallbacks(new android.content.ComponentCallbacks2() {
                        @Override public void onTrimMemory(int level) {
                            if (level >= TRIM_MEMORY_RUNNING_LOW && level != TRIM_MEMORY_UI_HIDDEN) lowMemory();
                        }
                        @Override public void onLowMemory() { lowMemory(); }
                        @Override public void onConfigurationChanged(android.content.res.Configuration c) { }
                    });
                }
            }
            return strong;
        } catch (java.io.IOException | RuntimeException | LinkageError refused) {
            // The mark stays: a load that fails rests like one cut short, and is tried again later.
            HaleyDiagnostics.line("hearing listener nemotron-speech failed (" + refused.getClass().getSimpleName() + "); small one for now, tried again later");
            return null;
        }
    }

    private OnlineRecognizer recognizer() {
        OnlineRecognizer strong;
        // One strong load at a time: two starts could load it twice or overwrite each other's mark.
        synchronized (LOADING) { strong = strongRecognizer(); }
        if (strong != null) return strong;
        listener = "zipformer-small";
        synchronized (LOADING) {
            synchronized (KEEP) {
                if (kept != null && keptSmall && !keptInUse) {
                    keptInUse = true;
                    keptTurn++;
                    HaleyDiagnostics.line("hearing listener zipformer-small on loadMs=0 (kept loaded)");
                    return kept;
                }
            }
            final long begin = SystemClock.elapsedRealtime();
            OnlineRecognizer small = loadSmall(app);
            final long took = SystemClock.elapsedRealtime() - begin;
            HaleyDiagnostics.line("hearing listener zipformer-small on loadMs=" + took);
            app.getSharedPreferences("haley_wake", Context.MODE_PRIVATE).edit().putLong("listener_load_ms", took).apply();
            synchronized (KEEP) {
                if (kept == null) { kept = small; keptSmall = true; keptSlow = took >= SLOW_LOAD_MS; keptInUse = true; keptTurn++; }
            }
            return small;
        }
    }

    /** One load at a time: a conversation that starts while the listener is being made ready waits for that one. */
    private static final Object LOADING = new Object();

    /** Loading the small listener takes long on this phone: as measured, or assumed on a 32-bit one. */
    static boolean slowListener(Context c) {
        long last = c.getApplicationContext().getSharedPreferences("haley_wake", Context.MODE_PRIVATE).getLong("listener_load_ms", -1);
        return last < 0 ? !android.os.Process.is64Bit() : last >= SLOW_LOAD_MS;
    }

    /** Makes the small listener ready before it is needed, on a phone where loading it is slow. */
    static void warmListener(Context c) {
        final Context app = c.getApplicationContext();
        if (!slowListener(app)) return;
        if (HaleyListener.NEMOTRON.equals(HaleyListener.here(app))) return;
        Thread t = new Thread(() -> {
            synchronized (LOADING) {
                synchronized (KEEP) { if (kept != null) return; }
                long begin = SystemClock.elapsedRealtime();
                try {
                    OnlineRecognizer small = loadSmall(app);
                    long took = SystemClock.elapsedRealtime() - begin;
                    HaleyDiagnostics.line("hearing listener zipformer-small made ready loadMs=" + took);
                    app.getSharedPreferences("haley_wake", Context.MODE_PRIVATE).edit().putLong("listener_load_ms", took).apply();
                    synchronized (KEEP) {
                        if (kept == null) { kept = small; keptSmall = true; keptSlow = took >= SLOW_LOAD_MS; } else small.release();
                    }
                } catch (RuntimeException | LinkageError none) {
                    HaleyDiagnostics.line("hearing listener not made ready: " + none.getClass().getSimpleName());
                }
            }
        }, "haley-listener-warm");
        t.setDaemon(true);
        t.start();
    }

    private static OnlineRecognizer loadSmall(Context app) {
        final java.io.File outside = HaleyVoiceFiles.asrDir(app);
        HaleyVoiceFiles.need(app, outside, ASR + "encoder.onnx", "The speech model", HaleyVoiceFiles.ASR_FOLDER);
        final String ASR = HaleyVoiceFiles.prefix(outside, VoiceConversation.ASR);
        final android.content.res.AssetManager files = HaleyVoiceFiles.assets(app, outside);
        OnlineModelConfig model = new OnlineModelConfig();
        model.getTransducer().setEncoder(ASR + "encoder.onnx");
        model.getTransducer().setDecoder(ASR + "decoder.onnx");
        model.getTransducer().setJoiner(ASR + "joiner.onnx");
        model.setTokens(ASR + "tokens.txt");
        model.setNumThreads(2);
        model.setProvider("cpu");
        OnlineRecognizerConfig config = new OnlineRecognizerConfig();
        config.setEnableEndpoint(false);
        config.setModelConfig(model);
        // The words as heard, nothing leaned toward a list of names (owner, Dec 7: the
        // hearing filter changed and blocked real words; the language model understands them).
        config.setDecodingMethod("greedy_search");
        return new OnlineRecognizer(files, config);
    }

    /**
     * Gemma sometimes answers the sound instead of writing it down ("I'm sorry, but I cannot
     * fulfill this request. I am unable to process audio recordings.", owner's phone, Dec 9
     * 08:59, which then ran as the owner's words). Such a reply, or one far longer than what the
     * recogniser heard, is not a reading of the sound: the recogniser's words stand.
     */
    static boolean notHeardWords(String said, String recognised) {
        String t = said.toLowerCase(java.util.Locale.ROOT);
        if (t.matches("(?s).*\\b(i'?m sorry|i am sorry|i cannot|i can't|i can not|i am unable|i'm unable|unable to (process|hear|transcribe)|"
                + "as an ai|audio recording|this request|no speech|cannot fulfill|can not fulfill|transcri(be|ption))\\b.*")) return true;
        int heard = recognised.isBlank() ? 0 : recognised.trim().split("\\s+").length;
        int words = said.trim().split("\\s+").length;
        return heard > 0 && words > heard * 2 + 4;
    }

    /** Natural log of 0.5: a word-piece the recogniser gave less than an even chance. */
    private static final float UNSURE = -0.69f;

    private static float[] joined(java.util.List<float[]> audio) {
        int n = 0;
        for (float[] a : audio) n += a.length;
        float[] all = new float[n];
        int at = 0;
        for (float[] a : audio) { System.arraycopy(a, 0, all, at, a.length); at += a.length; }
        return all;
    }

    private String gemmaListen(float[] sound, String other, String label) {
        long began = SystemClock.elapsedRealtime();
        long[] stats = new long[10];
        try {
            String said = new LocalChat().hear(app, sound, stats);
            HaleyDiagnostics.init(app);
            HaleyDiagnostics.line("hearing " + label + " by=gemma-4-e4b [" + (unnamed ? "not logged" : said) + "] ms=" + (SystemClock.elapsedRealtime() - began)
                + " encoderLoadMs=" + stats[3] / 1000 + " hearMs=" + stats[4] / 1000 + " writeMs=" + stats[5] / 1000
                + " soundMs=" + sound.length * 1000L / RATE + " other=" + listener + " [" + (unnamed ? "not logged" : other) + "]");
            return said;
        } catch (Exception | LinkageError failed) {
            HaleyDiagnostics.line("hearing " + label + " by=gemma-4-e4b failed: " + failed.getClass().getSimpleName());
            return null;
        } finally { Arrays.fill(sound, 0f); }
    }

    /**
     * The owner's choice of listener (HaleyListener). With Gemma chosen the chat model reads the
     * sound itself and its words are used; the recogniser's reading stands when Gemma is not on
     * the phone or says nothing. While the owner is comparing the two, the listener that was not
     * used hears the same sound afterwards, in the background, and both are logged with times.
     */
    private String gemmaHearing(String recognised, java.util.List<float[]> audio, float[] sureness, long voicedMs) {
        secondReading = null;
        // The service hears it as well; a click or a breath is not sent.
        // Follow-up talk not addressed to her stays on the phone (review, Dec 26): it may be someone
        // else in the room, so only her own recogniser hears it; the service hears accepted turns.
        if (!keepLocal() && HaleyListener.ONLINE.equals(HaleyListener.choice(app)) && !audio.isEmpty() && (!recognised.isBlank() || voicedMs >= 200)) {
            String said = HaleyOnlineEars.hear(app, joined(audio), !keepLocal());
            if (said != null) return said.isBlank() ? recognised : said;
        }
        boolean chosen = HaleyListener.GEMMA.equals(HaleyListener.here(app));
        // A second opinion: when the recogniser itself was unsure of a word-piece (it gives each
        // one a probability), Gemma hears the same sound and its reading is used. This catches
        // real words in the wrong place ("at a timer"), which no word list can, and costs the
        // extra second only on doubtful requests.
        float least = 0f;
        if (sureness != null) for (float p : sureness) least = Math.min(least, p);
        boolean unsure = !chosen && !recognised.isBlank() && least < UNSURE;
        if (!chosen && !unsure &&
                (recognised.isBlank() || LocalChat.modelBusy() || !HaleyListener.compare(app))) return recognised;
        if (audio.isEmpty() || !LocalChat.canHear(app)) return recognised;
        final float[] sound = joined(audio);
        if (chosen || unsure) {
            String said = gemmaListen(sound, recognised, chosen ? "heard" : "second-opinion least=" + least);
            return said == null || said.isBlank() || notHeardWords(said, recognised) ? recognised : said;
        }
        // The comparison is only a measurement: it never runs on an empty capture, and never
        // while a picture, sound or song is being made (it loads the chat model, which took the
        // graphics chip from a picture and memory from a song, Dec 7).
        if (recognised.isBlank() || HaleyHeadless.longJobRunning()) return recognised;
        final HaleySecondReading mine = secondReading = HaleySecondReading.begin(recognised);
        Thread t = new Thread(() -> {
            String said = null;
            try { said = gemmaListen(sound, recognised, "compare"); }
            finally { mine.end(said == null || notHeardWords(said, recognised) ? null : said); }
        }, "haley-hearing-compare");
        t.setDaemon(true);
        t.start();
        return recognised;
    }

    /**
     * A new utterance. Both recognisers read a sentence that starts at once badly; half a second of
     * quiet settles them (the small one: 59 first words of 64 instead of 54, quiet speech, Dec 12).
     */
    private OnlineStream begin(OnlineRecognizer asr) {
        OnlineStream s = asr.createStream("");
        s.acceptWaveform(new float[RATE / 2], RATE);
        return s;
    }

    /** The loudest sample of a capture, 0 to 1 (diagnostics only). */
    private static float peak(java.util.List<float[]> audio) {
        float most = 0f;
        for (float[] part : audio) for (float s : part) most = Math.max(most, Math.abs(s));
        return Math.round(most * 1000) / 1000f;
    }

    /** The owner's names for this recogniser's streams ("" when it has no hotword support). */

    private Vad voiceDetector() {
        final java.io.File outside = HaleyVoiceFiles.asrDir(app);
        HaleyVoiceFiles.need(app, outside, ASR + "silero_vad.onnx", "The speech model", HaleyVoiceFiles.ASR_FOLDER);
        VadModelConfig cfg = new VadModelConfig();
        cfg.getSileroVadModelConfig().setModel(HaleyVoiceFiles.prefix(outside, ASR) + "silero_vad.onnx");
        cfg.getSileroVadModelConfig().setWindowSize(FRAME);
        cfg.getSileroVadModelConfig().setThreshold(0.59f);
        cfg.getSileroVadModelConfig().setMinSpeechDuration(0.16f);
        cfg.getSileroVadModelConfig().setMinSilenceDuration(0.26f);
        cfg.setNumThreads(1);
        return new Vad(HaleyVoiceFiles.assets(app, outside), cfg);
    }

    private void record() {
        AudioRecord audio = null;
        AcousticEchoCanceler aec = null;
        android.media.audiofx.NoiseSuppressor quiet = null;
        OnlineRecognizer asr = null;
        Vad vad = null;
        OnlineStream stream = null;
        // The current utterance's audio, kept only until it is recognised (level 2 re-reading).
        java.util.ArrayList<float[]> heardAudio = new java.util.ArrayList<>();
        long deadline = SystemClock.elapsedRealtime() + SESSION_MS;
        String endedReason = "Conversation ended.";
        boolean heldOthers = false;
        try {
            if (!alive.get() || !mayUseMic()) return;
            int minimum = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT);
            if (minimum <= 0) throw new IOException("No 16kHz microphone.");
            // Talking over her (owner's switch): the phone's echo canceller only removes her voice
            // from the microphone when both ends are on the call path, so the phone is put in
            // communication mode before the microphone opens and her voice plays on that path,
            // on the loudspeaker unless a headset is in use. Restored when the talk ends.
            // The software canceller takes her voice out on the ordinary media path, so with it on
            // the phone stays out of communication mode.
            // Where the phone's own canceller gives only hiss, the software one does its work.
            HaleyApm soft = HaleyApm.on(app) || callMicDeaf(app) ? HaleyApm.open(RATE) : null;
            HaleyDiagnostics.init(app);
            HaleyDiagnostics.line("voice software echo canceller on=" + (soft != null)
                    + " switch=" + HaleyApm.on(app) + " library=" + HaleyApm.available());
            // With everything the phone plays as its reference, the software canceller gets the
            // plain microphone: a second canceller in front of it would keep changing the sound.
            final boolean wholePhone = soft != null && HaleyPlaybackSound.held();
            if (wholePhone) HaleyPlaybackSound.want(true, new short[0], 0);
            HaleyDiagnostics.line("voice removes everything the phone plays=" + wholePhone);
            if (HaleyBackgroundWakeService.bargeIn(app) && soft == null) callPath = enterCallPath();
            heldOthers = HaleyListenFocus.hold(app);
            slowHere = slowListener(app);
            // The plain microphone where the call-style one gives only hiss on this phone.
            boolean plain = wholePhone || callMicDeaf(app);
            HaleyDiagnostics.line("voice plain microphone=" + plain);
            // Her name was heard on this same microphone a moment ago: carry on with it, unless
            // the speech model must still load, which its buffer is too short for.
            final AudioRecord adopted = plain && kept != null ? HaleyWakeHandoff.adopt() : null;
            if (adopted != null) audio = adopted;
            else {
                HaleyWakeHandoff.claim();
                if (!HaleyMicLease.awaitClosed(1500)) HaleyDiagnostics.line("voice opening while another recorder is still open");
                audio = microphone(plain, minimum);
                HaleyMicLease.recorderOpening();
            }
            synchronized (micGate) { liveMic = audio; loadingModels = true; }
            HaleyDiagnostics.line("voice carries on with the wake microphone=" + (adopted != null));
            if (audio.getState() != AudioRecord.STATE_INITIALIZED)
                throw new IOException("Voice recorder could not initialize.");

            if (!plain && AcousticEchoCanceler.isAvailable()) {
                try {
                    aec = AcousticEchoCanceler.create(audio.getAudioSessionId());
                    // Talking over her is the owner's switch (off by default): see bargeIn.
                    fullDuplex = callPath && HaleyBackgroundWakeService.bargeIn(app) && aec != null
                        && (aec.getEnabled() || aec.setEnabled(true) == AudioEffect.SUCCESS && aec.getEnabled());
                } catch (RuntimeException ignored) { fullDuplex = false; }
                // The phone's echo canceller is on whenever the phone has one, whatever the
                // talk-over switch says: the switch only decides whether she listens while she
                // speaks (owner, Dec 11: this should be standard).
                boolean echoOn = false;
                try { echoOn = aec != null && (aec.getEnabled() || aec.setEnabled(true) == AudioEffect.SUCCESS); } catch (RuntimeException ignored) { }
                HaleyDiagnostics.init(app);
                HaleyDiagnostics.line("voice phone echo canceller on=" + echoOn);
            }
            // The phone's own noise suppressor, where there is one: steady noise and quiet
            // background sound are taken out before the words are recognised.
            if (!plain && android.media.audiofx.NoiseSuppressor.isAvailable()) {
                boolean on = false;
                try {
                    quiet = android.media.audiofx.NoiseSuppressor.create(audio.getAudioSessionId());
                    on = quiet != null && (quiet.getEnabled() || quiet.setEnabled(true) == AudioEffect.SUCCESS);
                } catch (RuntimeException ignored) { }
                HaleyDiagnostics.init(app);
                HaleyDiagnostics.line("voice phone noise suppressor on=" + on);
            }
            // The software canceller hears her through her own speech, so talking over her works
            // on the media path too.
            if (soft != null && HaleyBackgroundWakeService.bargeIn(app)) fullDuplex = true;
            softEcho = soft;
            if (soft == null && !fullDuplex) nameEcho = HaleyApm.open(RATE, false);
            // No canceller on this phone: back to the ordinary path, she simply does not listen
            // while she speaks.
            if (!fullDuplex && callPath) { leaveCallPath(); callPath = false; }
            HaleyDiagnostics.init(app);
            HaleyDiagnostics.line("voice hears her name while speaking, canceller=" + (soft != null || nameEcho != null || fullDuplex));
            HaleyDiagnostics.line("voice echo-cancel=" + fullDuplex + " call-path=" + callPath
                    + " aec-available=" + AcousticEchoCanceler.isAvailable());
            if (!alive.get() || !mayUseMic()) return;
            if (adopted == null) audio.startRecording();
            if (audio.getRecordingState() != AudioRecord.RECORDSTATE_RECORDING)
                throw new IOException("No active voice recording.");
            // The microphone is live; startup audio is bounded by the Android buffer.
            final long micOpenAt = SystemClock.elapsedRealtime();
            micOpen = true;
            emit(callbacks::onCaptureOpened);
            state("Listening. Getting speech recognition ready…");
            asr = recognizer();
            vad = voiceDetector();
            synchronized (micGate) { loadingModels = false; }
            if (!alive.get() || !mayUseMic()) return;
            final long startupMs = SystemClock.elapsedRealtime() - micOpenAt;
            HaleyDiagnostics.init(app);
            HaleyDiagnostics.line("voice ready ms-after-mic-open=" + startupMs);
            if (!VoiceStartupWindow.canKeepBeginning(startupMs, audio.getBufferSizeInFrames(), RATE, FRAME)) {
                // Do not run a partial command or replay this attempt after the owner tries again.
                float[] dropped = HaleyWakeHandoff.take();
                if (dropped != null) Arrays.fill(dropped, 0f);
                endedReason = VoiceStartupWindow.RETRY;
                return;
            }
            // Model initialization is not idle owner time; drain the captured beginning.
            keepAlive();
            state(fullDuplex ? "Listening. You can interrupt a reply."
                : "Listening. This audio route pauses listening while I speak.");

            short[] pcm = new short[FRAME];
            float[] frame = new float[FRAME];
            ArrayDeque<float[]> lead = new ArrayDeque<>();
            long begin = 0, lastVoice = 0, lastCandidateCheck = 0, silencedSince = 0, routePoll = 0;
            String previousCandidate = "";
            int stable = 0, voicedFrames = 0;
            int filled = 0, meter = 0;
            long micSamples = adopted == null ? 0 : HaleyWakeHandoff.liveSamples, openUntil = 0;
            Playback overlap = null;
            boolean interrupted = false, suppressed = false;
            double noise = 0.0015;
            final HaleyMicGain gain = new HaleyMicGain();
            gain.settle(noise);
            heardLoudest = 0; heardVoicedMs = 0; heardWords = false; othersMic = false;
            listenedAt = SystemClock.elapsedRealtime();
            // Until the call-style microphone has once carried sound on this phone, it is watched.
            HaleyMicCheck check = !plain && !callMicHeard(app) ? new HaleyMicCheck(CALL_MIC_FLAT_MS) : null;
            boolean swapped = false;
            long swappedAt = 0;

            // Words said in the same breath as the wake phrase start the first utterance.
            float[] handed = HaleyWakeHandoff.take();
            if (handed != null) heardLoudest = gain.prepareWake(handed, FRAME);
            if (handed != null && handed.length >= FRAME * 6) {
                stream = begin(asr);
                stream.acceptWaveform(handed, RATE);
                heardAudio.clear();
                heardAudio.add(Arrays.copyOf(handed, handed.length));
                Arrays.fill(handed, 0f);
                begin = lastVoice = SystemClock.elapsedRealtime();
                userSpeaking.set(true);
                state("Hearing you...");
            } else if (handed != null) {
                // A fast handoff may contain only the first syllable. Keep it
                // in the existing pre-roll until live speech is detected.
                if (handed.length > 0) lead.addLast(Arrays.copyOf(handed, handed.length));
                Arrays.fill(handed, 0f);
            }

            while (alive.get()) {
                long now = SystemClock.elapsedRealtime();
                if (!mayUseMic()) { endedReason = "Conversation stopped when the microphone became unavailable."; break; }
                if (now >= deadline && now >= waitUntil && stream == null || (now >= waitUntil && now - touched.get() >= IDLE_MS && requested.get() == null
                    && stream == null)) {
                    // A recorder observed earlier may have stopped before timeout.
                    othersMic = !heardWords && HaleyOtherListener.recording(app, audio.getAudioSessionId());
                    endedReason = HaleyOtherListener.missedReason(othersMic, false);
                    break;
                }
                if (Build.VERSION.SDK_INT >= 29 && now >= routePoll) {
                    routePoll = now + 500;
                    AudioRecordingConfiguration route = audio.getActiveRecordingConfiguration();
                    if (route != null && route.isClientSilenced()) {
                        if (silencedSince == 0) silencedSince = now;
                        if (now - silencedSince > 1500) {
                            othersMic = HaleyOtherListener.recording(app, audio.getAudioSessionId());
                            endedReason = HaleyOtherListener.missedReason(othersMic, true);
                            break;
                        }
                    } else silencedSince = 0;
                    if (fullDuplex && softEcho == null && aec != null && !aec.getEnabled()) fullDuplex = false;
                }

                int got = audio.read(pcm, filled, FRAME - filled, AudioRecord.READ_NON_BLOCKING);
                if (got < 0) throw new IOException("Audio read stopped.");
                if (got == 0) { SystemClock.sleep(10); continue; }
                filled += got;
                if (filled < FRAME) continue;
                filled = 0;
                if (visualize && playing.get() == null && (++meter & 1) == 0) {
                    String levels = HaleyBands.measure(pcm, 0, FRAME, RATE);
                    emit(() -> callbacks.onBands(false, levels));
                }
                if (check != null && playing.get() == null && now >= suppressUntil.get()) {
                    HaleyMicCheck.State carries = check.add(pcm, FRAME);
                    if (carries == HaleyMicCheck.State.HEARD) {
                        // Sound right across the change is a result. Sound only later, after a pause, proves
                        // little once, but the same at several openings in a row is one too.
                        if (swapped && now - swappedAt > SWAP_PROOF_MS) callMicHiss(app);
                        else callMicResult(app, !swapped);
                        check = null;
                    } else if (!swapped && carries == HaleyMicCheck.State.FLAT && stream == null) {
                        HaleyDiagnostics.line("voice call-style microphone carried only hiss: changing to the plain one");
                        closeMic();
                        if (aec != null) { aec.release(); aec = null; }
                        if (quiet != null) { try { quiet.release(); } catch (RuntimeException ignored) { } quiet = null; }
                        if (softEcho == null) {
                            fullDuplex = false; // it rested on the phone's own canceller
                            if (nameEcho == null) nameEcho = HaleyApm.open(RATE, false);
                        }
                        if (!alive.get() || !mayUseMic()) return;
                        audio = microphone(true, minimum);
                        HaleyMicLease.recorderOpening();
                        synchronized (micGate) { liveMic = audio; }
                        if (audio.getState() != AudioRecord.STATE_INITIALIZED) throw new IOException("No plain microphone.");
                        audio.startRecording();
                        if (audio.getRecordingState() != AudioRecord.RECORDSTATE_RECORDING) throw new IOException("No active voice recording.");
                        micSamples = 0;
                        lead.clear();
                        vad.reset();
                        keepAlive();
                        swapped = true;
                        swappedAt = SystemClock.elapsedRealtime();
                        check = new HaleyMicCheck(Integer.MAX_VALUE);
                        continue;
                    }
                }
                HaleyApm cleaner = softEcho;
                if (cleaner != null && wholePhone) {
                    HaleyPlaybackSound.want(true, pcm, FRAME);
                    cleaner.capture(app, pcm, 0, FRAME, HaleyApm.heardAt(audio, micSamples, FRAME));
                } else if (cleaner != null) cleaner.capture(pcm, 0, FRAME);
                micSamples += FRAME;
                Playback output = playing.get();
                // Just called by name: what follows ("Haley, stop that") is heard from here on,
                // without the pause that otherwise follows her voice.
                final boolean called = now < openUntil;
                final boolean over = output != null || now < suppressUntil.get();
                HaleyApm forName = nameEcho;
                if (over && forName != null) forName.capture(pcm, 0, FRAME);
                if (over && !called && !interrupted && nameHeard(pcm)) {
                    if (now - ownNameAt < OWN_NAME_MS) HaleyDiagnostics.line("voice her own voice sounded like the wake phrase");
                    else {
                        HaleyDiagnostics.line("voice called by name while speaking");
                        if (stream != null) { stream.release(); stream = null; }
                        heardAudio.clear(); lead.clear(); vad.reset();
                        userSpeaking.set(false);
                        overlap = null;
                        stable = voicedFrames = 0;
                        previousCandidate = "";
                        suppressed = false;
                        openUntil = now + AFTER_NAME_MS;
                        hearing.set(true);
                        keepAlive();
                        emit(callbacks::onWakeAgain); // before her speech ends, so it counts as a call and not as a new request after it
                        cancelSpeech();
                        state("Listening...");
                        continue;
                    }
                }
                if (called) output = null;
                // Without system echo cancellation never forward captured own-device playback.
                if ((output != null && (!fullDuplex || !output.echoSafe))
                    || (output == null && now < suppressUntil.get() && !interrupted && !called)) {
                    if (!suppressed) {
                        if (stream != null) { stream.release(); stream = null; }
                        heardAudio.clear();
                        userSpeaking.set(false);
                        lead.clear();
                        vad.reset();
                        overlap = null;
                        stable = voicedFrames = 0;
                        previousCandidate = "";
                        suppressed = true;
                    }
                    // Just after her last word, with her voice taken out: an owner who answers at once
                    // is not cut short at the first word.
                    if (output == null && (forName != null || cleaner != null)) {
                        if (lead.size() >= LEAD_FRAMES) lead.removeFirst();
                        float[] early = new float[FRAME];
                        for (int i = 0; i < FRAME; i++) early[i] = pcm[i] / 32768f;
                        gain.raise(early);
                        lead.addLast(early);
                    }
                    continue;
                }
                suppressed = false;
                if (!hearing.get()) {
                    // Working on a request: words are not taken, so talking in the room cannot cut
                    // in. Saying the wake phrase opens hearing again.
                    keepAlive();
                    if (stream != null) { stream.release(); stream = null; }
                    heardAudio.clear(); lead.clear(); userSpeaking.set(false); overlap = null;
                    if (!over && nameHeard(pcm)) {
                        vad.reset();
                        hearing.set(true);
                        emit(callbacks::onWakeAgain);
                        state("Listening...");
                    }
                    continue;
                }
                double energy = 0;
                for (int i = 0; i < FRAME; i++) {
                    float f = pcm[i] / 32768f;
                    frame[i] = f;
                    energy += (double) f * f;
                }
                double rms = Math.sqrt(energy / FRAME);
                heardLoudest = Math.max(heardLoudest, rms);
                if (stream == null) gain.settle(noise); // never in the middle of what is being said
                // Not while she speaks: what is left of her own voice would be raised with it.
                if (output == null) gain.raise(frame);
                vad.acceptWaveform(frame);
                boolean voice = vad.isSpeechDetected() && rms >= Math.max(output != null ? 0.0038 : 0.0012,
                    noise * (output != null ? 3.4 : 2.1));
                while (!vad.empty()) vad.pop();
                if (!voice && output == null && stream == null)
                    noise = Math.max(0.0005, Math.min(0.015, noise * 0.97 + rms * 0.03));

                if (stream == null) {
                    if (lead.size() >= LEAD_FRAMES) lead.removeFirst();
                    lead.addLast(Arrays.copyOf(frame, FRAME));
                    if (!voice) continue;
                    overlap = output;
                    stream = begin(asr);
                    heardAudio.clear();
                    for (float[] early : lead) { stream.acceptWaveform(early, RATE); heardAudio.add(early); }
                    lead.clear();
                    begin = lastVoice = now;
                    lastCandidateCheck = 0;
                    previousCandidate = "";
                    voicedFrames = stable = 0;
                    interrupted = false;
                    if (overlap == null) {
                        // A candidate started as the response was still synthesizing.
                        if (requested.get() != null) cancelSpeech();
                        userSpeaking.set(true);
                        state("Hearing you...");
                    }
                } else {
                    stream.acceptWaveform(frame, RATE);
                    heardAudio.add(Arrays.copyOf(frame, FRAME));
                }
                while (alive.get() && asr.isReady(stream)) asr.decode(stream);
                if (voice) {
                    lastVoice = now;
                    voicedFrames++;
                    heardVoicedMs += FRAME * 1000L / RATE;
                    if (overlap == null || interrupted) keepAlive();
                }

                if (overlap != null && !interrupted && output == overlap
                        && voicedFrames * (FRAME * 1000L / RATE) >= BARGE_MS
                        && now - lastCandidateCheck >= CANDIDATE_CHECK_MS) {
                    lastCandidateCheck = now;
                    String candidate = speechWords(asr.getResult(stream).getText());
                    if (candidate.equals(previousCandidate) && !candidate.isEmpty()) stable++;
                    else stable = 0;
                    previousCandidate = candidate;
                    if (shouldInterrupt(candidate, overlap.text, stable) && requested.compareAndSet(overlap, null)) {
                        interrupted = true;
                        userSpeaking.set(true);
                        overlap.cancel();
                        ledger.settle(overlap.id, SpeechLedger.End.CANCELLED);
                        keepAlive();
                        emit(callbacks::onBargeIn);
                        state("Interrupted. I'm listening.");
                    }
                }

                if (now - lastVoice >= END_SILENCE_MS || now - begin >= UTTERANCE_MS) {
                    String result = "";
                    boolean missed = false;
                    final String quality = interrupted ? "overlap"
                        : now - begin >= UTTERANCE_MS ? "truncated" : "clean";
                    if (overlap == null || interrupted) {
                        emit(callbacks::onCaptureEnd);
                        final long tail = SystemClock.elapsedRealtime();
                        // The large recogniser reads in longer steps, so it needs more quiet after
                        // the last word or that word comes out cut short.
                        stream.acceptWaveform(new float[listener.startsWith("nemotron") ? RATE * 6 / 5 : RATE / 2], RATE);
                        stream.inputFinished();
                        while (alive.get() && asr.isReady(stream)) asr.decode(stream);
                        com.k2fsa.sherpa.onnx.OnlineRecognizerResult heardResult = asr.getResult(stream);
                        result = heardResult.getText().trim();
                        // Which recogniser wrote it, and how long the owner waited for the words
                        // after they stopped speaking (a recogniser that falls behind shows here).
                        HaleyDiagnostics.init(app);
                        HaleyDiagnostics.line("hearing heard by=" + listener + " [" + (keepLocal() ? "not logged" : result) + "] afterSpeechMs="
                            + (SystemClock.elapsedRealtime() - tail) + " spokenMs=" + (now - begin)
                            + (result.isEmpty() ? " voicedMs=" + voicedFrames * (FRAME * 1000L / RATE)
                                + " peak=" + peak(heardAudio) + " gain=" + Math.round(gain.now() * 10) / 10f + " noise=" + Math.round(noise * 10000) / 10000f : ""));
                        // Someone spoke and no words came out: say so on the card and give them time
                        // to say it again, instead of closing as if nothing had been said.
                        missed = result.isEmpty() && voicedFrames * (FRAME * 1000L / RATE) >= MISSED_MS;
                        if (interrupted) result = stripEchoPrefix(result, overlap.text);
                        secondReading = null;
                        if (!interrupted) result = gemmaHearing(result, heardAudio, heardResult.getYsProbs(), voicedFrames * (FRAME * 1000L / RATE));
                        if (!interrupted && !result.isBlank()) HaleyVoiceId.heard(app, heardAudio, voicedFrames * (FRAME * 1000L / RATE));

                    }
                    stream.release();
                    stream = null;
                    userSpeaking.set(false);
                    lead.clear();
                    // The quiet after the last word stays: the next one may begin in it.
                    int quietFrames = (int) Math.min(LEAD_FRAMES, Math.max(0, now - lastVoice) * RATE / 1000 / FRAME - 3);
                    for (int i = Math.max(0, heardAudio.size() - Math.max(0, quietFrames)); i < heardAudio.size(); i++) lead.addLast(Arrays.copyOf(heardAudio.get(i), heardAudio.get(i).length));
                    heardAudio.clear();
                    vad.reset();
                    overlap = null;
                    if (!result.isBlank() && !(interrupted && stopPhrase(speechWords(result)))) {
                        String heard = result.length() <= 1000 ? result : result.substring(0, 1000);
                        keepAlive();
                        heardWords = true;
                        lastHeardAt = SystemClock.elapsedRealtime();
                        deadline = lastHeardAt + SESSION_MS; // a talk that goes on is not cut off in the middle
                        final String reading = secondReading == null ? null : String.valueOf(secondReading.id);
                        secondReading = null;
                        emit(() -> { callbacks.onCapture(quality); if (reading != null) callbacks.onSecondReading(reading); callbacks.onTranscript(heard); });
                    } else if (missed && result.isBlank() && playing.get() == null) {
                        keepAlive();
                        state("Listening. I didn't catch that, please say it again.");
                    } else if (playing.get() == null) state("Listening...");
                    interrupted = false;
                }
            }
        } catch (Exception | LinkageError | OutOfMemoryError e) {
            endedReason = "Haley could not start or continue offline conversation.";
        } finally {
            // Listened and took nothing: what the microphone carried, so a miss can be told from silence
            // (phone, Dec 13: nine seconds open, the owner spoke, and the log could not say why).
            if (listenedAt > 0 && !heardWords) {
                HaleyDiagnostics.init(app);
                HaleyDiagnostics.line("voice closed with nothing heard openMs=" + (SystemClock.elapsedRealtime() - listenedAt)
                    + " loudest=" + Math.round(heardLoudest * 100000) / 100000d + " voicedMs=" + heardVoicedMs
                    + " otherApp=" + othersMic + " why=" + endedReason);
            }
            micOpen = false;
            fullDuplex = false;
            HaleyApm cleaner = softEcho;
            softEcho = null;
            if (cleaner != null) cleaner.close();
            HaleyApm forNameOnly = nameEcho;
            nameEcho = null;
            if (forNameOnly != null) forNameOnly.close();
            userSpeaking.set(false);
            closeMic();
            if (aec != null) aec.release();
            if (quiet != null) { try { quiet.release(); } catch (RuntimeException ignored) { } }
            if (wakeAgain != null) { try { wakeAgain.close(); } catch (RuntimeException ignored) { } wakeAgain = null; }
            if (stream != null) stream.release();
            if (vad != null) vad.release();
            if (asr != null) giveBack(asr);
            if (callPath) { leaveCallPath(); callPath = false; }
            if (heldOthers) HaleyListenFocus.giveBack(app, 0);
            recordingRunning.set(false);
            end(endedReason);
        }
    }

    /** What this listening carried; only the recording thread uses these. */
    private double heardLoudest;
    private long heardVoicedMs, listenedAt;
    private boolean heardWords, othersMic;

    private volatile boolean callPath;
    private static final int CALL_MIC_FLAT_MS = 1500, CALL_MIC_HISSES = 3;
    private static final long SWAP_PROOF_MS = 600L, CALL_MIC_AGAIN_MS = 14 * 24 * 3_600_000L;
    private static final String CALL_MIC = "call_mic";

    /** The call-style microphone, with the phone's own echo canceller in front of it, or the plain one. */
    private static AudioRecord microphone(boolean plain, int minimum) {
        return new AudioRecord.Builder()
            .setAudioSource(plain ? MediaRecorder.AudioSource.VOICE_RECOGNITION : MediaRecorder.AudioSource.VOICE_COMMUNICATION)
            .setAudioFormat(new AudioFormat.Builder().setSampleRate(RATE)
                .setChannelMask(AudioFormat.CHANNEL_IN_MONO)
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
            // Room for what is said while the speech models load: recording starts before them and
            // everything said meanwhile is recognised as soon as they are ready. Where loading
            // takes half a minute, the first words after a restart are answered late, not lost.
            .setBufferSizeInBytes(Math.max(minimum, RATE * 2 * (slowHere ? 45 : 10))).build();
    }
    private static volatile boolean slowHere;

    /** What is known of this phone's call-style microphone: above 0 it carries sound, below 0 that many times only hiss. */
    private static int callMic(Context c) {
        return c.getApplicationContext().getSharedPreferences("haley_wake", Context.MODE_PRIVATE).getInt(CALL_MIC, 0);
    }
    private static boolean callMicHeard(Context c) { return callMic(c) > 0; }
    /** Speech that began on the call-style one and was heard only on the plain one, twice; tried again after two weeks. */
    private static boolean callMicDeaf(Context c) {
        long since = System.currentTimeMillis() - c.getApplicationContext().getSharedPreferences("haley_wake", Context.MODE_PRIVATE).getLong(CALL_MIC + "_at", 0);
        return callMic(c) <= -2 && since >= 0 && since < CALL_MIC_AGAIN_MS;
    }
    /** Opened with only hiss, and the plain one then heard something: after the third in a row, start plain. */
    private static void callMicHiss(Context c) {
        android.content.SharedPreferences p = c.getApplicationContext().getSharedPreferences("haley_wake", Context.MODE_PRIVATE);
        int times = p.getInt(CALL_MIC + "_hiss", 0) + 1;
        HaleyDiagnostics.line("voice call-style microphone: hiss at " + times + " opening(s) in a row");
        if (times < CALL_MIC_HISSES) { p.edit().putInt(CALL_MIC + "_hiss", times).apply(); return; }
        p.edit().putInt(CALL_MIC, -2).putLong(CALL_MIC + "_at", System.currentTimeMillis()).remove(CALL_MIC + "_hiss").apply();
    }
    private static void callMicResult(Context c, boolean heard) {
        int now = heard ? 1 : Math.max(-2, Math.min(0, callMic(c)) - 1);
        c.getApplicationContext().getSharedPreferences("haley_wake", Context.MODE_PRIVATE).edit().putInt(CALL_MIC, now)
                .putLong(CALL_MIC + "_at", System.currentTimeMillis()).remove(CALL_MIC + "_hiss").apply();
        HaleyDiagnostics.line("voice " + (heard ? "call-style microphone works here" : "the plain microphone hears where the call-style one did not, " + -now + " of 2"));
    }

    private final Object micGate = new Object();
    private boolean loadingModels;
    private AudioRecord liveMic;

    /** Stops and releases the recorder, once, and lets the next one open. */
    private void closeMic() {
        synchronized (micGate) {
            AudioRecord mic = liveMic;
            liveMic = null;
            if (mic == null) return;
            try { if (mic.getRecordingState() == AudioRecord.RECORDSTATE_RECORDING) mic.stop(); }
            catch (IllegalStateException ignored) { }
            mic.release();
            HaleyMicLease.recorderClosed();
        }
    }
    private int modeBefore = AudioManager.MODE_NORMAL;

    /** Communication mode with the loudspeaker (or the headset in use). False when refused. */
    private boolean enterCallPath() {
        try {
            AudioManager manager = app.getSystemService(AudioManager.class);
            if (manager == null) return false;
            modeBefore = manager.getMode();
            // Never take the audio mode away from a real call.
            if (modeBefore == AudioManager.MODE_IN_CALL || modeBefore == AudioManager.MODE_RINGTONE) return false;
            manager.setMode(AudioManager.MODE_IN_COMMUNICATION);
            if (android.os.Build.VERSION.SDK_INT >= 31) {
                android.media.AudioDeviceInfo speaker = null;
                boolean headset = false;
                for (android.media.AudioDeviceInfo d : manager.getAvailableCommunicationDevices()) {
                    int type = d.getType();
                    if (type == android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER) speaker = d;
                    else if (type != android.media.AudioDeviceInfo.TYPE_BUILTIN_EARPIECE) headset = true;
                }
                // The call path defaults to the earpiece; she belongs on the loudspeaker.
                if (!headset && speaker != null) manager.setCommunicationDevice(speaker);
            } else {
                manager.setSpeakerphoneOn(!manager.isWiredHeadsetOn() && !manager.isBluetoothScoOn());
            }
            return true;
        } catch (RuntimeException refused) {
            return false;
        }
    }

    private void leaveCallPath() {
        try {
            AudioManager manager = app.getSystemService(AudioManager.class);
            if (manager == null) return;
            if (android.os.Build.VERSION.SDK_INT >= 31) manager.clearCommunicationDevice();
            else manager.setSpeakerphoneOn(false);
            if (manager.getMode() == AudioManager.MODE_IN_COMMUNICATION) manager.setMode(modeBefore);
        } catch (RuntimeException ignored) { }
    }

    static String speechWords(String text) {
        if (text == null) return "";
        return Normalizer.normalize(text, Normalizer.Form.NFKD).toLowerCase(Locale.ROOT)
            .replaceAll("[^a-z0-9' ]+", " ").trim().replaceAll("\\s+", " ");
    }

    static boolean stopPhrase(String normalized) {
        return normalized.equals("stop") || normalized.equals("wait") || normalized.equals("hold on")
            || normalized.equals("stop talking") || normalized.equals("please stop")
            || normalized.equals("hang on") || normalized.equals("pause")
            || normalized.equals("haley stop") || normalized.equals("haley wait");
    }

    /** Require recognized words, stability, and separation from our playback before cancelling. */
    static boolean shouldInterrupt(String normalized, String ownSpeech, int stable) {
        if (normalized == null || normalized.isEmpty()) return false;
        String[] said = normalized.split(" ");
        String[] output = speechWords(ownSpeech).split(" ");
        if (resemblesOwnSpeech(said, output)) return false;
        if (stopPhrase(normalized)) return stable >= 1;
        // Three steady words, not two: a two-word echo of her own voice cut her replies short.
        return said.length >= 3 && stable >= 2;
    }

    private static boolean resemblesOwnSpeech(String[] said, String[] output) {
        for (int start = 0; start < output.length; start++) {
            int comparable = Math.min(said.length, output.length - start);
            if (comparable < Math.min(2, said.length)) continue;
            int matched = 0;
            for (int index = 0; index < comparable; index++)
                if (nearlyEqual(said[index], output[start + index])) matched++;
            if (matched == said.length || (said.length >= 4 && matched * 4 >= said.length * 3))
                return true;
        }
        return false;
    }

    private static boolean nearlyEqual(String left, String right) {
        if (left.equals(right)) return true;
        if (left.length() < 4 || right.length() < 4 || Math.abs(left.length() - right.length()) > 1)
            return false;
        int i = 0, j = 0, edits = 0;
        while (i < left.length() && j < right.length()) {
            if (left.charAt(i) == right.charAt(j)) { i++; j++; continue; }
            if (++edits > 1) return false;
            if (left.length() >= right.length()) i++;
            if (right.length() >= left.length()) j++;
        }
        return edits + (left.length() - i) + (right.length() - j) <= 1;
    }

    private static String stripEchoPrefix(String heard, String ownSpeech) {
        String[] words = speechWords(heard).split(" ");
        String[] output = speechWords(ownSpeech).split(" ");
        String[] original = heard.trim().split("\\s+");
        if (original.length != words.length) return heard;
        int matched = 0;
        for (int start = 0; start < output.length; start++) {
            int i = 0;
            while (i + 1 < words.length && i + start < output.length && words[i].equals(output[i + start]))
                i++;
            matched = Math.max(matched, i);
        }
        if (matched < 3) return heard;
        return String.join(" ", Arrays.copyOfRange(original, matched, original.length));
    }
}
