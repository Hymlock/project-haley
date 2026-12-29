package com.local.haley.agent.reader;

import java.util.Locale;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * What the owner said about reading, the same for the app, the wake panel and headless turns:
 * "continue my book", "read The Hobbit to me", "pause", "go back a paragraph", "read faster",
 * "next chapter", "where am I". Controls count only while something is being read or was read
 * in the last few minutes; later the same words belong to other features again.
 */
public final class HaleyReaderCommands {
    private HaleyReaderCommands() {}

    public enum Kind {
        CONTINUE, OPEN, PAUSE, RESUME, STOP, BACK_PARAGRAPH, REPEAT, NEXT_PARAGRAPH,
        NEXT_CHAPTER, PREVIOUS_CHAPTER, FASTER, SLOWER, NORMAL_SPEED, WHERE, LIST, RESTART
    }

    /** An accidental wake or another person at the lock screen may quiet an
     * existing reader, but never start it or expose a title or bookmark. */
    public static boolean allowedWhileLocked(Kind kind) {
        return kind == Kind.PAUSE || kind == Kind.STOP;
    }

    static final String MISSING_BOOK = "I couldn't find that book. Check the book folder in Documents or share the file to Haley.";

    public static final class Command {
        public final Kind kind;
        public final String title; // OPEN, or CONTINUE with a named book
        private final boolean explicitBook;
        Command(Kind kind, String title) { this(kind, title, false); }
        Command(Kind kind, String title, boolean explicitBook) {
            this.kind = kind; this.title = title; this.explicitBook = explicitBook;
        }
        public String missingSourceReply() {
            return explicitBook || explicitFileName(title) ? MISSING_BOOK : null;
        }
    }

    private static final String FILE_SUFFIX = "(?:txt|md|markdown|text|html|htm|xhtml|rtf|docx|odt|epub|pdf)";

    static boolean explicitFileName(String name) {
        return name != null && name.matches("(?i).+\\." + FILE_SUFFIX);
    }

    static String clean(String said) {
        return (said == null ? "" : said).toLowerCase(Locale.ROOT)
                .replace('’', '\'')
                .replaceAll(" +dot +(" + FILE_SUFFIX + ")\\b", ".$1")
                .replaceAll("[?!,]+|\\.(?!" + FILE_SUFFIX + "\\b)", " ")
                .replaceFirst("^\\s*(?:(?:hey|ok|okay) )?(?:haley|hailey|hayley)\\s+", "")
                .replaceAll("\\s+", " ").trim()
                .replaceFirst("^(?:please |can you |could you |would you |will you )+", "")
                .replaceFirst(" please$", "").trim();
    }

    private static final String BOOK = "(?:book|story|novel|audiobook|reading)";
    private static final Pattern CONTINUE = Pattern.compile(
            "^(?:continue|resume|keep reading|carry on with|go on with|pick up|get back to|back to) (?:reading )?(?:my|the) " + BOOK + "$"
            + "|^(?:pick up|continue|carry on) (?:reading )?(?:from )?where (?:i|we) (?:left off|stopped)$"
            + "|^(?:read|play) (?:me )?my " + BOOK + "$|^(?:let's |lets )?(?:continue|keep) reading$"
            + "|^(?:continue|resume|keep reading|pick up|read) (?:reading )?(?:my |the )?(?:book )?(.+?) (?:where (?:i|we) (?:left off|stopped)|from where (?:i|we) (?:left off|stopped))$");
    private static final Pattern OPEN = Pattern.compile(
            "^(?:read|start reading|read me|play) (?:me )?(?:the )?(?:book|story|novel|ebook|e-book) (.+?)(?: (?:to me|out loud|aloud|for me))*$"
            + "|^(?:read|start reading) (?:me )?(.+?) (?:to me|out loud|aloud|for me)(?: (?:to me|out loud|aloud|for me))*$"
            + "|^read me (.+)$");
    /** Things "read ... to me" means that are not books: other features answer them. */
    private static final Pattern NOT_A_BOOK = Pattern.compile(
            "^(?:this|that|it|everything|the screen|my screen|this screen|what's on (?:the|my) screen"
            + "|(?:this|the|that) (?:whole |entire |full )?(?:page|article|web ?page|web ?site|site)|this email|this message"
            + "|(?:my |the )?(?:clipboard|what i copied|copied text)"
            + "|(?:the|this|my|that) (?:document|pdf|file|letter|report|page of the document|doc)"
            + "|pages? [0-9]{1,3}(?: (?:to|through) (?:page )?[0-9]{1,3})?(?: of (?:the|this) (?:document|pdf))?"
            + "|(?:(?:the|this) )?open document|document"
            + "|my (?:messages|texts|email|emails|mail|notifications|calendar|schedule|news)"
            + "|the (?:news|weather|time)|a (?:story|poem|joke)|something|.*\\bmessages?\\b.*|.*\\bnotifications?\\b.*|.*\\bemails?\\b.*)$");
    private static final Pattern RESUME_MY_BOOK = Pattern.compile(
            "^read my (?:book|story|novel|audiobook)(?: (?:out loud|aloud|to me))?$");

