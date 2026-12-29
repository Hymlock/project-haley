package com.local.haley.agent.share;

import android.content.Context;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import androidx.annotation.NonNull;
import androidx.core.content.FileProvider;
import java.io.File;
import java.io.FileNotFoundException;
import java.util.List;
import java.util.concurrent.TimeUnit;

/** One read-only URI per approved copy; never serves a private original. */
public final class HaleyDraftCacheProvider extends FileProvider {
  public static final long MAX_AGE_MS = TimeUnit.HOURS.toMillis(2);
  private static final String ROOT = "haley-share";

  @Override
  public ParcelFileDescriptor openFile(@NonNull Uri uri, @NonNull String mode)
      throws FileNotFoundException {
    if (!"r".equals(mode)) throw new FileNotFoundException("Read-only attachment.");
    final Context ctx = getContext();
    final List<String> parts = uri.getPathSegments();
    if (ctx == null || parts.size() != 3 || !ROOT.equals(parts.get(0))
        || !parts.get(1).matches("[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}")
        || !parts.get(2).matches("[a-zA-Z0-9._() -]{1,100}")
        || parts.get(2).equals(".") || parts.get(2).equals("..")) {
      throw new FileNotFoundException("Unknown attachment.");
    }
    final File directory = new File(new File(ctx.getCacheDir(), ROOT), parts.get(1));
    final long timestamp = directory.lastModified();
    final long age = System.currentTimeMillis() - timestamp;
    if (timestamp <= 0 || age < 0 || age >= MAX_AGE_MS) {
      throw new FileNotFoundException("Attachment expired. Prepare a new draft.");
    }
    return super.openFile(uri, mode);
  }
}
