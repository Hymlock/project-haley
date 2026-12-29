package com.local.haley.agent;

import android.content.Context;
import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioRecord;
import android.media.AudioTrack;
import android.media.MediaRecorder;

import java.util.Arrays;
import java.util.Locale;
import java.util.regex.Pattern;

/**
 * Distance by echo (Stage 5, owner Dec 9: acoustic sensing). The phone plays a short run of chirps
 * near the top of hearing (17 to 21 kHz), listens for what comes back, and times the strongest echo
 * after the sound that reached the microphone directly. The method is the published one (chirp,
 * matched filter, direct path as time zero; BatMapper 2017 and others); the code is Haley's own.
 * Nothing is recorded to storage. It measures only when asked, and says so when no echo is clear.
 */
final class HaleySonar {
    private HaleySonar() {}

    static final int RATE = 48_000, CHIRP = 480, GAP = 2_880, TIMES = 36; // 10 ms of sound every 60 ms, about 2 s
    static final double LOW = 17_000, HIGH = 21_000;
    /** Nearer than this the speaker's own ringing covers the echo; farther, it is lost in the room. */
    static final double NEAR = 0.35, FAR = 5.0;
    /** Speaker to microphone, roughly: the direct sound has gone this far when it arrives. */
    private static final double DIRECT = 0.1;

    static final Pattern ASK = Pattern.compile(
            "^(?:(?:please |tell me |hey haley |haley |can you |could you )*)(?:how far (?:away )?(?:is|am i from|are we from) (?:the |that |this )?(?:nearest |closest |opposite )?(?:wall|ceiling|window)(?: away| from (?:here|me|the phone))?"
            + "|(?:measure|check) (?:the |my )?distance(?: (?:to|from) (?:the |that |this )?(?:nearest |closest |opposite )?(?:wall|ceiling|window|surface|thing in front(?: of (?:me|you|the phone))?))?"
            + "|how far (?:away )?is (?:the thing |whatever(?:'s| is) )?in front of (?:me|you|the phone)"
            + "|(?:use |start |run |open )?(?:your |the |a )?(?:sonar|echo ?location)(?: reading| measurement)?)[?.! ]*$",
            Pattern.CASE_INSENSITIVE);

    /** One chirp, faded in and out so it does not click; [quarter] turns it 90 degrees for the envelope. */
    static double[] chirp(boolean quarter) {
        double[] out = new double[CHIRP];
        double seconds = (double) CHIRP / RATE;
        for (int i = 0; i < CHIRP; i++) {
            double t = (double) i / RATE;
            double phase = 2 * Math.PI * (LOW * t + (HIGH - LOW) * t * t / (2 * seconds));
            double fade = 0.5 - 0.5 * Math.cos(2 * Math.PI * i / (CHIRP - 1));
            out[i] = fade * (quarter ? Math.cos(phase) : Math.sin(phase));
        }
        return out;
    }

    /** What was found: [metres] is NaN when no echo stands out, and [why] then says which. */
    record Echo(double metres, String why) { }

    /** How strongly the chirp starts at each sample from [from], whatever its phase. */
    private static double[] envelope(short[] heard, int from, int count, double[] a, double[] b) {
        double[] out = new double[count];
        for (int i = 0; i < count; i++) {
            int at = from + i;
            if (at < 0 || at + CHIRP > heard.length) continue;
            double x = 0, y = 0;
            for (int k = 0; k < CHIRP; k++) { x += heard[at + k] * a[k]; y += heard[at + k] * b[k]; }
            out[i] = Math.hypot(x, y);
        }
        return out;
    }

    static Echo measure(short[] heard, double metresPerSecond) {
        double[] a = chirp(false), b = chirp(true);
        // Where the run starts: the strongest chirp in the middle of the recording sets the beat.
        int middle = heard.length / 2 - GAP / 2;
        if (middle < GAP || heard.length < 10 * GAP) return new Echo(Double.NaN, "SHORT");
        double[] beat = envelope(heard, middle, GAP, a, b);
        int peak = top(beat, 0, beat.length);
        if (beat[peak] < 4 * median(beat)) return new Echo(Double.NaN, "FAINT");
        int first = (middle + peak) % GAP;
        int reach = (int) Math.ceil((2 * FAR + 1.5) / metresPerSecond * RATE);
        double[] sum = new double[reach];
        int used = 0;
        for (int base = first; base + reach + CHIRP < heard.length; base += GAP) {
            // The output and input clocks drift a little: the direct sound is found again each time.
            int lead = Math.max(0, base - 24);
            double[] near = envelope(heard, lead, 49, a, b);
            int zero = lead + top(near, 0, near.length);
            double direct = near[zero - lead];
            if (direct < 0.4 * beat[peak] || direct > 2.5 * beat[peak]) continue; // silence, or a bang over it
            double[] e = envelope(heard, zero, reach, a, b);
            for (int i = 0; i < reach; i++) sum[i] += e[i] / direct;
            used++;
        }
        if (used < 6) return new Echo(Double.NaN, "FAINT");
        int from = lag(NEAR, metresPerSecond), to = lag(FAR, metresPerSecond);
        // Beyond the farthest distance only the room's noise and last reverberation are left.
        double floor = median(Arrays.copyOfRange(sum, to, reach));
        int best = -1;
        double bestSize = 0;
        for (int i = from; i < to; i++) {
            if (sum[i] < sum[i - 1] || sum[i] < sum[i + 1] || sum[i] < 4 * floor) continue;
            // It has to stand out from what is around it, not ride on the speaker's own ringing.
            double around = median(Arrays.copyOfRange(sum, Math.max(1, i - 60), Math.min(reach, i + 60)));
            if (sum[i] < 2 * around) continue;
            double size = sum[i] * i; // sound spreads: a far wall is fainter than a near cup
            if (size > bestSize) { bestSize = size; best = i; }
        }
        if (best < 0) return new Echo(Double.NaN, "NONE");
        return new Echo((best * metresPerSecond / RATE + DIRECT) / 2, null);
    }

