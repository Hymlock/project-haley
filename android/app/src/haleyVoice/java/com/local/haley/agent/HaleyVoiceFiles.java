package com.local.haley.agent;

import android.content.Context;
import android.content.res.AssetManager;
import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStream;

/**
 * Where the speech models are read from. Each one lives in its own folder under the phone's
 * models folder (see HaleyModelStore). The speech engine reads a model either wholly from files
 * or wholly from the app package, so a folder counts only when every file it needs is there.
 * A build that still packs a model is used as before when the folder is absent.
 */
final class HaleyVoiceFiles {
    private HaleyVoiceFiles() {}

    static final String ASR_FOLDER = "voice-zipformer-small", WAKE_FOLDER = "wake-zipformer",
            AMY_FOLDER = "voice-amy-medium";

    private static File whole(Context c, String folder, long firstSize, String... names) {
        File d = HaleyModelStore.dir(c, folder);
        if (d == null) return null;
        for (int i = 0; i < names.length; i++) {
            File f = new File(d, names[i]);
            if (!f.isFile() || f.length() == 0 || (i == 0 && f.length() != firstSize)) return null;
        }
        return d;
    }

    /** The small command recogniser and the speech detector, or null when packed in the app. */
    static File asrDir(Context c) {
        return whole(c, ASR_FOLDER, 70108816L, "encoder.onnx", "decoder.onnx", "joiner.onnx", "tokens.txt",
                "silero_vad.onnx", "bpe.vocab");
    }

    /** The wake word model, or null when packed in the app. */
    static File wakeDir(Context c) {
        return whole(c, WAKE_FOLDER, 4807159L, "encoder.onnx", "decoder.onnx", "joiner.onnx", "tokens.txt",
                "bpe.model", "keywords_haley_default.txt", "keywords_custom_base.txt");
    }

    /** The Amy voice with its pronunciation data, or null when packed in the app. */
    static File amyDir(Context c) {
        File d = whole(c, AMY_FOLDER, 63201425L, "en_US-amy-medium.onnx", "tokens.txt");
        if (d == null) return null;
        File data = new File(d, "espeak-ng-data");
        return new File(data, ".complete").isFile() || (data.isDirectory() && !new File(data, ".copying").exists())
                || pronunciation(c, d) ? d : null;
    }

    /**
     * A downloaded Amy voice is the voice file and its tokens; the pronunciation data (a few
     * hundred small files) ships inside the app, so it is copied beside them the first time.
     */
    private static synchronized boolean pronunciation(Context c, File dir) {
        File data = new File(dir, "espeak-ng-data"), busy = new File(data, ".copying");
        try {
            AssetManager assets = c.getAssets();
            if (!data.isDirectory() && !data.mkdirs()) return false;
            busy.createNewFile();
            int n = 0;
            try (java.io.BufferedReader r = new java.io.BufferedReader(new java.io.InputStreamReader(
                    assets.open("voice/tts/manifest.txt"), java.nio.charset.StandardCharsets.UTF_8))) {
                for (String path; (path = r.readLine()) != null;) {
                    if (!path.startsWith("espeak-ng-data/") || path.contains("..")) continue;
                    File out = new File(dir, path);
                    File parent = out.getParentFile();
                    if (!parent.isDirectory() && !parent.mkdirs()) return false;
                    try (InputStream in = assets.open("voice/tts/" + path);
                         java.io.FileOutputStream sink = new java.io.FileOutputStream(out)) {
                        byte[] buf = new byte[128 * 1024];
                        for (int k; (k = in.read(buf)) != -1;) sink.write(buf, 0, k);
                    }
                    n++;
                }
            }
            if (n == 0) return false;
            new File(data, ".complete").createNewFile();
            return busy.delete() || !busy.exists();
        } catch (IOException e) {
            return false;
        }
    }

    /** "folder/" for file reading, or the path inside the app package. */
    static String prefix(File dir, String packed) { return dir == null ? packed : dir.getPath() + "/"; }

    /** Null tells the speech engine to read plain files. */
    static AssetManager assets(Context c, File dir) { return dir == null ? c.getAssets() : null; }

    /** One file of a model, from its folder or from the app package. */
    static InputStream open(Context c, File dir, String packed, String name) throws IOException {
        return dir == null ? c.getAssets().open(packed + name) : new FileInputStream(new File(dir, name));
    }

    /** Fails with words for the owner, before the speech engine is handed a file that is not there. */
    static void need(Context c, File dir, String packedFile, String what, String folder) {
        if (dir != null) return;
        try { c.getAssets().open(packedFile).close(); }
        catch (IOException none) {
            throw new IllegalStateException(what + " is not on this phone yet. Its files go in models/" + folder + ".");
        }
    }
}
