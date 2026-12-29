package com.local.haley.agent.share;

import android.app.Activity;
import android.app.KeyguardManager;
import android.content.ActivityNotFoundException;
import android.content.ClipData;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.net.Uri;
import androidx.core.content.FileProvider;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.UUID;

/**
 * Android side of {@link DraftHandoff}: a FileProvider-served share folder
 * (cacheDir/haley-share/<random>/name) and the system share sheet.
 *
 * <p>Manifest (owned by the integrator):
 * <pre>
 * &lt;provider android:name="androidx.core.content.FileProvider"
 *     android:authorities="${applicationId}.haleyshare"
 *     android:exported="false" android:grantUriPermissions="true"&gt;
 *   &lt;meta-data android:name="android.support.FILE_PROVIDER_PATHS"
 *       android:resource="@xml/haley_share_paths"/&gt;
 * &lt;/provider&gt;
 * </pre>
 * res/xml/haley_share_paths.xml: {@code <paths><cache-path name="share" path="haley-share/"/></paths>}
 * Only that one folder is exposed. The intent carries only a read grant on
 * the single URI, no recipients, and goes through Intent.createChooser so
 * the owner always picks the app.
 */
public final class AndroidDraftPlatform implements DraftHandoff.Platform, DraftHandoff.ShareFolder {
  private final Activity activity;
  private final String authority;
  private final File root;

  public AndroidDraftPlatform(Activity activity) {
    this.activity = activity;
    this.authority = activity.getPackageName() + ".haleyshare";
    this.root = new File(activity.getCacheDir(), "haley-share");
  }

  // --- ShareFolder ---

  @Override
  public String create(String displayName) throws IOException {
    File dir = new File(root, UUID.randomUUID().toString());
    if (!dir.mkdirs()) throw new IOException("mkdir");
    File f = new File(dir, displayName);
    if (!f.getCanonicalPath().startsWith(dir.getCanonicalPath() + File.separator)) {
      throw new IOException("name escapes share folder");
    }
    if (!f.createNewFile()) throw new IOException("exists");
    return f.getAbsolutePath();
  }

  private File file(String handle) throws IOException {
    File f = new File(handle);
    if (!f.getCanonicalPath().startsWith(root.getCanonicalPath() + File.separator)) {
      throw new IOException("outside share folder");
    }
    return f;
  }

  @Override
  public OutputStream write(String handle) throws IOException {
    return new FileOutputStream(file(handle));
  }

  @Override
  public InputStream read(String handle) throws IOException {
    return new FileInputStream(file(handle));
  }

  @Override
  public void delete(String handle) {
    try {
      File f = file(handle);
      f.delete();
      File dir = f.getParentFile();
      if (dir != null) dir.delete();
    } catch (IOException ignored) {
      // Outside the folder: never delete.
    }
  }

  @Override
  public String contentUri(String handle) {
    try {
      return FileProvider.getUriForFile(activity, authority, file(handle)).toString();
    } catch (IOException e) {
      throw new IllegalStateException(e);
    }
  }

  // --- Platform ---

  @Override
  public boolean isLocked() {
    KeyguardManager km = activity.getSystemService(KeyguardManager.class);
    return km == null || km.isDeviceLocked() || km.isKeyguardLocked();
  }

  @Override
  public boolean hasHandler(String mimeType) {
    Intent probe = new Intent(Intent.ACTION_SEND).setType(mimeType);
    return !activity.getPackageManager()
        .queryIntentActivities(probe, 0).isEmpty();
  }

