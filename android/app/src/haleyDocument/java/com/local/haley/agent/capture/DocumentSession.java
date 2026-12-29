package com.local.haley.agent.capture;

import android.app.Activity;
import android.app.AlertDialog;
import android.os.Handler;
import android.os.Looper;
import android.view.WindowManager;
import android.widget.Button;
import android.content.Context;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.graphics.pdf.PdfRenderer;
import android.os.Build;
import android.os.ParcelFileDescriptor;
import android.os.SystemClock;
import com.local.haley.agent.ocr.TableTextRecognizer;
import com.local.haley.agent.ocr.OcrTableAdapter;
import java.io.File;
import java.util.ArrayList;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.Executor;
import java.util.function.BooleanSupplier;
import java.util.function.Consumer;
import java.util.regex.Pattern;
import com.local.haley.agent.share.AndroidDraftPlatform;
import com.local.haley.agent.share.DraftHandoff;
import com.local.haley.agent.share.EmailDraftHandoff;
import com.local.haley.agent.share.HaleyDraftCacheProvider;
import com.local.haley.agent.share.ReviewedChartAttachment;

/** App adapter for one explicit, short-lived, on-device document session. */
public final class DocumentSession {
  private static final long MAX_SESSION_MS = 10 * 60_000L;
  private final Context context;
  private final DocumentCaptureRegistry registry;
  private String workflow;
  private String capture;
  private String sha;
  private long expires;
  private AlertDialog reviewDialog;
  private EmailDraftHandoff emailReview;
  private boolean picking;
  private String pdfCopy;
  private int pages;
  private int page;
  private String kind;
  private String name;

  public DocumentSession(Context context) {
    this.context = context.getApplicationContext();
    registry = DocumentCaptureActivity.registry(this.context);
  }

  public synchronized Intent newCamera() {
    clear();
    workflow = UUID.randomUUID().toString();
    expires = SystemClock.elapsedRealtime() + MAX_SESSION_MS;
    registry.startWorkflow(workflow);
    return new Intent(context, DocumentCaptureActivity.class)
        .putExtra(DocumentCaptureActivity.EXTRA_WORKFLOW, workflow);
  }

