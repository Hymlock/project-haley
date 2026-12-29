package com.local.haley.agent;

import android.content.Context;

/**
 * WebRTC's software echo canceller (AEC3) and noise suppressor for the command microphone
 * (libhaley_apm.so: freedesktop webrtc-audio-processing 1.3, see Build-ApmNative.ps1).
 *
 * <p>The echo reference is everything the phone plays while the owner's "Remove what the phone is
 * playing" switch holds Android's permission ({@link HaleyPlaybackSound}), lined up with the
 * microphone by {@link HaleyEchoReference}. Without it the reference is Haley's own speech alone:
 * {@link #render} is fed the PCM she hands to the speaker. The microphone is cleaned in 10 ms
 * frames by {@link #capture}. Off unless the owner turns on "software_echo" or that switch.
 */
public final class HaleyApm implements AutoCloseable {
    private static final boolean LOADED;
    static {
        boolean ok;
        try { System.loadLibrary("haley_apm"); ok = true; }
        catch (UnsatisfiedLinkError | SecurityException e) { ok = false; }
        LOADED = ok;
    }

    private static native long nativeCreate(int captureRate, boolean echo, boolean noise);
    private static native int nativeRender(long h, short[] pcm, int offset, int rate);
    private static native int nativeCapture(long h, short[] pcm, int offset, int delayMs);
    private static native void nativeDestroy(long h);

    public static boolean available() { return LOADED; }

    static boolean on(Context c) {
        return c.getApplicationContext().getSharedPreferences("haley_wake", Context.MODE_PRIVATE)
                .getBoolean("software_echo", false) || HaleyPlaybackSound.on(c);
    }

    static void setOn(Context c, boolean on) {
        c.getApplicationContext().getSharedPreferences("haley_wake", Context.MODE_PRIVATE)
                .edit().putBoolean("software_echo", on).apply();
    }

    /** One for the microphone at [captureRate]; null when the library is missing or fails. */
    public static HaleyApm open(int captureRate) { return open(captureRate, true); }

    /** [noise] also takes steady noise out; the wake listener was trained with it in and goes without. */
    static HaleyApm open(int captureRate, boolean noise) {
        if (!LOADED) return null;
        try {
            long h = nativeCreate(captureRate, true, noise);
            return h == 0 ? null : new HaleyApm(h, captureRate);
        } catch (UnsatisfiedLinkError e) {
            return null;
        }
    }

    private long handle;
    private final int captureRate;
    // The speaker's path from AudioTrack to the air and back to the microphone, as a first guess;
    // AEC3 finds the real delay itself.
    private volatile int delayMs = 60;
    private final Framer speech = new Framer(), mic = new Framer();

    private HaleyApm(long handle, int captureRate) {
        this.handle = handle;
        this.captureRate = captureRate;
    }

    /** Haley's speech as it plays: [count] samples of [pcm] from [offset], at [rate]. */
    public synchronized void render(short[] pcm, int offset, int count, int rate) {
        if (handle == 0 || count <= 0 || rate < 8000 || rate > 48000) return;
        // Her voice is already in what the phone is playing: the same sound twice, at two times,
        // would only confuse the canceller.
        if (lined != null) return;
        speech.feed(pcm, offset, count, rate / 100, false, (a, at) -> nativeRender(handle, a, at, rate));
    }

    /**
     * Cleans [count] microphone samples of [pcm] in place. The cleaned sound is one 10 ms frame
     * behind what was read (a steady delay; the first read starts with that much silence).
     */
    public synchronized void capture(short[] pcm, int offset, int count) {
        if (handle == 0 || count <= 0) return;
        mic.feed(pcm, offset, count, captureRate / 100, true, (a, at) -> nativeCapture(handle, a, at, delayMs));
    }

    private HaleyEchoReference.Aligned lined;
    private final short[] played = new short[HaleyEchoReference.Aligned.FRAME];
    private boolean moved;

