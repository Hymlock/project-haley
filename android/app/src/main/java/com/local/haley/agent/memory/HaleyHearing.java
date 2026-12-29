package com.local.haley.agent.memory;

import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.File;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/**
 * The wake panel's and wake conversation's side of lib/services/haley_hearing.dart: misheard
 * names ("walmort") snapped to the closest real one by sound and spelling, the owner's taught
 * words ("no, I said ...", kept in the encrypted memory as layers.vocab), and the same names
 * as recogniser hotwords. Same list (assets/haley/names.txt) and same rules as the Dart side.
 * Read only: teaching happens in Haley's app.
 */
public final class HaleyHearing {
    private HaleyHearing() {}

    /** Names in display form, keyed by joined letters and by sound. */
    static final class Vocabulary {
        final Map<String, String> byJoined = new HashMap<>();
        final Map<String, List<String>> byKey = new HashMap<>();
        final Map<String, String> personal = new HashMap<>();
        final Set<String> names = new LinkedHashSet<>();
        /** Every word of every name, lower case: a word here is known, never a mishearing. */
        final Set<String> nameWords = new HashSet<>();
        /** The words Haley's own requests are made of (assets/haley/commands.txt, from the skill book). */
        final Set<String> commands = new HashSet<>();

        void add(String n) {
            String name = n == null ? "" : n.trim();
            String joined = letters(name);
            if (joined.length() < 4 || !names.add(name)) return;
            for (String w : name.toLowerCase(Locale.ROOT).split("[^a-z0-9']+")) if (!w.isEmpty()) nameWords.add(letters(w));
            byJoined.put(joined, name);
            byKey.computeIfAbsent(soundKey(joined), k -> new ArrayList<>()).add(name);
        }
    }

    private static Vocabulary cached;
    private static long cachedAt;

    /** The owner's vocabulary: the shared list, launcher apps, memories and taught words. */
    static synchronized Vocabulary vocabulary(Context c) {
        long now = android.os.SystemClock.elapsedRealtime();
        if (cached != null && now - cachedAt < 10 * 60_000) return cached;
        Vocabulary v = new Vocabulary();
        Context app = c.getApplicationContext();
        try {
            File dir = new File(app.getNoBackupFilesDir(), "haley-memory");
            SealedMemoryStore store = new SealedMemoryStore(dir, "owner_memory", AndroidKeystoreAead.getOrCreate(false));
            final android.app.KeyguardManager km =
                    (android.app.KeyguardManager) app.getSystemService(Context.KEYGUARD_SERVICE);
            store.deviceLocked = () -> km == null || km.isDeviceLocked();
            SealedMemoryStore.Snapshot s = store.load();
            if (s.status == SealedMemoryStore.Status.OK && s.payload != null) addMemory(v, s.payload);
        } catch (Exception | LinkageError ignored) { }
        // The people the owner calls and texts, when the owner has already let Haley read contacts.
        try {
            if (app.checkSelfPermission(android.Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED) {
                try (android.database.Cursor cur = app.getContentResolver().query(
                        android.provider.ContactsContract.Contacts.CONTENT_URI,
                        new String[] {android.provider.ContactsContract.Contacts.DISPLAY_NAME_PRIMARY}, null, null,
                        android.provider.ContactsContract.Contacts.STARRED + " DESC")) {
                    int taken = 0;
                    while (cur != null && cur.moveToNext() && taken < 80) {
                        String name = cur.getString(0);
                        if (name == null || !name.matches("[A-Za-z][A-Za-z' .-]{2,40}")) continue;
                        v.add(name);
                        v.add(name.trim().split("\\s+")[0]);
                        taken++;
                    }
                }
            }
        } catch (RuntimeException ignored) { }
        try {
            PackageManager pm = app.getPackageManager();
            Intent launcher = new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER);
            int taken = 0;
            for (ResolveInfo info : pm.queryIntentActivities(launcher, 0)) {
                CharSequence label = info.loadLabel(pm);
                if (label != null && taken++ < 120) v.add(label.toString());
            }
        } catch (RuntimeException ignored) { }
        try (BufferedReader r = new BufferedReader(new InputStreamReader(
                app.getAssets().open("flutter_assets/assets/haley/names.txt"), StandardCharsets.UTF_8))) {
            for (String line; (line = r.readLine()) != null; ) {
                line = line.trim();
                if (!line.isEmpty() && !line.startsWith("#")) v.add(line);
            }
        } catch (Exception ignored) { }
        try (BufferedReader r = new BufferedReader(new InputStreamReader(
                app.getAssets().open("flutter_assets/assets/haley/commands.txt"), StandardCharsets.UTF_8))) {
            for (String line; (line = r.readLine()) != null; ) {
                line = line.trim();
                if (!line.isEmpty() && !line.startsWith("#")) v.commands.add(line);
            }
        } catch (Exception ignored) { }
        cached = v;
        cachedAt = now;
        return v;
    }

