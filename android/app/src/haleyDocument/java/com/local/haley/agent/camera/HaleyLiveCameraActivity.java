package com.local.haley.agent.camera;

import android.Manifest;
import android.annotation.SuppressLint;
import android.content.ContentValues;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.graphics.Matrix;
import android.os.Bundle;
import android.provider.MediaStore;
import android.view.Gravity;
import android.view.ViewGroup;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

import com.local.haley.agent.ocr.HaleySigns;
import androidx.activity.ComponentActivity;
import androidx.activity.result.ActivityResultLauncher;
import androidx.activity.result.contract.ActivityResultContracts;
import androidx.annotation.NonNull;
import androidx.camera.core.Camera;
import androidx.camera.core.CameraSelector;
import androidx.camera.core.ImageCapture;
import androidx.camera.core.ImageCaptureException;
import androidx.camera.core.ImageProxy;
import androidx.camera.core.Preview;
import androidx.camera.lifecycle.ProcessCameraProvider;
import androidx.camera.video.MediaStoreOutputOptions;
import androidx.camera.video.PendingRecording;
import androidx.camera.video.Quality;
import androidx.camera.video.QualitySelector;
import androidx.camera.video.Recorder;
import androidx.camera.video.Recording;
import androidx.camera.video.VideoCapture;
import androidx.camera.video.VideoRecordEvent;
import androidx.camera.view.PreviewView;
import androidx.core.content.ContextCompat;


import java.io.ByteArrayOutputStream;
import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.function.Consumer;

/**
 * The live camera Haley sees through: a full-screen preview with what she says written over
 * it, and buttons for photo, video and close. Voice drives it through HaleyLiveCamera; the
 * buttons do the same things by touch. Not exported; it only runs while visible and unlocked.
 */
public final class HaleyLiveCameraActivity extends ComponentActivity {
  static final String EXTRA_MODE = "com.local.haley.camera.MODE";
  static final String EXTRA_FRONT = "com.local.haley.camera.FRONT";
  private static final int MAX_SIDE = 1280;

  private final ExecutorService worker = Executors.newSingleThreadExecutor();
  private PreviewView view;
  private TextView captionView;
  private Button recordButton;
  private Button photoButton;
  private final java.util.List<Button> choices = new java.util.ArrayList<>();
  /** The picture just taken: it stays in sight, and what is asked next is about it. */
  private ImageView heldView;
  private Bitmap held;
  private boolean savingPhoto, previewFailed, answering;
  private static final String BUSY_PHOTO = "Wait for the current picture to finish first.";
  private static final String NO_PREVIEW = "The picture was saved, but I couldn’t open it. Please take another picture.";
  private ActivityResultLauncher<String[]> permission;
  private ProcessCameraProvider provider;
  private ImageCapture capture;
  private VideoCapture<Recorder> video;
  private Recording recording;
  private boolean recordingAudio;
  private Consumer<Object> startReply;
  private final java.util.List<Consumer<Object>> stopReplies = new java.util.ArrayList<>();
  private boolean stopping;
  private long videoRequest;
  private final HaleySigns signs = new HaleySigns(this);
  private Camera camera;
  private Button lightButton;
  private boolean bound;
  private boolean visible;
  private boolean front;
  private String mode = "look";

  boolean bound() {
    return bound && visible && !isFinishing() && !isDestroyed() && unlocked()
        && has(Manifest.permission.CAMERA);
  }

  boolean recording() {
    return recording != null;
  }

  boolean front() {
    return front;
  }

  /** CameraX's bound lens, not the requested facing field. */
  Boolean activeFront() {
    if (!bound() || camera == null) return null;
    final int lens;
    try { lens = camera.getCameraInfo().getLensFacing(); }
    catch (RuntimeException unavailable) { return null; }
    if (lens == CameraSelector.LENS_FACING_FRONT) return true;
    if (lens == CameraSelector.LENS_FACING_BACK) return false;
    return null;
  }

