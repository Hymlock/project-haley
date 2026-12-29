package com.local.haley.agent;

import com.local.haley.agent.export.GeneratedImageCatalog;
import java.io.IOException;
import java.util.Map;

/** Keep both online and on-device audio in the existing audio catalog. */
final class HaleyAudioIntake {
    private HaleyAudioIntake() {}

    static Map<String, Object> keep(GeneratedImageCatalog catalog, byte[] bytes, String label,
            boolean preview, long now) throws IOException {
        return keep(catalog, bytes, label, preview, now, "");
    }

    static Map<String, Object> keep(GeneratedImageCatalog catalog, byte[] bytes, String label,
            boolean preview, long now, String kind) throws IOException {
        String id = catalog.registerWav(bytes, label, now, kind);
        var verified = catalog.current(id);
        if (verified == null) throw new IOException("Could not read generated audio");
        String actualKind = catalog.audioKind(id, verified.contentVersion);
        return preview ? Map.of("id", id, "version", verified.contentVersion, "audioKind", actualKind, "preview", bytes)
                : Map.of("id", id, "version", verified.contentVersion, "audioKind", actualKind);
    }
}
