package com.local.haley.agent;

import android.app.WallpaperColors;
import android.app.WallpaperManager;
import android.content.Context;
import android.content.res.Configuration;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.os.Build;
import android.util.Base64;

import java.util.HashMap;
import java.util.Map;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;

/**
 * "Match my phone's theme": the colours the phone's own theme set. Android does not let an
 * app read a theme pack itself, but theme packs (RedMagic, Samsung, Pixel) feed the system
 * palette (Android 12+ dynamic colours) and the wallpaper colours, and both are readable with
 * no permission. "Learn from my home screen" sends one screenshot (taken only after the
 * owner's yes) to [analyse], which keeps only a few colour numbers; the picture is not kept.
 */
public final class HaleyPhoneTheme {
    private final Context app;

    public HaleyPhoneTheme(Context context) { app = context.getApplicationContext(); }

    public void register(BinaryMessenger messenger) { register(messenger, true); }

    /** The wake card can read system colours, but cannot analyse a screenshot. */
    public void registerReadOnly(BinaryMessenger messenger) { register(messenger, false); }

    private void register(BinaryMessenger messenger, boolean allowAnalysis) {
        new MethodChannel(messenger, "haley/phone_theme").setMethodCallHandler((call, result) -> {
            try {
                switch (call.method) {
                    case "read" -> result.success(read());
                    case "analyse" -> {
                        if (!allowAnalysis) { result.notImplemented(); return; }
                        result.success(call.arguments instanceof String s ? analyse(s) : null);
                    }
                    default -> result.notImplemented();
                }
            } catch (RuntimeException e) {
                result.success(null);
            }
        });
    }

    /** The phone's palette: accent tones, wallpaper colours, dark mode and text size. */
    Map<String, Object> read() {
        Map<String, Object> out = new HashMap<>();
        Configuration cfg = app.getResources().getConfiguration();
        out.put("dark", (cfg.uiMode & Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES);
        out.put("fontScale", (double) cfg.fontScale);
        out.put("sdk", Build.VERSION.SDK_INT);
        if (Build.VERSION.SDK_INT >= 31) {
            // Material You tones: 200 reads well on dark, 600 on light.
            out.put("accentDark", app.getColor(android.R.color.system_accent1_200));
            out.put("accentLight", app.getColor(android.R.color.system_accent1_600));
            out.put("secondary", app.getColor(android.R.color.system_accent2_200));
            out.put("tertiary", app.getColor(android.R.color.system_accent3_200));
            out.put("neutralDark", app.getColor(android.R.color.system_neutral1_900));
        }
        if (Build.VERSION.SDK_INT >= 27) {
            try {
                WallpaperColors w = WallpaperManager.getInstance(app).getWallpaperColors(WallpaperManager.FLAG_SYSTEM);
                if (w != null) {
                    out.put("wallPrimary", w.getPrimaryColor().toArgb());
                    if (w.getSecondaryColor() != null) out.put("wallSecondary", w.getSecondaryColor().toArgb());
                    if (w.getTertiaryColor() != null) out.put("wallTertiary", w.getTertiaryColor().toArgb());
                }
            } catch (RuntimeException ignored) { }
        }
        return out;
    }

    /** Colour numbers from one home-screen picture: the two strongest colours and how bright
     *  and vivid it is. The picture itself is dropped here. */
    static Map<String, Object> analyse(String base64Png) {
        byte[] png = Base64.decode(base64Png, Base64.DEFAULT);
        BitmapFactory.Options o = new BitmapFactory.Options();
        o.inSampleSize = 8;
        Bitmap b = BitmapFactory.decodeByteArray(png, 0, png.length, o);
        if (b == null) return null;
        try {
            int w = b.getWidth(), h = b.getHeight();
            int[] px = new int[w * h];
            b.getPixels(px, 0, w, 0, 0, w, h);
            return stats(px);
        } finally {
            b.recycle();
        }
    }

    /** Pure part: pixels in, colours out (also checked on the PC). */
    static Map<String, Object> stats(int[] px) {
        int buckets = 24;
        double[] weight = new double[buckets];
        double[] r = new double[buckets], g = new double[buckets], bl = new double[buckets];
        double light = 0, vivid = 0;
        float[] hsv = new float[3];
        for (int c : px) {
            rgbToHsv(c, hsv);
            light += hsv[2];
            vivid += hsv[1];
            if (hsv[1] < 0.35f || hsv[2] < 0.35f) continue;
            int k = Math.min(buckets - 1, (int) (hsv[0] / 360f * buckets));
            double wgt = hsv[1] * hsv[2];
            weight[k] += wgt;
            r[k] += wgt * ((c >> 16) & 0xff);
            g[k] += wgt * ((c >> 8) & 0xff);
            bl[k] += wgt * (c & 0xff);
        }
        int first = -1, second = -1;
        for (int k = 0; k < buckets; k++) if (weight[k] > 0 && (first < 0 || weight[k] > weight[first])) first = k;
        for (int k = 0; k < buckets; k++) {
            if (k == first || weight[k] <= 0) continue;
            int gap = Math.abs(k - first);
            if (Math.min(gap, buckets - gap) < 3) continue; // a clearly different hue
            if (second < 0 || weight[k] > weight[second]) second = k;
        }
        Map<String, Object> out = new HashMap<>();
        int n = Math.max(1, px.length);
        out.put("brightness", light / n);
        out.put("vividness", vivid / n);
        if (first >= 0) out.put("accent", mean(first, weight, r, g, bl));
        if (second >= 0) out.put("secondary", mean(second, weight, r, g, bl));
        return out;
    }

    private static int mean(int k, double[] w, double[] r, double[] g, double[] b) {
        return 0xff000000 | ((int) (r[k] / w[k]) << 16) | ((int) (g[k] / w[k]) << 8) | (int) (b[k] / w[k]);
    }

    /** Color.colorToHSV without the Android stub, so the PC check can run it. */
    static void rgbToHsv(int c, float[] out) {
        float r = ((c >> 16) & 0xff) / 255f, g = ((c >> 8) & 0xff) / 255f, b = (c & 0xff) / 255f;
        float max = Math.max(r, Math.max(g, b)), min = Math.min(r, Math.min(g, b)), d = max - min;
        float hue;
        if (d == 0) hue = 0;
        else if (max == r) hue = 60 * (((g - b) / d) % 6);
        else if (max == g) hue = 60 * (((b - r) / d) + 2);
        else hue = 60 * (((r - g) / d) + 4);
        if (hue < 0) hue += 360;
        out[0] = hue;
        out[1] = max == 0 ? 0 : d / max;
        out[2] = max;
    }
}
