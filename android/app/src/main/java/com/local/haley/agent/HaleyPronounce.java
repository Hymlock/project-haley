package com.local.haley.agent;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.regex.Pattern;

/**
 * The sounds of every word in a reply, for the Kokoro voice.
 *
 * The voice library (sherpa-onnx 2.x) reads a word only when the voice's pronunciation list
 * has it, and skips the rest in silence: her own name, the owner's name, and most plain
 * plurals and -ed / -ing forms (the list leaves those to the reader). So a reply with any
 * word the list lacks is given to the voice as sounds, worked out here: the list first, then
 * the regular endings the way the voice's own reference reader does them, then abbreviations
 * letter by letter, two known words written as one, and at last letter-to-sound rules. A word
 * with letters is never dropped.
 */
final class HaleyPronounce {
    private HaleyPronounce() {}

    private static String loadedFrom;
    private static Map<String, String[]> loaded = Collections.emptyMap();

    /** Pronunciations the list lacks and rules get wrong. */
    private static final Map<String, String[]> OWN = new HashMap<>();
    static {
        OWN.put("haley", new String[] {"h", "ˈ", "A", "l", "i"});
    }

    /** The voice's pronunciation list: one "word sound sound ..." per line; the first entry of a word wins. */
    static synchronized Map<String, String[]> list(File file) throws IOException {
        String path = file.getPath();
        if (path.equals(loadedFrom)) return loaded;
        Map<String, String[]> out = new HashMap<>(300_000);
        try (BufferedReader in = new BufferedReader(new InputStreamReader(new FileInputStream(file), StandardCharsets.UTF_8), 1 << 16)) {
            for (String line; (line = in.readLine()) != null;) {
                if (line.isEmpty() || line.charAt(0) == '#') continue;
                String[] parts = line.trim().split("\\s+");
                if (parts.length < 2) continue;
                String key = parts[0].toLowerCase(Locale.ROOT);
                if (!out.containsKey(key)) out.put(key, Arrays.copyOfRange(parts, 1, parts.length));
            }
        }
        loaded = out;
        loadedFrom = path;
        return out;
    }

    /**
     * [text] as the voice's sound tokens, or null when the list has every word as written
     * (the voice then reads the text itself, as before).
     */
    static String[][] tokens(File listFile, String text) throws IOException {
        if (text == null || text.isEmpty()) return null;
        return tokens(list(listFile), text, listFile.getName().contains("gb"));
    }

    static String[][] tokens(Map<String, String[]> d, String text, boolean british) {
        String t = text.replace('’', '\'').replace('‘', '\'').replace(":", ",").replace("…", "...")
                .replace("，", ",").replace("。", ".").replace("！", "!").replace("？", "?");
        List<String> out = new ArrayList<>();
        boolean missing = false;
        StringBuilder word = new StringBuilder();
        for (int i = 0; i <= t.length(); i++) {
            char c = i < t.length() ? t.charAt(i) : ' ';
            boolean space = c == ' ' || c == '\t' || c == '\n' || c == '\r';
            boolean mark = c == ',' || c == '.' || c == '!' || c == '?' || c == ';';
            if (!space && !mark) { word.append(c); continue; }
            if (word.length() > 0) {
                String w = word.toString();
                word.setLength(0);
                if (!known(d, w)) missing = true;
                String[] sounds = say(d, w, british);
                if (sounds.length > 0) out.addAll(Arrays.asList(sounds));
                else if (!out.isEmpty() && " ".equals(out.get(out.size() - 1))) out.remove(out.size() - 1);
            }
            if (mark) {
                // No space before a mark.
                if (!out.isEmpty() && " ".equals(out.get(out.size() - 1))) out.remove(out.size() - 1);
                if (!out.isEmpty()) out.add(String.valueOf(c));
            } else if (i < t.length() && !out.isEmpty() && !" ".equals(out.get(out.size() - 1))) {
                // The voice takes about 500 sounds at a time and cuts only at marks: a very
                // long run of words with no mark gets a light pause.
                int run = 0;
                for (int k = out.size() - 1; k >= 0 && !isMark(out.get(k)); k--) run++;
                if (run > 300 && !isMark(out.get(out.size() - 1))) out.add(",");
                out.add(" ");
            }
        }
        while (!out.isEmpty() && " ".equals(out.get(out.size() - 1))) out.remove(out.size() - 1);
        if (!missing || out.isEmpty()) return null;
        return new String[][] {out.toArray(new String[0])};
    }

    private static boolean isMark(String s) {
        return s.length() == 1 && ",.!?;".indexOf(s.charAt(0)) >= 0;
    }