    /** Memories and taught words from the owner memory payload (schema 2). */
    static void addMemory(Vocabulary v, String payload) throws org.json.JSONException {
        JSONObject j = new JSONObject(payload);
        JSONArray entries = j.optJSONArray("entries");
        for (int i = 0; entries != null && i < entries.length(); i++) {
            JSONObject e = entries.optJSONObject(i);
            String value = e == null ? "" : e.optString("value");
            if (value.length() >= 4 && value.length() <= 40 && !value.matches(".*\\d.*")) v.add(value);
        }
        JSONObject layers = j.optJSONObject("layers");
        JSONObject vocab = layers == null ? null : layers.optJSONObject("vocab");
        if (vocab != null) {
            for (java.util.Iterator<String> it = vocab.keys(); it.hasNext(); ) {
                String heard = it.next();
                String meant = vocab.optString(heard);
                v.personal.put(heard, meant);
                if (!letters(meant).equals(letters(heard))) v.add(meant);
            }
        }
    }

    /** What was said, with misheard names corrected (the owner's own wording otherwise). */
    public static String correct(Context c, String said) {
        try {
            String fixed = correct(vocabulary(c), said);
            if (!fixed.equals(said)) android.util.Log.i("flutter", "[HaleyHearing] corrected a misheard name");
            return fixed;
        } catch (RuntimeException e) {
            return said; // never block a request on this
        }
    }

    /** Recogniser hotwords: the names, upper case, separated by "/" (sherpa-onnx streams). */
    public static String hotwords(Context c) {
        StringBuilder sb = new StringBuilder();
        int n = 0;
        for (String name : vocabulary(c).names) {
            if (n >= 400) break;
            if (!name.matches("[A-Za-z' ]+")) continue;
            if (sb.length() > 0) sb.append('/');
            sb.append(name.toUpperCase(Locale.ROOT).replace("'", ""));
            n++;
        }
        return sb.toString();
    }

    static String letters(String s) {
        return s.toLowerCase(Locale.ROOT).replaceAll("[^a-z0-9]", "");
    }

    /** Same as soundKey in haley_hearing.dart. */
    static String soundKey(String word) {
        String s = word.toLowerCase(Locale.ROOT).replaceAll("[^a-z]", "");
        if (s.isEmpty()) return "";
        s = s.replaceFirst("^kn", "n").replaceFirst("^wr", "r").replaceFirst("^ps", "s")
                .replace("ph", "f").replace("ck", "k").replace("wh", "w").replace("dg", "j").replace("gh", "")
                .replaceAll("c(?=[eiy])", "s").replace("c", "k").replace("q", "k").replace("x", "ks")
                .replace("z", "s").replace("v", "f");
        StringBuilder out = new StringBuilder().append(s.charAt(0));
        String rest = s.substring(1).replaceAll("[aeiouyhw]", "");
        for (char ch : rest.toCharArray()) {
            if (out.charAt(out.length() - 1) == ch) continue;
            out.append(ch);
        }
        return out.toString();
    }

