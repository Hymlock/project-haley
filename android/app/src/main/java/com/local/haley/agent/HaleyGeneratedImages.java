package com.local.haley.agent;

import android.app.Activity;
import android.app.KeyguardManager;
import android.os.PowerManager;
import android.os.SystemClock;
import android.net.Uri;
import android.provider.DocumentsContract;
import com.local.haley.agent.export.AndroidSafStore;
import java.util.UUID;
import java.util.function.Supplier;
import java.util.function.BooleanSupplier;
import com.local.haley.agent.export.GeneratedImageCatalog;
import com.local.haley.agent.export.SafExportWriter;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;
import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.RejectedExecutionException;

/** Explicit offline image generation and catalog-only reads. No external paths. */
public final class HaleyGeneratedImages implements AutoCloseable {
    private static final int MAX_PREVIEW = 2 * 1024 * 1024;
    private static final int MAX_PROMPT = 400;
    /** A persisted picker-selected tree, never provided by Flutter or a model. */
    public record FolderSnapshot(String tree, long epoch) {}
    private record SaveReview(String token, FolderSnapshot folder, String id,
            String version, String baseName, long expires) {}
    private static final long REVIEW_MS = 25000;
    private final Supplier<FolderSnapshot> selectedFolder;
    private SaveReview pendingSave;
    private long exportRevision;

    /** The screen this bridge serves, or null for the headless engine (no window). */
    private final Activity activity;
    private final android.content.Context ctx;
    private final android.os.Handler main = new android.os.Handler(android.os.Looper.getMainLooper());
    private final GeneratedImageCatalog catalog;
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private final Object commitGate = new Object();
    private volatile boolean resumed;
    private volatile boolean closed;
    private long generation;
    private LocalImage render;
    private MethodChannel channel;

    public HaleyGeneratedImages(Activity activity, Supplier<FolderSnapshot> selectedFolder) {
        this.activity = activity;
        this.ctx = activity.getApplicationContext();
        this.selectedFolder = selectedFolder;
        catalog = new GeneratedImageCatalog(new File(ctx.getNoBackupFilesDir(),
                "haley/generated"));
    }

    /**
     * The headless engine's copy (no window): same catalog and engines, usable while the phone is
     * unlocked even when Haley's screen is closed. Export to a picked folder still needs the screen.
     */
    public HaleyGeneratedImages(android.content.Context context) {
        this.activity = null;
        this.ctx = context.getApplicationContext();
        this.resumed = true;
        this.selectedFolder = () -> null;
        catalog = new GeneratedImageCatalog(new File(ctx.getNoBackupFilesDir(),
                "haley/generated"));
    }

    /** Window focus for the screen copy; the headless copy has no window and needs none. */
    private boolean focused() { return activity == null || activity.hasWindowFocus(); }