    private static final Pattern PAUSE = Pattern.compile("^(?:pause|hold) (?:the )?(?:reading|book|it)$|^pause(?: it)?$|^wait$|^hold on$|^stop for a (?:moment|second|minute)$");
    private static final Pattern RESUME = Pattern.compile("^(?:keep|continue|carry on|resume|go on|start) (?:reading|again)$|^go on$|^continue$|^resume$|^unpause$|^play$|^keep going$");
    private static final Pattern STOP = Pattern.compile("^(?:stop|end|quit|cancel|close) (?:the )?(?:reading|book)$|^stop reading(?: (?:that|it|this))?$|^that's enough(?: reading)?$|^stop$");
    private static final Pattern BACK_PARAGRAPH = Pattern.compile("^(?:go )?back (?:a|one) paragraph$|^(?:previous|last) paragraph$|^go back$|^back up$|^rewind$|^back a bit$");
    private static final Pattern REPEAT = Pattern.compile("^(?:read|say) (?:that|it) again$|^repeat(?: that| the last (?:part|bit|sentence))?$|^what did (?:it|you) say$");
    private static final Pattern NEXT_PARAGRAPH = Pattern.compile("^(?:skip|skip ahead|skip this(?: part| paragraph)?|next paragraph|next part|go forward|forward a paragraph|skip a paragraph|fast forward)$");
    private static final Pattern NEXT_CHAPTER = Pattern.compile("^(?:next chapter|skip (?:this |the )?chapter|skip to the next chapter|go to the next chapter)$");
    private static final Pattern PREVIOUS_CHAPTER = Pattern.compile("^(?:previous chapter|last chapter|go back a chapter|back a chapter|start (?:of )?(?:this|the) chapter(?: again)?)$");
    private static final Pattern FASTER = Pattern.compile("^(?:read |talk |speak |go )?(?:a (?:bit|little) )?faster$|^speed (?:it )?up$|^(?:read|talk) more quickly$");
    private static final Pattern SLOWER = Pattern.compile("^(?:read |talk |speak |go )?(?:a (?:bit|little) )?slower$|^slow (?:it )?down$|^(?:read|talk) more slowly$");
    private static final Pattern NORMAL = Pattern.compile("^(?:normal|regular|usual) speed$|^read at (?:normal|regular|the usual) speed$");
    private static final Pattern WHERE = Pattern.compile("^where (?:am i|are we|was i|were we)(?: in (?:the|my) " + BOOK + ")?$|^how much is left(?: in (?:the|my) " + BOOK + ")?$|^what chapter (?:am i|are we) (?:on|in)$");
    private static final Pattern LIST = Pattern.compile("^what (?:books|book) am i reading$|^(?:list )?my books$|^which books? (?:am i|was i) reading$");
    private static final Pattern RESTART = Pattern.compile("^start (?:the book )?over$|^(?:read )?from the (?:start|beginning|top)$|^start from the beginning$");

    /**
     * The command in [said], or null. [active] is true while a book is open (reading or paused)
     * or was read in the last few minutes; [hasBooks] when any bookmark exists.
     */
    public static Command parse(String said, boolean active, boolean hasBooks) {
        String t = clean(said);
        if (t.isEmpty()) return null;
        if (RESUME_MY_BOOK.matcher(t).matches()) return new Command(Kind.CONTINUE, null);
        // "Keep reading" with a book open goes on with that book.
        if (active && RESUME.matcher(t).matches()) return new Command(Kind.RESUME, null);
        Matcher m = CONTINUE.matcher(t);
        if (m.matches()) return new Command(Kind.CONTINUE, m.group(1));
        if (LIST.matcher(t).matches()) return new Command(Kind.LIST, null);
        if (hasBooks && WHERE.matcher(t).matches() && t.matches(".*\\b" + BOOK + "\\b.*")) return new Command(Kind.WHERE, null);
        m = OPEN.matcher(t);
        if (m.matches()) {
            String title = m.group(1) != null ? m.group(1) : m.group(2) != null ? m.group(2) : m.group(3);
            title = title == null ? "" : title.trim();
            if (!title.isEmpty() && !NOT_A_BOOK.matcher(title).matches()) return new Command(Kind.OPEN, title, m.group(1) != null);
        }
        if (!active) return null;
        if (STOP.matcher(t).matches()) return new Command(Kind.STOP, null);
        if (PAUSE.matcher(t).matches()) return new Command(Kind.PAUSE, null);
        if (RESUME.matcher(t).matches()) return new Command(Kind.RESUME, null);
        if (NEXT_CHAPTER.matcher(t).matches()) return new Command(Kind.NEXT_CHAPTER, null);
        if (PREVIOUS_CHAPTER.matcher(t).matches()) return new Command(Kind.PREVIOUS_CHAPTER, null);
        if (BACK_PARAGRAPH.matcher(t).matches()) return new Command(Kind.BACK_PARAGRAPH, null);
        if (REPEAT.matcher(t).matches()) return new Command(Kind.REPEAT, null);
        if (NEXT_PARAGRAPH.matcher(t).matches()) return new Command(Kind.NEXT_PARAGRAPH, null);
        if (FASTER.matcher(t).matches()) return new Command(Kind.FASTER, null);
        if (SLOWER.matcher(t).matches()) return new Command(Kind.SLOWER, null);
        if (NORMAL.matcher(t).matches()) return new Command(Kind.NORMAL_SPEED, null);
        if (WHERE.matcher(t).matches()) return new Command(Kind.WHERE, null);
        if (RESTART.matcher(t).matches()) return new Command(Kind.RESTART, null);
        return null;
    }
}