  /** The system document picker: one image or PDF, a one-time grant, no storage permission. */
  public synchronized Intent newPicker() {
    clear();
    workflow = UUID.randomUUID().toString();
    expires = SystemClock.elapsedRealtime() + MAX_SESSION_MS;
    registry.startWorkflow(workflow);
    picking = true;
    return new Intent(Intent.ACTION_OPEN_DOCUMENT)
        .addCategory(Intent.CATEGORY_OPENABLE)
        .setType("*/*")
        .putExtra(Intent.EXTRA_MIME_TYPES, IntakePolicy.MIME_TYPES)
        .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, false);
  }

  /** True while the picker result needs worker-thread intake (decode/render). */
  public synchronized boolean picking() {
    return picking;
  }

  private static String sha256Hex(String text) {
    try {
      byte[] d = java.security.MessageDigest.getInstance("SHA-256")
          .digest(text.getBytes(java.nio.charset.StandardCharsets.UTF_8));
      StringBuilder b = new StringBuilder();
      for (byte x : d) b.append(String.format(java.util.Locale.ROOT, "%02x", x));
      return b.toString();
    } catch (java.security.NoSuchAlgorithmException e) {
      throw new IllegalStateException(e);
    }
  }

  private static String hex8() {
    return UUID.randomUUID().toString().replace("-", "").substring(0, 12);
  }

  private Map<String, Object> rejected(String status) {
    return Map.of("status", status, "spoken", IntakePolicy.spoken(status));
  }

  /** Worker thread. The picked URI is read once; nothing else is opened. */
  private Map<String, Object> acceptPicked(Intent data, BooleanSupplier locked) {
    return acceptUri(data.getData(), locked);
  }

  /**
   * Worker thread. One document the owner tapped inside the folder they already
   * approved for Haley (the existing folder grant). Same intake path as the picker.
   */
  public Map<String, Object> openApproved(android.net.Uri uri, BooleanSupplier locked) {
    synchronized (this) {
      clear();
      workflow = UUID.randomUUID().toString();
      expires = SystemClock.elapsedRealtime() + MAX_SESSION_MS;
      registry.startWorkflow(workflow);
      picking = true;
    }
    return acceptUri(uri, locked);
  }

  private Map<String, Object> acceptUri(android.net.Uri uri, BooleanSupplier locked) {
    String wf;
    DocumentCaptureRegistry.Ticket t;
    synchronized (this) {
      picking = false;
      if (uri == null || expired()) { clear(); return Map.of("status", "CANCELLED"); }
      wf = workflow;
      t = registry.begin(wf, System.currentTimeMillis());
      if (t == null) { clear(); return Map.of("status", "CANCELLED"); }
    }
    File temp = DocumentCaptureActivity.AndroidFiles.file(context, "in-" + hex8());
    String copy = "src-" + hex8() + ".pdf";
    try {
      DocumentIntake.Page p = DocumentIntake.fromUri(context, uri, temp,
          DocumentCaptureActivity.AndroidFiles.file(context, t.fileName),
          DocumentCaptureActivity.AndroidFiles.file(context, copy),
          () -> { synchronized (this) { return !wf.equals(workflow); } });
      synchronized (this) {
        if (!wf.equals(workflow)) {
          DocumentCaptureActivity.AndroidFiles.file(context, copy).delete();
          registry.invalidatePending(t.token);
          return Map.of("status", "CANCELLED");
        }
        if (p.text != null) {
          // Text documents need no image capture: hand the reviewed data back directly.
          registry.invalidatePending(t.token);
          kind = p.kind;
          pages = 1;
          name = p.name;
          String digest = sha256Hex(p.text);
          return Map.of("status", "OK", "kind", p.kind, "page", 0, "pages", 1,
              "name", p.name == null ? "Document" : p.name, "text", p.text,
              "captureId", "text-" + digest.substring(0, 16), "sha256", digest);
        }
        if ("application/pdf".equals(p.kind)) pdfCopy = copy;
        kind = p.kind;
        pages = p.pages;
        name = p.name;
        return complete(t, 0, locked);
      }
    } catch (IntakePolicy.Rejected r) {
      DocumentCaptureActivity.AndroidFiles.file(context, copy).delete();
      synchronized (this) {
        registry.invalidatePending(t.token);
        if (!wf.equals(workflow)) return Map.of("status", "CANCELLED");
        clear();
      }
      return rejected(r.status);
    }
  }

  /** Caller holds the lock. Registers the written page through the same ticket path as the camera. */
  private Map<String, Object> complete(DocumentCaptureRegistry.Ticket t, int pageIndex, BooleanSupplier locked) {
    DocumentCaptureRegistry.Result r = registry.complete(t.token, System.currentTimeMillis(), locked.getAsBoolean());
    if (r.status != DocumentCaptureRegistry.Status.OK || !"image/jpeg".equals(r.mimeType)) {
      return rejected(r.status == DocumentCaptureRegistry.Status.LOCKED ? "LOCKED" : "READ_FAILED");
    }
    capture = r.captureId;
    sha = r.sha256;
    page = pageIndex;
    return Map.of("status", "OK", "captureId", capture, "sha256", sha, "kind", kind,
        "page", page, "pages", pages, "name", name == null ? "Document" : name);
  }

  /** Worker thread. Another page of the same private PDF copy becomes the current capture. */
  public Map<String, Object> page(int index, String id, String hash, BooleanSupplier locked) {
    String wf;
    String copy;
    DocumentCaptureRegistry.Ticket t;
    synchronized (this) {
      if (locked.getAsBoolean()) return Map.of("status", "LOCKED");
      if (!owns(id, hash) || pdfCopy == null) return Map.of("status", "STALE_CAPTURE");
      try {
        IntakePolicy.checkPage(index, pages);
      } catch (IntakePolicy.Rejected r) {
        return rejected(r.status);
      }
      wf = workflow;
      copy = pdfCopy;
      t = registry.begin(wf, System.currentTimeMillis());
      if (t == null) return Map.of("status", "STALE_CAPTURE");
    }
    try {
      DocumentIntake.pdfPage(DocumentCaptureActivity.AndroidFiles.file(context, copy), index,
          DocumentCaptureActivity.AndroidFiles.file(context, t.fileName));
    } catch (IntakePolicy.Rejected r) {
      synchronized (this) { registry.invalidatePending(t.token); }
      return rejected(r.status);
    }
    synchronized (this) {
      if (!wf.equals(workflow) || !owns(id, hash)) { registry.invalidatePending(t.token); return Map.of("status", "CANCELLED"); }
      return complete(t, index, locked);
    }
  }

  public Map<String, Object> accept(int resultCode, Intent data, BooleanSupplier locked) {
    boolean picked;
    synchronized (this) { picked = picking; }
    if (picked) {
      if (resultCode != Activity.RESULT_OK || data == null) {
        synchronized (this) { clear(); }
        return Map.of("status", "CANCELLED");
      }
      return acceptPicked(data, locked);
    }
    return accept(resultCode, data);
  }

  public synchronized Map<String, Object> accept(int resultCode, Intent data) {
    if (resultCode != Activity.RESULT_OK || data == null || expired()) {
      boolean denied = data != null && !expired() &&
          "CAMERA_PERMISSION".equals(data.getStringExtra("status"));
      clear();
      return Map.of("status", denied ? "CAMERA_PERMISSION" : "CANCELLED");
    }
    String id = data.getStringExtra("captureId");
    String hash = data.getStringExtra("sha256");
    String mime = data.getStringExtra("mimeType");
    if (id == null || hash == null || !hash.matches("[a-f0-9]{64}")
        || !"image/jpeg".equals(mime) || registry.fileName(id) == null) {
      clear();
      return Map.of("status", "INVALID_CAPTURE");
    }
    capture = id;
    sha = hash;
    kind = "camera";
    pages = 1;
    return Map.of("status", "OK", "captureId", capture, "sha256", sha, "kind", "camera", "page", 0, "pages", 1);
  }

  private boolean expired() {
    return workflow == null || SystemClock.elapsedRealtime() >= expires;
  }

  private synchronized boolean owns(String id, String hash) {
    return !expired() && capture != null && capture.equals(id) && sha.equals(hash);
  }

  /** Metadata of the original private PDF copy, never bytes of a rendered page. */
  public synchronized Map<String, Object> originalPdfSize(String id, String hash) {
    if (!owns(id, hash) || !"application/pdf".equals(kind) || pdfCopy == null) {
      return Map.of("status", "STALE_CAPTURE");
    }
    File original = DocumentCaptureActivity.AndroidFiles.file(context, pdfCopy);
    try {
      java.nio.file.attribute.BasicFileAttributes parts = java.nio.file.Files.readAttributes(original.toPath(),
          java.nio.file.attribute.BasicFileAttributes.class, java.nio.file.LinkOption.NOFOLLOW_LINKS);
      long bytes = parts.size();
      if (!parts.isRegularFile() || bytes <= 0 || bytes > IntakePolicy.MAX_PDF_BYTES || !owns(id, hash)) {
        return Map.of("status", "STALE_CAPTURE");
      }
      return Map.of("status", "OK", "captureId", id, "sha256", hash, "size", bytes);
    } catch (Exception unavailable) {
      return Map.of("status", "LOCAL_READ_FAILED");
    }
  }

  /** On worker only. Re-hash the actual immutable capture, never open paths supplied by Flutter. */
  public Map<String, Object> current(String id, String hash) {
    if (!owns(id, hash)) return Map.of("status", "STALE_CAPTURE");
    OcrTableAdapter.Capture current = registry.current(id);
    if (current == null || !hash.equals(current.sha256) || !owns(id, hash)) {
      return Map.of("status", "STALE_CAPTURE");
    }
    return Map.of("status", "OK", "captureId", id, "sha256", hash);
  }

  public Map<String, Object> read(String id, String hash) {
    if (!owns(id, hash)) return Map.of("status", "STALE_CAPTURE");
    TableTextRecognizer recognizer = new TableTextRecognizer(context, c -> {
      if (!owns(id, hash)) return null;
      String name = registry.fileName(id);
      return name == null ? null : DocumentCaptureActivity.AndroidFiles.file(context, name);
    });
    try {
      Map<String, Object> result = new CaptureOcrBridge(registry, recognizer).read(id, hash);
      return owns(id, hash) ? result : Map.of("status", "STALE_CAPTURE");
    } finally {
      recognizer.close();
    }
  }

  /** Worker only. A finite search of the exact open document never replaces its visible capture. */
  public Map<String, Object> findText(String id, String hash, String query, int first, int last,
      BooleanSupplier allowed) {
    if (!allowed.getAsBoolean()) return Map.of("status", "CANCELLED");
    if (!"OK".equals(current(id, hash).get("status"))) return Map.of("status", "STALE_CAPTURE");
    final File original;
    final int total;
    final boolean pdf;
    synchronized (this) {
      if (!owns(id, hash)) return Map.of("status", "STALE_CAPTURE");
      pdf = pdfCopy != null;
      total = pdf ? pages : 1;
      if (first < 1 || last < first || last > total || query == null || query.length() > 96 ||
          space(query).isEmpty() || query.chars().anyMatch(c -> c < 32 || c == 127)) {
        return Map.of("status", "BAD_RANGE");
      }
      String file = pdf ? pdfCopy : registry.fileName(id);
      if (file == null) return Map.of("status", "STALE_CAPTURE");
      original = DocumentCaptureActivity.AndroidFiles.file(context, file);
    }
    Pattern exact = Pattern.compile("(?<![\\p{L}\\p{N}])" + Pattern.quote(space(query)) +
        "(?![\\p{L}\\p{N}])", Pattern.CASE_INSENSITIVE | Pattern.UNICODE_CASE);
    ArrayList<Integer> found = new ArrayList<>();
    int checked = 0;
    long deadline = SystemClock.elapsedRealtime() + 12_000L;
    File scratch = null;
    TableTextRecognizer recognizer = new TableTextRecognizer(context, c -> null);
    try {
      if (pdf) scratch = File.createTempFile("haley-document-find-", ".jpg", context.getCacheDir());
      for (int page = first; page <= last && checked < 12; page++) {
        if (checked > 0 && SystemClock.elapsedRealtime() >= deadline) break;
        if (!allowed.getAsBoolean() || !owns(id, hash)) return Map.of("status", "CANCELLED");
        if (pdf) DocumentIntake.pdfPage(original, page - 1, scratch);
        if (!allowed.getAsBoolean() || !owns(id, hash)) return Map.of("status", "CANCELLED");
        String text = recognizer.readWords(pdf ? scratch : original);
        if (!allowed.getAsBoolean() || !owns(id, hash)) return Map.of("status", "CANCELLED");
        if (exact.matcher(space(text)).find()) found.add(page);
        checked++;
      }
    } catch (Exception unrecoverable) {
      // Return only the successfully read prefix. The caller names its actual scope.
      if (checked == 0) return Map.of("status", "READ_FAILED");
    } finally {
      if (scratch != null) scratch.delete();
      recognizer.close();
    }
    if (!allowed.getAsBoolean() || !"OK".equals(current(id, hash).get("status"))) {
      return Map.of("status", "CANCELLED");
    }
    return Map.of("status", "OK", "found", found, "checked", checked, "last", first + checked - 1, "total", total);
  }

  /** A final in-process check on the receipt used by the selected reader. */
  public synchronized boolean ownsNarration(String id, String hash) { return owns(id, hash) && pdfCopy != null; }

  /** Read an exact private PDF in a bounded ordered pass, without replacing
   * its visible page, writing rendered copies, or looking for another file. */
  public Map<String, Object> readForNarration(String id, String hash, int first, int last,
      BooleanSupplier allowed) {
    if (!allowed.getAsBoolean()) return Map.of("status", "CANCELLED");
    if (!"OK".equals(current(id, hash).get("status"))) return Map.of("status", "STALE_CAPTURE");
    final File original;
    final int total;
    synchronized (this) {
      if (!owns(id, hash) || pdfCopy == null) return Map.of("status", "STALE_CAPTURE");
      total = pages;
      if (first < 1 || last < first || last > total) return Map.of("status", "BAD_RANGE");
      original = DocumentCaptureActivity.AndroidFiles.file(context, pdfCopy);
    }
    var words = new StringBuilder();
    var blank = new ArrayList<Integer>();
    int checked = 0;
    long deadline = SystemClock.elapsedRealtime() + 12_000L;
    TableTextRecognizer recognizer = new TableTextRecognizer(context, c -> null);
    try (ParcelFileDescriptor fd = ParcelFileDescriptor.open(original, ParcelFileDescriptor.MODE_READ_ONLY);
         PdfRenderer renderer = new PdfRenderer(fd)) {
      if (renderer.getPageCount() != total) return Map.of("status", "STALE_CAPTURE");
      for (int n = first; n <= last && checked < 12; n++) {
        if (checked != 0 && SystemClock.elapsedRealtime() >= deadline) break;
        if (!allowed.getAsBoolean() || !owns(id, hash)) return Map.of("status", "CANCELLED");
        String text;
        try (PdfRenderer.Page paper = renderer.openPage(n - 1)) {
          StringBuilder digital = new StringBuilder();
          boolean oversized = false;
          if (Build.VERSION.SDK_INT >= 35) for (var block : paper.getTextContents()) {
            String chunk = block.getText();
            if (chunk.length() >= 48_000 - digital.length()) {
              oversized = true;
              break;
            }
            digital.append(chunk).append('\n');
          }
          if (oversized) {
            if (checked == 0) return Map.of("status", "TOO_LARGE");
            break;
          }
          text = digital.toString().strip();
          if (text.isEmpty()) {
            if (!allowed.getAsBoolean() || !owns(id, hash)) return Map.of("status", "CANCELLED");
            int[] size = IntakePolicy.pageSize(paper.getWidth(), paper.getHeight());
            Bitmap rendered = Bitmap.createBitmap(size[0], size[1], Bitmap.Config.ARGB_8888);
            try {
              rendered.eraseColor(Color.WHITE);
              paper.render(rendered, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY);
              if (!allowed.getAsBoolean() || !owns(id, hash)) return Map.of("status", "CANCELLED");
              text = recognizer.readWords(rendered).strip();
            } finally {
              rendered.recycle();
            }
          }
        }
        if (!allowed.getAsBoolean() || !owns(id, hash)) return Map.of("status", "CANCELLED");
        if (text.length() + 2 > 48_000 - words.length()) {
          if (checked == 0) return Map.of("status", "TOO_LARGE");
          break; // keep complete pages, never silently trim a page midway
        }
        if (text.isEmpty()) blank.add(n);
        else {
          if (words.length() != 0) words.append('\n').append('\n');
          words.append(text);
        }
        checked++;
      }
    } catch (Exception | LinkageError | OutOfMemoryError failed) {
      if (checked == 0) return Map.of("status", "READ_FAILED");
    } finally {
      recognizer.close();
    }
    if (!allowed.getAsBoolean() || !"OK".equals(current(id, hash).get("status"))) {
      return Map.of("status", "CANCELLED");
    }
    return Map.of("status", "OK", "captureId", id, "sha256", hash, "first", first,
        "last", first + checked - 1, "total", total, "unreadable", blank, "text", words.toString());
  }

  private static String space(String value) {
    return java.text.Normalizer.normalize(value, java.text.Normalizer.Form.NFC)
        .replaceAll("[\\p{Z}\\s]+", " ").trim();
  }

  /** Stages the original PDF (all pages) or the exact verified photo for preview. */
  public void stageOriginalForPrint(String id, String hash, Executor worker, BooleanSupplier active,
      Consumer<Map<String, Object>> reply) {
    Handler main = new Handler(Looper.getMainLooper());
    worker.execute(() -> {
      File original = null;
      String title = null;
      String suffix = null;
      if (active.getAsBoolean() && "OK".equals(current(id, hash).get("status"))) {
        synchronized (this) {
          if (owns(id, hash)) {
            boolean pdf = pdfCopy != null;
            String file = pdf ? pdfCopy : registry.fileName(id);
            if (file != null) {
              original = DocumentCaptureActivity.AndroidFiles.file(context, file);
              suffix = pdf ? ".pdf" : ".jpg";
              title = name == null ? (pdf ? "Document.pdf" : "Document photo.jpg") : name;
            }
          }
        }
      }
      File staged = null;
      if (original != null) {
        try {
          staged = File.createTempFile("haley-document-preview-", suffix, context.getCacheDir());
          java.nio.file.Files.copy(original.toPath(), staged.toPath(),
              java.nio.file.StandardCopyOption.REPLACE_EXISTING);
        } catch (java.io.IOException | RuntimeException failed) {
          if (staged != null) staged.delete();
          staged = null;
        }
      }
      File copy = staged;
      String label = title;
      main.post(() -> {
        if (copy == null) {
          reply.accept(Map.of("status", "STALE_CAPTURE"));
          return;
        }
        // Native-only receipt. File and guard never go through a method channel.
        reply.accept(Map.of("file", copy, "title", label, "current",
            (BooleanSupplier) () -> active.getAsBoolean() && owns(id, hash)));
      });
    });
  }

  /** Main-thread entry. Worker prepares/checks bytes; only this native dialog can approve a draft. */
  public void reviewOriginal(Activity activity, String id, String hash, String recipient,
      Executor worker, BooleanSupplier active, Consumer<Map<String, Object>> reply) {
    reviewEmail(activity, id, hash, recipient, null, null, worker, active, reply);
  }

  public void reviewChart(Activity activity, String id, String hash, String recipient,
      byte[] png, String pngSha, Executor worker, BooleanSupplier active,
      Consumer<Map<String, Object>> reply) {
    if (png == null || pngSha == null) {
      reply.accept(Map.of("status", "INVALID_DRAFT"));
      return;
    }
    reviewEmail(activity, id, hash, recipient, png, pngSha, worker, active, reply);
  }

  private void reviewEmail(Activity activity, String id, String hash, String recipient,
      byte[] png, String pngSha, Executor worker, BooleanSupplier active,
      Consumer<Map<String, Object>> reply) {
    if (!active.getAsBoolean() || !owns(id, hash) || reviewDialog != null) {
      reply.accept(Map.of("status", "STALE_CAPTURE"));
      return;
    }
    String address = EmailDraftHandoff.normalizeRecipient(recipient);
    if (address == null) {
      reply.accept(Map.of("status", "BAD_RECIPIENT", "spoken", "Enter one valid email address."));
      return;
    }
    final boolean isChart = png != null;
    final ReviewedChartAttachment chart = isChart
        ? ReviewedChartAttachment.create(png, pngSha, () -> owns(id, hash)) : null;
    if (isChart && chart == null) {
      reply.accept(Map.of("status", "INVALID_DRAFT", "spoken",
          "I could not verify that chart image. No draft was opened."));
      return;
    }
    final String artifactId = isChart ? chart.entry().id : id;
    final String artifactSha = isChart ? chart.entry().sha256 : hash;
    final String label = isChart ? "reviewed chart (PNG)" : "original document photo (JPEG)";
    AndroidDraftPlatform platform = new AndroidDraftPlatform(activity);
    EmailDraftHandoff draft = new EmailDraftHandoff(
        isChart ? chart : registry.asAttachments(), platform, platform, SystemClock::elapsedRealtime);
    emailReview = draft;
    worker.execute(() -> {
      AndroidDraftPlatform.sweep(context, System.currentTimeMillis(), HaleyDraftCacheProvider.MAX_AGE_MS);
      DraftHandoff.Result prepared = draft.prepare(artifactId, artifactSha, address,
          isChart ? "Reviewed chart" : "Document photo", "");
      String token = draft.pendingToken();
      activity.runOnUiThread(() -> {
        if (emailReview != draft || !active.getAsBoolean() || !owns(id, hash)) {
          draft.cancel();
          if (emailReview == draft) emailReview = null;
          reply.accept(Map.of("status", "CANCELLED"));
          return;
        }
        if (prepared.status != DraftHandoff.Status.NEEDS_CONFIRMATION || token == null) {
          emailReview = null;
          reply.accept(resultMap(prepared));
          return;
        }
        AlertDialog dialog = new AlertDialog.Builder(activity)
            .setTitle("Review email draft")
            .setMessage("To: " + address + "\n\nAttachment: " + label + "\n"
                + "File fingerprint: " + artifactSha.substring(0, 12)
                + "\n\nHaley will only open an email app picker. You send the email yourself.")
            .setNegativeButton("Cancel", null)
            .setPositiveButton("Open email app picker", null)
            .create();
        final boolean[] accepted = {false};
        dialog.setOnDismissListener(ignored -> {
          if (reviewDialog == dialog) reviewDialog = null;
          if (!accepted[0]) {
            draft.cancel();
            if (emailReview == draft) emailReview = null;
            reply.accept(Map.of("status", "CANCELLED", "spoken", "No draft was opened."));
          }
        });
        reviewDialog = dialog;
        dialog.show();
        dialog.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        Button confirm = dialog.getButton(AlertDialog.BUTTON_POSITIVE);
        confirm.setFilterTouchesWhenObscured(true);
        confirm.setOnClickListener(v -> {
          if (emailReview != draft || platform.isLocked() || !owns(id, hash)) {
            dialog.dismiss();
            return;
          }
          accepted[0] = true;
          dialog.dismiss();
          worker.execute(() -> {
            EmailDraftHandoff.StagedReview stage =
                draft.stageReview(token, true, EmailDraftHandoff.Source.DEDICATED_TURN);
            // Give the parent window a turn to regain focus after its review closes.
            new Handler(Looper.getMainLooper()).postDelayed(() -> {
              if (emailReview != draft || !active.getAsBoolean() || !owns(id, hash)) {
                draft.discard(stage);
                if (emailReview == draft) emailReview = null;
                reply.accept(Map.of("status", "CANCELLED", "spoken", "No draft was opened."));
                return;
              }
              emailReview = null;
              final DraftHandoff.Result launched = draft.launch(stage);
              if (isChart && launched.status == DraftHandoff.Status.EMAIL_PICKER_OPENED) {
                reply.accept(Map.of("status", launched.status.name(), "spoken", launched.spoken,
                    "attachmentSha256", artifactSha));
              } else {
                reply.accept(resultMap(launched));
              }
            }, 180L);
          });
        });
      });
    });
  }

  private static Map<String, Object> resultMap(DraftHandoff.Result result) {
    return Map.of("status", result.status.name(), "spoken", result.spoken);
  }


  public synchronized void clear() {
    if (emailReview != null) emailReview.cancel();
    emailReview = null;
    if (reviewDialog != null) reviewDialog.dismiss();
    reviewDialog = null;
    // A never-started bridge must not touch another application's/Activity's registry.
    if (workflow != null) registry.endWorkflow();
    if (pdfCopy != null) DocumentCaptureActivity.AndroidFiles.file(context, pdfCopy).delete();
    pdfCopy = null;
    picking = false;
    pages = 0;
    page = 0;
    kind = null;
    name = null;
    workflow = null;
    capture = null;
    sha = null;
    expires = 0;
  }
}
