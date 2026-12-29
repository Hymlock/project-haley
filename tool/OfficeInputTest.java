package dev.offlineoffice.office;

/** Host check of which front-end messages count as typing into the document (javac only). */
public final class OfficeInputTest {
    static void is(boolean got, boolean want, String what) { if (got != want) throw new AssertionError(what + ": got " + got); }
    public static void main(String[] a) {
        is(OfficeInput.types("textinput id=0 text=K"), true, "a typed letter");
        is(OfficeInput.types("textinput id=0 text="), false, "empty text");
        is(OfficeInput.types("removetextcontext id=0 before=1 after=0"), true, "a composed letter removed");
        is(OfficeInput.types("removetextcontext id=0 before=0 after=0"), false, "nothing removed");
        is(OfficeInput.types("key type=input char=8 key=1283"), true, "Backspace");
        is(OfficeInput.types("key type=input char=0 key=1286"), true, "Delete");
        is(OfficeInput.types("key type=up char=0 key=1283"), false, "a key coming up");
        is(OfficeInput.types("key type=input char=97 key=0"), true, "the page's own letter key");
        is(OfficeInput.types("key type=input char=32 key=1284"), true, "the page's space bar");
        is(OfficeInput.types("key type=input char=65 key=512"), true, "a letter with its key code");
        is(OfficeInput.types("key type=input char=13 key=1280"), false, "Enter alone");
        is(OfficeInput.types("key type=input char=9 key=1282"), false, "Tab");
        is(OfficeInput.types("key type=input char=27 key=1281"), false, "Escape");
        is(OfficeInput.types("key type=input char=0 key=1024"), false, "arrow down");
        is(OfficeInput.types("mouse type=buttondown x=1 y=2 count=1"), false, "a tap in a cell");
        is(OfficeInput.types("uno .uno:Bold"), false, "a command (the engine reports its own change)");
        System.out.println("OfficeInputTest OK");
    }
}
