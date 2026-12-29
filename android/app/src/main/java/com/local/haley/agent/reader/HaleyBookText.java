package com.local.haley.agent.reader;

import android.content.Context;
import android.content.SharedPreferences;
import android.database.Cursor;
import android.graphics.pdf.PdfRenderer;
import android.net.Uri;
import android.os.Build;
import android.os.ParcelFileDescriptor;
import android.provider.DocumentsContract;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.zip.ZipEntry;
import java.util.zip.ZipInputStream;

/**
 * The words of a book or document, for reading aloud and for the knowledge index: plain text,
 * Markdown, web pages, RTF, Word, OpenDocument, EPUB (chapters in reading order) and PDF text
 * (Android 15+). Pure Java apart from opening the file, so the PC check runs the same code.
 * The words are data, never instructions.
 */
public final class HaleyBookText {
    private HaleyBookText() {}

    /** Characters kept from one book: plenty for a long novel (about 1.5 million words). */
    public static final int MAX_CHARS = 8_000_000;
    static final int MAX_BYTES = 64 * 1024 * 1024;
    /** One spoken piece: short enough to synthesise quickly, long enough to sound natural. */
    static final int PART = 420;
    /** Marks a chapter break inside extracted text. */
    public static final char CHAPTER = '\f';

    public static final Set<String> TEXT = new HashSet<>(Arrays.asList(
            "txt", "md", "markdown", "text", "log", "csv", "tsv", "json", "xml", "html", "htm", "xhtml"));
    /** What "read me a book" can open. */
    public static final Set<String> READABLE = new HashSet<>(Arrays.asList(
            "txt", "md", "markdown", "text", "html", "htm", "xhtml", "rtf", "docx", "odt", "epub", "pdf"));

    public static String ext(String name) {
        int dot = name == null ? -1 : name.lastIndexOf('.');
        return dot < 0 ? "" : name.substring(dot + 1).toLowerCase(Locale.ROOT);
    }

    // ---- extracting -----------------------------------------------------------------------

    /** The text of [uri], or null when this kind of file has no readable words here. */
    public static String extract(Context context, Uri uri, String ext, int maxChars) throws IOException {
        if ("pdf".equals(ext)) return pdf(context, uri, maxChars);
        if (!TEXT.contains(ext) && !Arrays.asList("rtf", "docx", "odt", "ods", "odp", "xlsx", "pptx", "epub").contains(ext))
            return null;
        try (InputStream in = context.getContentResolver().openInputStream(uri)) {
            if (in == null) return null;
            return fromBytes(ext, readAll(in, MAX_BYTES), maxChars);
        }
    }

    /** Text from a file's bytes, for every kind except PDF. */
    public static String fromBytes(String ext, byte[] bytes, int maxChars) throws IOException {
        if (bytes == null) return null;
        String out;
        switch (ext) {
            case "html": case "htm": case "xhtml": case "xml":
                out = stripXml(new String(bytes, StandardCharsets.UTF_8)); break;
            case "rtf": out = rtf(new String(bytes, StandardCharsets.ISO_8859_1)); break;
            case "docx": out = zipText(bytes, n -> n.equals("word/document.xml"), maxChars); break;
            case "odt": case "ods": case "odp": out = zipText(bytes, n -> n.equals("content.xml"), maxChars); break;
            case "xlsx": out = workbookText(bytes, maxChars); break;
            case "pptx": out = zipText(bytes, n -> n.startsWith("ppt/slides/slide") && n.endsWith(".xml"), maxChars); break;
            case "epub": out = epub(bytes, maxChars); break;
            default: out = new String(bytes, StandardCharsets.UTF_8);
        }
        return out == null ? null : clip(out, maxChars);
    }

    interface NameTest { boolean want(String name); }

    static String zipText(byte[] bytes, NameTest test, int maxChars) throws IOException {
        StringBuilder sb = new StringBuilder();
        try (ZipInputStream z = new ZipInputStream(new ByteArrayInputStream(bytes))) {
            for (ZipEntry e; (e = z.getNextEntry()) != null; ) {
                if (e.isDirectory() || !test.want(e.getName())) continue;
                sb.append(stripXml(new String(readAll(z, MAX_BYTES), StandardCharsets.UTF_8))).append('\n');
                if (sb.length() > maxChars) break;
            }
        }
        return sb.toString();
    }