  private static final class MissingLens extends Exception {}

  /** The other camera. Null when it turned, otherwise why not. */
  String turn() {
    if (savingPhoto || answering) return BUSY_PHOTO;
    if (recording != null) return "Stop the recording first, then I can turn the camera.";
    if (provider == null) return "The camera is not ready.";
    release();
    front = !front;
    try {
      bind();
      return null;
    } catch (Exception e) {
      front = !front;
      try { bind(); } catch (Exception gone) { bound = false; }
      return "This phone has no other camera I can use.";
    }
  }

  private int lightRequest;

  /** Report CameraX's completed operation and actual state, not a queued request. */
  void light(boolean on, Consumer<String> reply) {
    final Camera selected = camera;
    if (!bound() || selected == null) { reply.accept("The camera is not ready."); return; }
    if (!selected.getCameraInfo().hasFlashUnit()) {
      reply.accept(front ? "The front camera has no light. Say turn the camera, then ask again."
          : "This phone has no light I can use here.");
      return;
    }
    final int request = ++lightRequest;
    final var handler = new android.os.Handler(getMainLooper());
    final var settled = new java.util.concurrent.atomic.AtomicBoolean();
    final String unknown = "I could not verify whether the camera light changed.";
    final Runnable expired = () -> {
      if (settled.compareAndSet(false, true)) reply.accept(unknown);
    };
    final Consumer<String> finish = why -> {
      if (!settled.compareAndSet(false, true)) return;
      handler.removeCallbacks(expired);
      reply.accept(why);
    };
    handler.postDelayed(expired, 1500);
    try {
      final var operation = selected.getCameraControl().enableTorch(on);
      operation.addListener(() -> {
        if (settled.get()) return;
        if (!bound() || selected != camera || request != lightRequest) {
          finish.accept("The camera or its light request changed before I could verify it.");
          return;
        }
        boolean completed = false;
        try {
          operation.get(); // Listener runs only once the future has already completed.
          completed = true;
        } catch (InterruptedException interrupted) {
          Thread.currentThread().interrupt();
        } catch (java.util.concurrent.ExecutionException | java.util.concurrent.CancellationException failed) {
          // The controller rejected or superseded this change.
        }
        final Integer state = selected.getCameraInfo().getTorchState().getValue();
        final Boolean actual = state == null ? null
            : state == androidx.camera.core.TorchState.ON ? Boolean.TRUE
            : state == androidx.camera.core.TorchState.OFF ? Boolean.FALSE : null;
        if (actual != null && lightButton != null) lightButton.setText(actual ? "Light off" : "Light");
        finish.accept(HaleyCameraLightProof.confirmed(on, actual, completed) ? null : unknown);
      }, ContextCompat.getMainExecutor(this));
    } catch (RuntimeException refused) {
      finish.accept(unknown);
    }
  }

  private long zoomRequest;

