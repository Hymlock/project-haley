package com.local.haley.agent;

import android.graphics.Bitmap;
import android.graphics.Matrix;
import android.media.ExifInterface;
import java.io.IOException;
import java.io.InputStream;

/** Normalizes the selected photo before its preview is re-encoded without EXIF. */
public final class HaleyPhotoOrientation {
    private HaleyPhotoOrientation() {}

    public static int read(InputStream selectedPhoto) {
        try {
            return new ExifInterface(selectedPhoto).getAttributeInt(
                ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL);
        } catch (IOException | IllegalArgumentException ignored) {
            // Images without supported EXIF keep the decoded pixel orientation.
            return ExifInterface.ORIENTATION_NORMAL;
        }
    }

    /** Applies the stored-to-display transform; the caller owns both bitmaps. */
    public static Bitmap upright(Bitmap decoded, int orientation) {
        float[] values = transform(orientation);
        if (values == null) return decoded;
        Matrix matrix = new Matrix();
        matrix.setValues(values);
        return Bitmap.createBitmap(decoded, 0, 0, decoded.getWidth(), decoded.getHeight(), matrix, false);
    }

    // Coordinates from raw pixels to the displayed image. Bitmap.createBitmap
    // translates the transformed bounds back to the origin.
    static float[] transform(int orientation) {
        return switch (orientation) {
            case ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix(-1, 0, 0, 1);
            case ExifInterface.ORIENTATION_ROTATE_180 -> matrix(-1, 0, 0, -1);
            case ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix(1, 0, 0, -1);
            case ExifInterface.ORIENTATION_TRANSPOSE -> matrix(0, 1, 1, 0);
            case ExifInterface.ORIENTATION_ROTATE_90 -> matrix(0, -1, 1, 0);
            case ExifInterface.ORIENTATION_TRANSVERSE -> matrix(0, -1, -1, 0);
            case ExifInterface.ORIENTATION_ROTATE_270 -> matrix(0, 1, -1, 0);
            default -> null;
        };
    }

    private static float[] matrix(float xx, float xy, float yx, float yy) {
        return new float[] {xx, xy, 0, yx, yy, 0, 0, 0, 1};
    }
}
