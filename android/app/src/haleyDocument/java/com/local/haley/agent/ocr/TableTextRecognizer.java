package com.local.haley.agent.ocr;

import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.content.Context;
import android.media.ExifInterface;
import java.io.File;
import java.util.ArrayList;
import java.util.List;

/**
 * Haley's open on-device reader (HaleyOcr, PP-OCRv5 on ONNX Runtime) mapped to
 * {@link OcrTableAdapter.Word}.
 * Reads only the capture file Haley's own camera session wrote; the caller
 * resolves capture id -> private file. Must not run on the main thread.
 */
public final class TableTextRecognizer implements OcrTableAdapter.Recognizer {
  public interface CaptureFiles {
    /** App-private file for this capture, or null. */
    File fileFor(OcrTableAdapter.Capture capture);
  }

  private final CaptureFiles files;
  private final HaleySigns recognizer;

  public TableTextRecognizer(Context context, CaptureFiles files) {
    this.files = files;
    this.recognizer = new HaleySigns(context);
  }

  @Override
  public List<OcrTableAdapter.Word> recognize(OcrTableAdapter.Capture capture) throws Exception {
    HaleyOcr.Reading text = readPrivateText(files.fileFor(capture));
    List<OcrTableAdapter.Word> out = new ArrayList<>();
    for (HaleyOcr.Line line : text.lines()) {
      for (HaleyOcr.Word e : line.words()) {
        HaleyOcr.Box r = e.box();
        out.add(new OcrTableAdapter.Word(e.text(), r.left(), r.top(), r.right(), r.bottom(),
            e.confidence()));
      }
    }
    return out;
  }

  public String readWords(File validatedPrivateFile) throws Exception {
    return readPrivateText(validatedPrivateFile).getText();
  }

  /** A rendered private PDF page is already correctly oriented and must
   * not be written to another file just to read it. */
  public String readWords(Bitmap validatedPrivatePage) throws Exception {
    return recognizer.read(validatedPrivatePage, 0).getText();
  }

  private HaleyOcr.Reading readPrivateText(File f) throws Exception {
    if (f == null || !f.isFile()) throw new IllegalStateException("No private capture file.");
    ExifInterface exif = new ExifInterface(f.getPath());
    int rotation = switch (exif.getAttributeInt(ExifInterface.TAG_ORIENTATION,
        ExifInterface.ORIENTATION_UNDEFINED)) {
      case ExifInterface.ORIENTATION_UNDEFINED, ExifInterface.ORIENTATION_NORMAL -> 0;
      case ExifInterface.ORIENTATION_ROTATE_90 -> 90;
      case ExifInterface.ORIENTATION_ROTATE_180 -> 180;
      case ExifInterface.ORIENTATION_ROTATE_270 -> 270;
      default -> throw new IllegalStateException("Unsupported mirrored document orientation.");
    };
    BitmapFactory.Options bounds = new BitmapFactory.Options();
    bounds.inJustDecodeBounds = true;
    BitmapFactory.decodeFile(f.getPath(), bounds);
    if (bounds.outWidth < 64 || bounds.outHeight < 64 ||
        bounds.outWidth > 8192 || bounds.outHeight > 8192) {
      throw new IllegalStateException("Unsupported capture dimensions.");
    }
    BitmapFactory.Options decode = new BitmapFactory.Options();
    // Bound the pixel allocation even if chat or image models are resident.
    decode.inSampleSize = 1;
    while (Math.max(bounds.outWidth, bounds.outHeight) / decode.inSampleSize > 2048) {
      decode.inSampleSize *= 2;
    }
    Bitmap bm = BitmapFactory.decodeFile(f.getPath(), decode);
    if (bm == null) throw new IllegalStateException("Unreadable capture.");
    try {
      return recognizer.read(bm, rotation);
    } finally {
      bm.recycle();
    }
  }

  public void close() {
    recognizer.close();
  }
}