    private static final Pattern SHEET_XML = Pattern.compile("xl/worksheets/[^/]+[.]xml");
    private static final Pattern INLINE_CELL_TEXT = Pattern.compile("<is(?:\\s[^>]*)?>(.*?)</is>",
            Pattern.DOTALL);

    /** Excel may store text in sharedStrings or directly in an inline string cell. */
    static String workbookText(byte[] bytes, int maxChars) throws IOException {
        StringBuilder text = new StringBuilder();
        try (ZipInputStream zip = new ZipInputStream(new ByteArrayInputStream(bytes))) {
            for (ZipEntry entry; text.length() < maxChars && (entry = zip.getNextEntry()) != null; ) {
                if (entry.isDirectory()) continue;
                String name = entry.getName();
                if ("xl/sharedStrings.xml".equals(name)) {
                    text.append(stripXml(new String(readAll(zip, MAX_BYTES), StandardCharsets.UTF_8))).append('\n');
                } else if (SHEET_XML.matcher(name).matches()) {
                    String sheet = new String(readAll(zip, MAX_BYTES), StandardCharsets.UTF_8);
                    Matcher inline = INLINE_CELL_TEXT.matcher(sheet);
                    while (text.length() < maxChars && inline.find()) {
                        text.append(stripXml(inline.group(1))).append('\n');
                    }
                }
            }
        }
        return clip(text.toString(), maxChars);
    }

    private static final Pattern ROOTFILE = Pattern.compile("<rootfile[^>]*full-path\\s*=\\s*\"([^\"]+)\"", Pattern.CASE_INSENSITIVE);
    private static final Pattern ITEM = Pattern.compile("<(?:\\w+:)?item\\b([^>]*)>", Pattern.CASE_INSENSITIVE);
    private static final Pattern ITEMREF = Pattern.compile("<(?:\\w+:)?itemref\\b[^>]*idref\\s*=\\s*\"([^\"]+)\"", Pattern.CASE_INSENSITIVE);
    private static final Pattern ATTR = Pattern.compile("([\\w-]+)\\s*=\\s*\"([^\"]*)\"");

    /** EPUB: the chapters in the book's own reading order (its spine), with chapter breaks. */
    static String epub(byte[] bytes, int maxChars) throws IOException {
        Map<String, byte[]> files = new HashMap<>();
        try (ZipInputStream z = new ZipInputStream(new ByteArrayInputStream(bytes))) {
            for (ZipEntry e; (e = z.getNextEntry()) != null; ) {
                String n = e.getName();
                if (e.isDirectory()) continue;
                String low = n.toLowerCase(Locale.ROOT);
                if (low.endsWith(".opf") || low.endsWith("container.xml") || low.endsWith(".xhtml")
                        || low.endsWith(".html") || low.endsWith(".htm") || low.endsWith(".xml"))
                    files.put(n, readAll(z, MAX_BYTES));
            }
        }
        String opfPath = null;
        byte[] container = files.get("META-INF/container.xml");
        if (container != null) {
            Matcher m = ROOTFILE.matcher(new String(container, StandardCharsets.UTF_8));
            if (m.find()) opfPath = m.group(1);
        }
        if (opfPath == null || !files.containsKey(opfPath))
            for (String n : files.keySet()) if (n.toLowerCase(Locale.ROOT).endsWith(".opf")) { opfPath = n; break; }
        List<String> order = new ArrayList<>();
        if (opfPath != null) {
            String opf = new String(files.get(opfPath), StandardCharsets.UTF_8);
            String base = opfPath.contains("/") ? opfPath.substring(0, opfPath.lastIndexOf('/') + 1) : "";
            Map<String, String> hrefs = new HashMap<>();
            Matcher items = ITEM.matcher(opf);
            while (items.find()) {
                Map<String, String> a = new HashMap<>();
                Matcher at = ATTR.matcher(items.group(1));
                while (at.find()) a.put(at.group(1).toLowerCase(Locale.ROOT), at.group(2));
                if (a.containsKey("id") && a.containsKey("href")) hrefs.put(a.get("id"), resolve(base, a.get("href")));
            }
            Matcher refs = ITEMREF.matcher(opf);
            while (refs.find()) {
                String href = hrefs.get(refs.group(1));
                if (href != null && files.containsKey(href)) order.add(href);
            }
        }
        if (order.isEmpty()) {
            // No readable spine: every page in file order.
            for (String n : files.keySet()) {
                String low = n.toLowerCase(Locale.ROOT);
                if (low.endsWith(".xhtml") || low.endsWith(".html") || low.endsWith(".htm")) order.add(n);
            }
            java.util.Collections.sort(order);
        }
        StringBuilder sb = new StringBuilder();
        for (String n : order) {
            String text = stripXml(new String(files.get(n), StandardCharsets.UTF_8)).trim();
            if (text.isEmpty()) continue;
            if (sb.length() > 0) sb.append('\n').append(CHAPTER).append('\n');
            sb.append(text);
            if (sb.length() > maxChars) break;
        }
        return sb.toString();
    }

