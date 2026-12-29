package com.local.haley.agent.capture;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.media.ExifInterface;
import android.os.Build;
import com.local.haley.agent.ocr.HaleySigns;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.util.Map;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.BooleanSupplier;

/** Standalone on-device text reading, with no effect on the active document session. */
public final class PictureTextReader {
  private PictureTextReader() {}
  private static final AtomicBoolean readingPicture = new AtomicBoolean();

  /** Recognizes the exact selected card's bytes. No capture, file, or model prompt. */
  public static Map<String, Object> readPictureText(Context context, byte[] bytes, BooleanSupplier stop) {
    if (stop.getAsBoolean()) return Map.of("status", "CANCELLED");
    String type = IntakePolicy.sniff(bytes, bytes.length);
    if (type == null || !type.startsWith("image/")) return Map.of("status", "NOT_PICTURE");
    if (!readingPicture.compareAndSet(false, true)) return Map.of("status", "NOT_READY");
    Bitmap bitmap = null;
    try {
      BitmapFactory.Options bounds = new BitmapFactory.Options();
      bounds.inJustDecodeBounds = true;
      BitmapFactory.decodeByteArray(bytes, 0, bytes.length, bounds);
      int width = bounds.outWidth, height = bounds.outHeight;
      int sample = Math.max(1, IntakePolicy.sampleSize(width, height));
      while (Math.max(width, height) / sample > 1800) sample *= 2;
      if (stop.getAsBoolean()) return Map.of("status", "CANCELLED");
      BitmapFactory.Options options = new BitmapFactory.Options();
      options.inSampleSize = sample;
      bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.length, options);
      if (bitmap == null) return Map.of("status", "READ_FAILED");
      int rotation = 0;
      if (type.equals("image/jpeg") && Build.VERSION.SDK_INT >= 24) {
        try {
          int orientation = new ExifInterface(new ByteArrayInputStream(bytes)).getAttributeInt(
              ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL);
          rotation = orientation == ExifInterface.ORIENTATION_ROTATE_90 ? 90
              : orientation == ExifInterface.ORIENTATION_ROTATE_180 ? 180
              : orientation == ExifInterface.ORIENTATION_ROTATE_270 ? 270 : 0;
        } catch (IOException ignored) { /* No valid metadata. */ }
      }
      if (stop.getAsBoolean()) return Map.of("status", "CANCELLED");
      try (HaleySigns signs = new HaleySigns(context)) {
        String text = signs.read(bitmap, rotation, stop).getText().trim();
        if (stop.getAsBoolean()) return Map.of("status", "CANCELLED");
        if (text.isEmpty()) return Map.of("status", "NO_TEXT");
        final int chars = text.codePointCount(0, text.length());
        final int limit = 1600;
        return Map.of("status", "OK", "text",
            chars <= limit ? text : text.substring(0, text.offsetByCodePoints(0, limit)),
            "truncated", chars > limit);
      }
    } catch (IntakePolicy.Rejected rejected) {
      return Map.of("status", "BAD_SIZE");
    } catch (java.util.concurrent.CancellationException stopped) {
      return Map.of("status", "CANCELLED");
    } catch (Exception failed) {
      return Map.of("status", "READ_FAILED");
    } finally {
      if (bitmap != null) bitmap.recycle();
      readingPicture.set(false);
    }
  }
}