  @Override
  public boolean openChooser(DraftHandoff.Draft d) {
    Uri uri = Uri.parse(d.contentUri);
    Intent send = new Intent(Intent.ACTION_SEND)
        .setType(d.mimeType)
        .putExtra(Intent.EXTRA_STREAM, uri)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
    if (!d.subject.isEmpty()) send.putExtra(Intent.EXTRA_SUBJECT, d.subject);
    if (!d.body.isEmpty()) send.putExtra(Intent.EXTRA_TEXT, d.body);
    // ClipData so the read grant travels through the chooser to the chosen app.
    send.setClipData(ClipData.newRawUri("", uri));
    Intent chooser = Intent.createChooser(send, d.chooserTitle);
    chooser.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
    try {
      activity.startActivity(chooser);
      return true;
    } catch (ActivityNotFoundException | SecurityException e) {
      return false;
    }
  }

  @Override
  public boolean hasEmailApp() {
    Intent probe = new Intent(Intent.ACTION_SENDTO, Uri.parse("mailto:"));
    return !activity.getPackageManager()
        .queryIntentActivities(probe, 0).isEmpty();
  }

  /**
   * Plain ACTION_SEND (one recipient in EXTRA_EMAIL, EXTRA_STREAM, ClipData
   * read grant) in a chooser that excludes every SEND handler which is not
   * also an exact mailto: (SENDTO) component. Package identity alone is not enough.
   *
   * <p>Not used: a SENDTO mailto: selector. On API 36 the chooser then found
   * no targets at all (emulator run 2026-12-04, Gmail and a fake client
   * installed). Haley can not see the compose screen, so the caller only
   * reports that the email app picker opened; the owner checks the draft.
   */
  @Override
  public boolean openEmailCompose(DraftHandoff.Draft d, String recipient) {
    PackageManager pm = activity.getPackageManager();
    java.util.Set<android.content.ComponentName> mail = new java.util.HashSet<>();
    for (android.content.pm.ResolveInfo ri : pm.queryIntentActivities(
        new Intent(Intent.ACTION_SENDTO, Uri.parse("mailto:")), 0)) {
      if (ri.activityInfo != null && ri.activityInfo.exported) {
        mail.add(new android.content.ComponentName(ri.activityInfo.packageName, ri.activityInfo.name));
      }
    }
    Uri uri = Uri.parse(d.contentUri);
    Intent send = new Intent(Intent.ACTION_SEND)
        .setType(d.mimeType)
        .putExtra(Intent.EXTRA_EMAIL, new String[] {recipient})
        .putExtra(Intent.EXTRA_STREAM, uri)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
    if (!d.subject.isEmpty()) send.putExtra(Intent.EXTRA_SUBJECT, d.subject);
    if (!d.body.isEmpty()) send.putExtra(Intent.EXTRA_TEXT, d.body);
    send.setClipData(ClipData.newRawUri("", uri));
    java.util.List<android.content.ComponentName> exclude = new java.util.ArrayList<>();
    boolean anyMail = false;
    for (android.content.pm.ResolveInfo ri : pm.queryIntentActivities(send, 0)) {
      if (ri.activityInfo == null || !ri.activityInfo.exported) continue;
      android.content.ComponentName target =
          new android.content.ComponentName(ri.activityInfo.packageName, ri.activityInfo.name);
      if (mail.contains(target)) {
        anyMail = true;
      } else {
        exclude.add(target);
      }
    }
    if (!anyMail) return false;
    Intent chooser = Intent.createChooser(send, d.chooserTitle);
    chooser.putExtra(Intent.EXTRA_EXCLUDE_COMPONENTS, exclude.toArray(new android.content.ComponentName[0]));
    chooser.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
    try {
      activity.startActivity(chooser);
      return true;
    } catch (ActivityNotFoundException | SecurityException e) {
      return false;
    }
  }
  /** Removes handoff copies older than maxAgeMs (call on app start). */
  public static void sweep(Context ctx, long nowMs, long maxAgeMs) {
    File[] dirs = new File(ctx.getCacheDir(), "haley-share").listFiles();
    if (dirs == null) return;
    for (File dir : dirs) {
      if (nowMs - dir.lastModified() < maxAgeMs) continue;
      File[] files = dir.listFiles();
      if (files != null) for (File f : files) f.delete();
      dir.delete();
    }
  }
}