  /** Change zoom on the selected lens; spoken actions report only a verified state. */
  void zoom(float times, float step, Consumer<Float> reply) {
    final Camera selected = camera;
    final long request = ++zoomRequest;
    var old = selected == null ? null : selected.getCameraInfo().getZoomState().getValue();
    if (!bound() || old == null) {
      if (reply != null) reply.accept(null);
      return;
    }
    float target = HaleyCameraZoomProof.target(old.getMinZoomRatio(), old.getMaxZoomRatio(),
        old.getZoomRatio(), times, step);
    if (target <= 0f) {
      if (reply != null) reply.accept(null);
      return;
    }
    if (holding()) release();
    HaleyLiveCamera.previewChanged(this);
    final com.google.common.util.concurrent.ListenableFuture<Void> operation;
    try {
      operation = selected.getCameraControl().setZoomRatio(target);
    } catch (RuntimeException refused) {
      if (reply != null) reply.accept(null);
      return;
    }
    if (reply == null) return; // pinch gesture: no separate spoken confirmation
    final var handler = new android.os.Handler(getMainLooper());
    final long deadline = android.os.SystemClock.uptimeMillis() + 1500;
    final var finished = new java.util.concurrent.atomic.AtomicBoolean();
    final Consumer<Float> settle = actual -> {
      if (finished.compareAndSet(false, true)) reply.accept(actual);
    };
    handler.postDelayed(() -> settle.accept(null), 1500);
    operation.addListener(() -> {
      if (finished.get()) return;
      try {
        operation.get();
      } catch (InterruptedException interrupted) {
        Thread.currentThread().interrupt();
        settle.accept(null);
        return;
      } catch (java.util.concurrent.ExecutionException | java.util.concurrent.CancellationException failure) {
        settle.accept(null);
        return;
      }
      handler.post(new Runnable() {
        @Override public void run() {
          if (finished.get()) return;
          if (selected != camera || request != zoomRequest || !bound()
              || android.os.SystemClock.uptimeMillis() >= deadline) {
            settle.accept(null);
            return;
          }
          var state = selected.getCameraInfo().getZoomState().getValue();
          Float actual = state == null ? null : state.getZoomRatio();
          if (HaleyCameraZoomProof.matches(target, actual)) {
            HaleyLiveCamera.previewChanged(HaleyLiveCameraActivity.this);
            settle.accept(actual);
          } else handler.postDelayed(this, 25);
        }
      });
    }, ContextCompat.getMainExecutor(this));
  }

  boolean holding() {
    return held != null;
  }

  /** Back to what the camera sees now. */
  void release() {
    if (savingPhoto || answering) return;
    previewFailed = false;
    updateControls();
    if (held != null) HaleyLiveCamera.previewChanged(this);
    held = null;
    heldView.setImageDrawable(null);
    heldView.setVisibility(android.view.View.GONE);
    photoButton.setText("Take picture");
  }

  private void hold(Bitmap picture) {
    HaleyLiveCamera.previewChanged(this);
    held = picture;
    heldView.setImageBitmap(picture);
    heldView.setVisibility(android.view.View.VISIBLE);
    photoButton.setText("Take another");
  }

  void setMode(String m) {
    mode = m;
  }

