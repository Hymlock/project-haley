package com.local.haley.agent;

import java.io.BufferedReader;
import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.text.Normalizer;
import java.util.HashSet;
import java.util.Locale;
import java.util.Set;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Sherpa 2 skips unknown words. Only retain the index for the loaded voice. */
final class HaleyPronunciation {
    private static final Pattern WORD = Pattern.compile("[\\p{L}\\p{M}\\p{Nd}]+");
    private static final Pattern FRENCH_ELISION =
            Pattern.compile("(?<![\\p{L}])(l|d|qu)['\u2019]([\\p{L}\\p{M}]+)");
    private static final Pattern UNHANDLED_ELISION =
            Pattern.compile("(?<![\\p{L}])(?:\\p{L}|qu)['\u2019]\\p{L}");
    private final Set<String> known = new HashSet<>();
    private final boolean french, elides;

    HaleyPronunciation(File list, String language) throws IOException {
        french = "fr".equals(language);
        elides = french || "it".equals(language);
        try (BufferedReader in = Files.newBufferedReader(list.toPath(), StandardCharsets.UTF_8)) {
            for (String line; (line = in.readLine()) != null; ) {
                int split = line.indexOf(' ');
                if (split > 0) known.add(line.substring(0, split));
            }
        }
        if (known.isEmpty()) throw new IOException("Empty pronunciation list");
    }

    // Unsupported writing systems and runaway expansions decline the entire sentence.
    String prepare(String text) {
        if (text == null || text.length() > 4096) return null;
        String line = Normalizer.normalize(text.toLowerCase(Locale.ROOT), Normalizer.Form.NFC);
        if (french) line = line.replaceAll("\\bs['’](ils?)\\b", "s$1");
        if (french) {
            Matcher elisions = FRENCH_ELISION.matcher(line);
            StringBuffer joined = new StringBuffer();
            while (elisions.find()) {
                String key = "haleyel" + elisions.group(1) + elisions.group(2);
                if (!known.contains(key)) return null;
                elisions.appendReplacement(joined, Matcher.quoteReplacement(key));
            }
            elisions.appendTail(joined);
            line = joined.toString();
        }
        // Unknown elided words use the phone voice for the whole sentence.
        if (elides && UNHANDLED_ELISION.matcher(line).find()) return null;
        line = line.replace('’', ' ').replace('\'', ' ').replace('-', ' ');
        Matcher words = WORD.matcher(line);
        StringBuilder out = new StringBuilder();
        int last = 0;
        while (words.find()) {
            out.append(line, last, words.start());
            String word = words.group();
            if (known.contains(word)) out.append(word);
            // A word missing from the list (a name, an everyday word the list lacks) is not spelled
            // out in the middle of a translation: the phone's voice says the whole sentence instead.
            else if (word.codePointCount(0, word.length()) > 1) return null;
            else {
                String letters = Normalizer.normalize(word, Normalizer.Form.NFD)
                    .replaceAll("\\p{M}+", "").replace("ß", "ss").replace("œ", "oe").replace("æ", "ae");
                if (letters.isEmpty() || letters.length() > 48) return null;
                for (int i = 0; i < letters.length(); i++) {
                    String letter = letters.substring(i, i + 1);
                    if (!known.contains(letter)) return null;
                    if (i > 0) out.append(' ');
                    out.append(letter);
                }
            }
            last = words.end();
            if (out.length() > 4096) return null;
        }
        return last == 0 ? null : out.append(line, last, line.length()).toString();
    }
}
