package com.local.haley.agent;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/**
 * Finds a copy of Haley's models folder by what is in it, whatever it is called and wherever it
 * lies in Download or Documents, and brings files in whole or not at all. Finding moves nothing:
 * the owner is asked once, for all of it, and never file by file (owner, Dec 5, 13 and 29:
 * "There should be one approval. And then that's it."). Plain Java.
 */
final class HaleyModelHandoff {
    /** Her folder that is not in the vault's list. Taken along, but no proof by itself. */
    static final Set<String> MORE = Set.of("dictionary");
    static final int DEPTH = 3;

    private HaleyModelHandoff() {}

    /** One model folder to take in, and the copy it lies in. */
    record Take(File copy, File folder) {}

    /** [known]: each of her model folders with its files and their exact sizes. */
    static List<Take> find(File place, Map<String, Map<String, Long>> known) {
        List<Take> out = new ArrayList<>();
        look(place, DEPTH, known, out);
        return out;
    }

    private static void look(File dir, int depth, Map<String, Map<String, Long>> known, List<Take> out) {
        File[] kids = dir == null ? null : dir.listFiles(File::isDirectory);
        if (kids == null) return;
        for (File d : kids) {
            if (d.getName().startsWith(".") || d.getName().equals("Android")) continue;
            List<File> hers = folders(d, known);
            if (hers.isEmpty()) {
                if (depth > 1) look(d, depth - 1, known, out);
            } else {
                for (File f : hers) out.add(new Take(d, f));
            }
        }
    }

    /** Her own folders in [d], never another beside them; none when it is no copy. */
    private static List<File> folders(File d, Map<String, Map<String, Long>> known) {
        File[] kids = d.listFiles(File::isDirectory);
        if (kids == null) return List.of();
        // Named for it, one of her folders is enough. They may lie one level further down, as in
        // haley-models-backup/models/...
        boolean named = d.getName().toLowerCase(Locale.ROOT).replaceAll("[ _]+", "-").startsWith("haley-models");
        List<File> hers = new ArrayList<>();
        int proven = 0;
        for (File k : kids) {
            Map<String, Long> files = known.get(k.getName());
            if (files == null) {
                if (MORE.contains(k.getName())) hers.add(k);
                continue;
            }
            if (named) { hers.add(k); continue; }
            for (Map.Entry<String, Long> f : files.entrySet()) {
                if (new File(k, f.getKey()).length() != f.getValue()) continue;
                hers.add(k);
                proven++;
                break;
            }
        }
        return named || proven >= 2 ? hers : List.of();
    }

    /** Told how far a file has come; throws to stop it. */
    interface Watch { void at(long bytes) throws IOException; }

    /** Only this class makes files with this ending, and only in her own folder. */
    static final String PART = ".haley-moving";

    /**
     * Puts [from] at [to], checked, and leaves [from] where it is unless Android could simply rename
     * it. [hash]: what the file must be; empty for a file with no published hash, whose copy must
     * match the original, and which never replaces another file. Cut off at any point, [to] is not there and [from] still is.
     * [spare]: bytes that must stay free. True when [from] was renamed and is gone already.
     */
    static boolean bringIn(File from, File to, String hash, boolean rename, long spare, Watch watch) throws IOException {
        String mark = mark(from), is = hash(from, watch);
        if (!hash.isEmpty() && !hash.equals(is)) throw new IOException("it does not match the published file");
        if (to.exists()) {
            // Hers already: the original may go only because both were just proved the same.
            if (to.length() == from.length() && hash(to, watch).equals(is)) return false;
            if (hash.isEmpty()) throw new IOException("Haley has a different one already");
        }
        File dir = to.getParentFile();
        if (!dir.isDirectory() && !dir.mkdirs()) throw new IOException("Haley's storage is not available");
        if (!mark.equals(mark(from))) throw new IOException("it changed in the meantime");
        if (rename && from.renameTo(to)) return true;
        if (dir.getUsableSpace() < from.length() + spare) throw new IOException("there is not enough free space");
        File part = new File(to.getPath() + PART);
        boolean whole = false;
        try {
            try (InputStream in = new FileInputStream(from); FileOutputStream out = new FileOutputStream(part)) {
                byte[] buf = new byte[4 << 20];
                long total = 0;
                for (int n; (n = in.read(buf)) != -1; ) {
                    out.write(buf, 0, n);
                    total += n;
                    watch.at(total);
                }
                out.getFD().sync(); // on the storage before the original goes
            }
            if (!is.equals(hash(part, watch))) throw new IOException("the copy did not come out right");
            whole = part.renameTo(to);
            if (!whole) throw new IOException("the checked file could not be put in place");
            return false;
        } finally {
            if (!whole) part.delete();
        }
    }

    static String hash(File f, Watch watch) throws IOException {
        MessageDigest digest;
        try { digest = MessageDigest.getInstance("SHA-256"); }
        catch (java.security.NoSuchAlgorithmException e) { throw new IOException(e); }
        try (InputStream in = new FileInputStream(f)) {
            byte[] buf = new byte[4 << 20];
            long total = 0;
            for (int n; (n = in.read(buf)) != -1; ) {
                digest.update(buf, 0, n);
                total += n;
                watch.at(total);
            }
        }
        StringBuilder s = new StringBuilder();
        for (byte b : digest.digest()) s.append(String.format(Locale.ROOT, "%02x", b & 255));
        return s.toString();
    }

    /** The copy of [to] that was cut off when the phone or Haley stopped. Nothing uses it. */
    static void sweep(File to) { new File(to.getPath() + PART).delete(); }

    /** Every file under [dir]. */
    static void files(File dir, List<File> out) {
        File[] kids = dir.listFiles();
        if (kids == null) return;
        for (File k : kids) if (k.isDirectory()) files(k, out); else out.add(k);
    }

    /** Removes the folders [from] lay in, up to and with [top], as far as they are empty now. */
    static void prune(File from, File top) {
        for (File d = from.getParentFile(); d != null && d.getPath().startsWith(top.getPath()) && d.delete(); d = d.getParentFile()) {}
    }

    /** What a file is by the phone's own books. Another one when it was changed or replaced. */
    static String mark(File f) { return f.length() + "/" + f.lastModified(); }
}