    /** True when the voice library itself would read [word]: in the list, or every part between hyphens is. */
    static boolean known(Map<String, String[]> d, String word) {
        String key = word.toLowerCase(Locale.ROOT);
        if (d.containsKey(key)) return true;
        boolean letters = false;
        for (int i = 0; i < key.length(); i++) if (Character.isLetterOrDigit(key.charAt(i))) { letters = true; break; }
        if (!letters) return true; // a bare dash or bracket: nothing to say either way
        if (key.indexOf('-') < 0) return false;
        for (String part : key.split("-")) if (!part.isEmpty() && !d.containsKey(part)) return false;
        return true;
    }

    private static final String EDGE = "'\"()[]{}<>*_`~^|/#@&=+%$\\-";
    private static final Pattern PARTS = Pattern.compile("[^A-Za-z0-9']+|(?<=[a-z])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])|(?<=[A-Za-z])(?=[0-9])|(?<=[0-9])(?=[A-Za-z])");
    private static final String[] DIGITS = {"zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"};
    private static final String VOWELS = "aeiouy";

    /** The sounds of one written word; empty only when it has no letter or digit. */
    static String[] say(Map<String, String[]> d, String word, boolean british) {
        List<String> out = new ArrayList<>();
        say(d, word, british, out, 0);
        return out.toArray(new String[0]);
    }

    private static void say(Map<String, String[]> d, String word, boolean british, List<String> out, int depth) {
        int a = 0, b = word.length();
        while (a < b && EDGE.indexOf(word.charAt(a)) >= 0) a++;
        while (b > a && EDGE.indexOf(word.charAt(b - 1)) >= 0) b--;
        String raw = word.substring(a, b);
        if (raw.isEmpty()) return;
        String low = raw.toLowerCase(Locale.ROOT);
        String[] have = OWN.get(low);
        if (have == null) have = d.get(low);
        if (have == null) have = derive(d, low, british);
        if (have != null) { out.addAll(Arrays.asList(have)); return; }
        if (low.endsWith("'s") && low.length() > 2 && depth < 4) {
            List<String> base = new ArrayList<>();
            say(d, raw.substring(0, raw.length() - 2), british, base, depth + 1);
            if (!base.isEmpty()) { out.addAll(Arrays.asList(plural(base.toArray(new String[0]), british))); return; }
        }
        String[] parts = PARTS.split(raw);
        int real = 0;
        for (String p : parts) if (!p.isEmpty()) real++;
        if (real > 1 && depth < 4) {
            for (String p : parts) if (!p.isEmpty()) say(d, p, british, out, depth + 1);
            return;
        }
        if (low.chars().allMatch(Character::isDigit)) {
            for (int i = 0; i < low.length(); i++) {
                String[] digit = d.get(DIGITS[low.charAt(i) - '0']);
                if (digit != null) out.addAll(Arrays.asList(digit));
            }
            return;
        }
        String letters = low.replaceAll("[^a-z]", "");
        if (letters.isEmpty()) return;
        boolean vowel = false;
        for (int i = 0; i < letters.length(); i++) if (VOWELS.indexOf(letters.charAt(i)) >= 0) { vowel = true; break; }
        boolean capitals = raw.equals(raw.toUpperCase(Locale.ROOT)) && !raw.equals(low);
        if ((capitals && letters.length() <= 6) || !vowel || letters.length() == 1) {
            for (int i = 0; i < letters.length(); i++) {
                String[] letter = d.get(String.valueOf(letters.charAt(i)));
                if (letter != null) out.addAll(Arrays.asList(letter));
            }
            if (!out.isEmpty()) return;
        }
        String[] two = compound(d, letters, british);
        out.addAll(Arrays.asList(two != null ? two : lettersToSound(letters, british)));
    }

    private static String[] join(String[] a, String... b) {
        String[] out = Arrays.copyOf(a, a.length + b.length);
        System.arraycopy(b, 0, out, a.length, b.length);
        return out;
    }

    private static String[] plural(String[] stem, boolean british) {
        String last = stem[stem.length - 1];
        if ("ptkfθ".contains(last)) return join(stem, "s");
        if ("szʃʒʧʤ".contains(last)) return join(stem, british ? "ɪ" : "ᵻ", "z");
        return join(stem, "z");
    }

    private static String[] past(String[] stem, boolean british) {
        String last = stem[stem.length - 1];
        if ("pkfθʃsʧ".contains(last)) return join(stem, "t");
        if ("t".equals(last) || "d".equals(last)) return join(stem, british ? "ɪ" : "ᵻ", "d");
        return join(stem, "d");
    }

