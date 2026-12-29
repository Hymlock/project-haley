package com.local.haley.agent.camera;

import android.app.KeyguardManager;
import android.content.Context;
import android.content.Intent;
import android.os.Handler;
import android.os.Looper;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.function.Consumer;

/**
 * Haley's live camera: one entry point (reached by name from the app's haley/live_camera
 * channel) that opens HaleyLiveCameraActivity and acts on what it sees. Methods:
 * open {mode}, frame (a JPEG of what the camera sees now), readText (on-device text
 * recognition of the current view), photo (saved to Pictures/Haley), startVideo,
 * stopVideo (saved to Movies/Haley), caption {text} (shown over the preview), close, status.
 * The camera runs only in its own visible activity with the phone unlocked; nothing is
 * captured in the background and nothing leaves the phone.
 */
public final class HaleyLiveCamera {
  private HaleyLiveCamera() {}

  private static final Handler MAIN = new Handler(Looper.getMainLooper());
  private static final long OPEN_TIMEOUT_MS = 8000;
  private static HaleyLiveCameraActivity current;
  private static long previewRevision; // main thread, for the exact visible source
  private static final List<Consumer<String>> waiting = new ArrayList<>();

  /** Told true when the camera shows something and false when it is gone (HaleyLiveCameraBridge). */
  public static Consumer<Boolean> showing;

  /** A choice tapped on the camera ("describe", "translate", "read", "solve"), and where its answer goes; null = nobody there. */
  public static java.util.function.BiConsumer<String, Consumer<String>> picked;

  private static void tell(boolean open) {
    if (showing != null) showing.accept(open);
  }

  /** Told true when a video starts and false when it ends, however it was started or stopped
   *  (voice on either side, or the Record button), so both sides know whose "stop recording" it is. */
  public static Consumer<Boolean> filming;

  /** Only the camera on screen speaks: a replaced camera's late Finalize says nothing (detach already did). */
  static void tellFilming(HaleyLiveCameraActivity a, boolean on) {
    if (current != a) return;
    if (filming != null) filming.accept(on);
  }

  static void attach(HaleyLiveCameraActivity a) {
    // A camera that replaces another speaks for it: the old one's late detach and Finalize are silent.
    if (current != null && current != a && filming != null) filming.accept(false);
    current = a;
    previewRevision++;
  }

  static void ready(HaleyLiveCameraActivity a) {
    if (current != a) return;
    List<Consumer<String>> run = new ArrayList<>(waiting);
    waiting.clear();
    tell(true);
    for (Consumer<String> r : run) r.accept(null);
  }

  static void permissionDenied(HaleyLiveCameraActivity a) {
    if (current != a) return;
    List<Consumer<String>> run = new ArrayList<>(waiting);
    waiting.clear();
    for (Consumer<String> r : run) r.accept("CAMERA_PERMISSION");
  }

  static void lensUnavailable(HaleyLiveCameraActivity a, boolean front) {
    if (current != a) return;
    List<Consumer<String>> run = new ArrayList<>(waiting);
    waiting.clear();
    for (Consumer<String> r : run) r.accept(front ? "NO_FRONT_CAMERA" : "NO_BACK_CAMERA");
  }

  private static final HaleyCameraCaptureScope CAPTURE = new HaleyCameraCaptureScope();

  static void previewRebound(HaleyLiveCameraActivity activity) {
    CAPTURE.rebound(activity);
    previewChanged(activity);
  }

  static void previewChanged(HaleyLiveCameraActivity activity) {
    if (current == activity) previewRevision++;
  }

  private static boolean currentPreview(Context app, HaleyLiveCameraActivity activity, long revision) {
    android.os.PowerManager power = app.getSystemService(android.os.PowerManager.class);
    return revision > 0 && revision == previewRevision && current == activity && activity.bound()
        && power != null && power.isInteractive();
  }

  static void detach(HaleyLiveCameraActivity a) {
    if (current != a) return;
    CAPTURE.cancel();
    previewRevision++;
    current = null;
    tell(false);
    if (filming != null) filming.accept(false);
  }

  private static Map<String, Object> changedRead() {
    return status("CHANGED", "The camera preview changed. Ask again to use the current view.");
  }

  private static Map<String, Object> previewChanged() {
    return status("CHANGED", "The camera preview changed. Ask again to take a picture.");
  }

  private static Map<String, Object> opened(long request, boolean fresh) {
    if (!CAPTURE.current(request)) return previewChanged();
    HaleyLiveCameraActivity preview = current;
    Map<String, Object> result = status("OK", null);
    if (fresh) result.put("fresh", true);
    if (preview != null && preview.bound() && CAPTURE.arm(request, preview, preview.activeFront())) {
      result.put("captureReceipt", request);
    }
    return result;
  }

  static Map<String, Object> status(String code, String message) {
    Map<String, Object> m = new HashMap<>();
    m.put("ok", "OK".equals(code));
    m.put("status", code);
    if (message != null) m.put("message", message);
    return m;
  }

  private static boolean unlocked(Context c) {
    KeyguardManager km = c.getSystemService(KeyguardManager.class);
    return km != null && !km.isDeviceLocked() && !km.isKeyguardLocked();
  }

