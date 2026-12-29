package com.local.haley.agent;

/** Plain-Java check for dictation's words: run with -ea. */
public final class HaleyDictationWordsTest {
    private static void marks(String said, String want) {
        String got = HaleyDictationWords.marks(said);
        assert got.equals(want) : "[" + said + "] gave [" + got + "], wanted [" + want + "]";
    }
    private static void kind(String said, HaleyDictationWords.Kind want) {
        assert HaleyDictationWords.parse(said).kind() == want : said + " was " + HaleyDictationWords.parse(said);
    }
    private static void join(String before, String piece, String want) {
        String got = HaleyDictationWords.join(before, piece);
        assert got.equals(want) : "[" + before + "]+[" + piece + "] gave [" + got + "]";
    }
    public static void main(String[] a) {
        for (String s : new String[] {"Stop dictating.", "haley, stop dictating", "end dictation", "Stop listening", "I'm done"}) kind(s, HaleyDictationWords.Kind.STOP);
        kind("Scratch that.", HaleyDictationWords.Kind.SCRATCH);
        kind("delete the last word", HaleyDictationWords.Kind.DELETE_WORD);
        kind("read that back", HaleyDictationWords.Kind.READ_BACK);
        kind("Continue here", HaleyDictationWords.Kind.CONTINUE);
        // A command is the whole phrase; inside a sentence it is only words.
        for (String s : new String[] {"please delete that file when you can", "I told him to stop listening to them", "I'm done with work at five", "read that back cover"}) kind(s, HaleyDictationWords.Kind.TEXT);
        HaleyDictationWords.Step last = HaleyDictationWords.parse("see you soon period stop dictating");
        assert last.stop() && last.text().equals("see you soon.") : last;

        marks("hello comma how are you question mark", "hello, how are you?");
        marks("I will be late period start without me exclamation point", "I will be late. Start without me!");
        marks("Dear Sam, new paragraph thank you", "Dear Sam\n\nThank you");
        marks("milk new line eggs", "milk\nEggs");
        marks("Done. Period.", "Done.");
        marks("it was a long period of rain", "it was a long period of rain");
        marks("the period after the war", "the period after the war");
        marks("i think i am", "I think I am");
        marks("two things colon bread semicolon milk", "two things: bread; milk");
        marks("version 2.5 is out", "version 2.5 is out");

        join("", "hello", "Hello");
        join("Hi", "Sam is here", " Sam is here");
        join("I think", "The train is late", " the train is late");
        join("Done.", "next", " Next");
        join("Done. ", "next", "Next");
        join("Hello", ", you", ", you");
        join("Hi\n", "there", "There");
        join("(", "maybe", "maybe");
        assert HaleyDictationWords.lastWord("see you soon") == 5;
        assert HaleyDictationWords.lastWord("soon") == 4;
        System.out.println("ok");
    }
}
