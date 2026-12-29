package com.local.haley.agent.capture;

import android.Manifest;
import android.app.Activity;
import android.app.KeyguardManager;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.BitmapFactory;
import android.os.Bundle;
import android.view.Gravity;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;
import androidx.activity.ComponentActivity;
import androidx.activity.result.ActivityResultLauncher;
import androidx.activity.result.contract.ActivityResultContracts;
import androidx.camera.core.Camera;
import androidx.camera.core.CameraSelector;
import androidx.camera.core.ImageCapture;
import androidx.camera.core.ImageCaptureException;
import androidx.camera.core.Preview;
import androidx.camera.lifecycle.ProcessCameraProvider;
import androidx.camera.view.PreviewView;
import androidx.core.content.ContextCompat;
import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStream;

/**
 * Visible document camera for the photo -> OCR -> chart workflow, adapted
 * from the Haley Studio CaptureActivity donor (CameraX 1.5.2): photo only,
 * back lens, no video, no audio. The camera opens only after the owner
 * grants CAMERA and taps "Enable camera"; a photo is taken only by the
 * owner's tap on "Take photo" while this screen is visible.
 *
 * <p>The photo goes straight to the registry's ticket file in
 * noBackupFilesDir/captures. Leaving the screen (including screen lock)
 * kills the ticket, so a late CameraX callback is refused. Result extras:
 * {@code status}, and on success {@code captureId}, {@code sha256}, {@code mimeType}.
 *
 * <p>Start with extra {@link #EXTRA_WORKFLOW} = the active workflow id.
 */
public final class DocumentCaptureActivity extends ComponentActivity {
  public static final String EXTRA_WORKFLOW = "com.local.haley.capture.WORKFLOW";

  private static DocumentCaptureRegistry registry;

  /** One registry per process, over the app-private capture folder. */
  public static synchronized DocumentCaptureRegistry registry(Context ctx) {
    if (registry == null) registry = new DocumentCaptureRegistry(new AndroidFiles(ctx.getApplicationContext()));
    return registry;
  }

  private ActivityResultLauncher<String> permission;
  private PreviewView view;
  private TextView status;
  private Button enable;
  private Button capture;
  private ProcessCameraProvider provider;
  private Camera camera;
  private ImageCapture photo;
  private boolean visible;
  private boolean busy;
  private String workflow;
  private String pendingToken;

  private boolean unlocked() {
    KeyguardManager km = getSystemService(KeyguardManager.class);
    return km != null && !km.isDeviceLocked() && !km.isKeyguardLocked();
  }