  @Override
  protected void onCreate(Bundle b) {
    super.onCreate(b);
    getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
    String m = getIntent().getStringExtra(EXTRA_MODE);
    if (m != null) mode = m;
    front = b != null ? b.getBoolean(EXTRA_FRONT) : getIntent().getBooleanExtra(EXTRA_FRONT, false);
    HaleyLiveCamera.attach(this);

    FrameLayout root = new FrameLayout(this);
    root.setBackgroundColor(Color.BLACK);
    view = new PreviewView(this);
    view.setContentDescription("Haley live camera");
    root.addView(view, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

    android.view.ScaleGestureDetector pinch = new android.view.ScaleGestureDetector(this, new android.view.ScaleGestureDetector.SimpleOnScaleGestureListener() {
      @Override
      public boolean onScale(@NonNull android.view.ScaleGestureDetector d) {
        zoom(0, d.getScaleFactor(), null);
        return true;
      }
    });
    view.setOnTouchListener((v, e) -> {
      pinch.onTouchEvent(e);
      if (e.getAction() == android.view.MotionEvent.ACTION_UP) v.performClick();
      return true;
    });

    heldView = new ImageView(this);
    heldView.setBackgroundColor(Color.BLACK);
    heldView.setContentDescription("The picture you took");
    heldView.setVisibility(android.view.View.GONE);
    root.addView(heldView, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
    root.setFitsSystemWindows(true); // never under the status bar or the navigation keys

    captionView = new TextView(this);
    captionView.setMaxLines(12);
    captionView.setMovementMethod(new android.text.method.ScrollingMovementMethod());
    captionView.setAccessibilityLiveRegion(android.view.View.ACCESSIBILITY_LIVE_REGION_POLITE);
    captionView.setTextColor(Color.WHITE);
    captionView.setTextSize(16); // sp; this module cannot see HaleyTone, so its sizes are written out: gutter 16, title 16
    captionView.setBackgroundColor(0x99000000);
    captionView.setPadding(dp(16), dp(8), dp(16), dp(8));
    captionView.setText("Point me at something and take the picture. Then pick what you want to know.");
    FrameLayout.LayoutParams top = new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP);
    root.addView(captionView, top);

    LinearLayout bar = new LinearLayout(this);
    bar.setOrientation(LinearLayout.HORIZONTAL);
    bar.setGravity(Gravity.CENTER);
    bar.setPadding(dp(8), 0, dp(8), dp(16));
    LinearLayout asks = new LinearLayout(this);
    asks.setOrientation(LinearLayout.HORIZONTAL);
    asks.setPadding(dp(8), dp(8), dp(8), 0);
    choice(asks, "What is this", "describe", "Looking at it...");
    choice(asks, "Translate", "translate", "Reading it to translate...");
    choice(asks, "Read it", "read", "Reading the words...");
    choice(asks, "Solve it", "solve", "Working it out...");
    photoButton = button(bar, "Take picture", () -> {
      if (holding()) {
        release();
        caption("Point me at something and take the picture.");
      } else {
        photo(r -> {
          if (r instanceof Map<?, ?> got && !Boolean.TRUE.equals(got.get("ok"))) caption(String.valueOf(got.get("message")));
        });
      }
    });
    recordButton = button(bar, "Record", () -> {
      Consumer<Object> report = r -> {
        if (bound() && r instanceof Map<?, ?> result && !Boolean.TRUE.equals(result.get("ok")))
          caption(String.valueOf(result.get("message")));
      };
      if (recording == null) startVideo(report);
      else stopVideo(report);
    });
    button(bar, "Turn", () -> {
      String why = turn();
      if (why != null) caption(why);
    });
    lightButton = button(bar, "Light", () -> {
      Integer lit = camera == null ? null : camera.getCameraInfo().getTorchState().getValue();
      light(lit == null || lit != androidx.camera.core.TorchState.ON,
          why -> { if (why != null) caption(why); });
    });
    button(bar, "Close", this::finishCamera);
    for (int i = 0; i < bar.getChildCount(); i++) { // five in a row on a narrow phone
      Button each = (Button) bar.getChildAt(i);
      each.setTextSize(13);
      each.setPadding(dp(4), 0, dp(4), 0);
    }
    LinearLayout below = new LinearLayout(this);
    below.setOrientation(LinearLayout.VERTICAL);
    below.setBackgroundColor(0x99000000);
    below.addView(asks);
    below.addView(bar);
    root.addView(below, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.BOTTOM));
    setContentView(root);

    permission = registerForActivityResult(new ActivityResultContracts.RequestMultiplePermissions(), granted -> {
      if (Boolean.TRUE.equals(granted.get(Manifest.permission.CAMERA))) open();
      else {
        HaleyLiveCamera.permissionDenied(this);
        finishCamera();
      }
    });
    if (has(Manifest.permission.CAMERA)) open();
    else permission.launch(new String[] {Manifest.permission.CAMERA});
  }

  @Override
  protected void onNewIntent(@NonNull Intent intent) {
    super.onNewIntent(intent);
    String m = intent.getStringExtra(EXTRA_MODE);
    if (m != null) mode = m;
  }

  private boolean unlocked() {
    android.app.KeyguardManager keyguard = getSystemService(android.app.KeyguardManager.class);
    return keyguard != null && !keyguard.isDeviceLocked() && !keyguard.isKeyguardLocked();
  }

  private static Map<String, Object> notVisible() {
    return HaleyLiveCamera.status("CLOSED", "The camera is no longer visible or unlocked.");
  }

  private boolean has(String p) {
    return ContextCompat.checkSelfPermission(this, p) == PackageManager.PERMISSION_GRANTED;
  }

