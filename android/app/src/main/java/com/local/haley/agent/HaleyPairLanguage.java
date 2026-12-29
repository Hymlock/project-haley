package com.local.haley.agent;

import java.util.Locale;
import java.util.Map;
import java.util.Set;

/**
 * Which of the interpreter's two languages a written turn is in, from the words themselves. Whisper
 * names a language for each turn, and on short real turns it named English for Spanish 9 times out
 * of 9 (RedMagic, Dec 17), while the words it wrote were the speaker's. This reads the words: the
 * other language of the pair wins only on clear evidence (its own script, or several of its common
 * words and none of the named one's); anything unclear keeps Whisper's label. Never guesses from
 * whose turn it was. Pure Java, tried on the PC (tool/HaleyPairLanguageTest.java).
 */
public final class HaleyPairLanguage {
    private HaleyPairLanguage() {}

    private enum Script { LATIN, CYRILLIC, ARABIC, DEVANAGARI, BENGALI, TAMIL, THAI, GREEK, HEBREW, HANGUL, KANA, HAN, OTHER }

    /** The interpreter's languages (PolyglotDiplomatService.supportedLanguages) and their script. */
    private static final Map<String, Script> SCRIPT = Map.ofEntries(
            Map.entry("ru", Script.CYRILLIC), Map.entry("uk", Script.CYRILLIC),
            Map.entry("ar", Script.ARABIC), Map.entry("ur", Script.ARABIC), Map.entry("fa", Script.ARABIC),
            Map.entry("hi", Script.DEVANAGARI), Map.entry("bn", Script.BENGALI), Map.entry("ta", Script.TAMIL),
            Map.entry("th", Script.THAI), Map.entry("el", Script.GREEK), Map.entry("he", Script.HEBREW),
            Map.entry("ko", Script.HANGUL), Map.entry("ja", Script.KANA), Map.entry("zh", Script.HAN));

    /** Letters that mark a sibling language of the same script, so they rule [lang] out. */
    private static final Map<String, String> NOT_LETTERS = Map.of(
            "ru", "іїєґў", // Ukrainian (and Belarusian)
            "uk", "ыэъё",
            "ar", "پچژگکیےٹڈڑںھ", // Persian and Urdu
            "fa", "ےٹڈڑںھ", // Urdu
            "ur", "ژ");

    /** Letters a language's sentences nearly always have and its script siblings lack. */
    private static final Map<String, String> OWN_LETTERS = Map.of(
            "uk", "іїєґ",
            "fa", "پچژگکی",
            "ur", "ےٹڈڑںھ");

    /** Chinese grammar characters that Japanese sentences rarely use. */
    private static final String CHINESE = "的是了吗呢这那哪们么个不没很";

