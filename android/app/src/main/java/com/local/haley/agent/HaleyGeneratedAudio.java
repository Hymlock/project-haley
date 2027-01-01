package com.local.haley.agent;

import android.app.Activity;
import android.app.KeyguardManager;
import android.content.Context;
import android.media.MediaPlayer;
import android.os.PowerManager;
import android.os.SystemClock;
import com.local.haley.agent.export.AndroidSafStore;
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
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.RejectedExecutionException;
import java.util.function.Supplier;

/**
 * Offline neural audio generation (Studio LocalAudio donor, sa3.cpp) with
 * the same lifecycle, catalog, and approved-folder export handling as
 * HaleyGeneratedImages. One shared catalog class and export writer; the
 * only new surface is this bridge and the LocalAudio engine. Assets are
 * the pinned neural-audio GGUFs; without them, unavailable ΓÇö never faked.
 */
public final class HaleyGeneratedAudio implements AutoCloseable {
    private static final int MAX_PROMPT = 400;
    private static final long REVIEW_MS = 25000;
    // Same approved-folder snapshot type as the image bridge (one grant).
    private record SaveReview(String token, HaleyGeneratedImages.FolderSnapshot folder, String id,
            String version, String baseName, long expires) {}
    private record SoundReview(String token, String id, String version, String name, String type, long expires) {}
    private SoundReview pendingSound;
    private final Supplier<HaleyGeneratedImages.FolderSnapshot> selectedFolder;
    /** The screen this bridge serves, or null for the headless engine (no window). */
    private final Activity activity;
    private final android.content.Context ctx;
    private final android.os.Handler main = new android.os.Handler(android.os.Looper.getMainLooper());
    private final GeneratedImageCatalog catalog;
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private final Object commitGate = new Object();
    private SaveReview pendingSave;
    private long exportRevision;
    private long soundReviewEpoch;
    private volatile boolean resumed;
    private volatile boolean closed;
    private long generation;
    private LocalAudio render;
    private LocalSong song;
    private MediaPlayer player;
    private File previewFile;
    private String previewRequest;
    private long previewRevision;
    private String previewStatus = "IDLE";
    private MethodChannel channel;

    /** Every copy, the screen's and the card's: a sound one plays can be stopped from the other (Dec 29). */
    private static final java.util.Set<HaleyGeneratedAudio> LIVE =
            java.util.Collections.newSetFromMap(new java.util.WeakHashMap<>());

    /** Whether a sound or song Haley made is playing in either copy. Main thread. */
    public static boolean soundPlaying() {
        synchronized (LIVE) {
            for (HaleyGeneratedAudio a : LIVE) {
                MediaPlayer p = a.player;
                try { if (p != null && p.isPlaying()) return true; } catch (IllegalStateException ignored) { }
            }
        }
        return false;
    }

    /** A player of hers that could not be asked whether it plays: its state is not known (Dot, Dec 29). */
    public static boolean soundUnknown() {
        synchronized (LIVE) {
            for (HaleyGeneratedAudio a : LIVE) {
                MediaPlayer p = a.player;
                try { if (p != null) p.isPlaying(); } catch (IllegalStateException unknown) { return true; }
            }
        }
        return false;
    }

    /** Stops what plays in either copy; true only when something was playing and has stopped. Main thread. */
    public static boolean stopSounds() {
        java.util.List<HaleyGeneratedAudio> playing = new java.util.ArrayList<>();
        synchronized (LIVE) {
            for (HaleyGeneratedAudio a : LIVE) {
                MediaPlayer p = a.player;
                try { if (p != null && p.isPlaying()) playing.add(a); } catch (IllegalStateException ignored) { }
            }
        }
        // Stopped means the player says it is not playing any more, before it is let go.
        boolean all = true;
        for (HaleyGeneratedAudio a : playing) {
            MediaPlayer p = a.player;
            boolean quiet;
            try { p.pause(); quiet = !p.isPlaying(); } catch (RuntimeException failed) { quiet = false; }
            if (quiet) a.stopPlayback(); else all = false;
        }
        return all && !playing.isEmpty();
    }

    public HaleyGeneratedAudio(Activity activity, Supplier<HaleyGeneratedImages.FolderSnapshot> selectedFolder) {
        synchronized (LIVE) { LIVE.add(this); }
        this.activity = activity;
        this.ctx = activity.getApplicationContext();
        this.selectedFolder = selectedFolder;
        catalog = new GeneratedImageCatalog(new File(ctx.getNoBackupFilesDir(),
                "haley/generated-audio"));
    }