  private Button button(LinearLayout bar, String label, Runnable action) {
    Button b = new Button(this);
    b.setAllCaps(false);
    b.setText(label);
    b.setOnClickListener(v -> action.run());
    LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
    lp.setMargins(dp(4), 0, dp(4), 0);
    b.setMinHeight(dp(48));
    bar.addView(b, lp);
    return b;
  }

  /** One thing Haley can do with what is in view or with the picture just taken. */
  private void choice(LinearLayout row, String label, String ask, String working) {
    Button b = button(row, label, () -> {
      if (!bound()) return;
      java.util.function.BiConsumer<String, Consumer<String>> to = HaleyLiveCamera.picked;
      answering = true;
      updateControls();
      caption(working);
      final boolean[] back = {false};
      Consumer<String> done = said -> runOnUiThread(() -> {
        if (back[0]) return;
        back[0] = true;
        answering = false;
        if (!bound()) return;
        updateControls();
        caption(said == null || said.isEmpty() ? "I could not do that just now. Say \"Haley\" and ask, or tap it again." : said);
      });
      if (to == null) done.accept(null);
      else to.accept(ask, done);
    });
    b.setTextSize(13);
    b.setPadding(dp(4), 0, dp(4), 0);
    choices.add(b);
  }

  private void updateControls() {
    boolean ready = !savingPhoto && !answering;
    for (Button b : choices) b.setEnabled(ready && !previewFailed);
    photoButton.setEnabled(ready);
  }

  private int dp(int v) {
    return Math.round(v * getResources().getDisplayMetrics().density);
  }

  private void open() {
    com.google.common.util.concurrent.ListenableFuture<ProcessCameraProvider> f = ProcessCameraProvider.getInstance(this);
    f.addListener(() -> {
      try {
        if (isFinishing() || isDestroyed() || !unlocked() || !has(Manifest.permission.CAMERA)) return;
        provider = f.get();
        bind();
        if (bound()) HaleyLiveCamera.ready(this);
      } catch (MissingLens e) {
        HaleyLiveCamera.lensUnavailable(this, front);
        finishCamera();
      } catch (Exception e) {
        caption("The camera could not open: " + e.getMessage());
      }
    }, ContextCompat.getMainExecutor(this));
  }

  private void bind() throws Exception {
        HaleyLiveCamera.previewRebound(this);
        CameraSelector lens = front ? CameraSelector.DEFAULT_FRONT_CAMERA : CameraSelector.DEFAULT_BACK_CAMERA;
        if (!provider.hasCamera(lens)) throw new MissingLens();
        Preview preview = new Preview.Builder().build();
        preview.setSurfaceProvider(view.getSurfaceProvider());
        capture = new ImageCapture.Builder().setCaptureMode(ImageCapture.CAPTURE_MODE_MINIMIZE_LATENCY).build();
        Recorder recorder = new Recorder.Builder().setQualitySelector(QualitySelector.from(Quality.HD)).build();
        video = VideoCapture.withOutput(recorder);
        provider.unbindAll();
        try {
          camera = provider.bindToLifecycle(this, lens, preview, capture, video);
        } catch (IllegalArgumentException tooMany) {
          // Some phones cannot run preview, photo and video together: keep preview and photo.
          video = null;
          provider.unbindAll();
          camera = provider.bindToLifecycle(this, lens, preview, capture);
        }
        bound = true;
        if (lightButton != null) lightButton.setText("Light"); // a camera that was just bound has it off
  }

  @Override
  protected void onSaveInstanceState(@NonNull Bundle out) {
    super.onSaveInstanceState(out);
    out.putBoolean(EXTRA_FRONT, front);
  }

  void caption(String text) {
    runOnUiThread(() -> captionView.setText(text == null ? "" : text));
  }

