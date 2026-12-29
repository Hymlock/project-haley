package com.local.haley.agent;

import android.content.Context;
import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;

/**
 * Where every model lives on the phone: Android/data/&lt;package&gt;/files/models/&lt;folder&gt;/.
 *
 * No model is packed in the app. Each engine asks here for its file and uses it in place, so
 * there is one copy on the phone and the model selection screen can list what is there. A file is
 * accepted when its size matches and, checked once and remembered by size and time, its SHA-256
 * matches the published file. A file that fails the check is set aside, never loaded.
 */
public final class HaleyModelStore {
    private HaleyModelStore() {}

    /** The folder for one model, or null when the phone's storage is not mounted. */
    public static File dir(Context c, String folder) {
        File base = c.getExternalFilesDir(null);
        return base == null ? null : new File(new File(base, "models"), folder);
    }

    /** True when the file is in its folder with the right size (no hashing: cheap enough for a list). */
    public static boolean has(Context c, String folder, String name, long size) {
        File d = dir(c, folder);
        if (d == null) return false;
        File f = new File(d, name);
        return f.isFile() && (size <= 0 || f.length() == size);
    }

    /**
     * The model file, checked, or null when it is not on the phone. [sha] may be null for a file
     * with no published hash; its size still has to match.
     */
    public static File find(Context c, String folder, String name, long size, String sha) throws IOException {
        if (!has(c, folder, name, size)) return null;
        File f = new File(dir(c, folder), name);
        if (sha == null) return f;
        File stamp = new File(c.getNoBackupFilesDir(), "model-" + folder + "-" + name + ".verified");
        String expected = f.length() + ":" + f.lastModified() + ":" + sha;
        if (stamp.isFile() && stamp.length() < 512
                && expected.equals(new String(Files.readAllBytes(stamp.toPath()), StandardCharsets.UTF_8))) return f;
        if (!sha.equals(ChatModel.sha256(f, p -> {}))) {
            File aside = new File(f.getPath() + ".rejected");
            if (!f.renameTo(aside)) f.delete();
            stamp.delete();
            throw new IOException("The model file " + name + " did not verify and was set aside.");
        }
        Files.write(stamp.toPath(), expected.getBytes(StandardCharsets.UTF_8));
        return f;
    }

    private static final java.util.Map<String, Boolean> LOOKED = new java.util.concurrent.ConcurrentHashMap<>();

    /**
     * "ok", "missing" or "damaged", for a status list: it reads the stamp [find] leaves and hashes
     * only when there is none, remembering the answer for that exact size and time. It never moves,
     * deletes or stamps anything; setting a bad file aside stays with [find], when the file is used.
     */
    public static String look(Context c, String folder, String name, long size, String sha) {
        if (!has(c, folder, name, size)) return "missing";
        File f = new File(dir(c, folder), name);
        if (sha == null) return "ok";
        String expected = f.length() + ":" + f.lastModified() + ":" + sha;
        File stamp = new File(c.getNoBackupFilesDir(), "model-" + folder + "-" + name + ".verified");
        try {
            if (stamp.isFile() && stamp.length() < 512
                    && expected.equals(new String(Files.readAllBytes(stamp.toPath()), StandardCharsets.UTF_8))) return "ok";
        } catch (IOException unreadable) {
            // hash it below
        }
        String key = f.getPath() + "|" + expected;
        Boolean good = LOOKED.get(key);
        if (good == null) {
            try {
                good = sha.equals(ChatModel.sha256(f, p -> {}));
            } catch (IOException unreadable) {
                return "damaged";
            }
            LOOKED.put(key, good);
        }
        return good ? "ok" : "damaged";
    }

    /** What to tell the owner when a model is not there. */
    public static IOException missing(String what, String folder) {
        return new IOException(what + " is not on this phone yet. Its files go in models/" + folder + ".");
    }

    /**
     * Removes the private copy an older build unpacked from the app, once the model is being read
     * from its folder. [privateFolder] is a fixed name under the no-backup folder.
     */
    public static void retireOldCopy(Context c, String privateFolder) {
        File old = new File(c.getNoBackupFilesDir(), privateFolder);
        File[] inside = old.listFiles();
        if (inside == null) return;
        for (File f : inside) if (f.isFile()) f.delete();
        old.delete();
    }
}
