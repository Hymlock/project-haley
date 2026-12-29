package com.local.haley.agent.export;

import android.app.KeyguardManager;
import android.content.ContentResolver;
import android.content.Context;
import android.content.UriPermission;
import android.database.Cursor;
import android.net.Uri;
import android.provider.DocumentsContract;
import java.io.FileNotFoundException;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;
import java.util.function.BooleanSupplier;

/**
 * Real Storage Access Framework adapters for {@link SafExportWriter}.
 * Integration (owned by the integration checkout): persist the tree URI the
 * owner picked with ACTION_OPEN_DOCUMENT_TREE (takePersistableUriPermission
 * read+write) under an opaque handle, and pass that handle map here.
 */
public final class AndroidSafStore implements SafExportWriter.Store {
  private final ContentResolver resolver;

  public AndroidSafStore(Context context) {
    this.resolver = context.getContentResolver();
  }

  /**
   * Handle -> persisted tree. The handle map is Haley's own record of what
   * the owner picked; the grant is valid only while Android still lists the
   * exact URI in getPersistedUriPermissions().
   */
  public static SafExportWriter.Grants grants(Context context, Map<String, String> handleToTreeUri) {
    ContentResolver resolver = context.getContentResolver();
    return handle -> {
      String tree = handleToTreeUri.get(handle);
      if (tree == null) return null;
      for (UriPermission p : resolver.getPersistedUriPermissions()) {
        if (p.getUri().toString().equals(tree)) {
          return new SafExportWriter.TreeGrant(tree, p.isReadPermission(), p.isWritePermission());
        }
      }
      return null;
    };
  }

  public static SafExportWriter.Device device(Context context, BooleanSupplier cancelRequested) {
    KeyguardManager km = (KeyguardManager) context.getSystemService(Context.KEYGUARD_SERVICE);
    return new SafExportWriter.Device() {
      @Override
      public boolean isLocked() {
        return km == null || km.isDeviceLocked();
      }

      @Override
      public boolean cancelRequested() {
        return cancelRequested.getAsBoolean();
      }
    };
  }

  private static Uri treeRoot(String treeUri) {
    Uri tree = Uri.parse(treeUri);
    return DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree));
  }

  @Override
  public Set<String> childNames(String treeUri) throws IOException {
    Uri tree = Uri.parse(treeUri);
    Uri children = DocumentsContract.buildChildDocumentsUriUsingTree(
        tree, DocumentsContract.getTreeDocumentId(tree));
    Set<String> names = new HashSet<>();
    try (Cursor c = resolver.query(children,
        new String[] {DocumentsContract.Document.COLUMN_DISPLAY_NAME}, null, null, null)) {
      if (c == null) throw new IOException("Provider returned no listing.");
      while (c.moveToNext()) names.add(c.getString(0));
    }
    return names;
  }

  @Override
  public String createExact(String treeUri, String mimeType, String displayName) throws IOException {
    Uri doc;
    try {
      doc = DocumentsContract.createDocument(resolver, treeRoot(treeUri), mimeType, displayName);
    } catch (FileNotFoundException e) {
      return null;
    }
    if (doc == null) return null;
    // Providers may silently rename on collision ("x (1).png"): that is not
    // the name the owner approved, so remove it and let the caller pick the next.
    String actual = null;
    try (Cursor c = resolver.query(doc,
        new String[] {DocumentsContract.Document.COLUMN_DISPLAY_NAME}, null, null, null)) {
      if (c != null && c.moveToFirst()) actual = c.getString(0);
    }
    if (!displayName.equals(actual)) {
      DocumentsContract.deleteDocument(resolver, doc);
      return null;
    }
    return doc.toString();
  }

  @Override
  public boolean isInsideTree(String treeUri, String documentUri) throws IOException {
    Uri tree = Uri.parse(treeUri);
    Uri doc = Uri.parse(documentUri);
    if (!tree.getAuthority().equals(doc.getAuthority())) return false;
    try {
      return DocumentsContract.isChildDocument(resolver, treeRoot(treeUri), doc);
    } catch (UnsupportedOperationException | FileNotFoundException e) {
      // Provider cannot prove containment: fail closed (no string-prefix guess).
      return false;
    }
  }

  @Override
  public OutputStream openWrite(String documentUri) throws IOException {
    OutputStream out = resolver.openOutputStream(Uri.parse(documentUri), "wt");
    if (out == null) throw new IOException("No output stream.");
    return out;
  }

  @Override
  public InputStream openRead(String documentUri) throws IOException {
    InputStream in = resolver.openInputStream(Uri.parse(documentUri));
    if (in == null) throw new IOException("No input stream.");
    return in;
  }

  @Override
  public void delete(String documentUri) throws IOException {
    DocumentsContract.deleteDocument(resolver, Uri.parse(documentUri));
  }
}
