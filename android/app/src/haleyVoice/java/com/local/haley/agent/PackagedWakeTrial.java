package com.local.haley.agent;

import android.Manifest;
import android.app.KeyguardManager;
import android.content.Context;
import android.content.pm.PackageManager;
import android.media.AudioFormat;
import android.media.AudioRecord;
import android.media.MediaRecorder;
import android.os.PowerManager;
import android.os.SystemClock;
import java.io.IOException;
import java.util.Arrays;
import java.util.function.Consumer;

/** A single explicit trial, never a wake listener. Raw audio stays in memory. */
public final class PackagedWakeTrial implements HaleyVisibleVoice.WakeTrial {
    private static final int RATE = 16000;
    private static final long DURATION_MS = 9500;
    private final Context app;
    private volatile boolean cancelled;
    private final Object finishing = new Object();

    public PackagedWakeTrial(Context context) { app = context.getApplicationContext(); }

    @Override public boolean available() {
        // Preparations are strictly local. A build with no tokenizer must not
        // open the mic as part of a failed attempt.
        final java.io.File outside = HaleyVoiceFiles.wakeDir(app);
        try (var model = HaleyVoiceFiles.open(app, outside, "voice/kws/", "bpe.model");
             var encoder = HaleyVoiceFiles.open(app, outside, "voice/kws/", "encoder.onnx")) {
            if (model.read() < 0 || encoder.read() < 0) return false;
            String dir = app.getApplicationInfo().nativeLibraryDir;
            // Installed apps can load compressed or directly mapped APK libs.
            // Invoke the actual narrow JNI during preparation rather than
            // assuming that it lives at a separately extracted path.
            return dir != null && HaleyWakeTokenizer.prepare(app, "Hello Juniper") != null;
        } catch (IOException | RuntimeException | LinkageError unavailable) { return false; }
    }

    @Override public String activeLabel() {
        return new HaleyWakePreference(app).active().label();
    }

    @Override public void cancel() {
        synchronized (finishing) { cancelled = true; }
    }

    private boolean permitted() {
        KeyguardManager keyguard = app.getSystemService(KeyguardManager.class);
        PowerManager power = app.getSystemService(PowerManager.class);
        return !cancelled && app.checkSelfPermission(Manifest.permission.RECORD_AUDIO)
                == PackageManager.PERMISSION_GRANTED && keyguard != null &&
                !keyguard.isDeviceLocked() && !keyguard.isKeyguardLocked() &&
                power != null && power.isInteractive();
    }

    /** Called exactly once by the bridge worker after a visible, explicit tap. */
    @Override public String run(String label, Consumer<String> ready) {
        if (!permitted()) return "cancelled";
        HaleyWakeTokenizer.Candidate candidate;
        try { candidate = HaleyWakeTokenizer.prepare(app, label); }
        catch (IOException | RuntimeException invalid) { return "unavailable_phrase"; }

        HaleyWakePreference preference = new HaleyWakePreference(app);
        if (candidate.label().equals(preference.active().label())) return "unchanged";
        try (HaleyKeywordProbe probe = HaleyKeywordProbe.forCandidate(app, candidate)) {
            if (!permitted()) return "cancelled";
            boolean heard = listen(probe, ready);
            if (!heard) return permitted() ? "not_detected" : "cancelled";
            // AudioRecord is closed before settings are changed. Cancel and
            // commit linearize on this lock; whichever starts first wins.
            synchronized (finishing) {
                if (!permitted()) return "cancelled";
                return preference.activate(probe, candidate) ? "activated" : "failed";
            }
        } catch (IOException | RuntimeException | LinkageError failure) {
            return permitted() ? "failed" : "cancelled";
        }
    }

    private boolean listen(HaleyKeywordProbe probe, Consumer<String> ready) throws IOException {
        int min = AudioRecord.getMinBufferSize(RATE,
                AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT);
        if (min <= 0) throw new IOException("Microphone unavailable.");
        AudioRecord record = new AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION,
                RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT,
                Math.max(8192, min));
        short[] input = new short[512];
        float[] pcm = new float[512];
        try {
            if (!permitted()) return false;
            if (record.getState() != AudioRecord.STATE_INITIALIZED) {
                throw new IOException("Microphone unavailable.");
            }
            record.startRecording();
            if (record.getRecordingState() != AudioRecord.RECORDSTATE_RECORDING) {
                throw new IOException("Microphone unavailable.");
            }
            ready.accept("listening");
            long end = SystemClock.elapsedRealtime() + DURATION_MS;
            while (permitted() && SystemClock.elapsedRealtime() < end) {
                int n = record.read(input, 0, input.length, AudioRecord.READ_NON_BLOCKING);
                if (n < 0) throw new IOException("Microphone interrupted.");
                if (n == 0) { SystemClock.sleep(12); continue; }
                for (int i = 0; i < n; i++) pcm[i] = input[i] / 32768f;
                if (probe.accept(n == pcm.length ? pcm : Arrays.copyOf(pcm, n))) return true;
            }
            return false;
        } finally {
            try {
                if (record.getRecordingState() == AudioRecord.RECORDSTATE_RECORDING) record.stop();
            } finally {
                record.release();
                Arrays.fill(input, (short)0);
                Arrays.fill(pcm, 0f);
            }
        }
    }
}