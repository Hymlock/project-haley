package com.local.haley.agent.capture;

import com.local.haley.agent.ocr.OcrTableAdapter;
import com.local.haley.agent.share.DraftHandoff;
import java.io.IOException;
import java.io.InputStream;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.HashMap;
import java.util.Map;

/**
 * Captures for the camera -> OCR -> chart workflow. Android-free core.
 *
 * <p>A capture exists only if Haley's own visible camera screen took it for
 * the current workflow: {@link #begin} issues one ticket (random token and
 * file name in app-private storage) when the owner opens the camera; the
 * camera screen writes exactly that file and calls {@link #complete}. The
 * capture id + SHA-256 is then immutable; {@link #current} re-hashes the
 * file on every call, so a changed or deleted file is never served.
 *
 * <p>Refused: results for an old, cancelled, expired or lock-invalidated
 * ticket, wrong workflow, empty or oversized files, anything that is not a
 * JPEG/PNG, and images whose decoded size is out of bounds. Nothing here
 * reads shared storage or other apps' files, and nothing runs while the
 * camera screen is not visible.
 */
public final class DocumentCaptureRegistry implements OcrTableAdapter.Captures {

  public static final long MAX_BYTES = 12L * 1024 * 1024;
  public static final int MAX_SIDE = 8192;
  public static final int MIN_SIDE = 64;
  public static final long TICKET_MS = 5 * 60_000L;

  /** App-private capture folder (noBackupFilesDir/captures on Android). */
  public interface Files {
    /** Opens the file for reading, or throws if it is missing. */
    InputStream open(String name) throws IOException;

    long length(String name);

    void delete(String name);

    /** Decoded width/height without decoding pixels, or null if not an image. */
    int[] bounds(String name);
  }

  public static final class Ticket {
    public final String token;
    public final String workflowId;
    public final String fileName;
    final long issuedMs;

    Ticket(String token, String workflowId, String fileName, long issuedMs) {
      this.token = token;
      this.workflowId = workflowId;
      this.fileName = fileName;
      this.issuedMs = issuedMs;
    }
  }

  public enum Status { OK, NO_TICKET, STALE_TICKET, EXPIRED, LOCKED, EMPTY, TOO_LARGE, NOT_IMAGE,
    BAD_SIZE, READ_FAILED }

  public static final class Result {
    public final Status status;
    public final String captureId;
    public final String sha256;
    public final String mimeType;

    Result(Status status, String captureId, String sha256, String mimeType) {
      this.status = status;
      this.captureId = captureId;
      this.sha256 = sha256;
      this.mimeType = mimeType;
    }

    static Result no(Status s) { return new Result(s, null, null, null); }
  }

  private static final class Entry {
    final String workflowId;
    final String fileName;
    final String sha256;
    final String mimeType;

    Entry(String workflowId, String fileName, String sha256, String mimeType) {
      this.workflowId = workflowId;
      this.fileName = fileName;
      this.sha256 = sha256;
      this.mimeType = mimeType;
    }
  }

  private final Files files;
  private final SecureRandom random = new SecureRandom();
  private final Map<String, Entry> captures = new HashMap<>();
  private Ticket pending;
  private String activeWorkflow;

  public DocumentCaptureRegistry(Files files) {
    this.files = files;
  }

  /** Starts (or replaces) the workflow this registry serves; drops older captures. */
  public synchronized void startWorkflow(String workflowId) {
    endWorkflow();
    activeWorkflow = workflowId;
  }

  /** Ends the workflow: cancels the ticket and deletes its captures. */
  public synchronized void endWorkflow() {
    invalidatePending();
    for (Entry e : captures.values()) files.delete(e.fileName);
    captures.clear();
    activeWorkflow = null;
  }

  /** The owner opened the visible camera screen for the active workflow. */
  public synchronized Ticket begin(String workflowId, long nowMs) {
    if (activeWorkflow == null || !activeWorkflow.equals(workflowId)) return null;
    invalidatePending();
    String token = hex(16);
    pending = new Ticket(token, workflowId, "cap-" + hex(8) + ".img", nowMs);
    return pending;
  }

  /** Cancel, screen lock, camera screen left before the photo: the ticket dies. */
  public synchronized void invalidatePending() {
    if (pending != null) files.delete(pending.fileName);
    pending = null;
  }

  /** Invalidate only this camera instance's ticket, never a newer session. */
  public synchronized void invalidatePending(String token) {
    if (pending != null && pending.token.equals(token)) invalidatePending();
  }

