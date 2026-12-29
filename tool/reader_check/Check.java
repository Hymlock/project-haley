package com.local.haley.agent.reader;

import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

/**
 * Host check for "read me a book": the production reader classes (text extraction for EPUB,
 * Word, RTF and wrapped PDF-style text; pieces, paragraphs and chapters; the read-ahead buffer;
 * paragraph and chapter steps; spoken commands; bookmark matching). Run with org.json and
 * android.jar on the class path (see tool/reader_check/README).
 */
public final class Check {
    static int fails = 0;
    static void expect(boolean ok, String what) {
        System.out.println((ok ? "ok   " : "FAIL ") + what);
        if (!ok) fails++;
    }

    static byte[] zip(String[][] files) throws Exception {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        try (ZipOutputStream z = new ZipOutputStream(out)) {
            for (String[] f : files) {
                z.putNextEntry(new ZipEntry(f[0]));
                z.write(f[1].getBytes(StandardCharsets.UTF_8));
                z.closeEntry();
            }
        }
        return out.toByteArray();
    }

    public static void main(String[] a) throws Exception {
        // EPUB: chapters in spine order (not file order), markup and entities removed.
        byte[] epub = zip(new String[][] {
                {"mimetype", "application/epub+zip"},
                {"META-INF/container.xml", "<container><rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>"},
                {"OEBPS/content.opf", "<package><manifest><item id=\"c2\" href=\"text/ch2.xhtml\" media-type=\"application/xhtml+xml\"/>"
                        + "<item id=\"c1\" href=\"text/ch1.xhtml\" media-type=\"application/xhtml+xml\"/></manifest>"
                        + "<spine><itemref idref=\"c1\"/><itemref idref=\"c2\"/></spine></package>"},
                {"OEBPS/text/ch2.xhtml", "<html><head><title>x</title></head><body><h1>Chapter Two</h1><p>The dragon slept.</p></body></html>"},
                {"OEBPS/text/ch1.xhtml", "<html><body><h1>Chapter One</h1><p>In a hole in the ground there lived a hobbit.</p><p>It was a comfortable hole &amp; warm.</p></body></html>"},
        });
        String book = HaleyBookText.fromBytes("epub", epub, HaleyBookText.MAX_CHARS);
        expect(book.indexOf("hobbit") < book.indexOf("dragon"), "EPUB follows the spine order");
        expect(book.contains("comfortable hole & warm") && !book.contains("<p>") && !book.contains("x\n"), "EPUB markup and head removed");
        List<HaleyBookText.Part> parts = HaleyBookText.parts(book);
        expect(parts.get(0).chapter == 0 && parts.get(parts.size() - 1).chapter == 1, "EPUB chapters kept: " + parts.size() + " pieces");

        // Word.
        byte[] docx = zip(new String[][] {{"word/document.xml",
                "<w:document><w:body><w:p><w:r><w:t>First paragraph.</w:t></w:r></w:p><w:p><w:r><w:t>Second one.</w:t></w:r></w:p></w:body></w:document>"}});
        List<HaleyBookText.Part> dp = HaleyBookText.parts(HaleyBookText.fromBytes("docx", docx, 1000));
        expect(dp.size() == 2 && dp.get(1).text.equals("Second one."), "Word paragraphs");

        // RTF.
        String rtf = HaleyBookText.fromBytes("rtf", "{\\rtf1\\ansi{\\fonttbl{\\f0 Arial;}}\\f0\\fs24 Hello there.\\par Next line.\\par}".getBytes(StandardCharsets.ISO_8859_1), 1000);
        expect(rtf.contains("Hello there.") && rtf.contains("Next line.") && !rtf.contains("Arial") && !rtf.contains("\\"), "RTF words only: " + rtf.trim().replace("\n", " | "));

        // Hard-wrapped text (PDF pages, plain text) joins back into paragraphs.
        String wrapped = "It was a bright cold day in April, and the clocks were\nstriking thirteen. Winston Smith, his chin nuzzled into\nhis breast, slipped quickly through the glass doors.\n"
                + "Short end.\nThe hallway smelt of boiled cabbage and old rag mats. At one\nend of it a coloured poster, too large for indoor dis-\nplay, had been tacked to the wall.";
        List<HaleyBookText.Part> wp = HaleyBookText.parts(wrapped);
        expect(wp.get(0).text.startsWith("It was a bright") && wp.get(0).text.contains("were striking thirteen"), "wrapped lines joined");
        expect(wp.stream().anyMatch(p -> p.text.contains("indoor display")), "hyphen across lines joined");
        expect(wp.get(wp.size() - 1).paragraph > wp.get(0).paragraph, "paragraph breaks found");

        // Long paragraphs are cut at sentence ends into pieces of a speakable size.
        StringBuilder longP = new StringBuilder();
        for (int i = 0; i < 40; i++) longP.append("This is sentence number ").append(i).append(" of a long paragraph. ");
        List<HaleyBookText.Part> lp = HaleyBookText.parts(longP.toString());
        boolean sized = true;
        for (HaleyBookText.Part p : lp) sized &= p.text.length() <= HaleyBookText.PART && p.text.endsWith(".") && p.paragraph == 0;
        expect(lp.size() > 3 && sized, "long paragraph cut at sentence ends (" + lp.size() + " pieces)");

        // Paragraph and chapter steps.
        List<HaleyBookText.Part> steps = HaleyBookText.parts("One a. One b.\n\nTwo.\n\nThree.\fFour.\n\nFive.");
        expect(HaleyReader.step(steps, 2, -1, false) == 1, "back a paragraph goes to the start of the previous one");
        expect(HaleyReader.step(steps, 1, +1, false) == 2, "next paragraph");
        expect(steps.get(HaleyReader.step(steps, 0, +1, true)).text.equals("Four."), "next chapter");
        expect(HaleyReader.step(steps, 4, -1, true) == 0, "back a chapter");
        expect(HaleyReader.clampSpeed(9f) == 1.6f && HaleyReader.clampSpeed(0.1f) == 0.7f, "speed stays between 0.7 and 1.6");

        // Read-ahead: the next pieces are made while one plays; a jump drops what no longer fits.
        List<Integer> made = Collections.synchronizedList(new ArrayList<>());
        ReadAhead ahead = new ReadAhead(20, 4, 1f, (i, s) -> { made.add(i); return new ReadAhead.Speech(i, s, new short[10], 16000); });
        Thread worker = new Thread(() -> { try { while (ahead.work()) { } } catch (InterruptedException ignored) { } });
        worker.start();
        ReadAhead.Speech first = ahead.take(0, 2000);
        Thread.sleep(200);
        expect(first != null && ahead.isReady(1) && ahead.isReady(2) && ahead.isReady(3) && !ahead.isReady(4), "three pieces ready ahead of the one playing");
        ahead.seek(1);
        Thread.sleep(200);
        expect(ahead.isReady(4) && !ahead.isReady(0), "moving on makes the next piece and drops the old one");
        ahead.seek(10);
        expect(ahead.take(10, 2000) != null && !ahead.isReady(2), "a jump drops pieces that no longer fit");
        ahead.speed(1.3f);
        ReadAhead.Speech faster = ahead.take(10, 2000);
        expect(faster != null && faster.speed == 1.3f, "a speed change remakes the pieces at the new speed");
        ahead.close();
        worker.join(2000);
        expect(!worker.isAlive(), "the voice worker ends when reading ends");

        ReadAhead failing = new ReadAhead(3, 2, 1f, (i, s) -> i == 0 ? null : new ReadAhead.Speech(i, s, new short[1], 16000));
        Thread w2 = new Thread(() -> { try { while (failing.work()) { } } catch (InterruptedException ignored) { } });
        w2.start();
        expect(failing.take(0, 2000) == null && failing.failedAt(0), "a piece the voice can't say is skipped, not waited on forever");
        failing.close();

        // Spoken commands.
        expect(kind("continue my book", false, true) == HaleyReaderCommands.Kind.CONTINUE, "continue my book");
        expect(kind("Hey Haley, pick up where I left off", false, true) == HaleyReaderCommands.Kind.CONTINUE, "pick up where I left off");
        HaleyReaderCommands.Command named = HaleyReaderCommands.parse("continue the hobbit where I left off", false, true);
        expect(named != null && named.kind == HaleyReaderCommands.Kind.CONTINUE && "hobbit".equals(named.title), "continue a named book");
        HaleyReaderCommands.Command open = HaleyReaderCommands.parse("read the hobbit to me", false, false);
        expect(open != null && open.kind == HaleyReaderCommands.Kind.OPEN && open.title.equals("the hobbit"), "read <title> to me");
        expect(HaleyReaderCommands.parse("read the book Dune", false, false).title.equals("dune"), "read the book <title>");
        expect(HaleyReaderCommands.parse("read this to me", false, false) == null, "read this to me is the screen, not a book");
        expect(HaleyReaderCommands.parse("read my messages to me", false, false) == null, "read my messages is not a book");
        expect(HaleyReaderCommands.parse("pause", false, true) == null, "pause belongs to music when no book is open");
        expect(kind("pause", true, true) == HaleyReaderCommands.Kind.PAUSE, "pause while reading");
        expect(kind("go back a paragraph", true, true) == HaleyReaderCommands.Kind.BACK_PARAGRAPH, "go back a paragraph");
        expect(kind("read a little faster", true, true) == HaleyReaderCommands.Kind.FASTER, "read a little faster");
        expect(kind("slow down", true, true) == HaleyReaderCommands.Kind.SLOWER, "slow down");
        expect(kind("next chapter", true, true) == HaleyReaderCommands.Kind.NEXT_CHAPTER, "next chapter");
        expect(kind("keep reading", true, true) == HaleyReaderCommands.Kind.RESUME, "keep reading");
        expect(kind("stop reading", true, true) == HaleyReaderCommands.Kind.STOP, "stop reading");
        expect(kind("where am I in my book", false, true) == HaleyReaderCommands.Kind.WHERE, "where am I in my book");
        expect(HaleyReaderCommands.parse("where am I", false, true) == null, "where am I alone is about location when no book is open");
        expect(kind("what books am I reading", false, true) == HaleyReaderCommands.Kind.LIST, "what books am I reading");

        // Bookmarks by title.
        List<HaleyBookmarks.Book> books = HaleyBookmarks.parse("[{\"k\":\"a\",\"t\":\"The Hobbit\",\"p\":40,\"n\":100,\"at\":2},"
                + "{\"k\":\"b\",\"t\":\"Dune Messiah\",\"p\":5,\"n\":50,\"at\":3}]");
        expect(books.get(0).title.equals("Dune Messiah"), "newest bookmark first");
        expect(HaleyBookmarks.named(books, "the hobbit").key.equals("a") && books.get(1).percent() == 40, "bookmark found by title, 40 percent");
        expect(HaleyBookmarks.named(books, "war and peace") == null, "no bookmark for another title");
        expect(HaleyBookText.title("the_hobbit-tolkien.epub").equals("the hobbit tolkien"), "title from a file name");
        expect(HaleyReader.speedWords(1.15f).equals("1.15 times normal speed") && HaleyReader.speedWords(1f).equals("normal speed"), "speed said in words");

        if (fails > 0) { System.out.println(fails + " FAILED"); System.exit(1); }
        System.out.println("ALL PASS");
    }

    static HaleyReaderCommands.Kind kind(String said, boolean active, boolean books) {
        HaleyReaderCommands.Command c = HaleyReaderCommands.parse(said, active, books);
        return c == null ? null : c.kind;
    }
}
