package com.local.haley.agent.share;

import com.local.haley.agent.share.DraftHandoff.Artifact;
import com.local.haley.agent.share.DraftHandoff.Draft;
import com.local.haley.agent.share.DraftHandoff.Result;
import com.local.haley.agent.share.DraftHandoff.Status;
import java.security.SecureRandom;
import java.util.Locale;
import java.util.function.LongSupplier;
import java.util.regex.Pattern;

/**
 * Owner-reviewed email draft for one exact immutable artifact (e.g. a chart
 * made from a camera capture). Never sends and never claims a send.
 *
 * <p>Flow: {@link #prepare} takes one recipient the owner spoke or typed,
 * normalizes it, and returns a read-back (address spelled out, attachment
 * name and hash prefix). {@link #confirm} applies only to that exact
 * pending draft, only from a fresh dedicated turn, within two minutes, and
 * only if the artifact is unchanged. Then the attachment is copied and
 * verified and an email compose screen opens with that one recipient. The
 * owner reviews and presses send in their email app.
 *
 * <p>Any new prepare, a cancel, or a failed check discards the pending
 * draft; confirmations are single use.
 */
public final class EmailDraftHandoff {

  public static final long CONFIRM_WINDOW_MS = 120_000;
  private static final Pattern EMAIL = Pattern.compile(
      "^[a-z0-9._%+-]{1,64}@[a-z0-9-]{1,63}(\\.[a-z0-9-]{1,63})+$");

  /** Where a confirmation came from; only a fresh dedicated turn counts. */
  public enum Source { DEDICATED_TURN, SAME_TURN, MODEL_OR_CONTENT }

  /** A private checked copy; nothing is shared until the visible launcher accepts it. */
  public static final class StagedReview {
    public final Result result;
    private final DraftHandoff.Staged staged;
    private final Pending review;
    private boolean consumed;

    private StagedReview(Result result, DraftHandoff.Staged staged, Pending review) {
      this.result = result;
      this.staged = staged;
      this.review = review;
    }

    private synchronized boolean consume() {
      if (consumed || staged == null || review == null) return false;
      consumed = true;
      return true;
    }
  }

  private static final class Pending {
    final String token;
    final String artifactId;
    final String sha256;
    final String recipient;
    final String subject;
    final String body;
    final long createdMs;
    final long revision;

    Pending(String token, String artifactId, String sha256, String recipient, String subject,
        String body, long createdMs, long revision) {
      this.token = token;
      this.artifactId = artifactId;
      this.sha256 = sha256;
      this.recipient = recipient;
      this.subject = subject;
      this.body = body;
      this.createdMs = createdMs;
      this.revision = revision;
    }
  }

  private final DraftHandoff core;
  private final DraftHandoff.Artifacts artifacts;
  private final DraftHandoff.ShareFolder folder;
  private final DraftHandoff.Platform platform;
  private final LongSupplier clock;
  private final SecureRandom random = new SecureRandom();
  private Pending pending;
  private long revision;

  public EmailDraftHandoff(DraftHandoff.Artifacts artifacts, DraftHandoff.ShareFolder folder,
      DraftHandoff.Platform platform, LongSupplier clock) {
    this.core = new DraftHandoff(artifacts, folder, platform);
    this.artifacts = artifacts;
    this.folder = folder;
    this.platform = platform;
    this.clock = clock;
  }

  /** Token of the draft awaiting confirmation, or null. */
  public synchronized String pendingToken() {
    return pending == null ? null : pending.token;
  }

  /**
   * Normalizes a spoken or typed address: "Jo Smith at Example dot com"
   * becomes "josmith@example.com". Exactly one address; returns null when
   * it is not one plain address.
   */
  public static String normalizeRecipient(String raw) {
    if (raw == null) return null;
    // Hidden direction or control characters could make the read-back differ from the address.
    if (!DraftHandoff.clean(raw).equals(raw.trim()) || raw.matches("(?s).*[\\u0000-\\u001f].*")) return null;
    String s = DraftHandoff.clean(raw).toLowerCase(Locale.ROOT);
    if (s.startsWith("mailto:")) s = s.substring(7);
    s = s.replaceAll("\\s+at\\s+", "@").replaceAll("\\s+dot\\s+", ".")
        .replaceAll("\\s+(underscore)\\s+", "_").replaceAll("\\s+(dash|hyphen)\\s+", "-")
        .replaceAll("\\s+", "");
    if (s.length() > 254 || !EMAIL.matcher(s).matches()) return null;
    if (s.contains("..") || s.startsWith(".") || s.contains(".@") || s.contains("@-")) return null;
    return s;
  }

  /** Address spelled for TTS so the owner can catch a mishearing. */
  static String spell(String addr) {
    StringBuilder b = new StringBuilder();
    String[] parts = addr.split("@", 2);
    for (char c : parts[0].toCharArray()) {
      if (b.length() > 0) b.append(' ');
      b.append(c == '.' ? "dot" : c == '_' ? "underscore" : c == '-' ? "dash" : String.valueOf(c));
    }
    b.append(", at ").append(parts[1].replace(".", " dot "));
    return b.toString();
  }

