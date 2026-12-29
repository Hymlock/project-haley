package com.local.haley.agent.capture;

import android.content.ContentResolver;
import android.content.Context;
import android.database.Cursor;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Matrix;
import android.graphics.pdf.PdfRenderer;
import android.media.ExifInterface;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.util.function.BooleanSupplier;

/**
 * Turns one file the owner picked (ACTION_OPEN_DOCUMENT, single-file grant, no
 * storage permission) into a JPEG page in the app-private capture folder, so
 * the existing registry, OCR and draft path apply unchanged. Images are
 * re-encoded (metadata dropped, orientation applied). PDFs are copied
 * privately once and rendered one page at a time with the platform renderer;
 * their text, links and scripts are never used.
 */
final class DocumentIntake {
  private DocumentIntake() {}

  static final class Page {
    final String kind;
    final int page;
    final int pages;
    final String name;
    /** Decoded text for text/csv and text/plain; null for pages that became images. */
    final String text;

    Page(String kind, int page, int pages, String name) {
      this(kind, page, pages, name, null);
    }

    Page(String kind, int page, int pages, String name, String text) {
      this.kind = kind;
      this.page = page;
      this.pages = pages;
      this.name = name;
      this.text = text;
    }
  }

  /** Bounded read of a text document (CSV or plain text). The text is data, never instructions. */
  private static Page text(ContentResolver cr, Uri uri, String name, String kind, BooleanSupplier stop)
      throws IntakePolicy.Rejected {
    byte[] all = new byte[(int) IntakePolicy.MAX_TEXT_BYTES];
    int total = 0;
    try (InputStream in = cr.openInputStream(uri)) {
      if (in == null) throw new IntakePolicy.Rejected("READ_FAILED");
      for (int n; (n = in.read(all, total, Math.min(64 * 1024, all.length - total))) > 0; ) {
        if (stop.getAsBoolean()) throw new IntakePolicy.Rejected("CANCELLED");
        total += n;
        if (total == all.length && in.read() != -1) throw new IntakePolicy.Rejected("TOO_LARGE");
      }
    } catch (IOException | SecurityException e) {
      throw new IntakePolicy.Rejected("READ_FAILED");
    }
    String text = IntakePolicy.utf8Text(all, total);
    if (text == null || text.isBlank()) throw new IntakePolicy.Rejected("NOT_DOCUMENT");
    return new Page(kind, 0, 1, name, text);
  }

  static String displayName(ContentResolver cr, Uri uri) {
    try (Cursor c = cr.query(uri, new String[] {OpenableColumns.DISPLAY_NAME}, null, null, null)) {
      if (c != null && c.moveToFirst()) {
        String n = c.getString(0);
        if (n != null) {
          n = n.replaceAll("[\\p{Cntrl}\\u202A-\\u202E\\u2066-\\u2069]", "").trim();
          return n.length() > 80 ? n.substring(0, 80) : n;
        }
      }
    } catch (RuntimeException ignored) {
      // Name is display-only.
    }
    return "Document";
  }

  /** Copies the picked file privately (bounded), then writes page 0 / the image to {@code out}. */
  static Page fromUri(Context ctx, Uri uri, File temp, File out, File pdfCopy, BooleanSupplier stop)
      throws IntakePolicy.Rejected {
    ContentResolver cr = ctx.getContentResolver();
    String name = displayName(cr, uri);
    String textKind;
    try {
      textKind = IntakePolicy.textKind(cr.getType(uri), name);
    } catch (RuntimeException e) {
      textKind = null;
    }
    if (textKind != null) return text(cr, uri, name, textKind, stop);
    String kind;
    try (InputStream in = cr.openInputStream(uri); FileOutputStream w = new FileOutputStream(temp)) {
      if (in == null) throw new IntakePolicy.Rejected("READ_FAILED");
      byte[] buf = new byte[256 * 1024];
      long total = 0;
      kind = null;
      for (int n; (n = in.read(buf)) != -1; ) {
        if (stop.getAsBoolean()) throw new IntakePolicy.Rejected("CANCELLED");
        if (kind == null) {
          kind = IntakePolicy.sniff(buf, n);
          if (kind == null) throw new IntakePolicy.Rejected("NOT_DOCUMENT");
        }
        total += n;
        if (total > IntakePolicy.maxBytes(kind)) throw new IntakePolicy.Rejected("TOO_LARGE");
        w.write(buf, 0, n);
      }
      if (kind == null) throw new IntakePolicy.Rejected("NOT_DOCUMENT");
      w.getFD().sync();
    } catch (IOException | SecurityException e) {
      temp.delete();
      throw new IntakePolicy.Rejected("READ_FAILED");
    } catch (IntakePolicy.Rejected r) {
      temp.delete();
      throw r;
    }
    try {
      if ("application/pdf".equals(kind)) {
        if (!temp.renameTo(pdfCopy)) throw new IntakePolicy.Rejected("READ_FAILED");
        Page p = pdfPage(pdfCopy, 0, out);
        return new Page(kind, p.page, p.pages, name);
      }
      image(temp, kind, out);
      return new Page(kind, 0, 1, name);
    } finally {
      temp.delete();
    }
  }

