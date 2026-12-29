import com.local.haley.agent.share.DraftHandoff;
import com.local.haley.agent.share.DraftHandoff.*;
import com.local.haley.agent.share.EmailDraftHandoff;
import com.local.haley.agent.share.EmailDraftHandoff.Source;
import java.io.*;
import java.security.MessageDigest;
import java.util.*;

/** Host test: reviewed, no-auto-send email draft. Synthetic data, .invalid addresses only. */
public final class EmailDraftHandoffTest {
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

  static final Map<String, byte[]> bytes = new HashMap<>();

  static final class Store implements Artifacts {
    public Artifact current(String id) {
      byte[] b = bytes.get(id);
      if (b == null) return null;
      try {
        return new Artifact(id, sha(b), "image/png", "Rain chart", b.length);
      } catch (Exception e) {
        throw new RuntimeException(e);
      }
    }

    public InputStream open(String id) { return new ByteArrayInputStream(bytes.get(id)); }
  }

  static final class Folder implements ShareFolder {
    final Map<String, ByteArrayOutputStream> files = new HashMap<>();
    int n;

    public String create(String name) {
      String h = "h" + (++n) + "/" + name;
      files.put(h, new ByteArrayOutputStream());
      return h;
    }

    public OutputStream write(String h) { return files.get(h); }

    public InputStream read(String h) { return new ByteArrayInputStream(files.get(h).toByteArray()); }

    public void delete(String h) { files.remove(h); }

    public String contentUri(String h) { return "content://test.haleyshare/share/" + h; }
  }

  static final class Phone implements Platform {
    boolean email = true, launches = true, locked;
    int composeCalls;
    String lastRecipient;
    Draft lastDraft;

    public boolean isLocked() { return locked; }

    public boolean hasHandler(String m) { return true; }

    public boolean openChooser(Draft d) { throw new AssertionError("email flow must not use the plain chooser"); }

    @Override public boolean hasEmailApp() { return email; }

    @Override public boolean openEmailCompose(Draft d, String to) {
      composeCalls++;
      lastDraft = d;
      lastRecipient = to;
      return launches;
    }
  }