  /** What the camera sees now, as a JPEG no larger than 1280 pixels on a side. */
  void frame(Consumer<Object> reply) {
    if (!bound()) { reply.accept(notVisible()); return; }
    grab(bmp -> {
      if (bmp == null) {
        reply.accept(HaleyLiveCamera.status("FAILED", "The camera did not give me a picture."));
        return;
      }
      worker.execute(() -> {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        bmp.compress(Bitmap.CompressFormat.JPEG, 85, out);
        Map<String, Object> m = HaleyLiveCamera.status("OK", null);
        m.put("image", out.toByteArray());
        runOnUiThread(() -> reply.accept(bound() ? m : notVisible()));
      });
    });
  }

  /** On-device text recognition of the current view (HaleyOcr, bundled PP-OCRv5). */
  void readText(Consumer<Object> reply) {
    if (!bound()) { reply.accept(notVisible()); return; }
    grab(bmp -> {
      if (bmp == null) {
        reply.accept(HaleyLiveCamera.status("FAILED", "The camera did not give me a picture."));
        return;
      }
      if (!bound()) { reply.accept(notVisible()); return; }
      worker.execute(() -> {
        Map<String, Object> m;
        try {
          String words = signs.read(bmp, 0).getText();
          m = HaleyLiveCamera.status("OK", null);
          m.put("text", words);
        } catch (Exception e) {
          m = HaleyLiveCamera.status("FAILED", "I could not read text in the picture.");
        }
        Map<String, Object> said = m;
        runOnUiThread(() -> reply.accept(bound() ? said : notVisible()));
      });
    });
  }

  private void grab(Consumer<Bitmap> then) {
    // Never substitute a fresh live frame for a pending or unreadable save.
    if (savingPhoto || previewFailed) {
      then.accept(null);
      return;
    }
    if (held != null) {
      then.accept(held);
      return;
    }
    if (capture == null) {
      then.accept(null);
      return;
    }
    capture.takePicture(ContextCompat.getMainExecutor(this), new ImageCapture.OnImageCapturedCallback() {
      @Override
      public void onCaptureSuccess(@NonNull ImageProxy image) {
        Bitmap bmp;
        try {
          bmp = image.toBitmap();
          int deg = image.getImageInfo().getRotationDegrees();
          float scale = Math.min(1f, (float) MAX_SIDE / Math.max(bmp.getWidth(), bmp.getHeight()));
          if (deg != 0 || scale < 1f) {
            Matrix mx = new Matrix();
            mx.postScale(scale, scale);
            mx.postRotate(deg);
            bmp = Bitmap.createBitmap(bmp, 0, 0, bmp.getWidth(), bmp.getHeight(), mx, true);
          }
        } catch (RuntimeException e) {
          bmp = null;
        } finally {
          image.close();
        }
        then.accept(bmp);
      }

      @Override
      public void onError(@NonNull ImageCaptureException e) {
        then.accept(null);
      }
    });
  }

  private static String stamp() {
    return new SimpleDateFormat("yyyy-MM-dd HH.mm.ss", Locale.US).format(new Date());
  }

