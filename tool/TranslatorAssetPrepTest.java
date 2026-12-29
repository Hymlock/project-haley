import com.local.haley.agent.TranslatorAssetPrep;
import java.io.*;
import java.nio.file.*;
import java.security.MessageDigest;
import java.util.concurrent.atomic.AtomicInteger;

/** Host test: bundled translator files prepared privately, pinned, atomic, no other source. Synthetic bytes. */
public final class TranslatorAssetPrepTest {
  static int passed = 0;
  static void check(boolean ok, String what) {
    if (!ok) throw new AssertionError("FAILED: " + what);
    passed++;
    System.out.println("ok  " + what);
  }
  static String sha(byte[] b) throws Exception {
    StringBuilder sb = new StringBuilder();
    for (byte x : MessageDigest.getInstance("SHA-256").digest(b)) sb.append(String.format("%02x", x));
    return sb.toString();
  }
  static String fails(ThrowingRunnable r) {
    try { r.run(); return null; } catch (Exception e) { return e.getMessage(); }
  }
  interface ThrowingRunnable { void run() throws Exception; }

  public static void main(String[] args) throws Exception {
    byte[] model = new byte[3 * 1024 * 1024 + 17];
    for (int i = 0; i < model.length; i++) model[i] = (byte) (i * 31);
    String pin = sha(model);
    long size = model.length, lots = 1L << 40;
    Path dir = Files.createTempDirectory("haley-tr");
    File d = dir.toFile();
    AtomicInteger opens = new AtomicInteger();
    TranslatorAssetPrep.Source apk = n -> { opens.incrementAndGet(); return new ByteArrayInputStream(model); };

    File f = TranslatorAssetPrep.prepare(apk, d, "enc.onnx", size, pin, lots, () -> false);
    check(Files.readAllBytes(f.toPath()).length == model.length && sha(Files.readAllBytes(f.toPath())).equals(pin), "first use copies the bundled file and verifies its pin");
    check(!new File(d, "enc.onnx.partial").exists(), "no partial file is left");
    TranslatorAssetPrep.prepare(apk, d, "enc.onnx", size, pin, lots, () -> false);
    check(opens.get() == 1, "a stamped file is reused without reading the APK again");

    try (RandomAccessFile raf = new RandomAccessFile(f, "rw")) { raf.seek(10); raf.write(0x55); }
    f.setLastModified(f.lastModified() + 5000);
    TranslatorAssetPrep.prepare(apk, d, "enc.onnx", size, pin, lots, () -> false);
    check(opens.get() == 2 && sha(Files.readAllBytes(f.toPath())).equals(pin), "a changed file is prepared again from the APK");

    Files.write(new File(d, "dec.onnx.partial").toPath(), new byte[] {1, 2, 3});
    TranslatorAssetPrep.prepare(apk, d, "dec.onnx", size, pin, lots, () -> false);
    check(!new File(d, "dec.onnx.partial").exists() && new File(d, "dec.onnx").length() == size, "an interrupted earlier copy is discarded and redone");

    byte[] bad = model.clone(); bad[5] ^= 1;
    String m = fails(() -> TranslatorAssetPrep.prepare(n -> new ByteArrayInputStream(bad), d, "x.onnx", size, pin, lots, () -> false));
    check(m != null && m.contains("pinned checksum") && !new File(d, "x.onnx").exists() && !new File(d, "x.onnx.partial").exists(), "a corrupt bundled file is rejected and nothing is installed");

    m = fails(() -> TranslatorAssetPrep.prepare(n -> new ByteArrayInputStream(new byte[(int) size + 1]), d, "y.onnx", size, pin, lots, () -> false));
    check(m != null && m.contains("wrong size") && !new File(d, "y.onnx").exists(), "an oversize file is stopped early");

    m = fails(() -> TranslatorAssetPrep.prepare(apk, d, "z.onnx", size, pin, size, () -> false));
    check(m != null && m.startsWith("Free at least") && !new File(d, "z.onnx").exists(), "low disk is reported with the space needed, nothing written");

    m = fails(() -> TranslatorAssetPrep.prepare(n -> { throw new FileNotFoundException(n); }, d, "w.onnx", size, pin, lots, () -> false));
    check("This build does not include offline translation.".equals(m), "a build without the bundle says so (no external fallback)");

    m = fails(() -> TranslatorAssetPrep.prepare(apk, d, "s.onnx", size, pin, lots, () -> true));
    check(m != null && m.contains("stopped") && !new File(d, "s.onnx").exists() && !new File(d, "s.onnx.partial").exists(), "stop during preparation leaves nothing behind");

    System.out.println(passed + " checks passed");
  }
}
