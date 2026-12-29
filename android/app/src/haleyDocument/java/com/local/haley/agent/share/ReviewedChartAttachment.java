package com.local.haley.agent.share;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.ByteBuffer;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Arrays;
import java.util.function.BooleanSupplier;

/** One in-memory reviewed chart, scoped to its currently open document. */
public final class ReviewedChartAttachment implements DraftHandoff.Artifacts {
  private static final byte[] PNG = {(byte) 0x89, 'P', 'N', 'G', 13, 10, 26, 10};
  private static final int MAX_DIMENSION = 4096;
  private final byte[] bytes;
  private final DraftHandoff.Artifact entry;
  private final BooleanSupplier currentDocument;

  private ReviewedChartAttachment(byte[] bytes, String digest, BooleanSupplier currentDocument) {
    this.bytes = bytes;
    this.entry = new DraftHandoff.Artifact("reviewed-chart", digest, "image/png", "Reviewed chart.png", bytes.length);
    this.currentDocument = currentDocument;
  }

  public static ReviewedChartAttachment create(byte[] supplied, String expected, BooleanSupplier currentDocument) {
    if (supplied == null || supplied.length < 45 || supplied.length > DraftHandoff.MAX_BYTES ||
        expected == null || !expected.matches("[a-f0-9]{64}")) return null;
    byte[] snapshot = supplied.clone();
    if (!Arrays.equals(Arrays.copyOf(snapshot, PNG.length), PNG)) return null;
    ByteBuffer header = ByteBuffer.wrap(snapshot);
    if (header.getInt(8) != 13 || header.getInt(12) != 0x49484452) return null; // IHDR
    int width = header.getInt(16), height = header.getInt(20);
    if (width < 1 || width > MAX_DIMENSION || height < 1 || height > MAX_DIMENSION) return null;
    if (!digest(snapshot).equals(expected)) return null;
    return new ReviewedChartAttachment(snapshot, expected, currentDocument);
  }

  private static String digest(byte[] bytes) {
    try {
      final char[] hex = "0123456789abcdef".toCharArray();
      final byte[] sha = MessageDigest.getInstance("SHA-256").digest(bytes);
      final StringBuilder out = new StringBuilder(64);
      for (byte b : sha) out.append(hex[(b & 0xff) >>> 4]).append(hex[b & 15]);
      return out.toString();
    } catch (NoSuchAlgorithmException impossible) {
      throw new IllegalStateException(impossible);
    }
  }

  public DraftHandoff.Artifact entry() { return entry; }

  @Override public DraftHandoff.Artifact current(String id) {
    return entry.id.equals(id) && currentDocument.getAsBoolean() ? entry : null;
  }

  @Override public InputStream open(String id) throws IOException {
    if (current(id) == null) throw new IOException("stale chart");
    return new ByteArrayInputStream(bytes);
  }
}