    /**
     * The same, with everything the phone is playing as the reference. [firstNs]: when the first
     * of these samples was heard (System.nanoTime clock). Falls back to her own speech whenever
     * the phone's sound is not being captured.
     */
    void capture(Context c, short[] pcm, int offset, int count, long firstNs) {
        int shift = -1;
        synchronized (this) {
            if (handle == 0 || count <= 0) return;
            if (captureRate != HaleyEchoReference.RATE || !HaleyPlaybackSound.running()) {
                lined = null;
                capture(pcm, offset, count);
                return;
            }
            if (lined == null) lined = new HaleyEchoReference.Aligned(HaleyPlaybackSound.reference, HaleyPlaybackSound.delayFor(c));
            final HaleyEchoReference.Aligned line = lined;
            line.clock(firstNs, mic.waiting());
            moved = false;
            mic.feed(pcm, offset, count, captureRate / 100, true, (a, at) -> {
                moved |= line.next(a, at, played);
                nativeRender(handle, played, 0, HaleyEchoReference.RATE);
                nativeCapture(handle, a, at, 40);
            });
            if (moved) shift = line.shift();
        }
        if (shift >= 0) HaleyPlaybackSound.learned(c, shift);
    }

    /** When sample number [from] of [record] was heard: Android's own clock for it, or now less the [justRead] samples. */
    static long heardAt(android.media.AudioRecord record, long from, int justRead) {
        android.media.AudioTimestamp at = new android.media.AudioTimestamp();
        if (record.getTimestamp(at, android.media.AudioTimestamp.TIMEBASE_MONOTONIC) == android.media.AudioRecord.SUCCESS
                && at.nanoTime > 0)
            return at.nanoTime + (from - at.framePosition) * 1_000_000_000L / record.getSampleRate();
        return System.nanoTime() - justRead * 1_000_000_000L / record.getSampleRate();
    }

    /**
     * Cuts reads of any size (512 samples for the voice detector, whatever the speaker took) into
     * the 10 ms frames APM takes. With [replace], the processed frames are given back in place of
     * the read, one frame late: what waits in [in] and in [out] always adds up to one frame.
     */
    static final class Framer {
        interface Frame { void run(short[] a, int at); }
        private short[] in = new short[0], out = new short[0];
        private int inLength, outLength, frameSize;

        /** Samples kept from earlier reads, not yet a whole frame. */
        int waiting() { return inLength; }

        void feed(short[] pcm, int offset, int count, int frame, boolean replace, Frame each) {
            if (frame != frameSize) { inLength = 0; frameSize = frame; outLength = 0; if (replace) prime(frame); }
            in = grow(in, inLength + count);
            System.arraycopy(pcm, offset, in, inLength, count);
            inLength += count;
            int done = 0;
            if (replace) out = grow(out, outLength + inLength);
            for (; done + frame <= inLength; done += frame) {
                each.run(in, done);
                if (replace) { System.arraycopy(in, done, out, outLength, frame); outLength += frame; }
            }
            System.arraycopy(in, done, in, 0, inLength - done);
            inLength -= done;
            if (!replace) return;
            int ready = Math.min(count, outLength), gap = count - ready;
            java.util.Arrays.fill(pcm, offset, offset + gap, (short) 0);
            System.arraycopy(out, 0, pcm, offset + gap, ready);
            System.arraycopy(out, ready, out, 0, outLength - ready);
            outLength -= ready;
        }

        private void prime(int frame) {
            out = grow(out, frame);
            java.util.Arrays.fill(out, 0, frame, (short) 0);
            outLength = frame;
        }

        private static short[] grow(short[] a, int n) {
            return a.length >= n ? a : java.util.Arrays.copyOf(a, Math.max(n, a.length * 2));
        }
    }

    @Override public synchronized void close() {
        if (handle != 0) { nativeDestroy(handle); handle = 0; }
    }
}
