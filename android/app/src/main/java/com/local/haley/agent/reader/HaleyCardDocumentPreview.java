package com.local.haley.agent.reader;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Color;
import android.graphics.pdf.PdfRenderer;
import android.net.Uri;
import android.os.Build;
import android.os.ParcelFileDescriptor;
import android.util.Xml;

import org.xmlpull.v1.XmlPullParser;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.function.BooleanSupplier;
import java.util.zip.ZipEntry;
import java.util.zip.ZipInputStream;

/** Bounded, local, read-only card preview of one already-approved exact document. Worker only. */
public final class HaleyCardDocumentPreview {
    private HaleyCardDocumentPreview() {}
    public record Preview(Bitmap image, List<List<String>> grid, String text, String notice) {}

    private static final int MAX_WIDTH = 1024, MAX_HEIGHT = 1440, MAX_PIXELS = 1024 * 1440;
    private static final int MAX_FILE = 16 * 1024 * 1024, MAX_EXPANDED = 24 * 1024 * 1024;
    private static final int MAX_ENTRY = 8 * 1024 * 1024, MAX_ENTRIES = 512;
    private static final int MAX_TEXT = 16_000, MAX_ROWS = 8, MAX_COLS = 6, MAX_CELL = 180;
    private static final long MAX_PDF = 64L * 1024 * 1024, WORK_NANOS = 8_000_000_000L;
    private static final String UNAVAILABLE = "Preview unavailable. Open the exact file in Documents.";
    private static Preview empty(String notice) { return new Preview(null, List.of(), "", notice); }

    public static Preview from(Context app, Uri uri, String fileName, int maxWidthPx, BooleanSupplier allowed) {
        final long deadline = System.nanoTime() + WORK_NANOS;
        Preview result = null;
        try {
            check(allowed, deadline);
            int width = Math.max(1, Math.min(MAX_WIDTH, maxWidthPx));
            String ext = HaleyBookText.ext(fileName);
            if ("pdf".equals(ext)) {
                result = pdf(app, uri, width, allowed, deadline);
            } else if (List.of("png", "jpg", "jpeg", "webp", "bmp", "gif").contains(ext)) {
                Bitmap image = bitmap(read(app, uri, MAX_FILE, false, allowed, deadline), width);
                result = image == null ? empty(UNAVAILABLE) : new Preview(image, List.of(), "", "Image preview");
            } else if ("csv".equals(ext) || "tsv".equals(ext)) {
                byte[] bytes = read(app, uri, 128 * 1024, true, allowed, deadline);
                List<List<String>> rows = csv(new String(bytes, StandardCharsets.UTF_8), "tsv".equals(ext) ? '\t' : ',', bytes.length < 128 * 1024);
                result = new Preview(null, rows, "", "First complete rows (up to 8 × 6 cells)");
            } else if (List.of("docx", "xlsx", "pptx", "odt", "ods", "odp", "epub").contains(ext)) {
                byte[] bytes = read(app, uri, MAX_FILE, false, allowed, deadline);
                // Bound *all* ZIP entries, not just those we want: getNextEntry otherwise drains skipped entries.
                Map<String, byte[]> entries = inspectZip(bytes, "xlsx".equals(ext), allowed, deadline);
                check(allowed, deadline);
                if ("xlsx".equals(ext)) {
                    List<List<String>> grid = workbook(entries, allowed, deadline);
                    result = grid.isEmpty()
                            ? empty("No visible rows could be previewed from the first visible worksheet. Open it in Documents.")
                            : new Preview(null, grid, "",
                                    "First visible sheet, stored values (up to 8 × 6 cells; no formulas or formatting applied)");
                }
                if (result == null) {
                    String text = safeText(HaleyBookText.fromBytes(ext, bytes, MAX_TEXT));
                    check(allowed, deadline);
                    Bitmap image = ("pptx".equals(ext) || "odp".equals(ext))
                            ? HaleySlidePicture.from(bytes, width) : null;
                    result = new Preview(image, List.of(), text, image == null
                            ? "Extracted text preview (not the original layout)"
                            : "Embedded presentation thumbnail and extracted text (not a live slide)");
                }
            } else if (HaleyBookText.TEXT.contains(ext) || "rtf".equals(ext)) {
                byte[] bytes = read(app, uri, 128 * 1024, true, allowed, deadline);
                result = new Preview(null, List.of(), safeText(HaleyBookText.fromBytes(ext, bytes, MAX_TEXT)),
                        "First text excerpt (not original formatting)");
            } else {
                result = empty(UNAVAILABLE);
            }
            check(allowed, deadline);
            if (result.image() == null && result.grid().isEmpty() && result.text().isBlank())
                return empty(result.notice().isBlank() ? UNAVAILABLE : result.notice());
            return result;
        } catch (IOException | RuntimeException | org.xmlpull.v1.XmlPullParserException failure) {
            if (result != null && result.image() != null) result.image().recycle();
            return empty(UNAVAILABLE);
        }
    }