    private static final java.util.regex.Pattern CONTENT = java.util.regex.Pattern.compile(
            "\\b(?:saying|that says|remember|note|write|type|spell|quote|the word)\\b", java.util.regex.Pattern.CASE_INSENSITIVE);

    private static final Set<String> COMMON = new HashSet<>(Arrays.asList(
            "the", "and", "what", "when", "where", "open", "close", "near", "nearest", "about", "there", "their", "with",
            "from", "have", "this", "that", "time", "today", "tomorrow", "store", "shop", "hours", "call", "text", "play",
            "music", "please", "haley", "weather", "would", "could", "should", "right", "night", "morning", "water", "market",
            "mart", "target", "subway", "shell", "apple", "chrome", "steam", "signal", "teams", "sonic", "ross", "gap"));

    static String correct(Vocabulary v, String said) {
        String t = said == null ? "" : said.trim();
        if (t.isEmpty()) return said;
        String[] words = t.split("\\s+");
        java.util.regex.Matcher stop = CONTENT.matcher(t);
        int lastIndex = stop.find() ? t.substring(0, stop.end()).split("\\s+").length : words.length;
        List<String> out = new ArrayList<>();
        boolean changed = false;
        int i = 0;
        while (i < words.length) {
            if (i >= lastIndex) { out.add(words[i++]); continue; }
            int hitN = 0;
            String hit = null;
            for (int n = 3; n >= 1 && hit == null; n--) {
                if (i + n > lastIndex) continue;
                String raw = String.join(" ", Arrays.copyOfRange(words, i, i + n));
                String lower = raw.toLowerCase(Locale.ROOT).replaceAll("[^a-z0-9' ]", "").trim();
                String personal = v.personal.get(lower);
                if (personal != null) { hit = personal; hitN = n; break; }
                String joined = letters(raw);
                if (joined.length() < 4) continue;
                String exact = v.byJoined.get(joined);
                if (exact != null) {
                    if (n > 1) { hit = exact; hitN = n; }
                    break;
                }
                // A small word run into a name ("inaudible" for "in Audible") is both, not the name alone.
                String both = n == 1 ? runTogether(v, joined) : null;
                if (both != null) { hit = both; hitN = n; break; }
                if (n > 2) continue;
                boolean common = false;
                // One of Haley's own command words ("make", "generate") is never a misheard name ("Mike").
                for (int k = i; k < i + n; k++) {
                    String w = letters(words[k]);
                    if (COMMON.contains(w) || v.commands.contains(w.toLowerCase(Locale.ROOT))) common = true;
                }
                if (common) continue;
                String near = nearest(v, joined);
                if (near != null) { hit = near; hitN = n; }
            }
            if (hit == null) { out.add(words[i++]); continue; }
            String raw = String.join(" ", Arrays.copyOfRange(words, i, i + hitN));
            java.util.regex.Matcher tail = java.util.regex.Pattern.compile("[^A-Za-z0-9']+$").matcher(raw);
            String end = tail.find() ? tail.group() : "";
            String heard = raw.substring(0, raw.length() - end.length());
            if (!heard.equalsIgnoreCase(hit)) changed = true;
            out.add(hit + end);
            i += hitN;
        }
        return changed ? String.join(" ", out) : said;
    }

    /** "inaudible" -> "in Audible": a small word and a known name written as one word, or null. */
    static String runTogether(Vocabulary v, String joined) {
        for (String small : new String[] {"in", "on", "at", "to", "the", "my"}) {
            if (!joined.startsWith(small) || joined.length() < small.length() + 4) continue;
            String name = v.byJoined.get(joined.substring(small.length()));
            if (name != null) return small + " " + name;
        }
        return null;
    }

