package com.local.haley.agent.export;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Set;

/**
 * Copies one Haley-generated PNG, byte for byte, into a folder the owner
 * granted through the Android folder picker. Android-free core so it can be
 * tested on a host JVM; {@link AndroidSafStore} supplies the real provider.
 *
 * <p>Rules: the grant handle is resolved natively to the exact current tree
 * (never a model-chosen URI); read/write scope, source identity/version,
 * lock state and revocation are rechecked immediately before the write; the
 * file name is unique and never overwrites; bytes are verified by re-reading
 * the new document; any failure after creation deletes the new document and
 * reports failure. First slice: unchanged PNG only, no re-encoding.
 */
public final class SafExportWriter {

  /** Resolves an opaque grant handle to the current persisted tree. */
  public interface Grants {
    /** Null if the handle is unknown or Android no longer holds the grant. */
    TreeGrant resolve(String grantHandle);
  }

  public static final class TreeGrant {
    public final String treeUri;
    public final boolean canRead;
    public final boolean canWrite;

    public TreeGrant(String treeUri, boolean canRead, boolean canWrite) {
      this.treeUri = treeUri;
      this.canRead = canRead;
      this.canWrite = canWrite;
    }
  }

  /** Haley's generated-artifact catalog. */
  public interface Artifacts {
    /** Null if the id no longer exists. */
    Artifact current(String id);
  }

  public static final class Artifact {
    public final String id;
    public final String contentVersion;
    public final String mimeType;
    public final byte[] bytes;

    public Artifact(String id, String contentVersion, String mimeType, byte[] bytes) {
      this.id = id;
      this.contentVersion = contentVersion;
      this.mimeType = mimeType;
      this.bytes = bytes;
    }
  }

  /** The document provider, scoped to trees. */
  public interface Store {
    Set<String> childNames(String treeUri) throws IOException;

    /**
     * Create exactly [displayName] in the tree. Return null if a document
     * with that name already exists or the provider renamed it.
     */
    String createExact(String treeUri, String mimeType, String displayName) throws IOException;

    /** True only if [documentUri] is a descendant of [treeUri]. */
    boolean isInsideTree(String treeUri, String documentUri) throws IOException;

    OutputStream openWrite(String documentUri) throws IOException;

    InputStream openRead(String documentUri) throws IOException;

    void delete(String documentUri) throws IOException;
  }

  public interface Device {
    boolean isLocked();

    boolean cancelRequested();
  }

  public static final class Request {
    public final String grantHandle;
    public final String sourceId;
    public final String expectedVersion;
    public final String expectedSha256;
    public final String format;
    public final String baseName;

    public Request(String grantHandle, String sourceId, String expectedVersion,
        String expectedSha256, String format, String baseName) {
      this.grantHandle = grantHandle;
      this.sourceId = sourceId;
      this.expectedVersion = expectedVersion;
      this.expectedSha256 = expectedSha256;
      this.format = format;
      this.baseName = baseName;
    }
  }

  public enum Status {
    OK, UNSUPPORTED_FORMAT, LOCKED, REVOKED, NO_WRITE_SCOPE, STALE_SOURCE, NOT_PNG, NOT_WAV,
    NAME_EXHAUSTED, OUTSIDE_TREE, WRITE_FAILED, CANCELLED, READBACK_MISMATCH, TREE_CHANGED
  }

  public static final class Result {
    public final Status status;
    /** Receipt keys match the Dart routine effect check. Empty unless OK. */
    public final Map<String, Object> receipt;

    Result(Status status, Map<String, Object> receipt) {
      this.status = status;
      this.receipt = receipt;
    }

    static Result fail(Status s) {
      return new Result(s, new LinkedHashMap<>());
    }
  }

  static final byte[] PNG_SIGNATURE = {(byte) 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A};
  static final byte[] PDF_SIGNATURE = {'%', 'P', 'D', 'F', '-'};
  static final int MAX_NAME_TRIES = 100;
  static final int MAX_BYTES = 64 * 1024 * 1024;

  private final Grants grants;
  private final Artifacts artifacts;
  private final Store store;
  private final Device device;

  public SafExportWriter(Grants grants, Artifacts artifacts, Store store, Device device) {
    this.grants = grants;
    this.artifacts = artifacts;
    this.store = store;
    this.device = device;
  }

