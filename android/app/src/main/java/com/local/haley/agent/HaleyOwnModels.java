package com.local.haley.agent;

import android.content.Context;
import android.content.SharedPreferences;
import java.io.BufferedInputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.util.ArrayList;
import java.util.List;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/**
 * Models the owner added (owner, Dec 12). Each has its own folder, models/own-..., comes in through
 * Model Vault like any other file, and appears under the jobs it can do. It does a job only when
 * the owner picks it there.
 */
public final class HaleyOwnModels {
    private HaleyOwnModels() {}
    static final String MARK = "own-";
    private static final String KEY = "list";

    /** [hash] is "" until the publisher's or the landed file's is known; [format] "" until its header was read. */
    record Own(String id, String name, String file, long size, String hash, String url, String format) {
        HaleyModelVault.Item item() {
            return new HaleyModelVault.Item(id, name, "A model you added", "models/" + id, file, size, hash,
                    url.isEmpty() ? new String[0] : new String[] {url});
        }
        ChatModel.Known known() {
            return new ChatModel.Known("models/" + id, file, size, hash, format.isEmpty() ? ChatModel.Format.CHATML : ChatModel.Format.valueOf(format));
        }
    }

    private static volatile List<Own> all;

    private static SharedPreferences prefs(Context c) {
        return c.getApplicationContext().getSharedPreferences("haley_own_models", Context.MODE_PRIVATE);
    }

    static boolean is(String id) { return id != null && id.startsWith(MARK); }

    static List<Own> all(Context c) {
        List<Own> known = all;
        if (known != null) return known;
        List<Own> out = new ArrayList<>();
        try {
            JSONArray a = new JSONArray(prefs(c).getString(KEY, "[]"));
            for (int i = 0; i < a.length(); i++) {
                JSONObject o = a.getJSONObject(i);
                out.add(new Own(o.getString("id"), o.getString("name"), o.getString("file"), o.getLong("size"),
                        o.optString("hash"), o.optString("url"), o.optString("format")));
            }
        } catch (JSONException damaged) { /* an unreadable list is an empty one */ }
        return all = List.copyOf(out);
    }

    /** The list as it was last read; everything that lists, picks or runs models reads it first. */
    static List<Own> loaded() { return all == null ? List.of() : all; }

    static Own find(String id) {
        for (Own o : loaded()) if (o.id.equals(id)) return o;
        return null;
    }

    private static synchronized void save(Context c, List<Own> now) {
        JSONArray a = new JSONArray();
        try {
            for (Own o : now) a.put(new JSONObject().put("id", o.id).put("name", o.name).put("file", o.file).put("size", o.size)
                    .put("hash", o.hash).put("url", o.url).put("format", o.format));
        } catch (JSONException impossible) { return; }
        prefs(c).edit().putString(KEY, a.toString()).commit();
        all = List.copyOf(now);
    }

    /** Adds one, or gives back the one already added from the same file. "" when the file cannot be one. */
    static synchronized String add(Context c, String name, String file, long size, String hash, String url) {
        String plain = file == null ? "" : file.replaceAll("[^A-Za-z0-9._-]", "_");
        if (size <= 0 || !plain.toLowerCase(java.util.Locale.ROOT).endsWith(".gguf") || !(url.isEmpty() || url.startsWith("https://"))) return "";
        List<Own> now = new ArrayList<>(all(c));
        for (Own o : now) if (o.file.equals(plain) && o.size == size) return o.id;
        String id = MARK + Long.toHexString(System.currentTimeMillis());
        now.add(new Own(id, name == null || name.isBlank() ? plain : name.trim(), plain, size,
                hash != null && hash.matches("[0-9a-f]{64}") ? hash : "", url, ""));
        save(c, now);
        return id;
    }

    static synchronized void remove(Context c, String id) {
        List<Own> now = new ArrayList<>(all(c));
        if (now.removeIf(o -> o.id.equals(id))) save(c, now);
    }

    /** The whole file is here as [file]: its header decides whether it may stay, and how it is spoken to. */
    static synchronized void landed(Context c, String id, File file, String hash) throws IOException {
        HaleyGguf.Facts f = read(file);
        String why = HaleyGguf.cannot(f);
        if (!why.isEmpty()) throw new IOException(why);
        List<Own> now = new ArrayList<>();
        for (Own o : all(c)) now.add(!o.id.equals(id) ? o : new Own(o.id, o.name, o.file, o.size, hash, o.url, HaleyGguf.format(f.template()).name()));
        save(c, now);
    }

    static HaleyGguf.Facts read(File file) throws IOException {
        try (InputStream in = new BufferedInputStream(new FileInputStream(file), 1 << 16)) { return HaleyGguf.read(in); }
    }

    /** One row for each job it can do. */
    static List<HaleyModelCatalog.Entry> entries() {
        List<HaleyModelCatalog.Entry> out = new ArrayList<>();
        for (Own o : loaded()) for (String job : new String[] {HaleyModelCatalog.CHAT, HaleyModelCatalog.AGENT, HaleyModelCatalog.ROUTE, HaleyModelCatalog.TRANSLATE}) {
            out.add(new HaleyModelCatalog.Entry(job, o.id, o.name, "You added this one. Used only where you pick it.", true, new Object[] {o.id, o.file, o.size}));
        }
        return out;
    }
}
