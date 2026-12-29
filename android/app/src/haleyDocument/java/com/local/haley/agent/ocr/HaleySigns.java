package com.local.haley.agent.ocr;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.Matrix;
import java.util.ArrayList;
import java.util.List;
import java.util.function.BooleanSupplier;

/**
 * Reads the words in a picture whatever alphabet they are in. Haley's open reader (HaleyOcr) finds
 * the lines once; its main recognizer reads Latin, Chinese and Japanese, and the Korean and
 * Devanagari ones look only when the page is not plainly Latin; the one that finds its own letters
 * is believed (HaleySignPick). All on the phone. Not for the main thread.
 */
public final class HaleySigns implements AutoCloseable {
  private final Context context;
  private HaleyOcr ocr;
  private boolean closed;

  public HaleySigns(Context context) {
    this.context = context;
  }

  /** The reading of [picture], turned by [rotation] degrees, by the reader that knows its letters. */
  public HaleyOcr.Reading read(Bitmap picture, int rotation) throws Exception {
    return read(picture, rotation, () -> false);
  }

  /** As above; stops between lines once [stop] says so (CancellationException). */
  public synchronized HaleyOcr.Reading read(Bitmap picture, int rotation, BooleanSupplier stop) throws Exception {
    if (closed) throw new IllegalStateException("closed");
    if (ocr == null) ocr = new HaleyOcr(context);
    Bitmap upright = picture;
    if (rotation % 360 != 0) {
      Matrix turn = new Matrix();
      turn.postRotate(rotation);
      upright = Bitmap.createBitmap(picture, 0, 0, picture.getWidth(), picture.getHeight(), turn, true);
    }
    try {
      List<HaleyOcr.Box> lines = ocr.find(upright);
      HaleyOcr.Reading main = ocr.read(upright, lines, HaleyOcr.MAIN, stop);
      List<HaleySignPick.Line> mine = picks(main);
      if (lines.isEmpty() || HaleySignPick.page(mine)) return main;
      // One other alphabet's reader in memory at a time, beside the main one.
      HaleyOcr.Reading korean = alternate(upright, lines, HaleyOcr.KOREAN, stop);
      HaleyOcr.Reading hindi = alternate(upright, lines, HaleyOcr.DEVANAGARI, stop);
      // HaleySignPick's five places: Latin, Chinese and Japanese are all the main reader.
      int who = HaleySignPick.best(List.of(mine, mine, mine, picks(korean), picks(hindi)));
      return who == HaleySignPick.KOREAN ? korean : who == HaleySignPick.HINDI ? hindi : main;
    } finally {
      if (upright != picture) upright.recycle();
    }
  }

  private HaleyOcr.Reading alternate(Bitmap picture, List<HaleyOcr.Box> lines, int reader, BooleanSupplier stop)
      throws Exception {
    try {
      return ocr.read(picture, lines, reader, stop);
    } finally {
      ocr.drop(reader);
    }
  }

  private static List<HaleySignPick.Line> picks(HaleyOcr.Reading r) {
    List<HaleySignPick.Line> out = new ArrayList<>();
    for (HaleyOcr.Line l : r.lines()) out.add(new HaleySignPick.Line(l.text(), l.confidence()));
    return out;
  }

  @Override
  public synchronized void close() {
    closed = true;
    if (ocr != null) ocr.close();
  }
}
