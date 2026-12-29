package com.local.haley.agent;

import android.content.Context;

import com.k2fsa.sherpa.onnx.GeneratedAudio;
import com.local.haley.agent.reader.HaleyReader;
import com.local.haley.agent.reader.ReadAhead;

/**
 * The reader's voice: the owner's chosen offline voice (Kokoro, or Amy), at the reading speed.
 * Loaded by name from HaleyReader, so builds without the voice bundle simply say reading aloud
 * isn't available.
 */
public final class PackagedReaderVoice implements HaleyReader.Voice {
    private final LocalVoice voice;

    public PackagedReaderVoice(Context context) { voice = new LocalVoice(context); }

    @Override public ReadAhead.Speech make(int index, String text, float speed) {
        try {
            GeneratedAudio audio = voice.synth(text, speed);
            float[] samples = audio == null ? null : audio.getSamples();
            int rate = audio == null ? 0 : audio.getSampleRate();
            if (samples == null || samples.length == 0 || rate < 8000 || rate > 48000) return null;
            // The same steady loudness as Haley's replies (the model's level drifts per sentence).
            float peak = 0f;
            for (float s : samples) peak = Math.max(peak, Math.abs(s));
            float gain = peak > 0.02f ? Math.min(4f, 0.89f / peak) : 1f;
            short[] pcm = new short[samples.length];
            for (int i = 0; i < pcm.length; i++)
                pcm[i] = (short) (Math.max(-1f, Math.min(1f, samples[i] * gain)) * 32767);
            return new ReadAhead.Speech(index, speed, pcm, rate);
        } catch (Exception | LinkageError | OutOfMemoryError e) {
            return null;
        }
    }
}