    private static String nearest(Vocabulary v, String joined) {
        String key = soundKey(joined);
        java.util.Set<String> sameSound = new java.util.HashSet<>(v.byKey.getOrDefault(key, new ArrayList<>()));
        String other = key.endsWith("s") ? key.substring(0, key.length() - 1) : key + "s";
        sameSound.addAll(v.byKey.getOrDefault(other, new ArrayList<>()));
        String best = null;
        int bestD = 99;
        boolean tie = false;
        // Same rule as _nearest in haley_hearing.dart: every known name is weighed, not only
        // those with the very same sound key.
        for (String c : v.byJoined.values()) {
            String cj = letters(c);
            if (cj.isEmpty() || Math.abs(cj.length() - joined.length()) > 2) continue;
            boolean same = sameSound.contains(c);
            if (!same && (joined.length() < 5 || cj.charAt(0) != joined.charAt(0))) continue;
            int d = distance(joined, cj);
            int allowed = cj.length() >= 8 ? 2 : 1;
            if (d > allowed) continue;
            if (!same && d == 2 && distance(key, soundKey(cj)) > 1) continue;
            if (d < bestD) { best = c; bestD = d; tie = false; }
            else if (d == bestD && !c.equals(best)) tie = true;
        }
        return tie ? null : best;
    }

    static int distance(String a, String b) {
        int[] row = new int[b.length() + 1];
        for (int j = 0; j <= b.length(); j++) row[j] = j;
        for (int i = 1; i <= a.length(); i++) {
            int corner = row[0];
            row[0] = i;
            for (int j = 1; j <= b.length(); j++) {
                int keep = row[j];
                row[j] = Math.min(Math.min(row[j] + 1, row[j - 1] + 1), corner + (a.charAt(i - 1) == b.charAt(j - 1) ? 0 : 1));
                corner = keep;
            }
        }
        return row[b.length()];
    }

    // ---------------------------------------------------------------------------------------
    // Level 2: more than one guess. The streaming recogniser gives only its best guess, so for
    // a word that is close to a real name but not it ("walmort"), the same audio is decoded
    // again leaning toward that name, and the name wins only if the recogniser itself scores
    // that reading about as well as the first one. Level 3 (correct) still runs afterwards.

    /** A heard span (words start..end) that may be [name]. */
    public static final class Guess {
        public final int start, end, distance;
        public final String name;
        Guess(int start, int end, String name, int distance) {
            this.start = start; this.end = end; this.name = name; this.distance = distance;
        }
    }

    /** One more decode of the same audio: its words and its mean token log-probability. */
    public static final class Trial {
        public final String text;
        public final float score;
        public Trial(String text, float score) { this.text = text; this.score = score; }
    }

    /** Decodes the utterance again with [hotword] as the only hotword; null when it can't. */
    public interface Decoder { Trial decode(String hotword); }

    /** How much worse (mean log-probability per token) a re-reading may score and still win. */
    static final float MARGIN = 0.2f;
    /** Boost for the one name tried; the recogniser's own scores decide the rest. */
    static final String TRIAL_SCORE = " :2.0";

    /** Mean of the recogniser's token log-probabilities, or NaN when it gives none. */
    public static float meanScore(float[] ysProbs) {
        if (ysProbs == null || ysProbs.length == 0) return Float.NaN;
        double sum = 0;
        for (float p : ysProbs) sum += p;
        return (float) (sum / ysProbs.length);
    }

