import com.local.haley.agent.reader.HaleyReaderCommands;

public final class HaleyReaderSourceTest {
    public static void main(String[] args) {
        for (String source : new String[] {
                "read this screen to me", "read my PDF aloud", "read this report out loud",
                "read the open document to me", "read that doc for me", "read my clipboard",
                "read this whole page aloud", "read this web page to me", "read that full article aloud",
                "read page 3 aloud", "read pages 2 through 5 aloud", "read pages 1 to 3 of this PDF to me"
        }) {
            if (HaleyReaderCommands.parse(source, true, true) != null) {
                throw new AssertionError("The selected source was mistaken for a book: " + source);
            }
        }
        var named = HaleyReaderCommands.parse("read The Hobbit to me", true, true);
        var resume = HaleyReaderCommands.parse("read my book", true, true);
        var aloud = HaleyReaderCommands.parse("read my book aloud", true, true);
        var pause = HaleyReaderCommands.parse("pause reading", true, true);
        if (named == null || named.kind != HaleyReaderCommands.Kind.OPEN || !"the hobbit".equals(named.title)
                || resume == null || resume.kind != HaleyReaderCommands.Kind.CONTINUE
                || aloud == null || aloud.kind != HaleyReaderCommands.Kind.CONTINUE
                || pause == null || pause.kind != HaleyReaderCommands.Kind.PAUSE) {
            throw new AssertionError("Named books, bookmarks, and existing controls must still work");
        }
        var explicit = HaleyReaderCommands.parse("read the book Private Test", false, false);
        if (explicit == null || explicit.missingSourceReply() == null ||
                !explicit.missingSourceReply().contains("book folder in Documents") ||
                explicit.missingSourceReply().contains("Private Test") || named.missingSourceReply() != null) {
            throw new AssertionError("An explicit missing book needs local guidance; generic text may fall through");
        }
        for (var kind : HaleyReaderCommands.Kind.values()) {
            boolean quiet = kind == HaleyReaderCommands.Kind.PAUSE || kind == HaleyReaderCommands.Kind.STOP;
            if (HaleyReaderCommands.allowedWhileLocked(kind) != quiet) {
                throw new AssertionError("Locked reader action escaped the disclosure gate: " + kind);
            }
        }
        System.out.println("Reader source selection checks passed");
    }
}