    /**
     * The headless engine's copy (no window): same catalog and engines, usable while the phone is
     * unlocked even when Haley's screen is closed. Export to a picked folder still needs the screen.
     */
    public HaleyGeneratedAudio(android.content.Context context) {
        synchronized (LIVE) { LIVE.add(this); }
        this.activity = null;
        this.ctx = context.getApplicationContext();
        this.resumed = true;
        this.selectedFolder = () -> null;
        catalog = new GeneratedImageCatalog(new File(ctx.getNoBackupFilesDir(),
                "haley/generated-audio"));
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

    private boolean accessible() { return !closed && resumed && unlocked(); }

    private boolean soundReviewAllowed() {
        return activity != null && accessible() && focused()
                && ctx.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                        .getBoolean("flutter.haley_phone_sounds_allowed", false);
    }

    // A sound or a song that is being made keeps going when Haley leaves the screen or loses
    // focus (a notification shade, the wake panel, another app): a song takes minutes, and the
    // headless copy already makes them with no window at all. Only playback stops on leaving.
    public void setResumed(boolean resumed) {
        this.resumed = resumed;
        if (!resumed) {
            synchronized (commitGate) { pendingSound = null; soundReviewEpoch++; }
            stopPlayback();
        }
    }
    public void setWindowFocused(boolean focused) { }

    public void register(BinaryMessenger messenger) {
        channel = new MethodChannel(messenger, "com.local.haley/generated_audio");
        channel.setMethodCallHandler((call, result) -> {
            // Delete, rename or share one made item by voice (HaleyOutputHistory).
            if (HaleyCatalogActions.handles(call.method)) {
                HaleyCatalogActions.run(call, result, catalog, ctx, worker, this::accessible, this::startScreen);
                return;
            }
            switch (call.method) {
                case "available":
                    // All required assets + native library presence, checked
                    // on the worker (never the UI thread) and WITHOUT loading
                    // a model: asset opens are metadata-only here, and the
                    // native lib is located, not loaded (seq326).
                    submit(result, () -> {
                        String[] required = {
                            "neural-audio/stable-audio-open-small-dit-0.3B-v1.0-Q4_K_M.gguf",
                            "neural-audio/stable-audio-open-small-oobleck-v1.0-Q4_K_M.gguf",
                            "neural-audio/t5-base-encoder-0.1B-v1.0-Q4_K_M.gguf",
                        };
                        for (int i = 0; i < required.length; i++) {
                            String asset = required[i];
                            if (HaleyModelStore.has(ctx, LocalAudio.FOLDER, LocalAudio.FILES[i], LocalAudio.SIZES[i])) continue;
                            try (var in = ctx.getAssets().open(asset)) {
                                if (in.read() < 0) return false;
                            } catch (IOException unavailable) { return false; }
                        }
                        // extractNativeLibs=0 in this app: ARM64 libraries
                        // are mapped from the APK, NOT extracted, so
                        // nativeLibraryDir may contain no file. Probe the
                        // APK zip entry for the primary ABI instead, and
                        // also accept an extracted copy when one exists.
                        // The installed app process can be 32-bit on a 64-bit phone.
                        String[] abis = android.os.Process.is64Bit() ? android.os.Build.SUPPORTED_64_BIT_ABIS
                                : android.os.Build.SUPPORTED_32_BIT_ABIS;
                        String abi = abis.length > 0 ? abis[0] : "";
                        boolean inApk = false;
                        try (var zip = new java.util.zip.ZipFile(
                                ctx.getApplicationInfo().sourceDir)) {
                            var entry = zip.getEntry("lib/" + abi + "/libhaley_audio.so");
                            inApk = entry != null && entry.getSize() == 1346776L && entry.getMethod() == java.util.zip.ZipEntry.STORED;
                        } catch (IOException ignored) {}
                        String nativeDir = ctx.getApplicationInfo().nativeLibraryDir;
                        boolean extracted = nativeDir != null
                                && new File(nativeDir, "libhaley_audio.so").isFile();
                        return inApk || extracted;
                    });
                    return;
                case "generate": {
                    String prompt = call.argument("prompt");
                    Integer seconds = call.argument("seconds");
                    if (!accessible() || !focused()) {
                        result.error("UNAVAILABLE", "Open Haley and unlock to generate audio.", null);
                        return;
                    }
                    if (prompt == null || prompt.isBlank() || prompt.length() > MAX_PROMPT
                            || seconds == null || seconds < 2 || seconds > 11) {
                        result.error("INVALID_PROMPT", "Enter up to 400 characters and 2 to 11 seconds.", null);
                        return;
                    }
                    generate(prompt.trim(), seconds, call.argument("jobId"), result);
                    return;
                }
                case "songAvailable":
                    // Songs with sung words (ACE-Step): the engine library in the APK and the
                    // four model files in Haley's model folder. Nothing is loaded here.
                    submit(result, () -> {
                        // The APK must supply the library for the running process,
                        // not merely the preferred ABI supported by the device.
                        if (!android.os.Process.is64Bit()) {
                            return Map.of("engine", false, "unsupported", true);
                        }
                        String[] abis = android.os.Build.SUPPORTED_64_BIT_ABIS;
                        String abi = abis.length > 0 ? abis[0] : "";
                        String nativeDir = ctx.getApplicationInfo().nativeLibraryDir;
                        boolean lib = nativeDir != null && new File(nativeDir, "libhaley_song.so").isFile();
                        if (!lib && !abi.isEmpty()) {
                            try (var zip = new java.util.zip.ZipFile(ctx.getApplicationInfo().sourceDir)) {
                                lib = zip.getEntry("lib/" + abi + "/libhaley_song.so") != null;
                            } catch (IOException ignored) {}
                        }
                        if (!lib) return Map.of("engine", false);
                        return Map.of("engine", true, "models", LocalSong.modelsPresent(ctx),
                                "missing", LocalSong.missing(ctx));
                    });
                    return;
                case "song": {
                    String caption = call.argument("caption");
                    String lyrics = call.argument("lyrics");
                    Integer seconds = call.argument("seconds");
                    if (!accessible() || !focused()) {
                        result.error("UNAVAILABLE", "Open Haley and unlock to make a song.", null);
                        return;
                    }
                    if (!android.os.Process.is64Bit()) {
                        result.error("UNAVAILABLE", "This app build cannot make songs on this phone.", null);
                        return;
                    }
                    if (caption == null || caption.isBlank() || caption.length() > MAX_PROMPT
                            || (lyrics != null && lyrics.length() > 4000) || seconds == null
                            || seconds < LocalSong.MIN_SECONDS || seconds > LocalSong.MAX_SECONDS) {
                        result.error("INVALID_PROMPT", "Describe the song in up to 400 characters, 10 seconds to 4 minutes.", null);
                        return;
                    }
                    makeSong(caption.trim(), lyrics == null ? "" : lyrics, seconds, call.argument("jobId"), result);
                    return;
                }
                case "canKeepMade":
                    result.success(accessible());
                    return;
                case "keepMade": {
                    // Online producers use the same private catalog as LocalAudio and LocalSong.
                    // Do not rely on the Flutter client to validate the returned media.
                    if (!accessible()) {
                        result.error("UNAVAILABLE", "Unlock the phone to keep generated audio.", null);
                        return;
                    }
                    Object raw = call.argument("bytes");
                    Object title = call.argument("label");
                    Object rawKind = call.argument("audioKind");
                    String audioKind = rawKind instanceof String kind ? kind : "";
                    if (!(raw instanceof byte[] bytes) || !(title instanceof String label)
                            || label.isBlank() || label.length() > MAX_PROMPT
                            || bytes.length > com.local.haley.agent.export.WavFormat.MAX_BYTES) {
                        result.error("INVALID_AUDIO", "No valid wave audio to keep.", null);
                        return;
                    }
                    final long token;
                    synchronized (commitGate) { token = generation; }
                    submit(result, () -> {
                        synchronized (commitGate) {
                            if (!accessible() || generation != token) throw new IOException("Cancelled");
                            return HaleyAudioIntake.keep(catalog, bytes, label.trim(), false, System.currentTimeMillis(), audioKind);
                        }
                    });
                    return;
                }
                case "list":
                    if (!accessible()) {
                        result.error("UNAVAILABLE", "Open Haley while unlocked.", null);
                        return;
                    }
                    Integer limit = call.arguments instanceof Map ? call.argument("limit") : null;
                    int most = limit == null ? 20 : Math.max(1, limit);
                    submit(result, () -> {
                        List<Map<String, Object>> items = new ArrayList<>();
                        for (var entry : catalog.list(most)) {
                            Map<String, Object> item = new java.util.HashMap<>(summary(entry));
                            item.put("seconds", catalog.seconds(entry.id));
                            items.add(item);
                        }
                        return items;
                    }, true);
                    return;
                case "preview": {
                    String id = call.argument("id");
                    String version = call.argument("version");
                    if (!accessible() || id == null || version == null
                            || !version.matches("^[a-f0-9]{64}$")) {
                        result.success(null);
                        return;
                    }
                    submit(result, () -> {
                        var audio = catalog.current(id);
                        if (!accessible() || audio == null
                                || !Objects.equals(audio.contentVersion, version)) return null;
                        return audio.bytes;
                    });
                    return;
                }
                case "play": {
                    String id = call.argument("id");
                    String version = call.argument("version");
                    String request = call.argument("request");
                    if (!accessible() || id == null || version == null
                            || (request != null && !request.matches("[a-zA-Z0-9_-]{1,80}"))) {
                        result.success(false);
                        return;
                    }
                    startPreview(id, version, request, result);
                    return;
                }
                case "previewStatus":
                    result.success(call.arguments instanceof String request && request.equals(previewRequest)
                            ? previewStatus : "NOT_CURRENT");
                    return;
                case "stopPlayback":
                    if (call.arguments == null || (call.arguments instanceof String request
                            && request.equals(previewRequest))) stopPlayback();
                    result.success(null);
                    return;

                case "prepareExport": {
                    String src = call.argument("id");
                    String hash = call.argument("version");
                    String label = call.argument("name");
                    if (!accessible() || !focused() || src == null
                            || hash == null || !hash.matches("^[0-9a-f]{64}$")
                            || label == null || label.length() > 240) { // library names, whole (cleanLabel)
                        result.success(Map.of("status", "UNAVAILABLE"));
                        return;
                    }
                    prepareExport(src, hash, label, result);
                    return;
                }
                case "confirmExport":
                    if (!accessible() || !focused()
                            || !(call.arguments instanceof String token) || token.length() > 40) {
                        result.success(Map.of("status", "EXPIRED"));
                        return;
                    }
                    confirmExport(token, result);
                    return;
                case "prepareSound": {
                    String id = call.argument("id");
                    String version = call.argument("version");
                    String type = call.argument("type");
                    String label = call.argument("name");
                    if (!soundReviewAllowed() || id == null || version == null
                            || !version.matches("^[0-9a-f]{64}$") || !HaleyPhoneSound.validType(type)
                            || label == null || label.length() > 240) { // library names, whole (cleanLabel)
                        result.success(Map.of("status", "UNAVAILABLE"));
                        return;
                    }
                    if (!HaleyPhoneSound.canWrite(ctx)) {
                        try {
                            startScreen(new android.content.Intent(
                                    android.provider.Settings.ACTION_MANAGE_WRITE_SETTINGS,
                                    android.net.Uri.parse("package:" + ctx.getPackageName())));
                        } catch (RuntimeException ignored) { }
                        result.success(Map.of("status", "NEEDS_WRITE_SETTINGS"));
                        return;
                    }
                    final long reviewEpoch;
                    synchronized (commitGate) { reviewEpoch = ++soundReviewEpoch; pendingSound = null; }
                    submit(result, () -> {
                        var item = catalog.current(id);
                        if (item == null || !Objects.equals(item.contentVersion, version)) {
                            return Map.of("status", "STALE_SOURCE");
                        }
                        String saved = catalog.label(id);
                        String name = SafExportWriter.cleanName(saved == null ? label : saved);
                        String token = UUID.randomUUID().toString();
                        synchronized (commitGate) {
                            if (reviewEpoch != soundReviewEpoch || !soundReviewAllowed()) return Map.of("status", "UNAVAILABLE");
                            pendingSound = new SoundReview(token, id, version, name, type,
                                    SystemClock.elapsedRealtime() + REVIEW_MS);
                        }
                        return Map.of("status", "REVIEW", "token", token, "name", name, "type", type);
                    });
                    return;
                }
                case "confirmSound": {
                    final SoundReview review;
                    final long confirmEpoch;
                    synchronized (commitGate) {
                        review = pendingSound;
                        pendingSound = null;
                        confirmEpoch = soundReviewEpoch;
                    }
                    if (!soundReviewAllowed() || review == null
                            || !(call.arguments instanceof String token) || !review.token().equals(token)
                            || SystemClock.elapsedRealtime() > review.expires()) {
                        result.success(Map.of("status", "EXPIRED"));
                        return;
                    }
                    submit(result, () -> {
                        var item = catalog.current(review.id());
                        if (item == null || !Objects.equals(item.contentVersion, review.version())) {
                            return Map.of("status", "STALE_SOURCE");
                        }
                        synchronized (commitGate) {
                            if (confirmEpoch != soundReviewEpoch || !soundReviewAllowed())
                                return Map.of("status", "EXPIRED");
                        }
                        return Map.of("status", HaleyPhoneSound.install(ctx.getApplicationContext(),
                                item.bytes, review.name(), review.type()));
                    });
                    return;
                }
                case "cancelSound":
                    synchronized (commitGate) { pendingSound = null; soundReviewEpoch++; }
                    result.success(null);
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

    private static Map<String, Object> summary(GeneratedImageCatalog.Entry entry) {
        return Map.of("id", entry.id, "version", entry.contentVersion, "label", entry.label,
                "createdAt", entry.createdAtMs);
    }

    private void generate(String prompt, int seconds, String progressJobId, MethodChannel.Result result) {
        final LocalAudio job;
        final long token;
        synchronized (commitGate) {
            if (render != null) {
                result.error("BUSY", "Local audio is still finishing.", null);
                return;
            }
            render = job = new LocalAudio(progressJobId);
            token = ++generation;
        }
        submit(result, () -> {
            File wavFile = null;
            try {
                if (!accessible() || job.stopped) throw new IOException("Cancelled");
                int seed = new java.security.SecureRandom().nextInt(Integer.MAX_VALUE);
                wavFile = job.generate(ctx.getApplicationContext(), prompt, seconds, seed, ignored -> {});
                if (!wavFile.isFile()) throw new IOException("Invalid output");
                byte[] bytes = Files.readAllBytes(wavFile.toPath());
                synchronized (commitGate) {
                    if (!accessible() || generation != token || job.stopped) {
                        throw new IOException("Cancelled");
                    }
                    return HaleyAudioIntake.keep(catalog, bytes, prompt, true, System.currentTimeMillis(), "sound");
                }
            } finally {
                if (wavFile != null) wavFile.delete(); // renderer temp; catalog copy is kept
                synchronized (commitGate) { if (render == job) render = null; }
            }
        });
    }

    private void makeSong(String caption, String lyrics, int seconds, String progressJobId, MethodChannel.Result result) {
        final LocalSong job;
        final long token;
        synchronized (commitGate) {
            if (render != null || song != null) {
                result.error("BUSY", "Local audio is still finishing.", null);
                return;
            }
            song = job = new LocalSong(progressJobId);
            token = ++generation;
        }
        submit(result, () -> {
            File wavFile = null;
            try {
                if (!accessible() || job.stopped) throw new IOException("Cancelled");
                int seed = new java.security.SecureRandom().nextInt(Integer.MAX_VALUE);
                wavFile = job.generate(ctx.getApplicationContext(), caption, lyrics, seconds, seed, ignored -> {});
                byte[] bytes = Files.readAllBytes(wavFile.toPath());
                synchronized (commitGate) {
                    if (!accessible() || generation != token || job.stopped) throw new IOException("Cancelled");
                    return HaleyAudioIntake.keep(catalog, bytes, caption, false, System.currentTimeMillis(), "song");
                }
            } finally {
                if (wavFile != null) wavFile.delete();
                synchronized (commitGate) { if (song == job) song = null; }
            }
        });
    }

    private void prepareExport(String id, String version, String requestedName,
            MethodChannel.Result result) {
        final long stamp;
        synchronized (commitGate) { pendingSave = null; stamp = ++exportRevision; }
        submit(result, () -> {
            HaleyGeneratedImages.FolderSnapshot folder = selectedFolder.get();
            if (folder == null) return Map.of("status", "FOLDER_REQUIRED");
            var item = catalog.current(id);
            if (item == null || !Objects.equals(item.contentVersion, version)) {
                return Map.of("status", "STALE_SOURCE");
            }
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
                    "folder", "selected folder", "name", name + ".wav", "destination", "selected");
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
        if (review == null || !review.token().equals(token)
                || SystemClock.elapsedRealtime() > review.expires()) {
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
                    review.version(), review.version(), "wav", review.baseName()));
            if (receipt.status != SafExportWriter.Status.OK) {
                return Map.of("status", receipt.status.name());
            }
            return Map.of("status", "OK", "bytes", receipt.receipt.get("bytesWritten"));
        });
    }

    /** Disk and decoder setup stay off-main; only the still-current request can start. */
    private void startPreview(String id, String version, String request, MethodChannel.Result result) {
        stopPlayback();
        final long ticket = previewRevision;
        previewRequest = request;
        previewStatus = "STARTING";
        try {
            worker.execute(() -> {
                File file = null;
                MediaPlayer prepared = null;
                String status = "UNAVAILABLE";
                try {
                    var audio = catalog.current(id);
                    if (audio == null || !Objects.equals(audio.contentVersion, version)) {
                        status = "STALE";
                    } else {
                        file = File.createTempFile("haley-audio-preview-", ".wav", ctx.getCacheDir());
                        Files.write(file.toPath(), audio.bytes);
                        prepared = new MediaPlayer();
                        prepared.setDataSource(file.getAbsolutePath());
                        prepared.prepare();
                        status = "READY";
                    }
                } catch (Exception | LinkageError ignored) { }
                final File wav = file;
                final MediaPlayer next = prepared;
                final String loaded = status;
                main.post(() -> {
                    if (ticket != previewRevision || !accessible() || !"READY".equals(loaded)) {
                        disposePreview(next, wav);
                        if (ticket == previewRevision) previewStatus = "READY".equals(loaded) ? "STOPPED" : loaded;
                        result.success(false);
                        return;
                    }
                    player = next;
                    previewFile = wav;
                    try {
                        next.setOnCompletionListener(p -> finishPreview(ticket, p, "FINISHED"));
                        next.setOnErrorListener((p, what, extra) -> {
                            finishPreview(ticket, p, "UNAVAILABLE");
                            return true;
                        });
                        next.start();
                        previewStatus = "PLAYING";
                        result.success(true);
                    } catch (RuntimeException refused) {
                        finishPreview(ticket, next, "UNAVAILABLE");
                        result.success(false);
                    }
                });
            });
        } catch (RejectedExecutionException ignored) {
            previewStatus = "UNAVAILABLE";
            result.success(false);
        }
    }

    private void finishPreview(long ticket, MediaPlayer exact, String state) {
        if (previewRevision != ticket || exact != player) return;
        final File file = previewFile;
        player = null;
        previewFile = null;
        previewStatus = state;
        disposePreview(exact, file);
    }

    private static void disposePreview(MediaPlayer exact, File wav) {
        if (exact != null) {
            try { exact.release(); } catch (RuntimeException ignored) { }
        }
        if (wav != null) wav.delete();
    }

    private void stopPlayback() {
        if (android.os.Looper.myLooper() != main.getLooper()) {
            main.post(this::stopPlayback);
            return;
        }
        ++previewRevision;
        final MediaPlayer exact = player;
        final File file = previewFile;
        player = null;
        previewFile = null;
        previewStatus = "STOPPED";
        disposePreview(exact, file);
    }

    private void cancel() {
        final LocalAudio job;
        synchronized (commitGate) { generation++; exportRevision++; pendingSave = null; pendingSound = null; job = render; }
        if (job != null) job.stop();
        final LocalSong songJob;
        synchronized (commitGate) { songJob = song; }
        if (songJob != null) songJob.stop();
    }

    interface Work { Object run() throws Exception; }

    private void submit(MethodChannel.Result result, Work work) {
        submit(result, work, false);
    }

    private void submit(MethodChannel.Result result, Work work, boolean reportDenied) {
        try {
            worker.execute(() -> {
                try {
                    Object value = work.run();
                    main.post(() -> {
                        if (accessible()) result.success(value);
                        else if (reportDenied) result.error("UNAVAILABLE", "Open Haley while unlocked.", null);
                        else result.success(null);
                    });
                } catch (Exception | LinkageError error) {
                    main.post(() -> result.error("AUDIO_UNAVAILABLE",
                            "The local audio operation did not finish.", null));
                }
            });
        } catch (RejectedExecutionException ignored) {
            result.error("AUDIO_UNAVAILABLE", "The audio screen has closed.", null);
        }
    }

    @Override public void close() {
        synchronized (LIVE) { LIVE.remove(this); }
        closed = true;
        stopPlayback();
        cancel();
        if (channel != null) channel.setMethodCallHandler(null);
        worker.shutdown();
    }
}
