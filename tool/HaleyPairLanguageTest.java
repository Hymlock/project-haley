package com.local.haley.agent;

/** Interpreter turn-taking: the words decide between the two chosen languages only on clear evidence. Run on the PC. */
public final class HaleyPairLanguageTest {
    static int checks;

    static void is(String text, String heard, String one, String two, String want) {
        String got = HaleyPairLanguage.settle(text, heard, one, two);
        if (!want.equals(got)) throw new AssertionError(heard + "/" + one + "-" + two + " '" + text + "' -> " + got + ", want " + want);
        checks++;
    }

    public static void main(String[] args) {
        // Whisper named English for Spanish words (RedMagic, Dec 17): the words win.
        is("Muchas gracias, que tengas un buen día.", "en", "en", "es", "es");
        is("¿Dónde está la estación de tren?", "en", "es", "en", "es");
        is("Sí, claro, por favor.", "en", "en", "es", "es");
        is("Sí.", "en", "en", "es", "en"); // one common word only: unclear, keep the label
        // Review sweep, Dec 19: everyday short turns.
        is("Gracias.", "en", "en", "es", "es");
        is("Buenos días.", "en", "en", "es", "es");
        is("¿Cuánto cuesta?", "en", "en", "es", "es");
        is("¿Habla inglés?", "en", "en", "es", "es");
        is("Lo siento.", "en", "en", "es", "es");
        is("Gracias Maria for coming.", "en", "en", "es", "en");
        is("Café please.", "en", "en", "es", "en");
        is("I love jalapeños.", "en", "en", "es", "en");
        is("Hello.", "es", "en", "es", "es"); // short and not in the list: the label stays
        // Right labels stay.
        is("Where is the nearest train station?", "en", "en", "es", "en");
        is("Muchas gracias", "es", "en", "es", "es");
        is("Thank you, where is the station?", "es", "en", "es", "en");
        // Short, shared or name-only turns stay as heard.
        is("Okay.", "en", "en", "es", "en");
        is("María", "en", "en", "es", "en");
        is("Taxi, hotel.", "es", "en", "es", "es");
        // Code-switching: words of both sides means unclear.
        is("Where is la estación de tren por favor", "en", "en", "es", "en");
        // A third language label is never pulled into the pair here.
        is("Muchas gracias", "fr", "en", "es", "fr");
        // Scripts decide by themselves.
        is("Где находится вокзал?", "en", "en", "ru", "ru");
        is("駅はどこですか", "zh", "zh", "ja", "ja");
        is("火车站在哪里", "ja", "zh", "ja", "ja"); // Han without kana does not prove Chinese over Japanese... label kept
        is("Where is the station?", "ru", "en", "ru", "en");
        is("مرحبا كيف حالك", "en", "en", "ar", "ar");
        // Other Latin pairs.
        is("Où est la gare, s'il vous plaît? Merci.", "en", "en", "fr", "fr");
        is("Wo ist der Bahnhof, bitte?", "en", "de", "en", "de");
        is("Onde está a estação? Obrigado.", "es", "es", "pt", "es"); // shared Spanish words too: unclear, keep
        // Negatives: names, repeats, a third language, Japanese kanji.
        is("Meet El Paso La Paz", "en", "en", "es", "en");
        is("La la la", "en", "en", "es", "en");
        is("Houston, où est la gare de Lyon?", "en", "en", "es", "en");
        is("ou est la gare de Lyon", "en", "en", "es", "en");
        is("東京中央駅", "en", "en", "zh", "en");
        is("这是我的手机", "en", "en", "zh", "zh");
        is("Gracias. La cuenta, por favor.", "en", "en", "es", "es"); // sentence starts are not names
        // Second negatives.
        is("meet el paso la paz", "en", "en", "es", "en");
        is("不動産の会社", "en", "en", "zh", "en");
        is("Де найближча станція?", "en", "en", "ru", "en");
        is("Где ближайшая станция?", "en", "en", "uk", "en");
        is("Где ближайшая станция?", "en", "en", "ru", "ru");
        is("سلام، ایستگاه کجاست؟", "en", "en", "ar", "en"); // Persian letters are not Arabic
        is("Де найближча станція?", "en", "en", "uk", "uk");
        is("ایستگاه قطار کجاست؟", "en", "en", "fa", "fa");
        // Nonsense in, label out.
        is("", "en", "en", "es", "en");
        is("...", "es", "en", "es", "es");
        if (HaleyPairLanguage.settle(null, "en", "en", "es") != "en") throw new AssertionError("null text");
        if (!"en".equals(HaleyPairLanguage.settle("hola", "en", "en", "en"))) throw new AssertionError("same pair");
        checks += 2;
        System.out.println("HaleyPairLanguageTest passed, " + checks + " checks.");
    }
}