    /** Near misses worth a second listen, closest first, never overlapping, at most [max]. */
    static List<Guess> guesses(Vocabulary v, String said, int max) {
        List<Guess> out = new ArrayList<>();
        String t = said == null ? "" : said.trim();
        if (t.isEmpty() || max <= 0) return out;
        String[] words = t.split("\s+");
        java.util.regex.Matcher stop = CONTENT.matcher(t);
        int lastIndex = stop.find() ? t.substring(0, stop.end()).split("\s+").length : words.length;
        List<Guess> all = new ArrayList<>();
        for (int i = 0; i < lastIndex; i++) {
            for (int n = 1; n <= 2 && i + n <= lastIndex; n++) {
                String raw = String.join(" ", Arrays.copyOfRange(words, i, i + n));
                String joined = letters(raw);
                if (joined.length() < 4 || v.byJoined.containsKey(joined)) continue;
                if (n == 1 && runTogether(v, joined) != null) continue;
                if (v.personal.containsKey(raw.toLowerCase(Locale.ROOT).replaceAll("[^a-z0-9' ]", "").trim())) continue;
                boolean common = false;
                for (int k = i; k < i + n; k++) if (COMMON.contains(letters(words[k]))) common = true;
                if (common) continue;
                String key = soundKey(joined);
                String best = null;
                int bestD = 99;
                for (Map.Entry<String, String> e : v.byJoined.entrySet()) {
                    String cj = e.getKey();
                    if (Math.abs(cj.length() - joined.length()) > 3) continue;
                    int d = distance(joined, cj);
                    int allowed = cj.length() >= 8 ? 3 : cj.length() >= 5 ? 2 : 1;
                    if (soundKey(cj).equals(key)) allowed++;
                    if (d <= allowed && d < bestD) { best = e.getValue(); bestD = d; }
                }
                if (best != null) all.add(new Guess(i, i + n, best, bestD));
            }
        }
        all.sort((a, b) -> a.distance != b.distance ? Integer.compare(a.distance, b.distance)
                : Integer.compare(b.end - b.start, a.end - a.start));
        for (Guess g : all) {
            boolean overlaps = false;
            for (Guess o : out) if (g.start < o.end && o.start < g.end) overlaps = true;
            if (!overlaps) out.add(g);
            if (out.size() >= max) break;
        }
        return out;
    }

    /** Function words: never a doubtful word. */
    private static final Set<String> SMALL = new HashSet<>(Arrays.asList(
            "the", "and", "for", "you", "are", "was", "not", "but", "that", "this", "with", "from", "have", "has", "had",
            "his", "her", "its", "our", "out", "off", "all", "any", "can", "did", "does", "how", "who", "why", "what",
            "when", "where", "which", "will", "would", "could", "should", "about", "there", "their", "them", "then",
            "than", "into", "over", "just", "some", "your", "mine", "one", "two", "yes", "yet", "too", "also", "been"));

    /** What the last second listen weighed (for the diagnostics line; no audio, words only). */
    public static volatile String lastNote = "";
    /** Other readings the recogniser gave for the last utterance: evidence for the model stage. */
    public static volatile List<String> lastAlternatives = new ArrayList<>();

    // Level 4 is Haley's own language model (lib/services/haley_repair.dart). These give it what
    // only this side knows: which words are unknown, which of the owner's names are near them,
    // and what else the recogniser heard in the same audio.

    /** Words of [said] that are neither request words nor names nor everyday small words. */
    static List<String> unknownWords(Vocabulary v, String said) {
        List<String> out = new ArrayList<>();
        String t = said == null ? "" : said.trim();
        if (t.isEmpty() || v.commands.isEmpty()) return out;
        java.util.regex.Matcher stop = CONTENT.matcher(t);
        String head = stop.find() ? t.substring(0, stop.end()) : t;
        for (String word : head.split(" +")) {
            String w = letters(word);
            if (w.length() < 2 || w.matches(".*[0-9].*") || v.commands.contains(w) || v.nameWords.contains(w)
                    || v.byJoined.containsKey(w) || COMMON.contains(w) || SMALL.contains(w)) continue;
            if (!out.contains(w)) out.add(w);
        }
        return out;
    }

