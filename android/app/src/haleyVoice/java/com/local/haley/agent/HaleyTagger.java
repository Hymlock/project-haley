package com.local.haley.agent;

import android.content.Context;
import com.k2fsa.sherpa.onnx.*;
import java.util.*;

@androidx.annotation.Keep
public final class HaleyTagger implements HaleySoundWindow.Model {
    private final AudioTagging tagger;
    public HaleyTagger(Context c) {
        OfflineZipformerAudioTaggingModelConfig zip = new OfflineZipformerAudioTaggingModelConfig();
        zip.setModel("voice/sound-tags/model.int8.onnx.pack");
        AudioTaggingModelConfig model = new AudioTaggingModelConfig();
        model.setZipformer(zip);
        model.setProvider("cpu");
        model.setNumThreads(1);
        AudioTaggingConfig config = new AudioTaggingConfig();
        config.setModel(model);
        config.setLabels("voice/sound-tags/class_labels_indices.csv");
        tagger = new AudioTagging(c.getAssets(), config);
    }

    @Override public Set<String> classify(float[] samples) {
        Set<String> hits = new HashSet<>();
        OfflineStream stream = tagger.createStream();
        try {
            stream.acceptWaveform(samples, 16000);
            for (AudioEvent event : tagger.compute(stream, 8)) {
                String key = HaleySoundWindow.category(event.getName());
                if (key != null && event.getProb() >= 0.55f) hits.add(key);
            }
            return hits;
        } finally { stream.release(); }
    }
    @Override public void close() { tagger.release(); }
}