  public Result export(Request r) {
    if (!"png".equals(r.format) && !"wav".equals(r.format) && !"pdf".equals(r.format)
        && !"txt".equals(r.format) && !"csv".equals(r.format)) {
      return Result.fail(Status.UNSUPPORTED_FORMAT);
    }
    String extension = r.format;
    String mimeType = switch (r.format) {
      case "png" -> "image/png";
      case "wav" -> "audio/wav";
      case "csv" -> "text/csv";
      case "pdf" -> "application/pdf";
      default -> "text/plain";
    };
    Status pre = recheck(r, null);
    if (pre != null) return Result.fail(pre);
    TreeGrant tree = grants.resolve(r.grantHandle);
    Artifact source = artifacts.current(r.sourceId);
    if (tree == null) return Result.fail(Status.REVOKED);
    if (source == null || !r.expectedVersion.equals(source.contentVersion)) {
      return Result.fail(Status.STALE_SOURCE);
    }
    byte[] bytes = source.bytes.clone();
    String sha = sha256(bytes);

    String doc = null, saved = null;
    try {
      // Unique, non-overwriting name.
      String base = cleanName(r.baseName);
      Set<String> existing = store.childNames(tree.treeUri);
      for (int i = 1; i <= MAX_NAME_TRIES && doc == null; i++) {
        String name = i == 1 ? base + "." + extension : base + "-" + i + "." + extension;
        if (existing.contains(name)) continue;
        Status now = recheck(r, tree.treeUri); // immediately before create
        if (now != null) return Result.fail(now);
        doc = store.createExact(tree.treeUri, mimeType, name);
        saved = name;
      }
      if (doc == null) return Result.fail(Status.NAME_EXHAUSTED);
      if (!store.isInsideTree(tree.treeUri, doc)) return discard(doc, Status.OUTSIDE_TREE);

      Status beforeWrite = recheck(r, tree.treeUri);
      if (beforeWrite != null) return discard(doc, beforeWrite);
      try (OutputStream out = store.openWrite(doc)) {
        out.write(bytes);
        out.flush();
      }
      if (device.cancelRequested()) return discard(doc, Status.CANCELLED);

      byte[] back;
      try (InputStream in = store.openRead(doc)) {
        back = readBounded(in);
      }
      if (back == null || !Arrays.equals(back, bytes) || !sha.equals(sha256(back))) {
        return discard(doc, Status.READBACK_MISMATCH);
      }
      Status after = recheck(r, tree.treeUri);
      if (after != null) return discard(doc, after);

      Map<String, Object> receipt = new LinkedHashMap<>();
      receipt.put("folderGrant", r.grantHandle);
      receipt.put("format", extension);
      receipt.put("documentUri", doc);
      receipt.put("displayName", saved); // numbered when the name asked for was taken
      receipt.put("bytesWritten", back.length);
      receipt.put("sha256", sha);
      receipt.put("sourceId", source.id);
      receipt.put("sourceFormat", extension);
      receipt.put("sourceSha256", sha);
      receipt.put("reencodeVerified", false);
      receipt.put("overwrote", false);
      return new Result(Status.OK, receipt);
    } catch (IOException | RuntimeException e) {
      return doc == null ? Result.fail(Status.WRITE_FAILED) : discard(doc, Status.WRITE_FAILED);
    }
  }

  private static boolean isPlainText(byte[] bytes) {
    try {
      String text = java.nio.charset.StandardCharsets.UTF_8.newDecoder()
          .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
          .decode(java.nio.ByteBuffer.wrap(bytes)).toString();
      return text.indexOf(0) < 0;
    } catch (java.nio.charset.CharacterCodingException e) {
      return false;
    }
  }