  @Override
  protected void onCreate(Bundle b) {
    super.onCreate(b);
    workflow = getIntent().getStringExtra(EXTRA_WORKFLOW);
    if (workflow == null) {
      done("NO_WORKFLOW", null);
      return;
    }
    permission = registerForActivityResult(new ActivityResultContracts.RequestPermission(), granted -> {
      if (granted) open();
      else done("CAMERA_PERMISSION", null);
    });
    LinearLayout root = new LinearLayout(this);
    root.setOrientation(LinearLayout.VERTICAL);
    view = new PreviewView(this);
    view.setContentDescription("Haley document camera preview");
    root.addView(view, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f));
    status = new TextView(this);
    status.setText("Camera stays off until you open it.");
    status.setGravity(Gravity.CENTER);
    status.setTextSize(16); // sp; this module cannot see HaleyTone: gutter 16, title 16, touch 48
    int pad = Math.round(16 * getResources().getDisplayMetrics().density);
    status.setPadding(pad, pad / 2, pad, pad / 2);
    status.setAccessibilityLiveRegion(android.view.View.ACCESSIBILITY_LIVE_REGION_POLITE);
    root.addView(status);
    enable = button(root, "Enable camera", () -> {
      if (!visible || !hasWindowFocus() || !unlocked()) return;
      if (ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) open();
      else permission.launch(Manifest.permission.CAMERA);
    });
    capture = button(root, "Take photo", this::capture);
    capture.setEnabled(false);
    button(root, "Cancel", () -> done("CANCELLED", null));
    setContentView(root);
  }

  @Override
  protected void onStart() {
    super.onStart();
    visible = true;
  }

  @Override
  protected void onStop() {
    visible = false;
    // Screen locked or left: any photo still being written is not trusted.
    if (pendingToken != null) registry(this).invalidatePending(pendingToken);
    pendingToken = null;
    busy = false;
    super.onStop();
  }

  @Override
  protected void onDestroy() {
    if (provider != null) provider.unbindAll();
    super.onDestroy();
  }

  private Button button(LinearLayout root, String label, Runnable action) {
    Button b = new Button(this);
    b.setAllCaps(false);
    b.setText(label);
    b.setMinHeight(Math.round(48 * getResources().getDisplayMetrics().density));
    b.setOnClickListener(v -> action.run());
    root.addView(b);
    return b;
  }

  private void open() {
    if (!visible || !unlocked() || provider != null) return;
    enable.setEnabled(false);
    status.setText("Opening camera preview...");
    com.google.common.util.concurrent.ListenableFuture<ProcessCameraProvider> f = ProcessCameraProvider.getInstance(this);
    f.addListener(() -> {
      if (!visible || !unlocked() || isFinishing() || isDestroyed()) {
        enable.setEnabled(true);
        return;
      }
      try {
        provider = f.get();
        provider.unbindAll();
        Preview preview = new Preview.Builder().build();
        preview.setSurfaceProvider(view.getSurfaceProvider());
        photo = new ImageCapture.Builder().setCaptureMode(ImageCapture.CAPTURE_MODE_MAXIMIZE_QUALITY).build();
        camera = provider.bindToLifecycle(this, CameraSelector.DEFAULT_BACK_CAMERA, preview, photo);
        status.setText("Point at the page and tap Take photo.");
        capture.setEnabled(true);
      } catch (Exception e) {
        status.setText("No usable camera is available.");
        enable.setEnabled(true);
      }
    }, ContextCompat.getMainExecutor(this));
  }

  private void capture() {
    if (!visible || !hasWindowFocus() || !unlocked() || camera == null || photo == null || busy) return;
    DocumentCaptureRegistry reg = registry(this);
    DocumentCaptureRegistry.Ticket t = reg.begin(workflow, System.currentTimeMillis());
    if (t == null) {
      done("NO_WORKFLOW", null);
      return;
    }
    busy = true;
    pendingToken = t.token;
    capture.setEnabled(false);
    File out = AndroidFiles.file(this, t.fileName);
    photo.takePicture(new ImageCapture.OutputFileOptions.Builder(out).build(), ContextCompat.getMainExecutor(this),
        new ImageCapture.OnImageSavedCallback() {
          @Override
          public void onImageSaved(ImageCapture.OutputFileResults r) {
            if (!t.token.equals(pendingToken) || !visible || isFinishing() || isDestroyed()) {
              reg.invalidatePending(t.token);
              out.delete(); // CameraX may have recreated this canceled attempt's file.
              return;
            }
            pendingToken = null;
            busy = false;
            DocumentCaptureRegistry.Result result =
                reg.complete(t.token, System.currentTimeMillis(), !unlocked());
            if (result.status != DocumentCaptureRegistry.Status.OK) out.delete();
            done(null, result);
          }

          @Override
          public void onError(ImageCaptureException e) {
            reg.invalidatePending(t.token);
            out.delete();
            if (!t.token.equals(pendingToken)) return;
            pendingToken = null;
            busy = false;
            status.setText("Photo was not captured.");
            capture.setEnabled(true);
          }
        });
  }

  private void done(String failure, DocumentCaptureRegistry.Result r) {
    Intent data = new Intent();
    if (r != null) {
      data.putExtra("status", r.status.name());
      if (r.status == DocumentCaptureRegistry.Status.OK) {
        data.putExtra("captureId", r.captureId).putExtra("sha256", r.sha256).putExtra("mimeType", r.mimeType);
      }
    } else {
      data.putExtra("status", failure);
    }
    setResult(r != null && r.status == DocumentCaptureRegistry.Status.OK ? Activity.RESULT_OK : Activity.RESULT_CANCELED, data);
    finish();
  }

  /** noBackupFilesDir/captures, names issued by the registry only. */
  static final class AndroidFiles implements DocumentCaptureRegistry.Files {
    private final Context ctx;

    AndroidFiles(Context ctx) {
      this.ctx = ctx;
    }

    static File file(Context ctx, String name) {
      File dir = new File(ctx.getNoBackupFilesDir(), "captures");
      if (!dir.isDirectory()) dir.mkdirs();
      if (name.contains("/") || name.contains("\\") || name.startsWith(".")) throw new IllegalArgumentException(name);
      return new File(dir, name);
    }

    @Override
    public InputStream open(String name) throws IOException {
      return new FileInputStream(file(ctx, name));
    }

    @Override
    public long length(String name) {
      return file(ctx, name).length();
    }

    @Override
    public void delete(String name) {
      file(ctx, name).delete();
    }

    @Override
    public int[] bounds(String name) {
      BitmapFactory.Options o = new BitmapFactory.Options();
      o.inJustDecodeBounds = true;
      BitmapFactory.decodeFile(file(ctx, name).getPath(), o);
      return o.outWidth > 0 && o.outHeight > 0 ? new int[] {o.outWidth, o.outHeight} : null;
    }
  }
}
