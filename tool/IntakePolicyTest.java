import com.local.haley.agent.capture.IntakePolicy;

/** Host test: picked-file limits. Bytes decide the type, sizes and pages are bounded. Synthetic data. */
public final class IntakePolicyTest {
  static int passed = 0;
  static void check(boolean ok, String what) {
    if (!ok) throw new AssertionError("FAILED: " + what);
    passed++;
    System.out.println("ok  " + what);
  }
  static String rejects(Runnable r) {
    try { r.run(); return null; } catch (RuntimeException e) { return e.getCause() instanceof IntakePolicy.Rejected ? ((IntakePolicy.Rejected) e.getCause()).status : e.toString(); }
  }
  interface T { void run() throws IntakePolicy.Rejected; }
  static Runnable w(T t) { return () -> { try { t.run(); } catch (IntakePolicy.Rejected e) { throw new RuntimeException(e); } }; }
  static byte[] b(int... v) { byte[] o = new byte[v.length]; for (int i = 0; i < v.length; i++) o[i] = (byte) v[i]; return o; }

  public static void main(String[] a) throws Exception {
    check("image/jpeg".equals(IntakePolicy.sniff(b(0xFF, 0xD8, 0xFF, 0xE0), 4)), "JPEG by magic bytes");
    check("image/png".equals(IntakePolicy.sniff(b(0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A), 8)), "PNG by magic bytes");
    check("image/webp".equals(IntakePolicy.sniff("RIFF....WEBP".getBytes("US-ASCII"), 12)), "WebP by magic bytes");
    check("application/pdf".equals(IntakePolicy.sniff("%PDF-1.7".getBytes("US-ASCII"), 8)), "PDF by magic bytes");
    check(IntakePolicy.sniff("<html><script>".getBytes("US-ASCII"), 14) == null, "HTML named .pdf is refused");
    check(IntakePolicy.sniff("PK\u0003\u0004".getBytes("ISO-8859-1"), 4) == null, "zip/apk is refused");
    check(IntakePolicy.sniff(new byte[0], 0) == null, "empty is refused");
    check(IntakePolicy.maxBytes("application/pdf") > IntakePolicy.maxBytes("image/jpeg"), "PDF and image byte caps differ");
    check(IntakePolicy.sampleSize(4000, 3000) == 1 && IntakePolicy.sampleSize(20000, 15000) == 4, "decode sampling keeps memory bounded");
    check("BAD_SIZE".equals(rejects(w(() -> IntakePolicy.sampleSize(30, 2000)))), "too-thin images are refused");
    check("BAD_SIZE".equals(rejects(w(() -> IntakePolicy.sampleSize(30000, 30000)))), "pixel bombs are refused");
    int[] f = IntakePolicy.fit(8000, 2000);
    check(f[0] == 4096 && f[1] == 1024, "long side capped, aspect kept");
    int[] small = IntakePolicy.fit(800, 600);
    check(small[0] == 800 && small[1] == 600, "small images are not upscaled");
    int[] letter = IntakePolicy.pageSize(612, 792);
    check(letter[0] == 1700 && letter[1] == 2200, "US Letter page renders at 200 dpi");
    int[] poster = IntakePolicy.pageSize(14400, 7200);
    check(Math.max(poster[0], poster[1]) == 4096, "huge pages are capped");
    check("BAD_PAGE".equals(rejects(w(() -> IntakePolicy.pageSize(0, 792)))), "zero-size page refused");
    check(rejects(w(() -> IntakePolicy.checkPage(0, 1))) == null && rejects(w(() -> IntakePolicy.checkPage(4, 5))) == null, "valid pages accepted");
    check("BAD_PAGE".equals(rejects(w(() -> IntakePolicy.checkPage(5, 5)))) && "BAD_PAGE".equals(rejects(w(() -> IntakePolicy.checkPage(-1, 5)))), "out-of-range pages refused");
    check("EMPTY_PDF".equals(rejects(w(() -> IntakePolicy.checkPage(0, 0)))), "empty PDF refused");
    check("TOO_MANY_PAGES".equals(rejects(w(() -> IntakePolicy.checkPage(0, IntakePolicy.MAX_PDF_PAGES + 1)))), "page count capped");
    check(IntakePolicy.spoken("PDF_PROTECTED").contains("password") && IntakePolicy.spoken("whatever").equals("No document was opened."), "every status has a spoken explanation");
    check("text/csv".equals(IntakePolicy.textKind("application/octet-stream", "Budget.CSV")) && "text/plain".equals(IntakePolicy.textKind("text/plain", "notes")) && IntakePolicy.textKind("application/pdf", "x.pdf") == null, "text nominated by type or extension only");
    byte[] good = "﻿Month,Rain
Jan,4".getBytes(java.nio.charset.StandardCharsets.UTF_8);
    check("Month,Rain
Jan,4".equals(IntakePolicy.utf8Text(good, good.length)), "UTF-8 text accepted, BOM dropped");
    check(IntakePolicy.utf8Text(new byte[] {'a', 0, 'b'}, 3) == null && IntakePolicy.utf8Text(new byte[] {(byte) 0xC3, 0x28}, 2) == null, "NUL or malformed bytes are not text");
    System.out.println(passed + " checks passed");
  }
}
