package com.local.haley.agent;

import android.content.Context;
import java.io.BufferedReader;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;

/**
 * Haley's own voice (Kokoro, Emma and the other voices) ships inside the APK, so first run speaks
 * in her real voice before any model is downloaded (owner, Dec 8). On first launch the bundled
 * files are unpacked once into models/kokoro-multi-lang-v1_0, where the voice already looks.
 * A folder already there (downloaded or brought in) is left alone. Files named *.pack in the
 * APK are *.onnx on the phone (the build leaves raw .onnx files out of the package).
 */
public final class HaleyKokoroBundle {
    private static final String ASSETS = "kokoro/";
    private static final String DIR = "kokoro-multi-lang-v1_0";
    private static volatile boolean running;

    private HaleyKokoroBundle() {}

    /** Unpacks the bundled voice when it is in the APK and not yet on the phone. Safe to call often. */
    public static synchronized void ensure(Context context) {
        if (running) return;
        Context c = context.getApplicationContext();
        File existing = HaleyVoiceChoice.kokoroDir(c);
        if (existing != null) {
            addLanguages(c, existing);
            return;
        }
        File ext = c.getExternalFilesDir(null);
        if (ext == null) return;
        List<String> files = new ArrayList<>();
        try (BufferedReader r = new BufferedReader(new InputStreamReader(
                c.getAssets().open(ASSETS + "manifest.txt"), StandardCharsets.UTF_8))) {
            for (String line; (line = r.readLine()) != null; ) {
                line = line.trim();
                if (!line.isEmpty() && !line.contains("..")) files.add(line);
            }
        } catch (IOException notBundled) {
            return;
        }
        running = true;
        long began = android.os.SystemClock.elapsedRealtime();
        File models = new File(ext, "models");
        File temp = new File(models, "." + DIR + ".unpacking");
        File target = new File(models, DIR);
        try {
            deleteAll(temp);
            byte[] buf = new byte[1 << 16];
            for (String f : files) {
                File out = new File(temp, f.endsWith(".pack") ? f.substring(0, f.length() - 5) : f);
                File parent = out.getParentFile();
                if (parent != null && !parent.isDirectory() && !parent.mkdirs()) throw new IOException("mkdir");
                try (InputStream in = c.getAssets().open(ASSETS + DIR + "/" + f);
                     OutputStream o = new FileOutputStream(out)) {
                    for (int n; (n = in.read(buf)) > 0; ) o.write(buf, 0, n);
                }
            }
            if (target.exists()) {
                // Something arrived meanwhile (the Model Vault): keep it, drop the unpacked copy.
                deleteAll(temp);
            } else if (!temp.renameTo(target)) {
                throw new IOException("rename");
            }
            if (HaleyVoiceChoice.kokoroDir(c) != null) addLanguages(c, target);
            HaleyDiagnostics.line("voice kokoro unpacked from app ms=" + (android.os.SystemClock.elapsedRealtime() - began));
        } catch (IOException | RuntimeException e) {
            deleteAll(temp);
            HaleyDiagnostics.line("voice kokoro unpack failed " + e.getClass().getSimpleName());
        } finally {
            running = false;
        }
    }

    // Extra APK assets also reach earlier installations. Preserve custom lists.
    private static void addLanguages(Context c, File dir) {
        for (String language : new String[]{"es", "fr", "it", "pt-br", "de"}) {
            String name = "lexicon-" + language + ".txt";
            File target = new File(dir, name);
            if (target.isFile() && target.length() > 0) continue;
            File pending = new File(dir, "." + name + ".unpacking");
            try {
                try (InputStream in = c.getAssets().open(ASSETS + DIR + "/" + name);
                     FileOutputStream out = new FileOutputStream(pending)) {
                    byte[] block = new byte[32768];
                    for (int n; (n = in.read(block)) > 0; ) out.write(block, 0, n);
                    out.getFD().sync();
                }
                if (pending.length() == 0 || !pending.renameTo(target)) throw new IOException(name);
            } catch (IOException failure) {
                pending.delete();
                HaleyDiagnostics.line("interpreter missing " + name);
            }
        }
    }

    private static void deleteAll(File f) {
        File[] kids = f.listFiles();
        if (kids != null) for (File k : kids) deleteAll(k);
        //noinspection ResultOfMethodCallIgnored
        f.delete();
    }
}
