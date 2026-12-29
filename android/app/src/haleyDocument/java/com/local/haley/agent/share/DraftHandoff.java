package com.local.haley.agent.share;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.security.MessageDigest;
import java.util.Locale;

/**
 * Local, no-send email/message draft handoff. Android-free core.
 *
 * <p>Haley copies one exact app-private artifact (id + SHA-256) into a
 * dedicated share folder, re-verifies the copy, and asks the platform to
 * open the normal share sheet with that one attachment, a subject and a
 * body. The owner picks the app and presses send themselves.
 *
 * <p>Never: recipients (EXTRA_EMAIL/CC/BCC are refused, not filled), more
 * than one attachment, sending, or claiming anything was sent. The only
 * success Haley can report is that the share sheet opened.
 */
public final class DraftHandoff {

  public static final long MAX_BYTES = 8L * 1024 * 1024;
  public static final int MAX_SUBJECT = 120;
  public static final int MAX_BODY = 4000;

  public static final class Artifact {
    public final String id;
    public final String sha256;
    public final String mimeType;
    public final String displayName;
    public final long size;

    public Artifact(String id, String sha256, String mimeType, String displayName, long size) {
      this.id = id;
      this.sha256 = sha256;
      this.mimeType = mimeType;
      this.displayName = displayName;
      this.size = size;
    }
  }

  /** Haley's own artifacts only (generated images, chart exports). */
  public interface Artifacts {
    Artifact current(String id);

    InputStream open(String id) throws IOException;
  }

  /** The dedicated, FileProvider-exposed share folder. */
  public interface ShareFolder {
    /** Fresh file for this handoff; returns an opaque handle. */
    String create(String displayName) throws IOException;

    OutputStream write(String handle) throws IOException;

    InputStream read(String handle) throws IOException;

    void delete(String handle);

    /** content:// URI the FileProvider serves for this handle. */
    String contentUri(String handle);
  }

  /** What the Android layer launches. No recipient fields exist here. */
  public static final class Draft {
    public final String contentUri;
    public final String mimeType;
    public final String subject;
    public final String body;
    public final String chooserTitle;

    public Draft(String contentUri, String mimeType, String subject, String body, String chooserTitle) {
      this.contentUri = contentUri;
      this.mimeType = mimeType;
      this.subject = subject;
      this.body = body;
      this.chooserTitle = chooserTitle;
    }
  }

  public interface Platform {
    boolean isLocked();

    /** True if at least one app can take ACTION_SEND for this type. */
    boolean hasHandler(String mimeType);

    /** Opens the system share sheet with a read grant on the URI only. */
    boolean openChooser(Draft draft);

    /** True if an app handles mailto: compose (ACTION_SENDTO). */
    default boolean hasEmailApp() { return false; }

    /** Opens an email-app picker for one owner-confirmed recipient. Never sends. */
    default boolean openEmailCompose(Draft draft, String recipient) { return false; }
  }

  public enum Status {
    SHARE_SHEET_OPENED, EMAIL_PICKER_OPENED, NEEDS_CONFIRMATION, ATTACHMENT_STAGED, BAD_RECIPIENT, NOT_CONFIRMED,
    NO_EMAIL_APP, CANCELLED, RECIPIENTS_REFUSED, BAD_TEXT, LOCKED, UNKNOWN_ARTIFACT, STALE_ARTIFACT,
    TYPE_NOT_ALLOWED, TOO_LARGE, COPY_FAILED, COPY_MISMATCH, NO_APP, LAUNCH_FAILED
  }

  public static final class Result {
    public final Status status;
    /** What Haley may say. Never claims the message was sent. */
    public final String spoken;
    public final String artifactId;
    public final String sha256;

    public Result(Status status, String spoken, String artifactId, String sha256) {
      this.status = status;
      this.spoken = spoken;
      this.artifactId = artifactId;
      this.sha256 = sha256;
    }
  }

  public static final class Request {
    public final String artifactId;
    public final String expectedSha256;
    public final String subject;
    public final String body;
    /** Must be empty: recipients are the owner's job in the chosen app. */
    public final String[] recipients;

    public Request(String artifactId, String expectedSha256, String subject, String body,
        String... recipients) {
      this.artifactId = artifactId;
      this.expectedSha256 = expectedSha256;
      this.subject = subject;
      this.body = body;
      this.recipients = recipients == null ? new String[0] : recipients;
    }
  }

  private final Artifacts artifacts;
  private final ShareFolder folder;
  private final Platform platform;

  public DraftHandoff(Artifacts artifacts, ShareFolder folder, Platform platform) {
    this.artifacts = artifacts;
    this.folder = folder;
    this.platform = platform;
  }

