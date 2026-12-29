package com.local.haley.agent;

import android.content.Context;
import android.media.AudioManager;
import android.media.AudioRecordingConfiguration;
import android.media.MediaRecorder;
import android.os.SystemClock;

import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * Whether the owner is talking to another app right now. They dictate into the keyboard and other
 * assistants, and say "Haley" in the middle of a sentence about her: she came up over what they
 * were doing (phone, Dec 11, seven times). While another app is taking down speech, her name is
 * part of that speech. A call, a video being filmed and the phone's own assistant listening in the
 * background do not count, so "Haley" still works there.
 */
final class HaleyOtherListener {
    private HaleyOtherListener() {}

    /** An app that listens all day is not somebody dictating: after this long it stops counting. */
    static final long LONGEST_MS = 10 * 60_000;
    /** When each other recorder was first seen at a wake. */
    private static final Map<Integer, Long> since = new HashMap<>();

    /** One recorder another app has open: its audio session, what it records for, and whether Android mutes it. */
    static final class Recorder {
        final int session, source;
        final boolean silenced;
        Recorder(int session, int source, boolean silenced) { this.session = session; this.source = source; this.silenced = silenced; }
    }

    /** Shown when she listened and the microphone was not hers: silence with no reason looks like being ignored. */
    /** Her own wait ran out with the microphone open the whole time: nobody spoke to her. */
    static final String TIMED_OUT = "Conversation timed out.";
    static final String HAS_MIC = "Another app is using the microphone, so I may not hear you.";

    static final String MUTED = "Android muted the microphone. Check microphone access and try again.";

    /** A reason the owner can do something about, so it is shown instead of passing in silence. */
    static boolean worthSaying(String reason) { return HAS_MIC.equals(reason) || MUTED.equals(reason); }

    /** Haley's own other recorders: never "another app". */
    private static final Set<Integer> ours = java.util.concurrent.ConcurrentHashMap.newKeySet();
    static void ours(int session) { ours.add(session); }

    static String missedReason(boolean otherActiveNow, boolean silenced) {
        if (otherActiveNow) return HAS_MIC;
        if (silenced) return MUTED;
        return TIMED_OUT;
    }

    /** The phone's own assistant waiting for its name (MediaRecorder.AudioSource.HOTWORD, not open to apps). */
    private static final int HOTWORD = 1999;

    /** Whether another app has a microphone open for speech now, however long it has had it. Remembers nothing. */
    static boolean recording(Context c, int mine) {
        try {
            AudioManager audio = c.getSystemService(AudioManager.class);
            if (audio == null) return false;
            for (AudioRecordingConfiguration one : audio.getActiveRecordingConfigurations())
                if (one.getClientAudioSessionId() != mine && !ours.contains(one.getClientAudioSessionId()) && one.getClientAudioSource() != MediaRecorder.AudioSource.REMOTE_SUBMIX
                        && one.getClientAudioSource() != HOTWORD
                        && !(android.os.Build.VERSION.SDK_INT >= 29 && one.isClientSilenced())) return true;
        } catch (RuntimeException unavailable) { }
        return false;
    }

    static boolean dictating(Context c, int mine) {
        try {
            AudioManager audio = c.getSystemService(AudioManager.class);
            List<AudioRecordingConfiguration> open = audio == null ? null : audio.getActiveRecordingConfigurations();
            if (open == null || open.isEmpty()) return false;
            Recorder[] all = new Recorder[open.size()];
            for (int i = 0; i < all.length; i++) {
                AudioRecordingConfiguration one = open.get(i);
                all[i] = new Recorder(one.getClientAudioSessionId(), one.getClientAudioSource(),
                        android.os.Build.VERSION.SDK_INT >= 29 && one.isClientSilenced());
            }
            return dictating(all, mine, since, SystemClock.elapsedRealtime());
        } catch (RuntimeException unavailable) { return false; }
    }

    static synchronized boolean dictating(Recorder[] open, int mine, Map<Integer, Long> since, long now) {
        Set<Integer> here = new HashSet<>();
        boolean talking = false;
        for (Recorder one : open) {
            if (one.session == mine || one.silenced) continue;
            if (one.source != MediaRecorder.AudioSource.DEFAULT && one.source != MediaRecorder.AudioSource.MIC
                    && one.source != MediaRecorder.AudioSource.VOICE_RECOGNITION) continue;
            here.add(one.session);
            Long first = since.get(one.session);
            if (first == null) since.put(one.session, first = now);
            if (now - first < LONGEST_MS) talking = true;
        }
        since.keySet().retainAll(here);
        return talking;
    }
}