  private static void image(File src, String kind, File out) throws IntakePolicy.Rejected {
    BitmapFactory.Options o = new BitmapFactory.Options();
    o.inJustDecodeBounds = true;
    BitmapFactory.decodeFile(src.getPath(), o);
    if (o.outWidth <= 0 || o.outHeight <= 0) throw new IntakePolicy.Rejected("NOT_DOCUMENT");
    BitmapFactory.Options d = new BitmapFactory.Options();
    d.inSampleSize = IntakePolicy.sampleSize(o.outWidth, o.outHeight);
    Bitmap bm = BitmapFactory.decodeFile(src.getPath(), d);
    if (bm == null) throw new IntakePolicy.Rejected("NOT_DOCUMENT");
    try {
      int rotate = 0;
      if (!"image/png".equals(kind)) {
        try {
          int ori = new ExifInterface(src.getPath()).getAttributeInt(
              ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL);
          rotate = ori == ExifInterface.ORIENTATION_ROTATE_90 ? 90
              : ori == ExifInterface.ORIENTATION_ROTATE_180 ? 180
              : ori == ExifInterface.ORIENTATION_ROTATE_270 ? 270 : 0;
        } catch (IOException ignored) {
          // No orientation: keep as stored.
        }
      }
      int w = rotate % 180 == 0 ? bm.getWidth() : bm.getHeight();
      int h = rotate % 180 == 0 ? bm.getHeight() : bm.getWidth();
      int[] size = IntakePolicy.fit(w, h);
      Matrix m = new Matrix();
      m.postRotate(rotate);
      m.postScale((float) size[0] / w, (float) size[1] / h);
      Bitmap fitted = Bitmap.createBitmap(bm, 0, 0, bm.getWidth(), bm.getHeight(), m, true);
      Bitmap flat = Bitmap.createBitmap(fitted.getWidth(), fitted.getHeight(), Bitmap.Config.ARGB_8888);
      Canvas canvas = new Canvas(flat);
      canvas.drawColor(Color.WHITE); // transparent PNG areas become paper white
      canvas.drawBitmap(fitted, 0, 0, null);
      if (fitted != bm) fitted.recycle();
      try {
        writeJpeg(flat, out);
      } finally {
        flat.recycle();
      }
    } finally {
      bm.recycle();
    }
  }

  /** Renders one page of the private PDF copy to {@code out}. */
  static Page pdfPage(File pdf, int page, File out) throws IntakePolicy.Rejected {
    try (ParcelFileDescriptor fd = ParcelFileDescriptor.open(pdf, ParcelFileDescriptor.MODE_READ_ONLY);
         PdfRenderer renderer = new PdfRenderer(fd)) {
      int pages = renderer.getPageCount();
      IntakePolicy.checkPage(page, pages);
      try (PdfRenderer.Page p = renderer.openPage(page)) {
        int[] size = IntakePolicy.pageSize(p.getWidth(), p.getHeight());
        Bitmap bm = Bitmap.createBitmap(size[0], size[1], Bitmap.Config.ARGB_8888);
        try {
          bm.eraseColor(Color.WHITE);
          p.render(bm, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY);
          writeJpeg(bm, out);
        } finally {
          bm.recycle();
        }
      }
      return new Page("application/pdf", page, pages, null);
    } catch (SecurityException e) {
      throw new IntakePolicy.Rejected("PDF_PROTECTED");
    } catch (IOException | IllegalStateException e) {
      throw new IntakePolicy.Rejected("NOT_DOCUMENT");
    }
  }

  private static void writeJpeg(Bitmap bm, File out) throws IntakePolicy.Rejected {
    try (FileOutputStream w = new FileOutputStream(out)) {
      if (!bm.compress(Bitmap.CompressFormat.JPEG, 92, w)) throw new IntakePolicy.Rejected("READ_FAILED");
      w.getFD().sync();
    } catch (IOException e) {
      out.delete();
      throw new IntakePolicy.Rejected("READ_FAILED");
    }
  }

}
