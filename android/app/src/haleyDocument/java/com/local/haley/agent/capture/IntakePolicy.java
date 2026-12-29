package com.local.haley.agent.capture;

/**
 * Plain-Java limits for files the owner picks with the system document picker.
 * Host-testable. Content is identified by its bytes, never by the name or the
 * MIME type a provider claims, and a PDF's text, links and scripts are never
 * read as instructions: only rendered pixels go on to local OCR.
 */
public final class IntakePolicy {
  private IntakePolicy() {}

  /** Offered to the system picker. Text tables (CSV) and plain text are read as data only. */
  public static final String[] MIME_TYPES = {"image/jpeg", "image/png", "image/webp", "application/pdf",
      "text/csv", "text/comma-separated-values", "text/plain"};
  public static final long MAX_TEXT_BYTES = 2L * 1024 * 1024;
  public static final long MAX_IMAGE_BYTES = 25L * 1024 * 1024;
  public static final long MAX_PDF_BYTES = 60L * 1024 * 1024;
  public static final int MAX_PDF_PAGES = 500;
  /** Output pixels on the long side (registry accepts up to 8192). */
  public static final int MAX_SIDE = 4096;
  public static final int MIN_SIDE = 64;
  public static final int RENDER_DPI = 200;

  public static final class Rejected extends Exception {
    private static final long serialVersionUID = 1L;
    public final String status;

    public Rejected(String status) {
      super(status);
      this.status = status;
    }
  }

  /** What the bytes really are, or null. */
  public static String sniff(byte[] h, int n) {
    if (n >= 3 && (h[0] & 0xff) == 0xFF && (h[1] & 0xff) == 0xD8 && (h[2] & 0xff) == 0xFF) return "image/jpeg";
    if (n >= 8 && (h[0] & 0xff) == 0x89 && h[1] == 'P' && h[2] == 'N' && h[3] == 'G'
        && h[4] == 0x0D && h[5] == 0x0A && h[6] == 0x1A && h[7] == 0x0A) return "image/png";
    if (n >= 12 && h[0] == 'R' && h[1] == 'I' && h[2] == 'F' && h[3] == 'F'
        && h[8] == 'W' && h[9] == 'E' && h[10] == 'B' && h[11] == 'P') return "image/webp";
    if (n >= 5 && h[0] == '%' && h[1] == 'P' && h[2] == 'D' && h[3] == 'F' && h[4] == '-') return "application/pdf";
    return null;
  }

  public static long maxBytes(String kind) {
    return "application/pdf".equals(kind) ? MAX_PDF_BYTES : MAX_IMAGE_BYTES;
  }

  /** Power-of-two decode sample so the long side is at most MAX_SIDE * 2 before exact scaling. */
  public static int sampleSize(int w, int h) throws Rejected {
    if (w < MIN_SIDE || h < MIN_SIDE) throw new Rejected("BAD_SIZE");
    if ((long) w * h > 400_000_000L) throw new Rejected("BAD_SIZE");
    int sample = 1;
    while (Math.max(w, h) / sample > MAX_SIDE * 2) sample *= 2;
    return sample;
  }

  /** Output size for an image of w x h, long side at most MAX_SIDE, aspect kept. */
  public static int[] fit(int w, int h) throws Rejected {
    if (w < 1 || h < 1) throw new Rejected("BAD_SIZE");
    double scale = Math.min(1.0, (double) MAX_SIDE / Math.max(w, h));
    int ow = Math.max(1, (int) Math.round(w * scale)), oh = Math.max(1, (int) Math.round(h * scale));
    if (ow < MIN_SIDE || oh < MIN_SIDE) throw new Rejected("BAD_SIZE");
    return new int[] {ow, oh};
  }

  /** Pixel size for a PDF page given in points (1/72 in), at RENDER_DPI, capped. */
  public static int[] pageSize(int widthPt, int heightPt) throws Rejected {
    if (widthPt < 1 || heightPt < 1 || widthPt > 14_400 || heightPt > 14_400) throw new Rejected("BAD_PAGE");
    return fit((int) Math.round(widthPt * RENDER_DPI / 72.0), (int) Math.round(heightPt * RENDER_DPI / 72.0));
  }

  public static void checkPage(int page, int pages) throws Rejected {
    if (pages < 1) throw new Rejected("EMPTY_PDF");
    if (pages > MAX_PDF_PAGES) throw new Rejected("TOO_MANY_PAGES");
    if (page < 0 || page >= pages) throw new Rejected("BAD_PAGE");
  }

  /**
   * Text has no magic bytes, so the provider's type or the file extension may
   * only nominate it; {@link #utf8Text} must still accept the bytes.
   * Returns "text/csv", "text/plain" or null.
   */
  public static String textKind(String providerMime, String name) {
    String m = providerMime == null ? "" : providerMime.toLowerCase(java.util.Locale.ROOT);
    String n = name == null ? "" : name.toLowerCase(java.util.Locale.ROOT);
    if (m.equals("text/csv") || m.equals("text/comma-separated-values") || n.endsWith(".csv")) {
      return "text/csv";
    }
    if (m.equals("text/plain") || n.endsWith(".txt")) return "text/plain";
    return null;
  }

  /** Strict UTF-8 with no NUL bytes; a leading BOM is dropped. Null if not text. */
  public static String utf8Text(byte[] b, int n) {
    if (n < 0 || n > MAX_TEXT_BYTES) return null;
    int start = n >= 3 && (b[0] & 0xff) == 0xEF && (b[1] & 0xff) == 0xBB && (b[2] & 0xff) == 0xBF ? 3 : 0;
    for (int i = start; i < n; i++) if (b[i] == 0) return null;
    try {
      return java.nio.charset.StandardCharsets.UTF_8.newDecoder()
          .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
          .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
          .decode(java.nio.ByteBuffer.wrap(b, start, n - start)).toString();
    } catch (java.nio.charset.CharacterCodingException e) {
      return null;
    }
  }

  /** Short spoken explanation for a status. */
  public static String spoken(String status) {
    switch (status) {
      case "NOT_DOCUMENT": return "That file is not a photo or PDF I can read.";
      case "TOO_LARGE": return "That file is too large to read on this phone.";
      case "BAD_SIZE": return "That image is too small or too large to read.";
      case "PDF_PROTECTED": return "That PDF is password protected. Open an unprotected copy.";
      case "EMPTY_PDF": return "That PDF has no pages.";
      case "TOO_MANY_PAGES": return "That PDF has too many pages to open here.";
      case "BAD_PAGE": return "That page is not in this PDF.";
      case "LOCKED": return "Unlock the phone to open a document.";
      case "READ_FAILED": return "I could not read that file.";
      default: return "No document was opened.";
    }
  }
}
