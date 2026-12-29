package com.local.haley.agent.camera;

import android.app.KeyguardManager;
import android.content.Context;
import android.content.Intent;
import android.graphics.Bitmap;
import android.os.Handler;
import android.os.Looper;
import android.os.PowerManager;

import java.util.Map;
import java.util.function.BiConsumer;
import java.util.function.Consumer;

/**
 * Circle to search: the screen stands still and the owner circles or taps what they mean. Reached
 * by name from the app's haley/circle channel, with the same answers as Haley's camera. The picture
 * of the screen is taken by the caller, lives only while it is in sight, and is kept nowhere
 * unless the owner saves it. Methods: open, frame, readText, copy,
 * caption {text}, close, status, held.
 */
public final class HaleyCircle {
  private HaleyCircle() {}

  private static final Handler MAIN = new Handler(Looper.getMainLooper());
  private static HaleyCircleActivity current;
  static final String LAUNCH = "haley.circle.launch";
  private static final HaleyCircleLaunch<Bitmap> launch = new HaleyCircleLaunch<>();
  private record Opening(String ticket, Consumer<Object> reply) {}
  private static Opening waiting;

  static boolean unlocked(Context context) {
    KeyguardManager keyguard = context.getSystemService(KeyguardManager.class);
    PowerManager power = context.getSystemService(PowerManager.class);
    return keyguard != null && power != null && power.isInteractive()
        && !keyguard.isKeyguardLocked() && !keyguard.isDeviceLocked();
  }

  static Bitmap claim(String ticket) { return launch.claim(ticket); }

  private static void settle(Opening expected, String status, String message) {
    if (expected == null || waiting != expected) return;
    waiting = null;
    launch.clear(expected.ticket());
    expected.reply().accept(HaleyLiveCamera.status(status, message));
  }

  /** Told true when it comes up and false when it is gone. */
  public static Consumer<Boolean> showing;

  public static Runnable selectionChanged;

  static void selected(HaleyCircleActivity a) {
    if (current == a && selectionChanged != null) selectionChanged.run();
  }

  /** A choice tapped, or the first thing to do with what was circled, and where its answer goes. */
  public static BiConsumer<String, Consumer<String>> picked;

  static boolean up(HaleyCircleActivity a, String ticket) {
    if (current == a) return unlocked(a);
    final Opening expected = waiting;
    if (expected == null || !expected.ticket().equals(ticket) || !launch.held(ticket)) return false;
    if (!unlocked(a)) {
      settle(expected, "LOCKED", "Unlock your phone first, then ask again.");
      return false;
    }
    current = a;
    if (showing != null) showing.accept(true);
    settle(expected, "OK", null);
    return true;
  }

  static boolean isCurrent(HaleyCircleActivity a) { return a != null && current == a; }

  static void gone(HaleyCircleActivity a, String ticket) {
    Opening expected = waiting;
    if (expected != null && expected.ticket().equals(ticket))
      settle(expected, "CLOSED", "That screen request ended.");
    if (current != a) return;
    current = null;
    if (showing != null) showing.accept(false);
  }

  /** Always replies once, on the main thread. */
  public static void handle(Context context, String method, Map<?, ?> args, Consumer<Object> reply) {
    MAIN.post(() -> {
      HaleyCircleActivity a = current;
      if ("open".equals(method)) {
        settle(waiting, "REPLACED", "A newer screen request replaced that one.");
        if (!unlocked(context)) {
          reply.accept(HaleyLiveCamera.status("LOCKED", "Unlock your phone first, then ask again."));
          return;
        }
        if (!(args != null && args.get("privateHeldFrame") instanceof Bitmap frame)) {
          reply.accept(HaleyLiveCamera.status("FAILED", "I could not take a picture of the screen."));
          return;
        }
        if (a != null) a.finish();
        final Opening expected = new Opening(launch.stage(frame), reply);
        waiting = expected;
        try {
          context.startActivity(new Intent(context, HaleyCircleActivity.class)
              .putExtra(LAUNCH, expected.ticket())
              .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_NO_ANIMATION));
        } catch (RuntimeException refused) {
          settle(expected, "NO_START", "Android did not let me hold the screen still from here.");
          return;
        }
        MAIN.postDelayed(() -> settle(expected, "TIMEOUT", "The screen did not stand still. Ask me again."), 6000);
        return;
      }
      if ("close".equals(method)) {
        settle(waiting, "CLOSED", "That screen request ended.");
        if (a != null) a.finish();
        reply.accept(HaleyLiveCamera.status("OK", null));
        return;
      }
      if (!unlocked(context)) {
        if (a != null) a.finish();
        reply.accept(HaleyLiveCamera.status("LOCKED", "Unlock your phone first, then ask again."));
        return;
      }
      if (a == null) {
        reply.accept(HaleyLiveCamera.status("CLOSED", "Nothing is circled now."));
        return;
      }
      switch (method) {
        case "status" -> reply.accept(HaleyLiveCamera.status("OK", null));

        case "held" -> reply.accept(HaleyLiveCamera.status(a.chosen() ? "OK" : "NO", null));
        case "caption" -> {
          a.caption(args != null && args.get("text") instanceof String s ? s : "");
          reply.accept(HaleyLiveCamera.status("OK", null));
        }
        case "frame" -> a.frame(reply);
        case "readText" -> a.readText(reply);
        case "copy" -> a.copy(reply);
        default -> reply.accept(HaleyLiveCamera.status("UNKNOWN", "I cannot do that with what you circled."));
      }
    });
  }
}