    private void startScreen(android.content.Intent intent) {
        if (activity != null) activity.startActivity(intent);
        else ctx.startActivity(intent.addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK));
    }

    private boolean unlocked() {
        KeyguardManager keyguard = ctx.getSystemService(KeyguardManager.class);
        PowerManager power = ctx.getSystemService(PowerManager.class);
        return keyguard != null && !keyguard.isKeyguardLocked() &&
                !keyguard.isDeviceLocked() && power != null && power.isInteractive();
    }

    private boolean accessible() {
        return !closed && resumed && unlocked();
    }

    public void setResumed(boolean resumed) {
        this.resumed = resumed;
        if (!resumed) cancel();
    }

    public void setWindowFocused(boolean focused) {
        if (!focused) cancel();
    }

    public void register(BinaryMessenger messenger) {
        channel = new MethodChannel(messenger, "com.local.haley/generated_images");
        channel.setMethodCallHandler((call, result) -> {
            // Delete, rename or share one made item by voice (HaleyOutputHistory).
            if (HaleyCatalogActions.handles(call.method)) {
                HaleyCatalogActions.run(call, result, catalog, ctx, worker, this::accessible, this::startScreen);
                return;
            }
            switch (call.method) {
                case "available":
                    submit(result, () -> {
                        if (LocalImage.fluxChosen(ctx)) return true;
                        if (HaleyModelStore.has(ctx, LocalImage.FOLDER, LocalImage.NAME, LocalImage.SIZE)) return true;
                        try (var model = ctx.getAssets().open("image/" + LocalImage.NAME)) {
                            return model.read() >= 0;
                        } catch (IOException unavailable) { return false; }
                    });
                    return;
                case "generate":
                    if (!accessible() || !focused()) {
                        result.error("UNAVAILABLE", "Open Haley and unlock to generate.", null);
                        return;
                    }
                    // A bare prompt (touch and voice), or {prompt, seed} from Pipeline Studio's seed control.
                    Object promptArg = call.arguments;
                    Integer fixedSeed = null;
                    String progressJobId = null;
                    int[] want = {0, 0, 0}; // width, height, steps: the owner's picture settings (FLUX)
                    if (promptArg instanceof Map<?, ?> m) {
                        promptArg = m.get("prompt");
                        if (m.get("jobId") instanceof String id) progressJobId = id;
                        if (m.get("seed") instanceof Number n && n.longValue() >= 0 && n.longValue() <= Integer.MAX_VALUE) fixedSeed = n.intValue();
                        if (m.get("width") instanceof Number n && n.intValue() > 0 && n.intValue() <= 4096) want[0] = n.intValue();
                        if (m.get("height") instanceof Number n && n.intValue() > 0 && n.intValue() <= 4096) want[1] = n.intValue();
                        if (m.get("steps") instanceof Number n && n.intValue() > 0 && n.intValue() <= 50) want[2] = n.intValue();
                    }
                    if (!(promptArg instanceof String prompt) ||
                            prompt.isBlank() || prompt.length() > MAX_PROMPT) {
                        result.error("INVALID_PROMPT", "Enter up to 400 characters.", null);
                        return;
                    }
                    generate(prompt.trim(), fixedSeed, progressJobId, want, result);
                    return;
                case "change":
                    // A picture the owner already has, changed as they describe (FLUX.2 klein).
                    // The bytes come from the picture in front of the owner; the changed copy
                    // goes back to Dart, which keeps it as a new library item (registerEdit).
                    byte[] before = call.argument("bytes");
                    String wanted = call.argument("prompt");
                    if (!accessible() || !focused() || before == null || before.length < 8 || before.length > MAX_PREVIEW ||
                            wanted == null || wanted.isBlank() || wanted.length() > MAX_PROMPT) {
                        result.success(Map.of("status", "BAD_REQUEST"));
                        return;
                    }
                    change(before, wanted.trim(), result);
                    return;
                case "saveToPictures":
                    // The owner's explicit "Save to device" from the picture menu: one copy into
                    // Filed in the owner's folder, like everything she makes.
                    if (!(call.arguments instanceof byte[] bytes) || bytes.length < 8 || bytes.length > 32 * 1024 * 1024) {
                        result.success(null);
                        return;
                    }
                    submit(result, () -> savePicture(ctx, bytes));
                    return;
                case "keepMade":
                    // A picture a connected service made for a phone that has no picture model:
                    // any usual format comes in, a PNG of library size is kept.
                    byte[] made = call.argument("bytes");
                    String madeLabel = call.argument("label");
                    if (made == null || made.length < 8 || made.length > 24 * 1024 * 1024
                            || madeLabel == null || madeLabel.isBlank() || madeLabel.length() > MAX_PROMPT) {
                        result.success(null);
                        return;
                    }
                    submit(result, () -> {
                        int[] size = new int[2];
                        byte[] png = libraryPng(made, size);
                        synchronized (commitGate) {
                            String newId = catalog.register(png, madeLabel.trim(), System.currentTimeMillis());
                            SafExportWriter.Artifact kept = catalog.current(newId);
                            if (kept == null) return null;
                            return Map.of("id", newId, "version", kept.contentVersion, "preview", png,
                                    "width", size[0], "height", size[1]);
                        }
                    });
                    return;
                case "registerEdit":
                    // An edited copy of a picture (haley/picture_edit made the bytes): kept in the
                    // same private catalog as a new item; the original stays as it was.
                    byte[] edited = call.argument("bytes");
                    String editLabel = call.argument("label");
                    if (!accessible() || edited == null || edited.length < 8 || edited.length > MAX_PREVIEW ||
                            editLabel == null || editLabel.isBlank() || editLabel.length() > MAX_PROMPT) {
                        result.success(null);
                        return;
                    }
                    final long editGeneration;
                    synchronized (commitGate) { editGeneration = generation; }
                    submit(result, () -> {
                        synchronized (commitGate) {
                            if (generation != editGeneration || !accessible()) return null;
                            String newId = catalog.register(edited, editLabel.trim(), System.currentTimeMillis());
                            SafExportWriter.Artifact kept = catalog.current(newId);
                            if (kept == null) return null;
                            return Map.of("id", newId, "version", kept.contentVersion, "label", editLabel.trim());
                        }
                    });
                    return;
                case "list":
                    Integer limit = call.arguments instanceof Map ? call.argument("limit") : null;
                    int most = limit == null ? 20 : Math.max(1, limit);
                    if (!accessible()) { result.success(List.of()); return; }
                    submit(result, () -> {
                        List<Map<String, Object>> items = new ArrayList<>();
                        for (var entry : catalog.list(most)) items.add(summary(entry));
                        return accessible() ? items : List.of();
                    });
                    return;
                case "preview":
                    String id = call.argument("id");
                    String version = call.argument("version");
                    if (!accessible() || id == null || version == null ||
                            !version.matches("^[a-f0-9]{64}$")) {
                        result.success(null);
                        return;
                    }
                    submit(result, () -> {
                        var image = catalog.current(id);
                        if (!accessible() || image == null || image.bytes.length > MAX_PREVIEW ||
                                !Objects.equals(image.contentVersion, version)) return null;
                        return image.bytes;
                    });
                    return;
                case "prepareExport":
                    String src = call.argument("id");
                    String hash = call.argument("version");
                    String label = call.argument("name");
                    if (!accessible() || !focused() || src == null ||
                            hash == null || !hash.matches("^[0-9a-f]{64}$") ||
                            label == null || label.length() > 240) { // library names, whole (cleanLabel)
                        result.success(Map.of("status", "UNAVAILABLE"));
                        return;
                    }
                    Object destination = call.argument("destination");
                    if (destination != null && !"Pictures".equals(destination)) {
                        result.success(Map.of("status", "WRONG_FOLDER"));
                        return;
                    }
                    prepareExport(src, hash, label, destination != null, result);
                    return;
                case "confirmExport":
                    if (!accessible() || !focused() ||
                            !(call.arguments instanceof String token) || token.length() > 40) {
                        result.success(Map.of("status", "EXPIRED"));
                        return;
                    }
                    confirmExport(token, result);
                    return;
                case "cancelExport":
                    synchronized (commitGate) { pendingSave = null; exportRevision++; }
                    result.success(null);
                    return;
                case "cancel":
                    cancel();
                    result.success(null);
                    return;
                default:
                    result.notImplemented();
            }
        });
    }

    static byte[] libraryPng(byte[] made, int[] size) throws IOException {
        android.graphics.BitmapFactory.Options read = new android.graphics.BitmapFactory.Options();
        read.inJustDecodeBounds = true;
        android.graphics.BitmapFactory.decodeByteArray(made, 0, made.length, read);
        int longest = Math.max(read.outWidth, read.outHeight);
        if (longest <= 0) throw new IOException("Not a picture.");
        read.inJustDecodeBounds = false;
        read.inSampleSize = 1;
        while (longest / read.inSampleSize > 2048) read.inSampleSize *= 2;
        android.graphics.Bitmap full = android.graphics.BitmapFactory.decodeByteArray(made, 0, made.length, read);
        if (full == null) throw new IOException("Not a picture.");
        try {
            for (int side = 1024; side >= 320; side = side * 4 / 5) {
                float by = Math.min(1f, side / (float) Math.max(full.getWidth(), full.getHeight()));
                int w = Math.max(1, Math.round(full.getWidth() * by));
                int h = Math.max(1, Math.round(full.getHeight() * by));
                android.graphics.Bitmap fit = android.graphics.Bitmap.createScaledBitmap(full, w, h, true);
                java.io.ByteArrayOutputStream png = new java.io.ByteArrayOutputStream();
                fit.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, png);
                if (fit != full) fit.recycle();
                if (png.size() <= MAX_PREVIEW) { size[0] = w; size[1] = h; return png.toByteArray(); }
            }
        } finally { full.recycle(); }
        throw new IOException("That picture is too big to keep.");
    }

    private static Map<String, Object> summary(GeneratedImageCatalog.Entry entry) {
        return Map.of("id", entry.id, "version", entry.contentVersion, "label", entry.label,
                "createdAt", entry.createdAtMs);
    }

    private boolean renderCurrent(long token, LocalImage job) {
        synchronized (commitGate) {
            return HaleyImageResultProof.current(token, generation, accessible(), job.stopped);
        }
    }

    private void change(byte[] before, String prompt, MethodChannel.Result result) {
        final LocalImage job;
        final long token;
        synchronized (commitGate) {
            if (render != null) { result.success(Map.of("status", "BUSY")); return; }
            render = job = new LocalImage();
            token = ++generation;
        }
        submit(result, () -> {
            File png = null;
            android.graphics.Bitmap source = null;
            try {
                if (!renderCurrent(token, job)) return null;
                if (!LocalImage.fluxPresent(ctx)) return Map.of("status", "NO_MODEL", "folder", "models/" + LocalImage.FLUX_FOLDER);
                source = decodeEditSource(before);
                if (source == null) return Map.of("status", "BAD_IMAGE");
                if (!renderCurrent(token, job)) return null;
                png = job.flux(ctx.getApplicationContext(), prompt,
                        new java.security.SecureRandom().nextInt(Integer.MAX_VALUE), source, ignored -> {});
                if (!renderCurrent(token, job)) return null;
                if (!png.isFile() || png.length() > MAX_PREVIEW) return Map.of("status", "FAILED");
                return Map.of("status", "OK", "bytes", Files.readAllBytes(png.toPath()));
            } catch (IOException failed) {
                String why = failed.getMessage();
                return Map.of("status", job.stopped ? "STOPPED" : "FAILED", "why", why == null ? "" : why);
            } finally {
                if (source != null) source.recycle();
                if (png != null) png.delete();
                synchronized (commitGate) { if (render == job) render = null; }
            }
        }, () -> renderCurrent(token, job));
    }

    private static android.graphics.Bitmap decodeEditSource(byte[] bytes) {
        var options = new android.graphics.BitmapFactory.Options();
        options.inJustDecodeBounds = true;
        android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.length, options);
        int sample = HaleyImageResultProof.editSample(options.outWidth, options.outHeight);
        if (sample == 0) return null;
        options.inJustDecodeBounds = false;
        options.inSampleSize = sample;
        return android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.length, options);
    }

    private void generate(String prompt, Integer fixedSeed, String progressJobId, int[] want, MethodChannel.Result result) {
        final LocalImage job;
        final long token;
        synchronized (commitGate) {
            if (render != null) {
                result.error("BUSY", "A local image is still finishing.", null);
                return;
            }
            render = job = new LocalImage(progressJobId);
            job.wantWidth = want[0];
            job.wantHeight = want[1];
            job.wantSteps = want[2];
            token = ++generation;
        }
        submit(result, () -> {
            File png = null;
            try {
                if (!renderCurrent(token, job)) return null;
                final int seed = fixedSeed != null ? fixedSeed : new java.security.SecureRandom().nextInt(Integer.MAX_VALUE);
                png = job.render(ctx.getApplicationContext(), prompt, seed, ignored -> {});
                if (!png.isFile() || png.length() > MAX_PREVIEW) throw new IOException("Invalid output");
                byte[] bytes = Files.readAllBytes(png.toPath());
                synchronized (commitGate) {
                    if (!accessible() || generation != token || job.stopped) {
                        throw new IOException("Cancelled");
                    }
                    String id = catalog.register(bytes, prompt, System.currentTimeMillis());
                    SafExportWriter.Artifact verified = catalog.current(id);
                    if (verified == null) throw new IOException("Could not read generated image");
                    return Map.of("id", id, "version", verified.contentVersion, "preview", bytes, "seed", seed,
                        "model", job.usedModel, "width", job.usedWidth, "height", job.usedHeight, "steps", job.usedSteps, "note", job.standIn);
                }
            } finally {
                if (png != null) png.delete(); // Only this private temporary renderer output.
                synchronized (commitGate) {
                    if (render == job) render = null;
                }
            }
        }, () -> renderCurrent(token, job));
    }

    private void prepareExport(String id, String version, String requestedName,
            boolean picturesOnly, MethodChannel.Result result) {
        final long stamp;
        synchronized (commitGate) { pendingSave = null; stamp = ++exportRevision; }
        submit(result, () -> {
            FolderSnapshot folder = selectedFolder.get();
            if (folder == null) return Map.of("status", "FOLDER_REQUIRED");
            var item = catalog.current(id);
            if (item == null || !Objects.equals(item.contentVersion, version)) {
                return Map.of("status", "STALE_SOURCE");
            }
            String display = null;
            Uri tree = Uri.parse(folder.tree());
            if (picturesOnly &&
                    (!"com.android.externalstorage.documents".equals(tree.getAuthority()) ||
                            !"primary:Pictures".equals(DocumentsContract.getTreeDocumentId(tree)))) {
                return Map.of("status", "WRONG_FOLDER");
            }
            Uri root = DocumentsContract.buildDocumentUriUsingTree(tree,
                    DocumentsContract.getTreeDocumentId(tree));
            String field = DocumentsContract.Document.COLUMN_DISPLAY_NAME;
            try (var rows = ctx.getContentResolver().query(root,
                    new String[] {field}, null, null, null)) {
                if (rows != null && rows.moveToFirst()) display = rows.getString(0);
            }
            if (display == null || display.isBlank()) return Map.of("status", "FOLDER_REQUIRED");
            String name = SafExportWriter.cleanName(requestedName);
            String token = UUID.randomUUID().toString();
            synchronized (commitGate) {
                if (!accessible() || stamp != exportRevision || !folder.equals(selectedFolder.get())) {
                    return Map.of("status", "EXPIRED");
                }
                pendingSave = new SaveReview(token, folder, id, version, name,
                        SystemClock.elapsedRealtime() + REVIEW_MS);
            }
            return Map.of("status", "REVIEW", "token", token,
                    "folder", SafExportWriter.cleanName(display), "name", name + ".png", "destination", picturesOnly ? "Pictures" : "selected");
        });
    }

    private void confirmExport(String token, MethodChannel.Result result) {
        final SaveReview review;
        final long stamp;
        synchronized (commitGate) {
            review = pendingSave;
            pendingSave = null;
            stamp = exportRevision;
        }
        if (review == null || !review.token().equals(token) ||
                SystemClock.elapsedRealtime() > review.expires()) {
            result.success(Map.of("status", "EXPIRED"));
            return;
        }
        submit(result, () -> {
            final String handle = "current-picked-folder";
            SafExportWriter writer = new SafExportWriter(key -> {
                if (!handle.equals(key) || !review.folder().equals(selectedFolder.get())) return null;
                return new SafExportWriter.TreeGrant(review.folder().tree(), true, true);
            }, catalog, new AndroidSafStore(ctx),
                    AndroidSafStore.device(ctx, () -> {
                        synchronized (commitGate) {
                            return !accessible() || exportRevision != stamp;
                        }
                    }));
            var receipt = writer.export(new SafExportWriter.Request(handle, review.id(),
                    review.version(), review.version(), "png", review.baseName()));
            // Expose verified count, not URI, tree handle or prompt.
            if (receipt.status != SafExportWriter.Status.OK) {
                return Map.of("status", receipt.status.name());
            }
            return Map.of("status", "OK", "bytes",
                    receipt.receipt.get("bytesWritten"));
        });
    }

    private void cancel() {
        final LocalImage job;
        synchronized (commitGate) { generation++; exportRevision++; pendingSave = null; job = render; }
        if (job != null) job.stop();
    }

    interface Work { Object run() throws Exception; }

    /**
     * The picture menu's "Save to device" (in Haley and on the Home card): handed to the filer
     * (haley_filing.dart), which puts it in the owner's folder unless that picture is there already.
     */
    static String savePicture(android.content.Context ctx, byte[] bytes) throws IOException {
        boolean png = (bytes[0] & 0xff) == 0x89 && bytes[1] == 'P';
        long now = System.currentTimeMillis() * 1000;
        File outbox = new File(ctx.getFilesDir(), "haley/outbox");
        if (!outbox.isDirectory() && !outbox.mkdirs()) throw new IOException("No room");
        String id, ext = png ? "png" : "jpg";
        File body;
        do { id = now++ + "-picture"; body = new File(outbox, id + "." + ext); } while (!body.createNewFile());
        Files.write(body.toPath(), bytes);
        File half = new File(outbox, id + ".tmp");
        Files.write(half.toPath(), ("{\"kind\":\"pictures\",\"ext\":\"" + ext
                + "\",\"prompt\":\"\",\"name\":\"Saved picture\",\"source\":\"Haley\",\"same\":true}")
                .getBytes(java.nio.charset.StandardCharsets.UTF_8));
        if (!half.renameTo(new File(outbox, id + ".json"))) throw new IOException("Not kept");
        com.local.haley.agent.export.GeneratedImageCatalog.onMade.run();
        return "your Haley folder, under Pictures";
    }

    private void submit(MethodChannel.Result result, Work work) {
        submit(result, work, this::accessible);
    }

    private void submit(MethodChannel.Result result, Work work, BooleanSupplier deliver) {
        try {
            worker.execute(() -> {
                try {
                    Object value = work.run();
                    main.post(() -> result.success(deliver.getAsBoolean() ? value : null));
                } catch (Exception | LinkageError | OutOfMemoryError error) {
                    main.post(() -> {
                        if (!deliver.getAsBoolean()) result.success(null);
                        else result.error("IMAGE_UNAVAILABLE",
                                "The local image operation did not finish.", null);
                    });
                }
            });
        } catch (RejectedExecutionException ignored) {
            result.error("IMAGE_UNAVAILABLE", "The image screen has closed.", null);
        }
    }

    @Override public void close() {
        closed = true;
        cancel();
        if (channel != null) channel.setMethodCallHandler(null);
        worker.shutdown();
    }
}