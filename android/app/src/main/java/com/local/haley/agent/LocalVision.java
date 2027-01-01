package com.local.haley.agent;

import android.app.KeyguardManager;
import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.os.Handler;
import android.os.Looper;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;
import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * Offline picture describing, adapted from the Studio donor's LocalVision: the same
 * describeNative (llama.cpp mtmd) that is already compiled into Haley's chat engine, now on
 * Gemma 4 E4B (the owner's image, speech and chat model) with its vision projector beside it
 * in the external models folder. Pictures arrive as PNG/JPEG bytes and never leave the phone.
 */
public final class LocalVision {
    private static native byte[] describeNative(byte[] model, byte[] projector, byte[] question, byte[] rgb, int width, int height, long job);

    private static final ExecutorService WORKER = Executors.newSingleThreadExecutor();
    private static final Handler MAIN = new Handler(Looper.getMainLooper());
    private static volatile long activeJob;

    private LocalVision() {}

    static String deviceBlock(Context c) {
        String own = deviceBlock(android.os.Process.is64Bit(), ChatModel.totalMemory(c));
        return own.isEmpty() ? HaleyFit.blocked(c, HaleyModelCatalog.VISION, "gemma-vision") : own;
    }

    // Same conservative 7 GiB boundary already used for the Gemma multimodal
    // listener. This is an admission check, not a promise inference will finish.
    static String deviceBlock(boolean process64, long ram) {
        if (!process64) return "The local picture reader needs a 64-bit Haley build.";
        if (ram <= 0 || ram == Long.MAX_VALUE) return "I could not check whether this phone can run the local picture reader.";
        if (ram < 7L * 1024 * 1024 * 1024) return "This phone does not have enough memory for the local picture reader.";
        return "";
    }

    private static final String CHOOSE = "Open Model selection and look under Photo and camera understanding.";

    /** Shared availability for Studio, the photo table, live camera, and screen reading. */
    static String availability(Context c) {
        String blocked = deviceBlock(c);
        if (!blocked.isEmpty()) return blocked + " " + CHOOSE;
        if (!HaleyModelCatalog.firstHere(c, HaleyModelCatalog.VISION).equals("gemma-vision")) {
            return "No compatible photo model is ready on this phone. " + CHOOSE;
        }
        return "ok";
    }

    private static File checked(Context c, String itemId) throws IOException {
        for (HaleyModelVault.Item i : HaleyModelVault.ITEMS) {
            if (!itemId.equals(i.id())) continue;
            if (HaleyModelVault.verified(c, i)) return HaleyModelVault.target(c, i);
            return HaleyModelStore.find(c, new File(i.dir()).getName(), i.file(), i.size(), i.hash());
        }
        return null;
    }

    static String describe(Context c, byte[] encoded, String question, long id) throws IOException {
        String why = availability(c);
        if (!"ok".equals(why)) throw new IOException(why);
        if (!LocalChat.claim(c, "vision")) throw new IOException(HaleyModelNeed.words(c, HaleyModelCatalog.VISION, "gemma-vision", HaleyModelOffer.Kind.BUSY, ""));
        try {
            File model = checked(c, "gemma"), projector = checked(c, "gemma-vision");
            if (model == null || projector == null) {
                throw new IOException("The local picture model files did not pass verification. " + CHOOSE);
            }
            LocalChat.engineBuild();
            BitmapFactory.Options o = new BitmapFactory.Options();
            o.inJustDecodeBounds = true;
            BitmapFactory.decodeByteArray(encoded, 0, encoded.length, o);
            if (o.outWidth < 1 || o.outHeight < 1 || o.outWidth > 18000 || o.outHeight > 18000) throw new IOException("Unsupported picture size.");
            o.inJustDecodeBounds = false;
            o.inSampleSize = 1;
            while (Math.max(o.outWidth, o.outHeight) / o.inSampleSize > 1536) o.inSampleSize *= 2;
            Bitmap decoded = BitmapFactory.decodeByteArray(encoded, 0, encoded.length, o);
            if (decoded == null) throw new IOException("Could not read that picture.");
            double scale = Math.min(1, 768.0 / Math.max(decoded.getWidth(), decoded.getHeight()));
            Bitmap image = scale < 1 ? Bitmap.createScaledBitmap(decoded, Math.max(1, (int) (decoded.getWidth() * scale)), Math.max(1, (int) (decoded.getHeight() * scale)), true) : decoded;
            final int w = image.getWidth(), h = image.getHeight();
            final byte[] rgb = new byte[w * h * 3];
            try {
                int[] row = new int[w];
                for (int y = 0; y < h; y++) {
                    image.getPixels(row, 0, w, 0, y, w, 1);
                    for (int x = 0; x < w; x++) {
                        int p = row[x], at = (y * w + x) * 3;
                        rgb[at] = (byte) (p >> 16); rgb[at + 1] = (byte) (p >> 8); rgb[at + 2] = (byte) p;
                    }
                }
            } finally {
                if (image != decoded) image.recycle();
                decoded.recycle();
            }
            String q = question == null || question.trim().isEmpty() ? "Describe this picture." : question.trim();
            byte[] response = describeNative(model.getAbsolutePath().getBytes(StandardCharsets.UTF_8),
                projector.getAbsolutePath().getBytes(StandardCharsets.UTF_8), q.getBytes(StandardCharsets.UTF_8), rgb, w, h, id);
            if (response == null || response.length < 2) throw new IOException("No answer from the vision model.");
            String text = new String(response, 1, response.length - 1, StandardCharsets.UTF_8).trim();
            if (response[0] != '+') throw new IOException(text);
            return text;
        } finally {
            LocalChat.releaseSlot();
        }
    }

    private static boolean unlocked(Context c) {
        KeyguardManager k = c.getSystemService(KeyguardManager.class);
        return k == null || !k.isDeviceLocked();
    }

    /** Channel com.local.haley/vision: available, describe {image, question}, cancel. */
    public static void register(Context context, BinaryMessenger messenger) {
        Context app = context.getApplicationContext();
        new MethodChannel(messenger, "com.local.haley/vision").setMethodCallHandler((call, result) -> {
            switch (call.method) {
                case "available":
                    WORKER.execute(() -> { String why = availability(app); MAIN.post(() -> result.success(why)); });
                    return;
                case "cancel":
                    long job = activeJob;
                    if (job != 0) { try { LocalChat.cancelNative(job); } catch (LinkageError ignored) {} }
                    result.success(job != 0);
                    return;
                case "describe":
                    if (!unlocked(app)) { result.error("LOCKED", "Unlock the phone first.", null); return; }
                    if (!(call.arguments instanceof Map<?, ?> args) || !(args.get("image") instanceof byte[] bytes) ||
                            bytes.length < 8 || bytes.length > 32 * 1024 * 1024) {
                        result.error("INVALID", "Send one picture.", null);
                        return;
                    }
                    Object q = args.get("question");
                    String question = q instanceof String s && s.length() <= 600 ? s : "";
                    long id = LocalChat.JOBS.incrementAndGet();
                    activeJob = id;
                    WORKER.execute(() -> {
                        try {
                            String text = describe(app, bytes, question, id);
                            MAIN.post(() -> result.success(text));
                        } catch (IOException | RuntimeException | LinkageError e) {
                            String msg = e.getMessage() == null ? "The picture could not be described." : e.getMessage();
                            MAIN.post(() -> result.error("FAILED", msg, null));
                        } finally {
                            if (activeJob == id) activeJob = 0;
                        }
                    });
                    return;
                default:
                    result.notImplemented();
            }
        });
    }
}