    private static final Pattern DOUBLED_ED = Pattern.compile(".*([bcdgklmnprstvxz])\\1ed$");
    private static final Pattern DOUBLED_ING = Pattern.compile(".*(?:([bcdgklmnprstvxz])\\1ing|cking)$");

    /** The regular endings (-s, -'s, -ed, -ing) of a word the list has, as the voice's reference reader forms them. */
    static String[] derive(Map<String, String[]> d, String w, boolean british) {
        int n = w.length();
        String[] s;
        if (w.endsWith("'s") && (s = d.get(w.substring(0, n - 2))) != null) return plural(s, british);
        if (w.endsWith("s'") && (s = d.get(w.substring(0, n - 1))) != null) return s;
        if (n > 2 && w.endsWith("s")) {
            if (!w.endsWith("ss") && (s = d.get(w.substring(0, n - 1))) != null) return plural(s, british);
            if (n > 4 && w.endsWith("es") && !w.endsWith("ies") && (s = d.get(w.substring(0, n - 2))) != null) return plural(s, british);
            if (n > 4 && w.endsWith("ies") && (s = d.get(w.substring(0, n - 3) + "y")) != null) return plural(s, british);
        }
        if (n > 2 && w.endsWith("d")) {
            if (!w.endsWith("dd") && (s = d.get(w.substring(0, n - 1))) != null) return past(s, british);
            if (n > 4 && w.endsWith("ed") && !w.endsWith("eed") && (s = d.get(w.substring(0, n - 2))) != null) return past(s, british);
            if (n > 5 && DOUBLED_ED.matcher(w).matches() && (s = d.get(w.substring(0, n - 3))) != null) return past(s, british);
            if (n > 4 && w.endsWith("ied") && (s = d.get(w.substring(0, n - 3) + "y")) != null) return past(s, british);
        }
        if (n > 4 && w.endsWith("ing")) {
            if ((s = d.get(w.substring(0, n - 3))) != null) return join(s, "ɪ", "ŋ");
            if ((s = d.get(w.substring(0, n - 3) + "e")) != null) return join(s, "ɪ", "ŋ");
            if (DOUBLED_ING.matcher(w).matches() && (s = d.get(w.substring(0, n - 4))) != null) return join(s, "ɪ", "ŋ");
        }
        return null;
    }

    /** Two known words written as one ("backyard", "workflows"): the split with the longest short half. */
    private static String[] compound(Map<String, String[]> d, String w, boolean british) {
        String[] best = null;
        int bestScore = 0;
        for (int k = 3; k <= w.length() - 3; k++) {
            String a = w.substring(0, k), b = w.substring(k);
            String[] pa = d.get(a), pb = d.get(b);
            if (pa == null) pa = derive(d, a, british);
            if (pb == null) pb = derive(d, b, british);
            if (pa == null || pb == null) continue;
            int score = Math.min(a.length(), b.length());
            if (score > bestScore) { bestScore = score; best = join(pa, pb); }
        }
        return best;
    }

    private static final String[][] GROUPS = {
        {"tion", "ʃ ə n"}, {"sion", "ʒ ə n"}, {"eigh", "A"}, {"ough", "#O"}, {"augh", "ɔ ː"}, {"igh", "I"}, {"tch", "ʧ"},
        {"sch", "s k"}, {"dge", "ʤ"}, {"ch", "ʧ"}, {"sh", "ʃ"}, {"th", "θ"}, {"ph", "f"}, {"wh", "w"}, {"ck", "k"}, {"ng", "ŋ"},
        {"qu", "k w"}, {"gh", ""}, {"ee", "i ː"}, {"ea", "i ː"}, {"oo", "u ː"}, {"ou", "W"}, {"oi", "Y"}, {"oy", "Y"},
        {"ai", "A"}, {"ay", "A"}, {"au", "ɔ ː"}, {"aw", "ɔ ː"}, {"oa", "#O"}, {"ue", "u ː"}, {"ew", "j u ː"},
        {"ar", "#AR"}, {"er", "#ER"}, {"ir", "#ER"}, {"ur", "#ER"}, {"or", "#OR"},
    };
    private static final String SIMPLE = "bdfhjklmnprstvwzgq";
    private static final String[] SIMPLE_SOUND = {"b", "d", "f", "h", "ʤ", "k", "l", "m", "n", "p", "ɹ", "s", "t", "v", "w", "z", "ɡ", "k"};
    private static final List<String> OPEN_ENDS = Arrays.asList("ey", "y", "ie", "o", "a", "er", "en", "on", "an");
    private static final String VOWEL_SOUNDS = "AIOQWYaeiouæɑɒɔəɛɜɪʊʌɚ";