  public Result open(Request req) {
    if (req.recipients.length > 0) {
      return fail(Status.RECIPIENTS_REFUSED,
          "I do not fill in recipients. Pick them yourself in the app.", req);
    }
    String subject = clean(req.subject);
    String body = clean(req.body);
    if (subject.length() > MAX_SUBJECT || body.length() > MAX_BODY) {
      return fail(Status.BAD_TEXT, "The draft text is too long.", req);
    }
    if (platform.isLocked()) {
      return fail(Status.LOCKED, "Unlock the phone first, then ask me again.", req);
    }
    Staged st = stage(req.artifactId, req.expectedSha256, true);
    if (st.failure != null) return fail(st.failure, st.spoken, req);
    Artifact a = st.artifact;
    String handle = st.handle;
    try {
      Draft d = new Draft(folder.contentUri(handle), a.mimeType, subject, body, "Send with");
      if (!platform.openChooser(d)) {
        folder.delete(handle);
        return fail(Status.LAUNCH_FAILED, "I could not open the share sheet.", req);
      }
      return new Result(Status.SHARE_SHEET_OPENED,
          "I opened the share sheet with the draft and one attachment. Choose an app and "
              + "recipients, then send it yourself. I have not sent anything.",
          a.id, a.sha256);
    } catch (RuntimeException e) {
      folder.delete(handle);
      return fail(Status.LAUNCH_FAILED, "I could not open the share sheet.", req);
    }
  }

  /** An attachment copied into the share folder and verified, or why not. */
  static final class Staged {
    final Status failure;
    final String spoken;
    final Artifact artifact;
    final String handle;

    Staged(Status failure, String spoken, Artifact artifact, String handle) {
      this.failure = failure;
      this.spoken = spoken;
      this.artifact = artifact;
      this.handle = handle;
    }

    static Staged no(Status s, String spoken) { return new Staged(s, spoken, null, null); }
  }

  /** Checks the exact artifact, copies it, verifies the copy and the source again. */
  Staged stage(String artifactId, String expectedSha256, boolean needShareHandler) {
    Artifact a = artifacts.current(artifactId);
    if (a == null) return Staged.no(Status.UNKNOWN_ARTIFACT, "I can not find that file any more.");
    if (!a.sha256.equals(expectedSha256)) {
      return Staged.no(Status.STALE_ARTIFACT, "That file changed since you chose it, so I stopped.");
    }
    if (!allowedType(a.mimeType)) {
      return Staged.no(Status.TYPE_NOT_ALLOWED, "I only attach images and chart data files.");
    }
    if (a.size <= 0 || a.size > MAX_BYTES) {
      return Staged.no(Status.TOO_LARGE, "That file is too large to attach.");
    }
    if (needShareHandler && !platform.hasHandler(a.mimeType)) {
      return Staged.no(Status.NO_APP, "No app on this phone can take that attachment.");
    }

    String handle = null;
    try {
      handle = folder.create(safeName(a.displayName, a.mimeType));
      String copied;
      try (InputStream in = artifacts.open(a.id); OutputStream out = folder.write(handle)) {
        copied = copy(in, out);
      }
      String readBack;
      try (InputStream in = folder.read(handle)) {
        readBack = copy(in, null);
      }
      if (!copied.equals(a.sha256) || !readBack.equals(a.sha256)) {
        folder.delete(handle);
        return Staged.no(Status.COPY_MISMATCH, "The attachment copy did not match, so I stopped.");
      }
      // The source must still be the same file after copying.
      Artifact after = artifacts.current(a.id);
      if (after == null || !after.sha256.equals(a.sha256)) {
        folder.delete(handle);
        return Staged.no(Status.STALE_ARTIFACT, "That file changed while I copied it, so I stopped.");
      }
      return new Staged(null, null, a, handle);
    } catch (IOException | RuntimeException e) {
      if (handle != null) folder.delete(handle);
      return Staged.no(Status.COPY_FAILED, "I could not prepare the attachment.");
    }
  }

  static boolean allowedType(String mime) {
    return "image/png".equals(mime) || "image/jpeg".equals(mime) || "text/csv".equals(mime);
  }

  static String clean(String s) {
    if (s == null) return "";
    return s.replaceAll("[\\u0000-\\u0008\\u000b-\\u001f\\u007f\\u202a-\\u202e\\u2066-\\u2069]", " ")
        .trim();
  }

  static String safeName(String name, String mime) {
    String base = clean(name).replaceAll("[\\\\/:*?\"<>|\\s]+", "-").replaceAll("^[.-]+", "");
    if (base.length() > 60) base = base.substring(0, 60);
    if (base.isEmpty()) base = "haley";
    String ext = mime.equals("image/png") ? ".png" : mime.equals("image/jpeg") ? ".jpg" : ".csv";
    if (!base.toLowerCase(Locale.ROOT).endsWith(ext)) base += ext;
    return base;
  }

  private static String copy(InputStream in, OutputStream out) throws IOException {
    try {
      MessageDigest md = MessageDigest.getInstance("SHA-256");
      byte[] buf = new byte[8192];
      long total = 0;
      int n;
      while ((n = in.read(buf)) > 0) {
        total += n;
        if (total > MAX_BYTES) throw new IOException("too large");
        md.update(buf, 0, n);
        if (out != null) out.write(buf, 0, n);
      }
      StringBuilder sb = new StringBuilder();
      for (byte b : md.digest()) sb.append(String.format("%02x", b));
      return sb.toString();
    } catch (java.security.NoSuchAlgorithmException e) {
      throw new IOException(e);
    }
  }

  private static Result fail(Status s, String spoken, Request req) {
    return new Result(s, spoken, req.artifactId, null);
  }

}