    private static String safeText(String text) {
        return text == null ? "" : text.substring(0, Math.min(text.length(), MAX_TEXT));
    }

    private static void check(BooleanSupplier allowed, long deadline) throws IOException {
        if (allowed == null || !allowed.getAsBoolean() || System.nanoTime() - deadline >= 0
                || Thread.currentThread().isInterrupted()) throw new IOException("Preview not available");
    }

    private static byte[] read(Context app, Uri uri, int limit, boolean prefix,
                               BooleanSupplier allowed, long deadline) throws IOException {
        check(allowed, deadline);
        try (InputStream in = app.getContentResolver().openInputStream(uri)) {
            if (in == null) throw new IOException("Missing file");
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] buffer = new byte[16 * 1024];
            while (out.size() < limit) {
                check(allowed, deadline);
                int n = in.read(buffer, 0, Math.min(buffer.length, limit - out.size()));
                if (n < 0) break;
                if (n == 0) throw new IOException("Empty read");
                out.write(buffer, 0, n);
            }
            check(allowed, deadline);
            if (!prefix && out.size() == limit && in.read() != -1) throw new IOException("File too large");
            return out.toByteArray();
        }
    }

    private static Map<String, byte[]> inspectZip(byte[] bytes, boolean workbook, BooleanSupplier allowed, long deadline)
            throws IOException {
        Map<String, byte[]> files = new HashMap<>();
        java.util.Set<String> seen = new java.util.HashSet<>();
        int count = 0, total = 0;
        byte[] buffer = new byte[16 * 1024];
        try (ZipInputStream zip = new ZipInputStream(new ByteArrayInputStream(bytes))) {
            for (ZipEntry e; (e = zip.getNextEntry()) != null;) {
                check(allowed, deadline);
                String n = e.getName();
                if (++count > MAX_ENTRIES || !seen.add(n)) throw new IOException("Archive too large or ambiguous");
                // Drain even directory entries under the same budget; do not let getNextEntry do so unbounded.
                boolean keep = workbook && (n.equals("xl/workbook.xml") || n.equals("xl/_rels/workbook.xml.rels")
                        || n.equals("xl/sharedStrings.xml") || n.matches("xl/worksheets/[^/]+[.]xml"));
                ByteArrayOutputStream out = keep ? new ByteArrayOutputStream() : null;
                int size = 0;
                for (int got; (got = zip.read(buffer)) != -1;) {
                    check(allowed, deadline);
                    if (got == 0 || (size += got) > MAX_ENTRY || (total += got) > MAX_EXPANDED)
                        throw new IOException("Archive expands beyond preview limit");
                    if (out != null) out.write(buffer, 0, got);
                }
                if (out != null) files.put(n, out.toByteArray());
            }
        }
        return files;
    }

    private static Bitmap bitmap(byte[] bytes, int width) {
        BitmapFactory.Options dim = new BitmapFactory.Options();
        dim.inJustDecodeBounds = true;
        BitmapFactory.decodeByteArray(bytes, 0, bytes.length, dim);
        if (dim.outWidth <= 0 || dim.outHeight <= 0) return null;
        BitmapFactory.Options opt = new BitmapFactory.Options();
        opt.inSampleSize = 1;
        opt.inPreferredConfig = Bitmap.Config.ARGB_8888;
        while ((long) Math.ceil((double) dim.outWidth / opt.inSampleSize) > width
                || Math.ceil((double) dim.outHeight / opt.inSampleSize) > MAX_HEIGHT
                || Math.ceil((double) dim.outWidth / opt.inSampleSize)
                   * Math.ceil((double) dim.outHeight / opt.inSampleSize) > MAX_PIXELS) {
            if (opt.inSampleSize >= (1 << 29)) return null;
            opt.inSampleSize *= 2;
        }
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.length, opt);
    }

    private static Preview pdf(Context app, Uri uri, int width, BooleanSupplier allowed, long deadline)
            throws IOException {
        check(allowed, deadline);
        ParcelFileDescriptor descriptor = app.getContentResolver().openFileDescriptor(uri, "r");
        if (descriptor == null) throw new IOException("Missing PDF");
        PdfRenderer renderer;
        try {
            long length = descriptor.getStatSize();
            if (length <= 0 || length > MAX_PDF) throw new IOException("PDF exceeds preview limit");
            check(allowed, deadline);
            renderer = new PdfRenderer(descriptor);
        } catch (IOException | RuntimeException e) {
            descriptor.close();
            throw e;
        }
        // PdfRenderer owns the descriptor after successful construction.
        Bitmap image = null;
        try (PdfRenderer r = renderer) {
            if (r.getPageCount() < 1) return empty(UNAVAILABLE);
            try (PdfRenderer.Page page = r.openPage(0)) {
                int w = page.getWidth(), h = page.getHeight();
                if (w <= 0 || h <= 0) return empty(UNAVAILABLE);
                double scale = Math.min((double) width / w, (double) MAX_HEIGHT / h);
                int bw = Math.max(1, (int) Math.floor(w * scale));
                int bh = Math.max(1, (int) Math.floor(h * scale));
                check(allowed, deadline);
                image = Bitmap.createBitmap(bw, bh, Bitmap.Config.ARGB_8888);
                image.eraseColor(Color.WHITE);
                page.render(image, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY);
                check(allowed, deadline);
                String text = "";
                if (Build.VERSION.SDK_INT >= 35) {
                    try {
                        StringBuilder words = new StringBuilder();
                        for (android.graphics.pdf.content.PdfPageTextContent part : page.getTextContents()) {
                            if (words.length() >= MAX_TEXT) break;
                            String value = part.getText();
                            if (value != null) words.append(value, 0, Math.min(value.length(), MAX_TEXT - words.length()));
                            words.append('\n');
                        }
                        text = safeText(words.toString());
                    } catch (RuntimeException ignored) { /* keep the actual rendered page */ }
                }
                check(allowed, deadline);
                return new Preview(image, List.of(), text, "PDF page 1 of " + r.getPageCount()
                        + (Build.VERSION.SDK_INT < 35 ? ". PDF text extraction needs Android 15 or newer." : ""));
            }
        } catch (IOException | RuntimeException failure) {
            if (image != null) image.recycle();
            throw failure;
        }
    }

    /** Quoted CSV/TSV first complete rows; quoted newlines and doubled quotes are data. */
    static List<List<String>> csv(String input, char delimiter, boolean completeInput) {
        List<List<String>> rows = new ArrayList<>();
        List<String> row = new ArrayList<>();
        StringBuilder cell = new StringBuilder();
        boolean quoted = false;
        for (int i = 0; i < input.length() && rows.size() < MAX_ROWS; i++) {
            char ch = input.charAt(i);
            if (i == 0 && ch == '\ufeff') continue;
            if (ch == '"') {
                if (quoted && i + 1 < input.length() && input.charAt(i + 1) == '"') {
                    if (cell.length() < MAX_CELL) cell.append('"');
                    i++;
                } else if (quoted || cell.length() == 0) quoted = !quoted;
                else if (cell.length() < MAX_CELL) cell.append(ch);
            } else if (!quoted && (ch == delimiter || ch == '\n' || ch == '\r')) {
                addCell(row, cell.toString()); cell.setLength(0);
                if (ch != delimiter) {
                    rows.add(List.copyOf(row)); row.clear();
                    if (ch == '\r' && i + 1 < input.length() && input.charAt(i + 1) == '\n') i++;
                }
            } else if (cell.length() < MAX_CELL) cell.append(ch);
        }
        if (completeInput && !quoted && rows.size() < MAX_ROWS && (!row.isEmpty() || cell.length() > 0)) {
            addCell(row, cell.toString()); rows.add(List.copyOf(row));
        }
        return List.copyOf(rows);
    }

    private static void addCell(List<String> row, String value) {
        if (row.size() < MAX_COLS) row.add(value.substring(0, Math.min(value.length(), MAX_CELL)));
    }

    private static XmlPullParser parser(byte[] bytes) throws org.xmlpull.v1.XmlPullParserException {
        XmlPullParser p = Xml.newPullParser();
        p.setFeature(XmlPullParser.FEATURE_PROCESS_NAMESPACES, true);
        p.setFeature(XmlPullParser.FEATURE_PROCESS_DOCDECL, false);
        p.setInput(new ByteArrayInputStream(bytes), null);
        return p;
    }

    private static String attr(XmlPullParser p, String key) {
        for (int i = 0; i < p.getAttributeCount(); i++)
            if (key.equals(p.getAttributeName(i))) return p.getAttributeValue(i);
        return "";
    }

    private static List<List<String>> workbook(Map<String, byte[]> files, BooleanSupplier allowed, long deadline)
            throws IOException, org.xmlpull.v1.XmlPullParserException {
        byte[] book = files.get("xl/workbook.xml"), rels = files.get("xl/_rels/workbook.xml.rels");
        if (book == null || rels == null) return List.of();
        String id = "";
        XmlPullParser p = parser(book);
        for (int ev; (ev = p.next()) != XmlPullParser.END_DOCUMENT;) {
            check(allowed, deadline);
            if (ev == XmlPullParser.START_TAG && "sheet".equals(p.getName())
                    && !"hidden".equals(attr(p, "state")) && !"veryHidden".equals(attr(p, "state"))) {
                id = attr(p, "id"); break;
            }
        }
        if (id.isEmpty()) return List.of();
        String path = "";
        p = parser(rels);
        for (int ev; (ev = p.next()) != XmlPullParser.END_DOCUMENT;) {
            check(allowed, deadline);
            if (ev == XmlPullParser.START_TAG && "Relationship".equals(p.getName())
                    && id.equals(attr(p, "Id")) && !"External".equalsIgnoreCase(attr(p, "TargetMode"))
                    && attr(p, "Type").endsWith("/worksheet")) {
                String target = attr(p, "Target");
                path = target.startsWith("/") ? target.substring(1) : "xl/" + target;
                break;
            }
        }
        if (!path.matches("xl/worksheets/[^/]+[.]xml") || !files.containsKey(path)) return List.of();
        List<String> shared = new ArrayList<>();
        if (files.containsKey("xl/sharedStrings.xml")) {
            p = parser(files.get("xl/sharedStrings.xml"));
            StringBuilder word = new StringBuilder();
            boolean inItem = false;
            for (int ev; (ev = p.next()) != XmlPullParser.END_DOCUMENT;) {
                check(allowed, deadline);
                if (ev == XmlPullParser.START_TAG && "si".equals(p.getName())) { inItem = true; word.setLength(0); }
                else if (inItem && ev == XmlPullParser.START_TAG && "t".equals(p.getName())) {
                    String t = p.nextText(); word.append(t, 0, Math.min(t.length(), MAX_CELL - word.length()));
                } else if (ev == XmlPullParser.END_TAG && "si".equals(p.getName())) {
                    if (shared.size() >= 100_000) throw new IOException("String table exceeds preview limit");
                    shared.add(word.toString()); inItem = false;
                }
            }
        }
        p = parser(files.get(path));
        List<List<String>> rows = new ArrayList<>();
        List<String> row = null;
        int column = -1;
        String type = "", value = "";
        boolean inCell = false;
        boolean[] hiddenColumns = new boolean[MAX_COLS];
        for (int ev; rows.size() < MAX_ROWS && (ev = p.next()) != XmlPullParser.END_DOCUMENT;) {
            check(allowed, deadline);
            String tag = p.getName();
            if (ev == XmlPullParser.START_TAG && "col".equals(tag) && hidden(attr(p, "hidden"))) {
                try {
                    int min = Math.max(1, Integer.parseInt(attr(p, "min")));
                    int max = Math.min(MAX_COLS, Integer.parseInt(attr(p, "max")));
                    for (int i = min; i <= max; i++) hiddenColumns[i - 1] = true;
                } catch (NumberFormatException badColumn) { return List.of(); }
            } else if (ev == XmlPullParser.START_TAG && "row".equals(tag))
                row = hidden(attr(p, "hidden")) ? null : new ArrayList<>();
            else if (row != null && ev == XmlPullParser.START_TAG && "c".equals(tag)) {
                column = column(attr(p, "r"), row.size()); type = attr(p, "t"); value = ""; inCell = true;
            } else if (inCell && ev == XmlPullParser.START_TAG && ("v".equals(tag) || "t".equals(tag))) {
                String t = p.nextText();
                if (!"t".equals(tag) || "inlineStr".equals(type))
                    value += t.substring(0, Math.min(t.length(), MAX_CELL - value.length()));
            } else if (inCell && ev == XmlPullParser.END_TAG && "c".equals(tag)) {
                if (column >= 0 && column < MAX_COLS) {
                    while (row.size() <= column) row.add("");
                    if ("s".equals(type)) {
                        try { int ix = Integer.parseInt(value); value = ix >= 0 && ix < shared.size() ? shared.get(ix) : ""; }
                        catch (NumberFormatException malformed) { value = ""; }
                    }
                    if (!hiddenColumns[column]) row.set(column, value);
                }
                inCell = false;
            } else if (row != null && ev == XmlPullParser.END_TAG && "row".equals(tag)) {
                if (!row.isEmpty()) {
                    List<String> visible = new ArrayList<>();
                    for (int i = 0; i < row.size(); i++) if (!hiddenColumns[i]) visible.add(row.get(i));
                    if (!visible.isEmpty()) rows.add(List.copyOf(visible));
                }
                row = null;
            }
        }
        return List.copyOf(rows);
    }

    private static boolean hidden(String value) { return "1".equals(value) || "true".equalsIgnoreCase(value); }

    private static int column(String reference, int fallback) {
        if (reference.isEmpty()) return fallback;
        int result = 0;
        for (int i = 0; i < reference.length(); i++) {
            char c = reference.charAt(i);
            if (c < 'A' || c > 'Z') break;
            result = result * 26 + c - 'A' + 1;
            if (result > MAX_COLS) return MAX_COLS;
        }
        return result - 1;
    }
}