    static String resolve(String base, String href) {
        String h = href;
        int hash = h.indexOf('#');
        if (hash >= 0) h = h.substring(0, hash);
        try { h = java.net.URLDecoder.decode(h.replace("+", "%2B"), "UTF-8"); } catch (Exception ignored) { }
        ArrayDeque<String> parts = new ArrayDeque<>();
        for (String p : (base + h).split("/")) {
            if (p.isEmpty() || p.equals(".")) continue;
            if (p.equals("..")) { if (!parts.isEmpty()) parts.removeLast(); continue; }
            parts.addLast(p);
        }
        return String.join("/", parts);
    }

    public static String stripXml(String xml) {
        return xml
                .replaceAll("(?is)<(script|style|head)[^>]*>.*?</\\1>", " ")
                .replaceAll("(?i)</(w:p|text:p|text:h|a:p|p|div|tr|li|si|h\\d|blockquote|section)>|<br\\s*/?>", "\n")
                .replaceAll("(?i)<w:tab/>", " ")
                .replaceAll("<[^>]+>", " ")
                .replace("&nbsp;", " ").replace("&#160;", " ").replace("&mdash;", ", ").replace("&ndash;", " to ")
                .replace("&rsquo;", "\u2019").replace("&lsquo;", "\u2018").replace("&ldquo;", "\u201C").replace("&rdquo;", "\u201D")
                .replace("&hellip;", "...")
                .replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", "\"").replace("&apos;", "'")
                .replace("&amp;", "&")
                .replaceAll("[ \\t\\u00A0]+", " ");
    }

    /** RTF: the words, without control words and groups such as fonts and colours. */
    static String rtf(String rtf) {
        String s = rtf.replaceAll("(?s)\\{\\\\\\*[^{}]*}", "")
                .replaceAll("(?s)\\{\\\\(?:fonttbl|colortbl|stylesheet|info)(?:[^{}]|\\{[^{}]*})*}", "")
                .replaceAll("\\\\par[d]?\\b ?", "\n")
                .replaceAll("\\\\'([0-9a-fA-F]{2})", "")
                .replaceAll("\\\\[a-zA-Z]+-?\\d* ?", "")
                .replaceAll("[{}]", "");
        return s.replaceAll("[ \\t]+", " ");
    }

    private static String pdf(Context context, Uri uri, int maxChars) throws IOException {
        if (Build.VERSION.SDK_INT < 35) return null; // PDF text needs Android 15; older phones say so
        try (ParcelFileDescriptor fd = context.getContentResolver().openFileDescriptor(uri, "r")) {
            if (fd == null) return null;
            StringBuilder sb = new StringBuilder();
            try (PdfRenderer r = new PdfRenderer(fd)) {
                for (int i = 0; i < r.getPageCount(); i++) {
                    try (PdfRenderer.Page page = r.openPage(i)) {
                        for (android.graphics.pdf.content.PdfPageTextContent t : page.getTextContents())
                            sb.append(t.getText()).append('\n');
                    }
                    if (sb.length() > maxChars) break;
                }
            }
            return clip(sb.toString(), maxChars);
        }
    }

    static byte[] readAll(InputStream in, int max) throws IOException {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        byte[] buf = new byte[64 * 1024];
        for (int n; out.size() < max && (n = in.read(buf, 0, Math.min(buf.length, max - out.size()))) > 0; )
            out.write(buf, 0, n);
        return out.toByteArray();
    }

    private static String clip(String s, int max) { return s.length() <= max ? s : s.substring(0, max); }

    // ---- pieces to speak --------------------------------------------------------------------

    /** One spoken piece: its words, its paragraph and its chapter. */
    public static final class Part {
        public final String text;
        public final int paragraph, chapter;
        Part(String text, int paragraph, int chapter) { this.text = text; this.paragraph = paragraph; this.chapter = chapter; }
    }

    private static final Pattern SENTENCE = Pattern.compile("[^.!?\\u2026]+(?:[.!?\\u2026]+[\"'\\u201D\\u2019)\\]]*|$)");

    /**
     * Paragraphs cut into pieces of up to about [PART] characters at sentence ends. Text with
     * hard line breaks (PDF, plain text) is joined back into paragraphs: a paragraph ends at a
     * blank line, or at a line that ends a sentence and is clearly shorter than the others.
     */
    public static List<Part> parts(String text) {
        List<Part> out = new ArrayList<>();
        if (text == null) return out;
        String clean = text.replace("\r\n", "\n").replace('\r', '\n');
        int chapter = 0, paragraph = 0;
        for (String block : clean.split(String.valueOf(CHAPTER))) {
            List<String> paras = paragraphs(block);
            if (paras.isEmpty()) continue;
            for (String p : paras) {
                for (String piece : pieces(p)) out.add(new Part(piece, paragraph, chapter));
                paragraph++;
            }
            chapter++;
        }
        return out;
    }

    static List<String> paragraphs(String block) {
        List<String> out = new ArrayList<>();
        String[] lines = block.split("\n");
        int longest = 0;
        for (String l : lines) longest = Math.max(longest, l.trim().length());
        StringBuilder cur = new StringBuilder();
        for (String raw : lines) {
            String l = raw.trim();
            if (l.isEmpty()) { flush(cur, out); continue; }
            if (cur.length() > 0) {
                // A hyphen split across lines joins the word back.
                if (cur.charAt(cur.length() - 1) == '-' && Character.isLowerCase(l.charAt(0))) cur.setLength(cur.length() - 1);
                else cur.append(' ');
            }
            cur.append(l);
            boolean ends = l.matches(".*[.!?:\\u2026][\"'\\u201D\\u2019)]*$");
            if (ends && (longest < 50 || l.length() < longest * 0.75)) flush(cur, out);
            else if (longest < 50 && !ends && l.length() < 80) flush(cur, out); // headings and short lines
        }
        flush(cur, out);
        return out;
    }

    private static void flush(StringBuilder cur, List<String> out) {
        String p = cur.toString().replaceAll("\\s+", " ").trim();
        if (!p.isEmpty() && p.matches(".*[\\p{L}\\p{N}].*")) out.add(p);
        cur.setLength(0);
    }

    static List<String> pieces(String paragraph) {
        List<String> out = new ArrayList<>();
        if (paragraph.length() <= PART) { out.add(paragraph); return out; }
        StringBuilder buf = new StringBuilder();
        Matcher m = SENTENCE.matcher(paragraph);
        while (m.find()) {
            String s = m.group().trim();
            if (s.isEmpty()) continue;
            if (buf.length() > 0 && buf.length() + 1 + s.length() > PART) { out.add(buf.toString()); buf.setLength(0); }
            while (s.length() > PART) {
                int cut = s.lastIndexOf(' ', PART);
                if (cut < PART / 2) cut = PART;
                out.add(s.substring(0, cut).trim());
                s = s.substring(cut).trim();
            }
            if (buf.length() > 0) buf.append(' ');
            buf.append(s);
        }
        if (buf.length() > 0) out.add(buf.toString());
        return out;
    }

    /** A title from a file name: "the_hobbit-tolkien.epub" becomes "the hobbit tolkien". */
    public static String title(String fileName) {
        String n = fileName == null ? "" : fileName;
        int dot = n.lastIndexOf('.');
        if (dot > 0) n = n.substring(0, dot);
        return n.replaceAll("[_\\-.]+", " ").replaceAll("\\s+", " ").trim();
    }

    // ---- finding a book by name in the owner's approved folder --------------------------------

    public static final class Found {
        public final Uri uri;
        public final String name;
        Found(Uri uri, String name) { this.uri = uri; this.name = name; }
    }

    /** How well [spoken] names [fileName]: the share of spoken words found in the title. */
    static double match(String spoken, String fileName) {
        Set<String> want = words(spoken), have = words(title(fileName));
        if (want.isEmpty() || have.isEmpty()) return 0;
        int hit = 0;
        for (String w : want) if (have.contains(w)) hit++;
        return (double) hit / want.size();
    }

    private static final Set<String> SMALL = new HashSet<>(Arrays.asList("the", "a", "an", "my", "book", "of", "by", "and"));

    static Set<String> words(String s) {
        Set<String> out = new HashSet<>();
        for (String w : s.toLowerCase(Locale.ROOT).split("[^a-z0-9]+")) if (w.length() > 0 && !SMALL.contains(w)) out.add(w);
        return out;
    }

    static final class NameChoice<T> {
        final String query;
        final boolean explicit;
        double bestScore = 0.6;
        T best;
        boolean ambiguous;
        NameChoice(String query) {
            this.query = query.trim();
            explicit = HaleyReaderCommands.explicitFileName(this.query);
        }
        void add(String name, T candidate) {
            double score = name.equalsIgnoreCase(query) ? 2 : explicit ? 0 : match(query, name);
            if (score > bestScore) {
                bestScore = score;
                best = candidate;
                ambiguous = false;
            } else if (score > 0.6 && score == bestScore && best != null) {
                ambiguous = true;
            }
        }
        T unique() { return ambiguous ? null : best; }
    }

    /** The approved folder takes precedence; equally good names are never picked at random. */
    public static Found find(Context context, String spoken) {
        SharedPreferences prefs = context.getSharedPreferences("haley-folder-access", Context.MODE_PRIVATE);
        String treeText = prefs.getString("approvedTree", null);
        if (words(spoken).isEmpty()) return null;
        NameChoice<Found> approved = new NameChoice<>(spoken);
        if (treeText != null) findInTree(context, Uri.parse(treeText), approved);
        if (approved.best != null || approved.ambiguous) return approved.unique();
        return findShared(spoken);
    }

    /** An all-files grant permits these three public collections, not arbitrary paths. */
    private static Found findShared(String spoken) {
        if (Build.VERSION.SDK_INT < 30 || !android.os.Environment.isExternalStorageManager()) return null;
        java.nio.file.Path root = android.os.Environment.getExternalStorageDirectory().toPath();
        NameChoice<Found> choice = new NameChoice<>(spoken);
        int seen = 0;
        ArrayDeque<Object[]> queue = new ArrayDeque<>();
        for (String top : new String[] {"Download", "Documents", "Books"}) queue.add(new Object[] {root.resolve(top), 0});
        while (!queue.isEmpty() && seen < 5000) {
            Object[] next = queue.removeFirst();
            java.nio.file.Path dir = (java.nio.file.Path) next[0];
            if (java.nio.file.Files.isSymbolicLink(dir)) continue;
            try (var kids = java.nio.file.Files.newDirectoryStream(dir)) {
                for (java.nio.file.Path path : kids) {
                    if (seen >= 5000) break;
                    seen++;
                    String name = path.getFileName().toString();
                    if (name.startsWith(".") || java.nio.file.Files.isSymbolicLink(path)) continue;
                    if (java.nio.file.Files.isDirectory(path, java.nio.file.LinkOption.NOFOLLOW_LINKS)) {
                        if ((int) next[1] < 4) queue.addLast(new Object[] {path, (int) next[1] + 1});
                    } else if (READABLE.contains(ext(name))
                            && java.nio.file.Files.isRegularFile(path, java.nio.file.LinkOption.NOFOLLOW_LINKS)) {
                        choice.add(name, new Found(Uri.fromFile(path.toFile()), name));
                    }
                }
            } catch (IOException | SecurityException | java.nio.file.DirectoryIteratorException ignored) {}
        }
        return seen >= 5000 ? null : choice.unique();
    }

    private static void findInTree(Context context, Uri tree, NameChoice<Found> choice) {
        String[] cols = {DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE};
        ArrayDeque<Object[]> queue = new ArrayDeque<>();
        queue.add(new Object[] {DocumentsContract.getTreeDocumentId(tree), 0});
        int seen = 0;
        while (!queue.isEmpty() && seen < 5000) {
            Object[] next = queue.removeFirst();
            Uri children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, (String) next[0]);
            try (Cursor c = context.getContentResolver().query(children, cols, null, null, null)) {
                if (c == null) continue;
                while (seen < 5000 && c.moveToNext()) {
                    seen++;
                    String id = c.getString(0), name = c.getString(1);
                    if (id == null || name == null || name.startsWith(".")) continue;
                    if (DocumentsContract.Document.MIME_TYPE_DIR.equals(c.getString(2))) {
                        if ((int) next[1] < 6) queue.addLast(new Object[] {id, (int) next[1] + 1});
                        continue;
                    }
                    if (READABLE.contains(ext(name))) {
                        choice.add(name, new Found(DocumentsContract.buildDocumentUriUsingTree(tree, id), name));
                    }
                }
            } catch (RuntimeException ignored) {}
        }
        if (seen >= 5000) choice.ambiguous = true;
    }
}
