package com.local.haley.agent;

import android.content.Context;
import android.content.SharedPreferences;

import java.io.File;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * Which offline voice Haley speaks with. Amy is no longer offered (owner, Dec 9: its recordings
 * have no documented licence); it is used only if an older Amy file is already in the app's assets.
 * Kokoro voices need the Kokoro model folder beside the language models (no download
 * inside the app). Emma is the default and Heart is the fallback when the chosen voice
 * cannot speak; Amy is used only when the Kokoro files are missing or broken.
 */
final class HaleyVoiceChoice {
    static final String AMY = "amy";
    static final String DEFAULT_KOKORO = "kokoro-emma";
    /** The owner's fallback voice when the chosen voice cannot speak. */
    static final String FALLBACK = "kokoro-heart";
    private static final String PREFS = "haley_voice", KEY = "voice";

    /** id, label, Kokoro speaker id (-1 for Amy), lexicon. */
    private static final String[][] VOICES = {
        {"kokoro-emma", "Emma (British, warm)", "21", "lexicon-gb-en.txt"},
        {"kokoro-isabella", "Isabella (British)", "22", "lexicon-gb-en.txt"},
        {"kokoro-heart", "Heart (American, warm)", "3", "lexicon-us-en.txt"},
        {"kokoro-bella", "Bella (American)", "2", "lexicon-us-en.txt"},
        {"kokoro-nicole", "Nicole (American, soft)", "6", "lexicon-us-en.txt"},
        {"kokoro-george", "George (British, male)", "26", "lexicon-gb-en.txt"},
        {HaleyModelCatalog.PHONE, "This phone's own voice", "-1", ""},
        {AMY, "Amy (basic, only if the others are missing)", "-1", ""},
    };

    private HaleyVoiceChoice() {}

    private static volatile Boolean amyBundled;

    /** Whether this build carries the Amy voice (debug test builds only). */
    static boolean amyBundled(Context c) {
        Boolean known = amyBundled;
        if (known != null) return known;
        boolean found = false;
        try {
            String[] files = c.getApplicationContext().getAssets().list("voice/tts");
            if (files != null) for (String f : files) found |= f.equals("en_US-amy-medium.onnx");
        } catch (java.io.IOException none) {
            found = false;
        }
        amyBundled = found;
        return found;
    }

    static File kokoroDir(Context c) {
        File ext = c.getApplicationContext().getExternalFilesDir(null);
        if (ext == null) return null;
        File dir = new File(ext, "models/kokoro-multi-lang-v1_0");
        for (String need : new String[] {"model.onnx", "voices.bin", "tokens.txt", "espeak-ng-data",
                "lexicon-gb-en.txt", "lexicon-us-en.txt"}) {
            if (!new File(dir, need).exists()) return null;
        }
        return dir;
    }

    private static String[] find(String id) {
        for (String[] v : VOICES) if (v[0].equals(id)) return v;
        return null;
    }

    /** The voice to speak with now: the saved pick when usable, otherwise the phone's default. */
    static String current(Context c) {
        SharedPreferences p = c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE);
        String saved = p.getString(KEY, null);
        boolean kokoro = kokoroDir(c) != null;
        boolean amy = amyBundled(c);
        // A phone with little memory speaks with its own voice unless the owner picked one of Haley's.
        if (HaleyFit.weak(c) && (saved == null || !kokoro || saved.equals(HaleyModelCatalog.PHONE))) return HaleyModelCatalog.PHONE;
        if (HaleyModelCatalog.PHONE.equals(saved)) saved = null;
        if (saved != null && find(saved) != null && (saved.equals(AMY) ? amy : kokoro)) return saved;
        return kokoro || !amy ? DEFAULT_KOKORO : AMY;
    }

    /** The owner's chosen voice, or "". */
    static String saved(Context c) {
        return c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY, "");
    }

    /** Whether the owner chose a voice. */
    static boolean chosen(Context c) {
        return c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE).contains(KEY);
    }

    /** Back to what this phone speaks with by itself. Every voice here is Haley's own, so a chosen one stays. */
    static boolean automatic(Context c) {
        return true;
    }

    static boolean set(Context c, String id) {
        if (find(id) == null) return false;
        String before = current(c);
        c.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(KEY, id).apply();
        if (!before.equals(current(c))) com.local.haley.agent.reader.HaleyReader.selectedVoiceChanged();
        return true;
    }

    /** The Kokoro voice ids, British then American, so a run over them loads each lexicon once (wake starter set). */
    static List<String> kokoroVoices() {
        List<String> out = new ArrayList<>();
        for (String lexicon : new String[] {"lexicon-gb-en.txt", "lexicon-us-en.txt"})
            for (String[] v : VOICES) if (v[3].equals(lexicon)) out.add(v[0]);
        return out;
    }

    static int speaker(String id) { String[] v = find(id); return v == null ? -1 : Integer.parseInt(v[2]); }
    static String lexicon(String id) { String[] v = find(id); return v == null ? "" : v[3]; }

    static List<Map<String, Object>> list(Context c) {
        boolean kokoro = kokoroDir(c) != null, amy = amyBundled(c);
        String now = current(c);
        List<Map<String, Object>> out = new ArrayList<>();
        for (String[] v : VOICES) {
            if (v[0].equals(AMY) && !amy) continue;
            boolean phone = v[0].equals(HaleyModelCatalog.PHONE);
            if (phone && !HaleyFit.weak(c)) continue;
            Map<String, Object> m = new HashMap<>();
            m.put("id", v[0]);
            m.put("label", v[1]);
            m.put("available", phone || (v[0].equals(AMY) ? amy : kokoro));
            m.put("selected", v[0].equals(now));
            out.add(m);
        }
        return out;
    }
}