  /** The camera screen finished writing ticket.fileName. */
  public synchronized Result complete(String token, long nowMs, boolean locked) {
    Ticket t = pending;
    if (t == null) return Result.no(Status.NO_TICKET);
    if (!t.token.equals(token)) return Result.no(Status.STALE_TICKET);
    pending = null; // single use from here on
    if (locked) {
      files.delete(t.fileName);
      return Result.no(Status.LOCKED);
    }
    if (nowMs - t.issuedMs > TICKET_MS || !t.workflowId.equals(activeWorkflow)) {
      files.delete(t.fileName);
      return Result.no(Status.EXPIRED);
    }
    long len = files.length(t.fileName);
    if (len <= 0) {
      files.delete(t.fileName);
      return Result.no(Status.EMPTY);
    }
    if (len > MAX_BYTES) {
      files.delete(t.fileName);
      return Result.no(Status.TOO_LARGE);
    }
    String mime;
    String sha;
    try (InputStream in = files.open(t.fileName)) {
      byte[] head = new byte[8];
      int n = in.readNBytes(head, 0, 8);
      mime = sniff(head, n);
      if (mime == null) {
        files.delete(t.fileName);
        return Result.no(Status.NOT_IMAGE);
      }
    } catch (IOException e) {
      files.delete(t.fileName);
      return Result.no(Status.READ_FAILED);
    }
    int[] b = files.bounds(t.fileName);
    if (b == null || b[0] < MIN_SIDE || b[1] < MIN_SIDE || b[0] > MAX_SIDE || b[1] > MAX_SIDE) {
      files.delete(t.fileName);
      return Result.no(b == null ? Status.NOT_IMAGE : Status.BAD_SIZE);
    }
    sha = hash(t.fileName);
    if (sha == null) {
      files.delete(t.fileName);
      return Result.no(Status.READ_FAILED);
    }
    String id = "doc-" + hex(8);
    captures.put(id, new Entry(t.workflowId, t.fileName, sha, mime));
    return new Result(Status.OK, id, sha, mime);
  }

  /** For OCR: only active-workflow captures whose bytes still match. */
  @Override
  public synchronized OcrTableAdapter.Capture current(String id) {
    Entry e = captures.get(id);
    if (e == null || !e.workflowId.equals(activeWorkflow)) return null;
    String now = hash(e.fileName);
    if (now == null) {
      captures.remove(id);
      return null;
    }
    // A changed file reports its new hash, so any expected-hash check fails.
    return new OcrTableAdapter.Capture(id, now, now.equals(e.sha256));
  }

  /** Private file name for a capture, for the OCR recognizer. */
  public synchronized String fileName(String id) {
    Entry e = captures.get(id);
    return e == null || !e.workflowId.equals(activeWorkflow) ? null : e.fileName;
  }

  /**
   * The original document as an email/share attachment: same id, the
   * current hash (a changed file reports its new hash, so a draft bound to
   * the captured hash is refused), and the bytes of exactly that file.
   */
  public DraftHandoff.Artifacts asAttachments() {
    return new DraftHandoff.Artifacts() {
      @Override
      public DraftHandoff.Artifact current(String id) {
        synchronized (DocumentCaptureRegistry.this) {
          Entry e = captures.get(id);
          if (e == null || !e.workflowId.equals(activeWorkflow)) return null;
          String now = hash(e.fileName);
          if (now == null) return null;
          return new DraftHandoff.Artifact(id, now, e.mimeType, "Document photo", files.length(e.fileName));
        }
      }

      @Override
      public InputStream open(String id) throws IOException {
        synchronized (DocumentCaptureRegistry.this) {
          Entry e = captures.get(id);
          if (e == null || !e.workflowId.equals(activeWorkflow)) throw new IOException("no capture");
          return files.open(e.fileName);
        }
      }
    };
  }

  static String sniff(byte[] h, int n) {
    if (n >= 3 && (h[0] & 0xff) == 0xFF && (h[1] & 0xff) == 0xD8 && (h[2] & 0xff) == 0xFF) return "image/jpeg";
    if (n >= 8 && (h[0] & 0xff) == 0x89 && h[1] == 'P' && h[2] == 'N' && h[3] == 'G'
        && h[4] == 0x0D && h[5] == 0x0A && h[6] == 0x1A && h[7] == 0x0A) return "image/png";
    return null;
  }

  private String hash(String name) {
    try (InputStream in = files.open(name)) {
      MessageDigest md = MessageDigest.getInstance("SHA-256");
      byte[] buf = new byte[8192];
      long total = 0;
      int r;
      while ((r = in.read(buf)) > 0) {
        total += r;
        if (total > MAX_BYTES) return null;
        md.update(buf, 0, r);
      }
      StringBuilder sb = new StringBuilder();
      for (byte x : md.digest()) sb.append(String.format("%02x", x));
      return sb.toString();
    } catch (IOException | java.security.NoSuchAlgorithmException e) {
      return null;
    }
  }

  private String hex(int bytes) {
    byte[] b = new byte[bytes];
    random.nextBytes(b);
    StringBuilder sb = new StringBuilder();
    for (byte x : b) sb.append(String.format("%02x", x));
    return sb.toString();
  }
}