    /** Short everyday words that are common in one language and rare in the others it is paired with. */
    private static final Map<String, Set<String>> WORDS = Map.ofEntries(
            Map.entry("en", Set.of("the", "is", "are", "and", "you", "what", "where", "how", "this", "that", "with", "have", "please", "thank", "thanks", "yes", "it", "my", "your", "of", "to", "do", "i'm", "can", "want")),
            Map.entry("es", Set.of("el", "la", "los", "las", "es", "está", "están", "que", "qué", "de", "y", "en", "por", "para", "con", "un", "una", "dónde", "cómo", "gracias", "sí", "hola", "muy", "bien", "yo", "tú", "usted", "quiero", "tengo", "puedo", "mi", "su", "pero", "más",
                    "buenos", "buenas", "días", "noches", "tardes", "lo", "siento", "entiendo", "cuánto", "cuesta", "habla", "perdón", "baño")),
            Map.entry("fr", Set.of("le", "la", "les", "est", "et", "je", "tu", "vous", "nous", "que", "qui", "de", "des", "du", "un", "une", "où", "comment", "merci", "oui", "bonjour", "c'est", "pas", "avec", "pour", "très")),
            Map.entry("de", Set.of("der", "die", "das", "ist", "und", "ich", "du", "sie", "wir", "nicht", "ein", "eine", "wo", "wie", "danke", "ja", "mit", "für", "bitte", "auch", "gut", "zu", "es")),
            Map.entry("pt", Set.of("o", "os", "as", "é", "está", "que", "de", "do", "da", "e", "em", "um", "uma", "onde", "como", "obrigado", "obrigada", "sim", "não", "você", "eu", "muito", "bem", "para", "com")),
            Map.entry("it", Set.of("il", "lo", "gli", "è", "sono", "che", "di", "del", "della", "e", "un", "una", "dove", "come", "grazie", "sì", "non", "io", "tu", "lei", "molto", "bene", "per", "con", "ciao")),
            Map.entry("nl", Set.of("de", "het", "een", "is", "en", "ik", "jij", "je", "u", "wij", "niet", "waar", "hoe", "dank", "bedankt", "ja", "met", "voor", "van", "dat", "goed")),
            Map.entry("sv", Set.of("och", "är", "det", "jag", "du", "vi", "inte", "en", "ett", "var", "hur", "tack", "ja", "med", "för", "på", "att", "bra")),
            Map.entry("no", Set.of("og", "er", "det", "jeg", "du", "vi", "ikke", "en", "et", "hvor", "hvordan", "takk", "ja", "med", "for", "på", "å", "bra")),
            Map.entry("da", Set.of("og", "er", "det", "jeg", "du", "vi", "ikke", "en", "et", "hvor", "hvordan", "tak", "ja", "med", "for", "på", "at", "godt")),
            Map.entry("fi", Set.of("ja", "on", "ei", "minä", "sinä", "me", "se", "missä", "miten", "kiitos", "kyllä", "hyvä", "mitä", "olen", "onko")),
            Map.entry("pl", Set.of("i", "jest", "nie", "to", "ja", "ty", "my", "gdzie", "jak", "dziękuję", "tak", "z", "w", "na", "się", "proszę", "dobrze", "co")),
            Map.entry("cs", Set.of("a", "je", "není", "to", "já", "ty", "my", "kde", "jak", "děkuji", "ano", "s", "v", "na", "se", "prosím", "dobře", "co")),
            Map.entry("hu", Set.of("a", "az", "és", "van", "nem", "én", "te", "mi", "hol", "hogy", "hogyan", "köszönöm", "igen", "egy", "jó", "kérem")),
            Map.entry("ro", Set.of("și", "este", "nu", "eu", "tu", "noi", "unde", "cum", "mulțumesc", "da", "cu", "în", "pe", "un", "o", "bine", "vă", "rog")),
            Map.entry("tr", Set.of("ve", "bir", "bu", "ne", "nerede", "nasıl", "teşekkür", "evet", "hayır", "ben", "sen", "biz", "değil", "için", "çok", "iyi", "mı", "mi")),
            Map.entry("vi", Set.of("và", "là", "không", "tôi", "bạn", "chúng", "ở", "đâu", "thế", "nào", "cảm", "ơn", "vâng", "có", "của", "một", "rất", "tốt")),
            Map.entry("tl", Set.of("ang", "ng", "mga", "sa", "ako", "ikaw", "ka", "siya", "kami", "saan", "paano", "salamat", "oo", "hindi", "po", "ito", "na", "may")),
            Map.entry("id", Set.of("dan", "yang", "di", "ini", "itu", "saya", "anda", "kami", "mana", "bagaimana", "terima", "kasih", "ya", "tidak", "ada", "dengan", "untuk", "apa")),
            Map.entry("ms", Set.of("dan", "yang", "di", "ini", "itu", "saya", "awak", "anda", "kami", "mana", "bagaimana", "terima", "kasih", "ya", "tidak", "ada", "dengan", "untuk", "apa")),
            Map.entry("sw", Set.of("na", "ni", "wa", "ya", "kwa", "mimi", "wewe", "sisi", "wapi", "vipi", "asante", "ndiyo", "hapana", "habari", "nzuri", "sana", "hii")));

    /**
     * The label to use for [text], given Whisper's [heard] and the pair [one], [two]. Returns [heard]
     * unless the words are clearly the other language of the pair.
     */
    public static String settle(String text, String heard, String one, String two) {
        if (text == null || heard == null || one == null || two == null || one.equals(two)) return heard;
        if (!heard.equals(one) && !heard.equals(two)) return heard;
        String other = heard.equals(one) ? two : one;
        // Han alone can be either; only kana tells Japanese apart, so Chinese never overrules a Japanese label.
        if (other.equals("zh") && heard.equals("ja")) return heard;
        int theirs = score(text, other);
        if (theirs < 2 || score(text, heard) > 0) return heard;
        // Words shared with a third language (French "la", "est", "de") are not evidence for either.
        for (String third : WORDS.keySet()) {
            if (!third.equals(other) && !third.equals(heard) && score(text, third) >= theirs) return heard;
        }
        return other;
    }