  /** The single entry the app calls by reflection. Always replies once, on the main thread. */
  public static void handle(Context context, String method, Map<?, ?> args, Consumer<Object> reply) {
    MAIN.post(() -> {
      Context app = context.getApplicationContext();
      HaleyLiveCameraActivity a = current;
      switch (method) {
        case "status": {
          boolean visible = a != null && a.bound();
          Map<String, Object> state = status(visible ? "OK" : "CLOSED",
              a != null && a.recording() ? "recording" : null);
          if (visible && currentPreview(app, a, previewRevision)) state.put("previewRevision", previewRevision);
          Boolean lens = a == null ? null : a.activeFront();
          if (lens != null) state.put("front", lens);
          reply.accept(state);
          return;
        }
        case "open": {
          if (!unlocked(app)) {
            reply.accept(status("LOCKED", "Unlock the phone first, then ask again."));
            return;
          }
          Object m = args == null ? null : args.get("mode");
          String mode = m instanceof String s ? s : "look";
          Boolean front = args != null && args.get("front") instanceof Boolean f ? f : null;
          final long request = CAPTURE.begin();
          if (a != null && a.bound()) {
            a.setMode(mode);
            if (args != null && Boolean.TRUE.equals(args.get("live"))) a.release();
            if (front == null || front == a.front()) { reply.accept(opened(request, false)); return; }
            String why = a.turn();
            reply.accept(why == null ? opened(request, true) : status("FAILED", why));
            return;
          }
          waitForCamera(reply, () -> reply.accept(opened(request, true)));
          if (a == null) {
            try {
              app.startActivity(new Intent(app, HaleyLiveCameraActivity.class)
                  .putExtra(HaleyLiveCameraActivity.EXTRA_MODE, mode)
                  .putExtra(HaleyLiveCameraActivity.EXTRA_FRONT, Boolean.TRUE.equals(front))
                  .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP));
            } catch (RuntimeException e) {
              waiting.clear();
              reply.accept(status("NO_START", "Android did not let me open the camera from here."));
            }
          }
          return;
        }
        case "close":
          CAPTURE.cancel();
          if (a != null) a.finishCamera(reply);
          else reply.accept(status("OK", null));
          return;
        default:
          break;
      }
      if (a == null || !a.bound()) {
        reply.accept(status("CLOSED", "The camera is not open."));
        return;
      }
      switch (method) {
        case "frame", "readText": {
          long revision = args != null && args.containsKey("previewRevision")
              ? args.get("previewRevision") instanceof Number n ? n.longValue() : 0
              : previewRevision;
          if (!currentPreview(app, a, revision)) {
            reply.accept(changedRead());
            return;
          }
          Consumer<Object> finish = value -> {
            if (!currentPreview(app, a, revision)) {
              reply.accept(changedRead());
              return;
            }
            if (value instanceof Map<?, ?> captured && Boolean.TRUE.equals(captured.get("ok"))) {
              String field = "frame".equals(method) ? "image" : "text";
              Map<String, Object> result = status("OK", null);
              result.put(field, captured.get(field));
              result.put("previewRevision", revision);
              reply.accept(result);
            } else reply.accept(value);
          };
          if ("frame".equals(method)) a.frame(finish); else a.readText(finish);
          return;
        }
        case "held": { // is a picture the owner took still on the screen?
          reply.accept(status(a.holding() ? "OK" : "NO", null));
          return;
        }
        case "turn": {
          CAPTURE.cancel();
          String why = a.turn();
          Map<String, Object> m = status(why == null ? "OK" : "FAILED", why);
          m.put("front", a.front());
          reply.accept(m);
          return;
        }
        case "light": {
          if (args == null || !(args.get("on") instanceof Boolean on)) {
            reply.accept(status("FAILED", "Say whether to turn the camera light on or off."));
            return;
          }
          a.light(on, why -> reply.accept(status(why == null ? "OK" : "FAILED", why)));
          return;
        }
        case "zoom": {
          float times = args != null && args.get("times") instanceof Number n ? n.floatValue() : 0f;
          float step = args != null && args.get("step") instanceof Number n ? n.floatValue() : 1f;
          a.zoom(times, step, now -> {
            Map<String, Object> m = status(now == null ? "FAILED" : "OK",
                now == null ? "I could not verify a zoom change on this camera." : null);
            if (now != null) m.put("times", now.doubleValue());
            reply.accept(m);
          });
          return;
        }

        case "photo": {
          if (!unlocked(app)) {
            reply.accept(status("LOCKED", "Unlock the phone first, then ask again."));
            return;
          }
          Long request = args != null && args.get("captureReceipt") instanceof Number n ? n.longValue() : null;
          if (!CAPTURE.take(request, a, a.activeFront())) {
            reply.accept(previewChanged());
            return;
          }
          a.photo(reply);
          return;
        }
        case "startVideo":
          a.startVideo(reply);
          return;
        case "stopVideo":
          a.stopVideo(reply);
          return;
        case "caption": {
          if (args != null && args.containsKey("previewRevision")) {
            long revision = args.get("previewRevision") instanceof Number n ? n.longValue() : 0;
            if (!currentPreview(app, a, revision)) {
              reply.accept(status("CHANGED", null));
              return;
            }
          }
          Object t = args == null ? null : args.get("text");
          a.caption(t instanceof String s ? s : "");
          reply.accept(status("OK", null));
          return;
        }
        default:
          reply.accept(status("UNKNOWN", "Unknown camera action."));
      }
    });
  }

  private static void waitForCamera(Consumer<Object> reply, Runnable then) {
    final boolean[] done = {false};
    Consumer<String> go = failure -> {
      if (done[0]) return;
      done[0] = true;
      if (failure == null) then.run();
      else reply.accept(status(failure, switch (failure) {
        case "NO_FRONT_CAMERA" -> "This phone has no front camera Haley can use.";
        case "NO_BACK_CAMERA" -> "This phone has no back camera Haley can use.";
        default -> null;
      }));
    };
    waiting.add(go);
    MAIN.postDelayed(() -> {
      if (done[0]) return;
      done[0] = true;
      waiting.remove(go);
      reply.accept(status("TIMEOUT", "The camera did not open. Check that Haley may use the camera."));
    }, OPEN_TIMEOUT_MS);
  }
}