  /** A photo saved to Pictures/Haley; replies with its name and a small JPEG to show. */
  void photo(Consumer<Object> reply) {
    if (savingPhoto || answering) { reply.accept(HaleyLiveCamera.status("BUSY", BUSY_PHOTO)); return; }
    if (!bound()) { reply.accept(notVisible()); return; }
    if (capture == null) {
      reply.accept(HaleyLiveCamera.status("FAILED", "The camera is not ready."));
      return;
    }
    if (holding()) release();
    String name = "Haley photo " + stamp();
    ContentValues values = new ContentValues();
    values.put(MediaStore.Images.Media.DISPLAY_NAME, name + ".jpg");
    values.put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg");
    values.put(MediaStore.Images.Media.RELATIVE_PATH, "Pictures/Haley");
    ImageCapture.OutputFileOptions out = new ImageCapture.OutputFileOptions.Builder(
        getContentResolver(), MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values).build();
    savingPhoto = true;
    updateControls();
    try {
      capture.takePicture(out, ContextCompat.getMainExecutor(this), new ImageCapture.OnImageSavedCallback() {
        @Override
        public void onImageSaved(@NonNull ImageCapture.OutputFileResults r) {
          Map<String, Object> m = HaleyLiveCamera.status("OK", null);
          m.put("name", name);
          m.put("place", "Pictures/Haley");
          if (!bound()) { savingPhoto = false; reply.accept(notVisible()); return; }
          android.net.Uri at = r.getSavedUri();
          worker.execute(() -> {
            Bitmap saved = at == null ? null : shown(at);
            runOnUiThread(() -> {
              savingPhoto = false;
              if (!bound()) { reply.accept(notVisible()); return; }
              previewFailed = saved == null;
              updateControls();
              if (previewFailed) {
                caption(NO_PREVIEW);
                reply.accept(HaleyLiveCamera.status("SAVED_NO_PREVIEW", NO_PREVIEW));
                return;
              }
              hold(saved);
              caption("Saved to your Haley folder. What should I do with it?");
              reply.accept(m);
            });
          });
        }

        @Override
        public void onError(@NonNull ImageCaptureException e) {
          photoFailed(reply);
        }
      });
    } catch (RuntimeException failure) {
      photoFailed(reply);
    }
  }

  private void photoFailed(Consumer<Object> reply) {
    savingPhoto = false;
    if (bound()) updateControls();
    reply.accept(HaleyLiveCamera.status("FAILED", "The photo was not saved."));
  }

  /** The saved picture the right way up, no larger than is looked at. */
  private Bitmap shown(android.net.Uri at) {
    try {
      return android.graphics.ImageDecoder.decodeBitmap(android.graphics.ImageDecoder.createSource(getContentResolver(), at), (d, info, src) -> {
        d.setAllocator(android.graphics.ImageDecoder.ALLOCATOR_SOFTWARE);
        float scale = Math.min(1f, (float) MAX_SIDE / Math.max(info.getSize().getWidth(), info.getSize().getHeight()));
        d.setTargetSize(Math.max(1, Math.round(info.getSize().getWidth() * scale)), Math.max(1, Math.round(info.getSize().getHeight() * scale)));
      });
    } catch (java.io.IOException | RuntimeException | LinkageError e) { // no ImageDecoder before Android 9
      return null;
    }
  }