    /** Evidence that [text] is in [lang]: 3 for its own script, else the count of its common words; 0 for none. */
    static int score(String text, String lang) {
        Script want = SCRIPT.getOrDefault(lang, Script.LATIN);
        int letters = 0, inScript = 0;
        for (int i = 0; i < text.length(); ) {
            int cp = text.codePointAt(i);
            i += Character.charCount(cp);
            if (!Character.isLetter(cp)) continue;
            letters++;
            Script s = scriptOf(cp);
            if (s == want || want == Script.KANA && s == Script.HAN) inScript++;
        }
        if (letters == 0) return 0;
        if (want == Script.KANA) {
            // Japanese is told from Chinese by its kana; Han alone is not enough.
            boolean kana = text.codePoints().anyMatch(cp -> scriptOf(cp) == Script.KANA);
            return kana && inScript * 2 > letters ? 3 : 0;
        }
        if (want == Script.HAN) {
            // Han alone is also Japanese kanji ("Tokyo Central Station"): Chinese needs its own grammar
            // words, and any kana means Japanese.
            boolean chinese = text.codePoints().anyMatch(cp -> CHINESE.indexOf(cp) >= 0)
                    && text.codePoints().noneMatch(cp -> scriptOf(cp) == Script.KANA);
            return chinese && inScript * 2 > letters ? 3 : 0;
        }
        if (want != Script.LATIN) {
            // Languages sharing a script: the other one's own letters rule this one out.
            String lower = text.toLowerCase(Locale.ROOT);
            String not = NOT_LETTERS.getOrDefault(lang, "");
            if (lower.codePoints().anyMatch(cp -> not.indexOf(cp) >= 0)) return 0;
            String own = OWN_LETTERS.getOrDefault(lang, "");
            if (!own.isEmpty() && lower.codePoints().noneMatch(cp -> own.indexOf(cp) >= 0)) return 0;
            return inScript * 2 > letters ? 3 : 0;
        }
        if (inScript * 2 <= letters) return 0;
        // Spanish alone opens a question or an exclamation with ¿ or ¡ (review sweep, Dec 19).
        if (lang.equals("es") && (text.indexOf('¿') >= 0 || text.indexOf('¡') >= 0)) return 3;
        Set<String> common = WORDS.get(lang);
        if (common == null) return 0;
        // Each word once ("la la la" is one), and capitalised words inside a sentence are names
        // ("El Paso", "La Paz"), not evidence.
        Set<String> seen = new java.util.HashSet<>();
        boolean longer = false;
        boolean start = true;
        for (String w : text.replace('\u2019', '\'').split("(?<=[.!?¿¡])|[^\\p{L}'.!?¿¡]+")) {
            String word = w.replaceAll("[.!?¿¡]", "");
            boolean ends = w.matches(".*[.!?]$") || w.matches("^[¿¡].*");
            if (word.isEmpty()) { if (ends) start = true; continue; }
            boolean name = !start && Character.isUpperCase(word.codePointAt(0));
            String lower = word.toLowerCase(Locale.ROOT);
            if (!name && common.contains(lower)) seen.add(lower);
            if (!name && common.contains(lower) && lower.length() >= 3) longer = true;
            start = w.matches(".*[.!?]$");
        }
        // Articles alone ("el", "la") also open names written small ("el paso", "la paz").
        int found = longer ? seen.size() : Math.min(seen.size(), 1);
        // A whole turn of one longer common word ("Gracias.") is as clear as two in a sentence;
        // a short one ("Sí.") stays unclear.
        if (found == 1 && words(text) == 1 && seen.iterator().next().length() >= 4) return 2;
        return found;
    }

    private static int words(String text) {
        int n = 0;
        for (String w : text.split("[^\\p{L}']+")) if (!w.isEmpty()) n++;
        return n;
    }

    private static Script scriptOf(int cp) {
        Character.UnicodeScript s;
        try { s = Character.UnicodeScript.of(cp); } catch (IllegalArgumentException e) { return Script.OTHER; }
        switch (s) {
            case LATIN: return Script.LATIN;
            case CYRILLIC: return Script.CYRILLIC;
            case ARABIC: return Script.ARABIC;
            case DEVANAGARI: return Script.DEVANAGARI;
            case BENGALI: return Script.BENGALI;
            case TAMIL: return Script.TAMIL;
            case THAI: return Script.THAI;
            case GREEK: return Script.GREEK;
            case HEBREW: return Script.HEBREW;
            case HANGUL: return Script.HANGUL;
            case HIRAGANA: case KATAKANA: return Script.KANA;
            case HAN: return Script.HAN;
            default: return Script.OTHER;
        }
    }
}