    private static void add(List<String> out, String sounds, boolean british) {
        switch (sounds) {
            case "": return;
            case "#O": out.add(british ? "Q" : "O"); return;
            case "#AR": out.add("ɑ"); out.add(british ? "ː" : "ɹ"); return;
            case "#ER": out.add("ɜ"); out.add(british ? "ː" : "ɹ"); return;
            case "#OR": out.add("ɔ"); out.add(british ? "ː" : "ɹ"); return;
            default: out.addAll(Arrays.asList(sounds.split(" ")));
        }
    }

    private static boolean vowelBefore(String w, int end) {
        for (int i = 0; i < end; i++) if (VOWELS.indexOf(w.charAt(i)) >= 0) return true;
        return false;
    }

    private static String longSound(char c) {
        switch (c) { case 'a': return "A"; case 'e': return "i ː"; case 'i': case 'y': return "I"; case 'o': return "#O"; default: return "u ː"; }
    }

    private static String shortSound(char c, boolean british) {
        switch (c) {
            case 'a': return british ? "a" : "æ";
            case 'e': return "ɛ";
            case 'o': return british ? "ɒ" : "ɑ";
            case 'u': return "ʌ";
            default: return "ɪ";
        }
    }

    /** Letter-to-sound rules for a word nothing else knows (a name, a made-up word). Rough, but never silent. */
    static String[] lettersToSound(String w, boolean british) {
        List<String> out = new ArrayList<>();
        int n = w.length(), i = 0;
        while (i < n) {
            char c = w.charAt(i);
            String rest = w.substring(i);
            if (i == 0 && rest.startsWith("kn")) { out.add("n"); i += 2; continue; }
            if (i == 0 && rest.startsWith("wr")) { out.add("ɹ"); i += 2; continue; }
            if (rest.equals("e") && n > 2 && vowelBefore(w, n - 1)) break; // silent final e
            if ((rest.equals("ey") || rest.equals("ie") || rest.equals("y")) && i > 0 && vowelBefore(w, i)) { out.add("i"); break; }
            if (rest.equals("er") && i > 0 && vowelBefore(w, i)) { out.add(british ? "ə" : "ɚ"); break; }
            if (rest.equals("ow")) { add(out, "#O", british); break; }
            if (rest.equals("es") && i > 0 && (w.charAt(i - 1) == 'c' || w.charAt(i - 1) == 'g')) { out.add("ɪ"); out.add("z"); break; }
            String[] hit = null;
            for (String[] g : GROUPS) {
                if (!rest.startsWith(g[0])) continue;
                // r-vowels only before a consonant or the end ("very" is not "v-er-y")
                if (g[1].startsWith("#") && g[0].endsWith("r") && i + 2 < n && VOWELS.indexOf(w.charAt(i + 2)) >= 0) continue;
                hit = g;
                break;
            }
            if (hit != null) { add(out, hit[1], british); i += hit[0].length(); continue; }
            if (VOWELS.indexOf(c) >= 0) {
                if (c == 'y' && i == 0) { out.add("j"); i++; continue; }
                boolean oneConsonant = i + 1 < n && VOWELS.indexOf(w.charAt(i + 1)) < 0;
                if (i + 2 == n - 1 && oneConsonant && w.charAt(i + 2) == 'e') { add(out, longSound(c), british); i++; continue; }
                if (i + 2 < n && oneConsonant && OPEN_ENDS.contains(w.substring(i + 2)) && !vowelBefore(w, i)) {
                    add(out, longSound(c), british); i++; continue;
                }
                if (c == 'a' && i == n - 1 && i > 0) { out.add("ə"); i++; continue; }
                if (c == 'o' && i == n - 1) { add(out, "#O", british); i++; continue; }
                if (c == 'i' && i == n - 1) { out.add("i"); i++; continue; }
                add(out, shortSound(c, british), british);
                i++;
                continue;
            }
            if (c == 'c') { out.add(i + 1 < n && "eiy".indexOf(w.charAt(i + 1)) >= 0 ? "s" : "k"); i++; }
            else if (c == 'g' && i + 2 == n && w.charAt(i + 1) == 'e') { out.add("ʤ"); i++; }
            else if (c == 'x') { if (i == 0) out.add("z"); else { out.add("k"); out.add("s"); } i++; }
            else if (SIMPLE.indexOf(c) >= 0) { out.add(SIMPLE_SOUND[SIMPLE.indexOf(c)]); i++; }
            else i++;
            if (i < n && w.charAt(i) == c && VOWELS.indexOf(c) < 0) i++; // a doubled consonant is said once
        }
        for (int k = 0; k < out.size(); k++) {
            if (VOWEL_SOUNDS.contains(out.get(k))) { out.add(k, "ˈ"); break; }
        }
        return out.toArray(new String[0]);
    }
}
