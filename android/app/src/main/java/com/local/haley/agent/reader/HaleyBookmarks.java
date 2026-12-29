package com.local.haley.agent.reader;

import android.content.Context;
import android.content.SharedPreferences;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/**
 * Where the owner stopped in each book or document, kept on the phone in Haley's private
 * storage (no backup): title, where it came from, the piece reached, how many pieces, when,
 * and the reading speed. Text that has no file of its own (the screen, the clipboard, a
 * scanned page) is kept beside its bookmark so "continue" works later. "Forget" removes both.
 */
public final class HaleyBookmarks {
    private HaleyBookmarks() {}

    static final String PREFS = "haley_reader", KEY = "books_v1";
    static final int MAX = 30;

    public static final class Book {
        public final String key, title, uri;
        public final int part, total, chapter;
        public final long at;
        public final float speed;
        public Book(String key, String title, String uri, int part, int total, int chapter, long at, float speed) {
            this.key = key; this.title = title; this.uri = uri; this.part = part; this.total = total;
            this.chapter = chapter; this.at = at; this.speed = speed;
        }
        public int percent() { return total <= 0 ? 0 : Math.min(100, Math.round(100f * part / total)); }
        public boolean finished() { return total > 0 && part >= total; }

        JSONObject json() throws JSONException {
            return new JSONObject().put("k", key).put("t", title).put("u", uri == null ? "" : uri)
                    .put("p", part).put("n", total).put("c", chapter).put("at", at).put("s", (double) speed);
        }
        static Book of(JSONObject j) {
            String u = j.optString("u");
            return new Book(j.optString("k"), j.optString("t"), u.isEmpty() ? null : u, j.optInt("p"), j.optInt("n"),
                    j.optInt("c"), j.optLong("at"), (float) j.optDouble("s", 1.0));
        }
    }

    private static SharedPreferences prefs(Context c) {
        return c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }

    /** Newest first. */
    public static synchronized List<Book> all(Context c) {
        return parse(prefs(c).getString(KEY, "[]"));
    }

    static List<Book> parse(String raw) {
        List<Book> out = new ArrayList<>();
        try {
            JSONArray a = new JSONArray(raw);
            for (int i = 0; i < a.length(); i++) {
                JSONObject j = a.optJSONObject(i);
                if (j != null && !j.optString("k").isEmpty()) out.add(Book.of(j));
            }
        } catch (JSONException ignored) { }
        out.sort((x, y) -> Long.compare(y.at, x.at));
        return out;
    }

    public static synchronized void save(Context c, Book b) {
        List<Book> books = all(c);
        books.removeIf(x -> x.key.equals(b.key));
        books.add(0, b);
        while (books.size() > MAX) {
            Book old = books.remove(books.size() - 1);
            textFile(c, old.key).delete();
        }
        JSONArray a = new JSONArray();
        try { for (Book x : books) a.put(x.json()); } catch (JSONException ignored) { }
        prefs(c).edit().putString(KEY, a.toString()).apply();
    }

    public static Book latest(Context c) {
        for (Book b : all(c)) if (!b.finished()) return b;
        return null;
    }

    /** The bookmark whose title best matches [spoken], or null. */
    public static Book named(Context c, String spoken) {
        return named(all(c), spoken);
    }

    static Book named(List<Book> books, String spoken) {
        Book best = null;
        double bestScore = 0.6;
        for (Book b : books) {
            double s = HaleyBookText.match(spoken, b.title);
            if (s > bestScore) { bestScore = s; best = b; }
        }
        return best;
    }

    /** Removes every bookmark whose title or source mentions [needle] ("forget my book ..."). */
    public static synchronized int forget(Context c, String needle) {
        String n = needle == null ? "" : needle.toLowerCase(Locale.ROOT).trim();
        if (n.isEmpty()) return 0;
        List<Book> books = all(c);
        List<Book> keep = new ArrayList<>();
        int gone = 0;
        for (Book b : books) {
            boolean hit = b.title.toLowerCase(Locale.ROOT).contains(n) || (b.uri != null && b.uri.toLowerCase(Locale.ROOT).contains(n));
            if (!hit) {
                String text = readText(c, b.key);
                hit = text != null && text.toLowerCase(Locale.ROOT).contains(n);
            }
            if (hit) { gone++; textFile(c, b.key).delete(); } else keep.add(b);
        }
        JSONArray a = new JSONArray();
        try { for (Book x : keep) a.put(x.json()); } catch (JSONException ignored) { }
        prefs(c).edit().putString(KEY, a.toString()).apply();
        return gone;
    }

    // ---- text kept for sources without a file ---------------------------------------------

    static File textFile(Context c, String key) {
        return new File(new File(c.getApplicationContext().getNoBackupFilesDir(), "haley-reader"), key.replaceAll("[^A-Za-z0-9_-]", "_") + ".txt");
    }

    public static void keepText(Context c, String key, String text) {
        File f = textFile(c, key);
        try {
            File dir = f.getParentFile();
            if (dir != null && !dir.isDirectory() && !dir.mkdirs()) return;
            Files.write(f.toPath(), text.getBytes(StandardCharsets.UTF_8));
        } catch (IOException ignored) { }
    }

    public static String readText(Context c, String key) {
        File f = textFile(c, key);
        if (!f.isFile()) return null;
        try { return new String(Files.readAllBytes(f.toPath()), StandardCharsets.UTF_8); }
        catch (IOException e) { return null; }
    }

    /** A stable key: the file's address, or a hash of text that has none. */
    public static String keyFor(String uri, String text) {
        String basis = uri != null ? "u:" + uri : "t:" + (text == null ? "" : text.length() + ":" + text.substring(0, Math.min(2000, text.length())));
        try {
            byte[] d = java.security.MessageDigest.getInstance("SHA-256").digest(basis.getBytes(StandardCharsets.UTF_8));
            StringBuilder sb = new StringBuilder();
            for (int i = 0; i < 12; i++) sb.append(String.format(Locale.ROOT, "%02x", d[i]));
            return sb.toString();
        } catch (java.security.NoSuchAlgorithmException e) {
            return Integer.toHexString(basis.hashCode());
        }
    }
}
