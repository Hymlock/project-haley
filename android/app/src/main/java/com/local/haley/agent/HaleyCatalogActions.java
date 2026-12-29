package com.local.haley.agent;

import android.content.ClipData;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import androidx.core.content.FileProvider;
import com.local.haley.agent.export.GeneratedImageCatalog;
import com.local.haley.agent.export.SafExportWriter;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.io.File;
import java.nio.file.Files;
import java.util.Objects;
import java.util.concurrent.Executor;
import java.util.function.BooleanSupplier;
import java.util.function.Consumer;

/**
 * Voice actions on one made picture, sound or song in a private catalog (owner, Dec 8:
 * "manipulate anything we need to by voice"): forget (delete it from Haley), rename, and
 * share through Android's share sheet. Each names the exact version it was shown, so a
 * changed or missing entry is never touched.
 */
final class HaleyCatalogActions {
    private HaleyCatalogActions() {}

    static boolean handles(String method) {
        return "forget".equals(method) || "rename".equals(method) || "share".equals(method);
    }

    static void run(MethodCall call, MethodChannel.Result result, GeneratedImageCatalog catalog, Context ctx,
                    Executor worker, BooleanSupplier accessible, Consumer<Intent> start) {
        String id = call.argument("id");
        String version = call.argument("version");
        String name = call.argument("name");
        if (!accessible.getAsBoolean() || id == null || version == null || !version.matches("^[a-f0-9]{64}$")
                || ("rename".equals(call.method) && (name == null || name.isBlank() || name.length() > 120))) {
            result.success(false);
            return;
        }
        android.os.Handler main = new android.os.Handler(android.os.Looper.getMainLooper());
        try {
            worker.execute(() -> {
                Object out;
                try {
                    var item = catalog.current(id);
                    if (!accessible.getAsBoolean() || item == null || !Objects.equals(item.contentVersion, version)) {
                        out = false;
                    } else if ("forget".equals(call.method)) {
                        out = catalog.forget(id);
                    } else if ("rename".equals(call.method)) {
                        out = catalog.rename(id, name.trim());
                    } else {
                        // A copy in Haley's cache, named after it, offered to the share sheet.
                        File dir = new File(ctx.getCacheDir(), "share");
                        if (!dir.isDirectory() && !dir.mkdirs()) throw new java.io.IOException("No share dir.");
                        File[] old = dir.listFiles();
                        if (old != null) for (File f : old) f.delete();
                        String base = name == null || name.isBlank() ? "haley" : SafExportWriter.cleanName(name);
                        File copy = new File(dir, base + ("audio/wav".equals(item.mimeType) ? ".wav" : ".png"));
                        Files.write(copy.toPath(), item.bytes);
                        Uri uri = FileProvider.getUriForFile(ctx, ctx.getPackageName() + ".fileprovider", copy);
                        Intent send = new Intent(Intent.ACTION_SEND).setType(item.mimeType).putExtra(Intent.EXTRA_STREAM, uri);
                        send.setClipData(ClipData.newRawUri(copy.getName(), uri));
                        send.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
                        Intent chooser = Intent.createChooser(send, copy.getName());
                        main.post(() -> {
                            try { start.accept(chooser); } catch (RuntimeException ignored) { }
                        });
                        out = true;
                    }
                } catch (Exception e) {
                    out = false;
                }
                final Object done = out;
                main.post(() -> result.success(done));
            });
        } catch (RuntimeException busy) {
            result.success(false);
        }
    }
}