  /** Null if everything still holds; otherwise the reason to stop. */
  private Status recheck(Request r, String expectedTree) {
    if (device.cancelRequested()) return Status.CANCELLED;
    if (device.isLocked()) return Status.LOCKED;
    TreeGrant g = grants.resolve(r.grantHandle);
    if (g == null) return Status.REVOKED;
    if (expectedTree != null && !expectedTree.equals(g.treeUri)) return Status.TREE_CHANGED;
    if (!g.canRead || !g.canWrite) return Status.NO_WRITE_SCOPE;
    Artifact a = artifacts.current(r.sourceId);
    if (a == null || !a.contentVersion.equals(r.expectedVersion)) return Status.STALE_SOURCE;
    boolean formatOk;
    if ("wav".equals(r.format)) {
      formatOk = "audio/wav".equals(a.mimeType) && WavFormat.isWav(a.bytes);
      if (!formatOk) return Status.NOT_WAV; // never mislabel a WAV failure
    } else if ("txt".equals(r.format) || "csv".equals(r.format)) {
      // Compatibility for the pending text exports: strict UTF-8,
      // no NUL, same byte bound. No signature exists for text formats.
      formatOk = ("csv".equals(r.format) ? "text/csv" : "text/plain").equals(a.mimeType)
          && a.bytes.length <= MAX_BYTES && isPlainText(a.bytes);
      if (!formatOk) return Status.UNSUPPORTED_FORMAT;
    } else if ("pdf".equals(r.format)) {
      // A PDF laid out by Haley from reviewed text (document translation).
      formatOk = "application/pdf".equals(a.mimeType) && a.bytes.length >= PDF_SIGNATURE.length
          && Arrays.equals(Arrays.copyOf(a.bytes, PDF_SIGNATURE.length), PDF_SIGNATURE);
      if (!formatOk) return Status.UNSUPPORTED_FORMAT;
    } else {
      formatOk = "image/png".equals(a.mimeType) && a.bytes.length >= 8
          && Arrays.equals(Arrays.copyOf(a.bytes, 8), PNG_SIGNATURE);
      if (!formatOk || a.bytes.length > MAX_BYTES) return Status.NOT_PNG;
    }
    if (a.bytes.length > MAX_BYTES) return Status.STALE_SOURCE;
    if (!sha256(a.bytes).equals(r.expectedSha256)) return Status.STALE_SOURCE;
    return null;
  }

  private Result discard(String doc, Status s) {
    try {
      store.delete(doc);
    } catch (IOException | RuntimeException ignored) {
      // The failure is still reported; the owner is told the copy is unverified.
    }
    return Result.fail(s);
  }

  public static String cleanName(String in) {
    String s = in == null ? "" : in.replaceAll("[\\\\/:*?\"<>|\\p{Cntrl}\\u202A-\\u202E\\u2066-\\u2069]", " ")
        .replaceAll("\\s+", " ").trim();
    if (s.toLowerCase().endsWith(".png")) s = s.substring(0, s.length() - 4).trim();
    if (s.isEmpty() || s.startsWith(".")) s = "haley-image";
    return cut(s, 80);
  }

  /**
   * A picture's or sound's name in her library: cleaned like a file name, but whole (her request,
   * which can be long); only past 240 letters cut, and then at a word. At 80 it lost the end of
   * requests mid-word ("with mountain", RedMagic, Dec 31).
   */
  public static String cleanLabel(String in) {
    String s = in == null ? "" : in.replaceAll("[\\\\/:*?\"<>|\\p{Cntrl}\\u202A-\\u202E\\u2066-\\u2069]", " ")
        .replaceAll("\\s+", " ").trim();
    if (s.toLowerCase().endsWith(".png")) s = s.substring(0, s.length() - 4).trim();
    if (s.isEmpty() || s.startsWith(".")) s = "haley-image";
    return cut(s, 240);
  }

  /** At most [max] letters, cut at the last word that fits when there is one. */
  static String cut(String s, int max) {
    if (s.length() <= max) return s;
    int space = s.lastIndexOf(' ', max);
    return (space > max / 2 ? s.substring(0, space) : s.substring(0, max)).trim();
  }

  private static byte[] readBounded(InputStream in) throws IOException {
    ByteArrayOutputStream out = new ByteArrayOutputStream();
    byte[] buf = new byte[64 * 1024];
    int n;
    while ((n = in.read(buf)) > 0) {
      out.write(buf, 0, n);
      if (out.size() > MAX_BYTES) return null;
    }
    return out.toByteArray();
  }

  public static String sha256(byte[] b) {
    try {
      byte[] d = MessageDigest.getInstance("SHA-256").digest(b);
      StringBuilder sb = new StringBuilder(64);
      for (byte x : d) sb.append(String.format("%02x", x));
      return sb.toString();
    } catch (NoSuchAlgorithmException e) {
      throw new IllegalStateException(e);
    }
  }
}