  @SuppressLint("MissingPermission")
  void startVideo(Consumer<Object> reply) {
    if (savingPhoto || answering) { reply.accept(HaleyLiveCamera.status("BUSY", BUSY_PHOTO)); return; }
    if (!bound()) { reply.accept(notVisible()); return; }
    if (video == null) {
      reply.accept(HaleyLiveCamera.status("NO_VIDEO", "This phone cannot record video in Haley's camera while the preview runs."));
      return;
    }
    if (recording != null) {
      reply.accept(stopping || startReply != null
          ? HaleyLiveCamera.status("BUSY", "The recording is changing. Please wait.")
          : startedVideo(true));
      return;
    }
    release();
    String name = "Haley video " + stamp();
    ContentValues values = new ContentValues();
    values.put(MediaStore.Video.Media.DISPLAY_NAME, name + ".mp4");
    values.put(MediaStore.Video.Media.RELATIVE_PATH, "Movies/Haley");
    MediaStoreOutputOptions out = new MediaStoreOutputOptions.Builder(
        getContentResolver(), MediaStore.Video.Media.EXTERNAL_CONTENT_URI).setContentValues(values).build();
    final long request = ++videoRequest;
    startReply = reply;
    try {
      PendingRecording pending = video.getOutput().prepareRecording(this, out);
      recordingAudio = has(Manifest.permission.RECORD_AUDIO);
      if (recordingAudio) pending = pending.withAudioEnabled();
      recording = pending.start(ContextCompat.getMainExecutor(this), event -> {
        if (request != videoRequest) return;
        if (event instanceof VideoRecordEvent.Start) {
          if (!bound() || stopping) { requestStop(); return; }
          recordButton.setText("Stop");
          caption(recordingAudio ? "Recording. Say stop recording when you are done."
              : "Recording without sound. Microphone permission is off.");
          replyStarted(true);
          HaleyLiveCamera.tellFilming(this, true);
        } else if (event instanceof VideoRecordEvent.Finalize fin) {
          android.net.Uri uri = fin.getOutputResults().getOutputUri();
          boolean saved = !fin.hasError() && uri != null && !android.net.Uri.EMPTY.equals(uri)
              && fin.getRecordingStats().getNumBytesRecorded() > 0;
          recording = null;
          stopping = false;
          videoRequest++;
          replyStarted(false);
          HaleyLiveCamera.tellFilming(this, false);
          if (bound()) {
            recordButton.setText("Record");
            caption(saved ? "Saved the video to your Haley folder." : "I could not verify the saved video.");
          }
          Map<String, Object> result = HaleyLiveCamera.status(saved ? "OK" : "FAILED",
              saved ? null : "I could not verify the saved video.");
          if (saved) {
            result.put("name", name);
            result.put("place", "Movies/Haley");
            result.put("savedVideo", true);
          }
          finishStops(result);
        }
      });
      new android.os.Handler(getMainLooper()).postDelayed(() -> {
        if (request == videoRequest && startReply != null) requestStop();
      }, 8000);
    } catch (RuntimeException failed) {
      replyStarted(false);
    }
  }

  private void replyStarted(boolean ok) {
    Consumer<Object> reply = startReply;
    startReply = null;
    if (reply != null) reply.accept(startedVideo(ok));
  }

  private Map<String, Object> startedVideo(boolean ok) {
    Map<String, Object> result = HaleyLiveCamera.status(ok ? "OK" : "FAILED",
        ok ? null : "I could not confirm that video recording started.");
    if (ok) result.put("audioEnabled", recordingAudio);
    return result;
  }

  private void finishStops(Object result) {
    var waiting = new java.util.ArrayList<>(stopReplies);
    stopReplies.clear();
    for (Consumer<Object> reply : waiting) reply.accept(result);
  }

  private void requestStop() {
    if (recording == null || stopping) return;
    stopping = true;
    replyStarted(false);
    recording.stop();
  }

  void stopVideo(Consumer<Object> reply) {
    if (recording == null) {
      reply.accept(HaleyLiveCamera.status("NOT_RECORDING", "I am not recording."));
      return;
    }
    stopReplies.add(reply);
    final long request = videoRequest;
    new android.os.Handler(getMainLooper()).postDelayed(() -> {
      if (request == videoRequest && stopReplies.remove(reply)) {
        reply.accept(HaleyLiveCamera.status("TIMEOUT", "I could not verify the saved video."));
      }
    }, 10000);
    requestStop();
  }

  private void finishCamera() {
    requestStop();
    finish();
  }

  void finishCamera(Consumer<Object> reply) {
    if (recording != null) stopVideo(reply);
    else reply.accept(HaleyLiveCamera.status("OK", null));
    finish();
  }

  @Override
  protected void onStart() {
    super.onStart();
    visible = true;
    if (bound()) HaleyLiveCamera.ready(this);
  }

  @Override
  protected void onStop() {
    visible = false;
    HaleyLiveCamera.previewChanged(this);
    // Leaving the camera ends it: nothing is captured once it is out of sight.
    requestStop();
    if (!isChangingConfigurations()) finish();
    super.onStop();
  }

  @Override
  protected void onDestroy() {
    bound = false;
    HaleyLiveCamera.detach(this);
    if (provider != null) provider.unbindAll();
    new Thread(signs::close, "haley-signs-close").start(); // waits for a reading in hand
    worker.shutdown();
    super.onDestroy();
  }
}