  public synchronized Result prepare(String artifactId, String expectedSha256, String recipientRaw, String subject,
      String body) {
    pending = null;
    revision++;
    String to = normalizeRecipient(recipientRaw);
    if (to == null) {
      return new Result(Status.BAD_RECIPIENT,
          "I did not get one clear email address. Say it again, like name at example dot com.",
          artifactId, null);
    }
    String sub = DraftHandoff.clean(subject), bod = DraftHandoff.clean(body);
    if (sub.length() > DraftHandoff.MAX_SUBJECT || bod.length() > DraftHandoff.MAX_BODY) {
      return new Result(Status.BAD_TEXT, "The draft text is too long.", artifactId, null);
    }
    Artifact a = artifacts.current(artifactId);
    if (a == null) return new Result(Status.UNKNOWN_ARTIFACT, "I can not find that file any more.", artifactId, null);
    if (!a.sha256.equals(expectedSha256)) {
      return new Result(Status.STALE_ARTIFACT, "That file changed since you chose it, so I stopped.",
          artifactId, null);
    }
    if (!DraftHandoff.allowedType(a.mimeType)) {
      return new Result(Status.TYPE_NOT_ALLOWED, "I only attach images and chart data files.", artifactId, null);
    }
    byte[] t = new byte[12];
    random.nextBytes(t);
    StringBuilder tok = new StringBuilder();
    for (byte x : t) tok.append(String.format("%02x", x));
    pending = new Pending(tok.toString(), a.id, a.sha256, to, sub, bod, clock.getAsLong(), revision);
    return new Result(Status.NEEDS_CONFIRMATION,
        "Draft an email to " + spell(to) + ", with " + a.displayName + " attached, file "
            + a.sha256.substring(0, 8) + "? I will open it for you to check and send yourself. "
            + "Say yes to open the draft, or no.",
        a.id, a.sha256);
  }

  public synchronized void cancel() {
    revision++;
    pending = null;
  }

  /** Compatibility API used by simple callers; performs snapshot copy and launch. */
  public Result confirm(String token, boolean yes, Source source) {
    return launch(stageReview(token, yes, source));
  }

  /** Worker-thread stage. No Android activity is launched here. */
  public StagedReview stageReview(String token, boolean yes, Source source) {
    Pending p;
    synchronized (this) {
      p = pending;
      pending = null;
    }
    if (p == null || token == null || !p.token.equals(token)) {
      return refused(Status.NOT_CONFIRMED, "There is no draft waiting for that answer.", null);
    }
    if (!yes) return refused(Status.CANCELLED, "Okay, no draft.", p);
    if (source != Source.DEDICATED_TURN) {
      return refused(Status.NOT_CONFIRMED, "I need you to confirm in a separate answer. Ask me again.", p);
    }
    if (expired(p)) {
      return refused(Status.NOT_CONFIRMED, "That took too long, so I dropped the draft. Ask again.", p);
    }
    if (platform.isLocked()) {
      return refused(Status.LOCKED, "Unlock the phone first, then ask me again.", p);
    }
    if (!platform.hasEmailApp()) {
      return refused(Status.NO_EMAIL_APP,
          "No email app here can open a draft. You can use the share sheet and add the recipient yourself.", p);
    }
    DraftHandoff.Staged copy = core.stage(p.artifactId, p.sha256, false);
    if (copy.failure != null) return refused(copy.failure, copy.spoken, p);
    return new StagedReview(
        new Result(Status.ATTACHMENT_STAGED, "Attachment copy verified.", p.artifactId, p.sha256),
        copy, p);
  }

  private StagedReview refused(Status code, String spoken, Pending p) {
    return new StagedReview(new Result(code, spoken, p == null ? null : p.artifactId, null), null, null);
  }

  private boolean expired(Pending p) {
    long age = clock.getAsLong() - p.createdMs;
    return age < 0 || age > CONFIRM_WINDOW_MS;
  }

  /** Discard on any screen, route, lifecycle, or workflow change before dispatch. */
  public void discard(StagedReview request) {
    if (request != null && request.consume()) folder.delete(request.staged.handle);
  }

  /** UI-thread only. The caller must still own the same visible document review. */
  public synchronized Result launch(StagedReview request) {
    if (request == null) return refused(Status.NOT_CONFIRMED, "No draft available.", null).result;
    if (request.staged == null) return request.result;
    if (!request.consume()) return refused(Status.NOT_CONFIRMED, "That draft was already used.", null).result;
    Pending p = request.review;
    DraftHandoff.Staged st = request.staged;
    if (p.revision != revision || expired(p) || platform.isLocked()) {
      folder.delete(st.handle);
      return refused(Status.NOT_CONFIRMED, "That review is no longer active, so nothing was opened.", p).result;
    }
    try {
      Draft d = new Draft(folder.contentUri(st.handle), st.artifact.mimeType, p.subject, p.body, "Email with");
      if (!platform.openEmailCompose(d, p.recipient)) {
        folder.delete(st.handle);
        return refused(Status.LAUNCH_FAILED, "No verified email compose target could open the attachment.", p).result;
      }
    } catch (RuntimeException e) {
      folder.delete(st.handle);
      return refused(Status.LAUNCH_FAILED, "I could not open the email draft.", p).result;
    }
    return new Result(Status.EMAIL_PICKER_OPENED,
        "I opened the email app picker with a draft to " + p.recipient + " and the file. Pick your "
            + "email app, check the recipient and attachment are there, then send it yourself. "
            + "I have not sent anything.",
        p.artifactId, p.sha256);
  }
}