  public static void main(String[] args) throws Exception {
    byte[] png = {(byte) 0x89, 'P', 'N', 'G', 4, 5};
    bytes.put("chart1", png);
    String h = sha(png);
    long[] now = {1_000_000};
    Folder f = new Folder();
    Phone p = new Phone();
    EmailDraftHandoff e = new EmailDraftHandoff(new Store(), f, p, () -> now[0]);

    check("jo.smith@example.invalid".equals(EmailDraftHandoff.normalizeRecipient(" Jo dot Smith at Example dot invalid ")),
        "spoken address normalized");
    check(EmailDraftHandoff.normalizeRecipient("a@x.invalid, b@x.invalid") == null
        && EmailDraftHandoff.normalizeRecipient("a@x.invalid;b@x.invalid") == null
        && EmailDraftHandoff.normalizeRecipient("no-at-sign") == null
        && EmailDraftHandoff.normalizeRecipient("a@b") == null
        && EmailDraftHandoff.normalizeRecipient("a..b@x.invalid") == null, "anything but one plain address refused");
    check(EmailDraftHandoff.normalizeRecipient("x@ex‮ample.invalid") == null, "bidi tricks in the address refused");

    Result r = e.prepare("chart1", h, "jo dot smith at example dot invalid", "Rain", "Chart from my notebook.");
    check(r.status == Status.NEEDS_CONFIRMATION && r.spoken.contains("j o dot s m i t h, at example dot invalid")
        && r.spoken.contains(h.substring(0, 8)) && p.composeCalls == 0,
        "read-back spells recipient and cites the file; nothing opened yet");
    String tok = e.pendingToken();
    check(e.confirm(tok, true, Source.SAME_TURN).status == Status.NOT_CONFIRMED && e.pendingToken() == null
        && p.composeCalls == 0, "same-turn yes refused and the draft dropped");

    e.prepare("chart1", h, "jo@example.invalid", "Rain", "");
    tok = e.pendingToken();
    check(e.confirm(tok, true, Source.MODEL_OR_CONTENT).status == Status.NOT_CONFIRMED, "model/content yes refused");

    e.prepare("chart1", h, "jo@example.invalid", "Rain", "");
    tok = e.pendingToken();
    Result ok = e.confirm(tok, true, Source.DEDICATED_TURN);
    check(ok.status == Status.EMAIL_PICKER_OPENED && p.lastRecipient.equals("jo@example.invalid")
        && p.lastDraft.contentUri.startsWith("content://") && ok.sha256.equals(h),
        "fresh-turn yes opens the compose screen with exactly that recipient and file");
    check(ok.spoken.contains("I have not sent anything") && !ok.spoken.toLowerCase().contains("email sent")
        && !ok.spoken.toLowerCase().contains("opened an email draft") && ok.spoken.contains("check the recipient and attachment"),
        "receipt never claims a send or a compose screen Haley can not see");
    check(e.confirm(tok, true, Source.DEDICATED_TURN).status == Status.NOT_CONFIRMED && p.composeCalls == 1,
        "confirmation is single use");

    e.prepare("chart1", h, "jo@example.invalid", "Rain", "");
    String old = e.pendingToken();
    e.prepare("chart1", h, "pat@example.invalid", "Rain", "");
    check(e.confirm(old, true, Source.DEDICATED_TURN).status == Status.NOT_CONFIRMED && p.composeCalls == 1,
        "changed recipient: the old confirmation no longer applies");

    e.prepare("chart1", h, "jo@example.invalid", "Rain", "");
    tok = e.pendingToken();
    e.cancel();
    check(e.confirm(tok, true, Source.DEDICATED_TURN).status == Status.NOT_CONFIRMED && p.composeCalls == 1,
        "cancel discards the draft");
    e.prepare("chart1", h, "jo@example.invalid", "Rain", "");
    check(e.confirm(e.pendingToken(), false, Source.DEDICATED_TURN).status == Status.CANCELLED, "no means no draft");

    e.prepare("chart1", h, "jo@example.invalid", "Rain", "");
    tok = e.pendingToken();
    now[0] += EmailDraftHandoff.CONFIRM_WINDOW_MS + 1;
    check(e.confirm(tok, true, Source.DEDICATED_TURN).status == Status.NOT_CONFIRMED, "late yes refused");

    e.prepare("chart1", h, "jo@example.invalid", "Rain", "");
    tok = e.pendingToken();
    bytes.put("chart1", new byte[] {1, 2, 3});
    check(e.confirm(tok, true, Source.DEDICATED_TURN).status == Status.STALE_ARTIFACT && p.composeCalls == 1,
        "source changed after read-back: refused");
    bytes.put("chart1", png);
    check(e.prepare("chart1", "00".repeat(32), "jo@example.invalid", "", "").status == Status.STALE_ARTIFACT
        && e.pendingToken() == null, "stale hash at prepare refused");
    check(e.prepare("gone", h, "jo@example.invalid", "", "").status == Status.UNKNOWN_ARTIFACT, "unknown file refused");
    check(e.prepare("chart1", h, "jo and pat", "", "").status == Status.BAD_RECIPIENT, "unclear recipient asked again");

    p.email = false;
    e.prepare("chart1", h, "jo@example.invalid", "Rain", "");
    Result none = e.confirm(e.pendingToken(), true, Source.DEDICATED_TURN);
    check(none.status == Status.NO_EMAIL_APP && none.spoken.contains("share sheet") && p.composeCalls == 1,
        "no email app: says so honestly, offers share sheet, opens nothing");
    p.email = true;

    int files = f.files.size();
    p.launches = false;
    e.prepare("chart1", h, "jo@example.invalid", "Rain", "");
    check(e.confirm(e.pendingToken(), true, Source.DEDICATED_TURN).status == Status.LAUNCH_FAILED
        && f.files.size() == files, "compose failed to open: said so, copy removed");
    p.launches = true;

    p.locked = true;
    e.prepare("chart1", h, "jo@example.invalid", "Rain", "");
    check(e.confirm(e.pendingToken(), true, Source.DEDICATED_TURN).status == Status.LOCKED, "locked phone refused");

    Folder preview = new Folder();
    Phone compose = new Phone();
    EmailDraftHandoff split = new EmailDraftHandoff(new Store(), preview, compose, () -> now[0]);
    split.prepare("chart1", h, "jo@example.invalid", "Rain", "");
    var staged = split.stageReview(split.pendingToken(), true, Source.DEDICATED_TURN);
    check(staged.result.status == Status.ATTACHMENT_STAGED && compose.composeCalls == 0
        && preview.files.size() == 1, "verified worker stage creates no external launch");
    split.cancel();
    check(split.launch(staged).status == Status.NOT_CONFIRMED && preview.files.isEmpty()
        && compose.composeCalls == 0, "cancel after copy prevents picker and removes checked copy");

    split.prepare("chart1", h, "jo@example.invalid", "Rain", "");
    staged = split.stageReview(split.pendingToken(), true, Source.DEDICATED_TURN);
    compose.locked = true;
    check(split.launch(staged).status == Status.NOT_CONFIRMED && preview.files.isEmpty()
        && compose.composeCalls == 0, "lock after copy prevents picker and removes copy");
    compose.locked = false;

    split.prepare("chart1", h, "jo@example.invalid", "Rain", "");
    staged = split.stageReview(split.pendingToken(), true, Source.DEDICATED_TURN);
    split.prepare("chart1", h, "other@example.invalid", "Rain", "");
    check(split.launch(staged).status == Status.NOT_CONFIRMED && preview.files.isEmpty()
        && compose.composeCalls == 0, "recipient replacement invalidates previously staged photo");

    staged = split.stageReview(split.pendingToken(), true, Source.DEDICATED_TURN);
    split.discard(staged);
    check(split.launch(staged).status == Status.NOT_CONFIRMED && preview.files.isEmpty()
        && compose.composeCalls == 0, "a discarded worker result can never launch");

    split.prepare("chart1", h, "jo@example.invalid", "Rain", "");
    staged = split.stageReview(split.pendingToken(), true, Source.DEDICATED_TURN);
    check(split.launch(staged).status == Status.EMAIL_PICKER_OPENED
        && split.launch(staged).status == Status.NOT_CONFIRMED
        && compose.composeCalls == 1, "staged review is single-use at launch");

    System.out.println("\nAll " + passed + " email draft checks passed.");
  }
}
