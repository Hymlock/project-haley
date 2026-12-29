package com.local.haley.agent;

import android.content.Context;

import com.k2fsa.sherpa.onnx.GeneratedAudio;

import java.util.Collections;
import java.util.List;

/**
 * The app's own Kokoro as the wake starter set needs it (HaleyWakeKokoro, WAKE-LOOP-DESIGN Part 2
 * item 3). It renders silently into memory through LocalVoice.renderQuiet: never through the
 * speaker, never the playback lock, never the reply cache, and no Amy fallback. It uses only the
 * Kokoro files already on the phone (models/kokoro-multi-lang-v1_0). The starter set asks
 * HaleyWakeKokoro.Yield before every clip, so a wake or a reply stops it between clips.
 * Loaded by name from HaleyWakeParts, so builds without the voice bundle have no Kokoro here.
 */
public final class HaleyWakeKokoroVoice implements HaleyWakeKokoro {
    private final Context app;
    private final LocalVoice voice;

    public HaleyWakeKokoroVoice(Context context) {
        app = context.getApplicationContext();
        voice = new LocalVoice(app);
    }

    /** Kokoro's voices, British then American, so a run loads each pronunciation list once. Empty without the files. */
    @Override public List<String> voices() {
        return HaleyVoiceChoice.kokoroDir(app) == null ? Collections.emptyList() : HaleyVoiceChoice.kokoroVoices();
    }

    @Override public float[] render(String text, String id, float speed) {
        try {
            GeneratedAudio audio = voice.renderQuiet(id, text, speed);
            return audio == null ? null : HaleyWakeKokoroAudio.toWake(audio.getSamples(), audio.getSampleRate());
        } catch (RuntimeException | LinkageError | OutOfMemoryError failed) {
            return null;
        }
    }
}