    private static int lag(double metres, double speed) { return (int) Math.round((2 * metres - DIRECT) / speed * RATE); }

    private static int top(double[] v, int from, int to) {
        int best = from;
        for (int i = from + 1; i < to; i++) if (v[i] > v[best]) best = i;
        return best;
    }

    private static double median(double[] v) {
        double[] s = v.clone();
        Arrays.sort(s);
        return s.length == 0 ? 0 : s[s.length / 2];
    }

    static String words(Echo e) {
        if (Double.isNaN(e.metres())) {
            return switch (e.why()) {
                case "FAINT" -> "I could hardly hear my own chirps. Turn the media volume up to about half, keep the speaker uncovered, and ask again.";
                case "SHORT" -> "The microphone stopped early, so another app may be using it. Try again in a moment.";
                default -> "I heard no clear echo. Point the phone straight at a flat, hard surface between about 1 and 16 feet away and hold it still.";
            };
        }
        double inches = e.metres() / 0.0254;
        long feet = (long) (inches / 12), rest = Math.round(inches - feet * 12);
        if (rest == 12) { feet++; rest = 0; }
        String us = feet == 0 ? rest + " inches" : feet + (feet == 1 ? " foot" : " feet") + (rest == 0 ? "" : " " + rest + (rest == 1 ? " inch" : " inches"));
        return String.format(Locale.US, "The strongest echo came from about %s away, or %.1f meters. That is the biggest flat surface "
                + "the sound met, so point the phone straight at what you mean. Take it as a guide.", us, e.metres());
    }

    /** Children and pets hear 17 kHz: however high the media volume is, the chirps stay this far below the speaker's full level. */
    private static final float LOUDEST_DB = -12;

    private static float gentle(android.media.AudioManager audio) {
        if (android.os.Build.VERSION.SDK_INT < 28) return 0.25f;
        float now = audio.getStreamVolumeDb(android.media.AudioManager.STREAM_MUSIC,
                audio.getStreamVolume(android.media.AudioManager.STREAM_MUSIC), android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER);
        return now <= LOUDEST_DB || Float.isNaN(now) ? 1f : (float) Math.pow(10, (LOUDEST_DB - now) / 20);
    }

    /** Plays and listens for about two seconds. Not on the main thread. */
    static String answer(Context context) {
        if (context.checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            return "I need microphone access to measure with sound. Turn it on for Haley in Permissions.";
        }
        android.media.AudioManager audio = context.getSystemService(android.media.AudioManager.class);
        if (audio.getMode() != android.media.AudioManager.MODE_NORMAL) return "You're on a call, so I won't play my chirps now. Ask again after it.";
        double[] one = chirp(false);
        short[] play = new short[GAP * TIMES];
        for (int n = 0; n < TIMES; n++) for (int i = 0; i < CHIRP; i++) play[n * GAP + i] = (short) (one[i] * 26_000);
        short[] heard = new short[play.length + RATE / 4];
        AudioRecord rec = null;
        AudioTrack out = null;
        try {
            int min = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT);
            if (min <= 0) return "I couldn't open the microphone to measure with sound.";
            // Unprocessed: the phone's own echo and noise cleaning would take the echoes away.
            for (int source : new int[] {MediaRecorder.AudioSource.UNPROCESSED, MediaRecorder.AudioSource.VOICE_RECOGNITION}) {
                rec = new AudioRecord(source, RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, Math.max(min, RATE));
                if (rec.getState() == AudioRecord.STATE_INITIALIZED) break;
                rec.release();
                rec = null;
            }
            if (rec == null) return "I couldn't open the microphone to measure with sound.";
            HaleyOtherListener.ours(rec.getAudioSessionId());
            out = new AudioTrack.Builder()
                    .setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build())
                    .setAudioFormat(new AudioFormat.Builder().setSampleRate(RATE).setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
                    .setTransferMode(AudioTrack.MODE_STATIC).setBufferSizeInBytes(play.length * 2).build();
            out.write(play, 0, play.length);
            // Headphones or a car would play the chirps somewhere else.
            for (android.media.AudioDeviceInfo d : audio.getDevices(android.media.AudioManager.GET_DEVICES_OUTPUTS)) {
                if (d.getType() == android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER) out.setPreferredDevice(d);
            }
            out.setVolume(gentle(audio));
            rec.startRecording();
            out.play();
            int got = 0;
            long until = android.os.SystemClock.elapsedRealtime() + 4_000;
            while (got < heard.length && android.os.SystemClock.elapsedRealtime() < until) {
                int n = rec.read(heard, got, Math.min(RATE / 10, heard.length - got));
                if (n < 0) break;
                got += n;
            }
            long silent = 0;
            for (int i = 0; i < got; i++) if (heard[i] == 0) silent++;
            if (got == 0 || silent > got * 0.95) return "The microphone gave me only silence, so another app may be using it. Try again in a moment.";
            Echo e = measure(Arrays.copyOf(heard, got), 343); // a room at about 68 degrees
            HaleyDiagnostics.line("sonar " + (e.why() == null ? String.format(Locale.US, "echo m=%.2f", e.metres()) : e.why()) + " samples=" + got);
            return words(e);
        } catch (RuntimeException failed) {
            return "I couldn't measure with sound just now.";
        } finally {
            if (out != null) { try { out.stop(); } catch (RuntimeException ignored) { } out.release(); }
            if (rec != null) { try { rec.stop(); } catch (RuntimeException ignored) { } rec.release(); }
        }
    }
}