    /** The owner's names that one of [words] may have been: loose on purpose, the model decides. */
    static List<String> namesNear(Vocabulary v, List<String> words) {
        List<String> out = new ArrayList<>();
        for (String w : words) {
            String key = soundKey(w);
            for (Map.Entry<String, String> e : v.byJoined.entrySet()) {
                if (out.size() >= 12) return out;
                String first = letters(e.getValue().split(" ")[0]);
                for (String c : new String[] {e.getKey(), first}) {
                    if (c.length() < 3 || Math.abs(c.length() - w.length()) > 3) continue;
                    if (distance(w, c) <= Math.max(2, c.length() / 3) || soundKey(c).equals(key)
                            || (w.length() >= 3 && c.startsWith(w.substring(0, 3)))) {
                        if (!out.contains(e.getValue())) out.add(e.getValue());
                        break;
                    }
                }
            }
        }
        return out;
    }

    public static List<String> unknownWords(Context c, String said) {
        try { return unknownWords(vocabulary(c), said); } catch (RuntimeException e) { return new ArrayList<>(); }
    }

    /** Everything the model stage needs for [said], in one call. */
    public static Map<String, Object> look(Context c, String said) {
        Map<String, Object> out = new HashMap<>();
        try {
            Vocabulary v = vocabulary(c);
            List<String> unknown = unknownWords(v, said);
            out.put("unknown", unknown);
            out.put("names", namesNear(v, unknown));
            Map<String, String> taught = new HashMap<>();
            for (Map.Entry<String, String> e : v.personal.entrySet()) if (taught.size() < 20) taught.put(e.getKey(), e.getValue());
            out.put("taught", taught);
            List<String> alternatives = new ArrayList<>();
            for (String a : lastAlternatives) if (!letters(a).equals(letters(said)) && alternatives.size() < 3) alternatives.add(a);
            out.put("alternatives", alternatives);
        } catch (RuntimeException e) {
            out.put("unknown", new ArrayList<String>());
        }
        return out;
    }

    /** Level 2 for the recogniser: [said] with any name or request word the audio itself supports put back. */
    public static String rescore(Context c, String said, float score, Decoder decoder) {
        try {
            Vocabulary v = vocabulary(c);
            StringBuilder note = new StringBuilder("names=").append(guesses(v, said, 2).size());
            final List<String> heardAlso = new ArrayList<>();
            final Decoder listening = hotword -> {
                Trial t = decoder.decode(hotword);
                if (t != null && !t.text.isEmpty() && !heardAlso.contains(t.text)) heardAlso.add(t.text);
                return t;
            };
            String fixed = rescore(v, said, score, listening);
            note.append(" unknown=").append(unknownWords(v, fixed));
            lastAlternatives = heardAlso;
            lastNote = note.toString();
            return fixed;
        } catch (RuntimeException e) {
            lastNote = "failed " + e.getClass().getSimpleName();
            return said;
        }
    }

    static String rescore(Vocabulary v, String said, float score, Decoder decoder) {
        List<Guess> guesses = guesses(v, said, 2);
        if (guesses.isEmpty() || decoder == null) return said;
        String[] words = said.trim().split("\s+");
        List<Guess> won = new ArrayList<>();
        for (Guess g : guesses) {
            String hotword = g.name.toUpperCase(Locale.ROOT).replaceAll("[^A-Z0-9' ]", " ").replace("'", "").trim();
            if (hotword.isEmpty()) continue;
            Trial t = decoder.decode(hotword + TRIAL_SCORE);
            if (t == null || !letters(t.text).contains(letters(g.name))) continue;
            boolean scored = !Float.isNaN(score) && !Float.isNaN(t.score);
            if (scored && t.score < score - MARGIN) continue;
            won.add(g);
        }
        if (won.isEmpty()) return said;
        List<String> out = new ArrayList<>();
        for (int i = 0; i < words.length; ) {
            Guess hit = null;
            for (Guess g : won) if (g.start == i) hit = g;
            if (hit == null) { out.add(words[i++]); continue; }
            String last = words[hit.end - 1];
            java.util.regex.Matcher tail = java.util.regex.Pattern.compile("[^A-Za-z0-9']+$").matcher(last);
            out.add(hit.name + (tail.find() ? tail.group() : ""));
            i = hit.end;
        }
        return String.join(" ", out);
    }
}
