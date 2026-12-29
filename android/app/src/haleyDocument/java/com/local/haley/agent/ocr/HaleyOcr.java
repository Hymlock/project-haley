package com.local.haley.agent.ocr;

import ai.onnxruntime.OnnxTensor;
import ai.onnxruntime.OrtEnvironment;
import ai.onnxruntime.OrtException;
import ai.onnxruntime.OrtSession;
import android.content.Context;
import android.content.res.AssetManager;
import android.graphics.Bitmap;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.FloatBuffer;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CancellationException;
import java.util.function.BooleanSupplier;

/**
 * Haley's open text reader: PaddleOCR PP-OCRv5 mobile (PaddlePaddle, Apache-2.0) on the ONNX
 * Runtime Haley already carries. It takes the place of Google's closed ML Kit reader, so the
 * public GPL-3 build has no closed library (owner decision, Dec 27 2026). One detector finds the
 * lines; a recognizer reads each. Three recognizers: main (Latin, Chinese, Japanese), Korean and
 * Devanagari. The models come from the app's own assets (ocr/), staged by
 * tool/ocr/stage_ppocrv5.py and pinned in the Gradle build. All on the phone; not for the main
 * thread.
 */
public final class HaleyOcr implements AutoCloseable {
  public static final int MAIN = 0, KOREAN = 1, DEVANAGARI = 2;
  private static final String[] NAMES = {"main", "korean", "devanagari"};

  // The detector's own settings (inference.yml of PP-OCRv5_mobile_det).
  static final int DET_LONG = 960;
  static final float DET_THRESH = 0.3f, BOX_THRESH = 0.6f, UNCLIP = 1.5f;
  static final float[] DET_MEAN = {0.485f, 0.456f, 0.406f}, DET_STD = {0.229f, 0.224f, 0.225f};
  // Lines shorter than REC_MIN_WIDTH are padded on the right to it, as PaddleOCR's own reader does.
  static final int REC_HEIGHT = 48, REC_MIN_WIDTH = 320, REC_MAX_WIDTH = 3200;

  /** A word or a line, in the picture's own pixels. */
  public record Box(float left, float top, float right, float bottom) {
    public int width() { return Math.round(right - left); }
    public int height() { return Math.round(bottom - top); }
  }
  public record Word(String text, Box box, float confidence) {}
  public record Line(String text, Box box, float confidence, List<Word> words) {}

  /** What one recognizer read: lines top to bottom, each left to right. */
  public record Reading(List<Line> lines) {
    public String getText() {
      StringBuilder b = new StringBuilder();
      for (Line l : lines) {
        if (l.text().isEmpty()) continue;
        if (b.length() > 0) b.append('\n');
        b.append(l.text());
      }
      return b.toString();
    }
  }

  private final AssetManager assets;
  private final OrtEnvironment env = OrtEnvironment.getEnvironment();
  private OrtSession detector;
  private final OrtSession[] readers = new OrtSession[NAMES.length];
  private final String[][] charsets = new String[NAMES.length][];
  private boolean closed;

  public HaleyOcr(Context context) {
    this.assets = context.getApplicationContext().getAssets();
  }

  /** The text lines' boxes in [picture]. */
  public synchronized List<Box> find(Bitmap picture) throws OrtException, IOException {
    open();
    if (detector == null) {
      try (OrtSession.SessionOptions options = new OrtSession.SessionOptions()) {
        detector = env.createSession(bytes("ocr/det.onnx.pack"), options);
      }
    }
    int w = picture.getWidth(), h = picture.getHeight();
    float scale = Math.min(1f, DET_LONG / (float) Math.max(w, h));
    int nw = Math.max(32, Math.round(w * scale / 32f) * 32), nh = Math.max(32, Math.round(h * scale / 32f) * 32);
    Bitmap small = Bitmap.createScaledBitmap(picture, nw, nh, true);
    float[] input;
    try {
      input = chw(small, DET_MEAN, DET_STD);
    } finally {
      if (small != picture) small.recycle();
    }
    float[] map;
    try (OnnxTensor x = OnnxTensor.createTensor(env, FloatBuffer.wrap(input), new long[] {1, 3, nh, nw});
         OrtSession.Result r = detector.run(Map.of(detector.getInputNames().iterator().next(), x))) {
      map = flat((OnnxTensor) r.get(0));
    }
    return boxes(map, nw, nh, w / (float) nw, h / (float) nh, w, h);
  }

  /** Reads each of [lines] in [picture] with [reader] (MAIN, KOREAN or DEVANAGARI). */
  public synchronized Reading read(Bitmap picture, List<Box> lines, int reader) throws OrtException, IOException {
    return read(picture, lines, reader, () -> false);
  }

  /** As above; stops between lines once [stop] says so (CancellationException). */
  public synchronized Reading read(Bitmap picture, List<Box> lines, int reader, BooleanSupplier stop)
      throws OrtException, IOException {
    open();
    if (readers[reader] == null) {
      // Both or neither: a reader is kept only once its characters and its model are loaded.
      String[] chars = charset(new String(bytes("ocr/" + NAMES[reader] + ".txt"), StandardCharsets.UTF_8));
      try (OrtSession.SessionOptions options = new OrtSession.SessionOptions()) {
        readers[reader] = env.createSession(bytes("ocr/" + NAMES[reader] + ".onnx.pack"), options);
      }
      charsets[reader] = chars;
    }
    OrtSession session = readers[reader];
    List<Line> out = new ArrayList<>();
    for (Box b : lines) {
      if (stop.getAsBoolean()) throw new CancellationException("stopped");
      int x0 = Math.max(0, (int) b.left()), y0 = Math.max(0, (int) b.top());
      int x1 = Math.min(picture.getWidth(), (int) Math.ceil(b.right()));
      int y1 = Math.min(picture.getHeight(), (int) Math.ceil(b.bottom()));
      if (x1 - x0 < 2 || y1 - y0 < 2) continue;
      int tw = Math.max(8, Math.min(REC_MAX_WIDTH, (int) Math.ceil(REC_HEIGHT * (x1 - x0) / (double) (y1 - y0))));
      Bitmap cut = Bitmap.createBitmap(picture, x0, y0, x1 - x0, y1 - y0);
      Bitmap line = Bitmap.createScaledBitmap(cut, tw, REC_HEIGHT, true);
      int width = Math.max(REC_MIN_WIDTH, tw);
      float[] input;
      try {
        input = pad(chw(line, new float[] {0.5f, 0.5f, 0.5f}, new float[] {0.5f, 0.5f, 0.5f}), tw, REC_HEIGHT, width);
      } finally {
        if (line != cut) line.recycle();
        if (cut != picture) cut.recycle();
      }
      float[] probs;
      long[] shape;
      try (OnnxTensor x = OnnxTensor.createTensor(env, FloatBuffer.wrap(input), new long[] {1, 3, REC_HEIGHT, width});
           OrtSession.Result r = session.run(Map.of(session.getInputNames().iterator().next(), x))) {
        shape = ((OnnxTensor) r.get(0)).getInfo().getShape();
        probs = flat((OnnxTensor) r.get(0));
      }
      out.add(decode(probs, (int) shape[1], (int) shape[2], charsets[reader], new Box(x0, y0, x1, y1), width / (float) tw));
    }
    return new Reading(out);
  }

  /** Lets go of a recognizer that is not in use, to give back its memory. */
  public synchronized void drop(int reader) {
    if (readers[reader] == null) return;
    try {
      readers[reader].close();
    } catch (OrtException ignored) { /* already gone */ }
    readers[reader] = null;
    charsets[reader] = null;
  }

  @Override
  public synchronized void close() {
    closed = true;
    for (int i = 0; i < readers.length; i++) drop(i);
    if (detector != null) {
      try {
        detector.close();
      } catch (OrtException ignored) { /* already gone */ }
      detector = null;
    }
  }

  private void open() {
    if (closed) throw new IllegalStateException("closed");
  }

  private byte[] bytes(String asset) throws IOException {
    try (InputStream in = assets.open(asset)) {
      ByteArrayOutputStream all = new ByteArrayOutputStream(Math.max(1 << 16, in.available()));
      byte[] buf = new byte[1 << 16];
      for (int n; (n = in.read(buf)) > 0; ) all.write(buf, 0, n);
      return all.toByteArray();
    }
  }

  /** CHW floats in BGR order, as the PaddleOCR models were trained. */
  private static float[] chw(Bitmap b, float[] mean, float[] std) {
    int w = b.getWidth(), h = b.getHeight(), n = w * h;
    int[] px = new int[n];
    b.getPixels(px, 0, w, 0, 0, w, h);
    return chw(px, w, h, mean, std);
  }

  // ---- The parts below use no Android class, so host tests can check them. ----

  /** CHW floats in BGR order from ARGB pixels. */
  static float[] chw(int[] px, int w, int h, float[] mean, float[] std) {
    int n = w * h;
    float[] out = new float[3 * n];
    for (int i = 0; i < n; i++) {
      int p = px[i];
      float r = ((p >> 16) & 255) / 255f, g = ((p >> 8) & 255) / 255f, bl = (p & 255) / 255f;
      out[i] = (bl - mean[0]) / std[0];
      out[n + i] = (g - mean[1]) / std[1];
      out[2 * n + i] = (r - mean[2]) / std[2];
    }
    return out;
  }

  /** CHW planes [w] wide, padded with zeros on the right to [to]. */
  static float[] pad(float[] chw, int w, int h, int to) {
    if (to == w) return chw;
    float[] out = new float[3 * h * to];
    for (int c = 0; c < 3; c++) {
      for (int y = 0; y < h; y++) System.arraycopy(chw, (c * h + y) * w, out, (c * h + y) * to, w);
    }
    return out;
  }

  /** The model's characters: index 0 is the CTC blank, then one per line, then a space. */
  static String[] charset(String file) {
    String[] lines = file.split("\n", -1);
    int n = lines.length;
    while (n > 0 && lines[n - 1].isEmpty()) n--;
    String[] out = new String[n + 2];
    out[0] = "";
    for (int i = 0; i < n; i++) out[i + 1] = lines[i];
    out[n + 1] = " ";
    return out;
  }

  /**
   * DB post-processing, kept to upright boxes: pixels above the threshold, joined into regions;
   * a region counts when its mean score passes BOX_THRESH, and grows by the unclip distance.
   */
  static List<Box> boxes(float[] map, int w, int h, float sx, float sy, int maxW, int maxH) {
    int[] label = new int[w * h];
    int[] stack = new int[w * h];
    List<Box> found = new ArrayList<>();
    List<float[]> raw = new ArrayList<>(); // each box's own left and right, before it grew
    int next = 0;
    for (int start = 0; start < w * h && found.size() < 1000; start++) {
      if (label[start] != 0 || map[start] <= DET_THRESH) continue;
      next++;
      int top = 0, count = 0, x0 = w, y0 = h, x1 = -1, y1 = -1;
      double sum = 0;
      stack[top++] = start;
      label[start] = next;
      while (top > 0) {
        int i = stack[--top], x = i % w, y = i / w;
        count++;
        sum += map[i];
        if (x < x0) x0 = x;
        if (x > x1) x1 = x;
        if (y < y0) y0 = y;
        if (y > y1) y1 = y;
        if (x > 0) top = push(map, label, stack, top, i - 1, next);
        if (x < w - 1) top = push(map, label, stack, top, i + 1, next);
        if (y > 0) top = push(map, label, stack, top, i - w, next);
        if (y < h - 1) top = push(map, label, stack, top, i + w, next);
      }
      int bw = x1 - x0 + 1, bh = y1 - y0 + 1;
      if (bw < 3 || bh < 3 || sum / count < BOX_THRESH) continue;
      float d = bw * bh * UNCLIP / (2f * (bw + bh));
      found.add(new Box(Math.max(0, (x0 - d) * sx), Math.max(0, (y0 - d) * sy),
          Math.min(maxW, (x1 + 1 + d) * sx), Math.min(maxH, (y1 + 1 + d) * sy)));
      raw.add(new float[] {x0 * sx, (x1 + 1) * sx});
    }
    // Reading order: rows top to bottom, then left to right. A line joins the row above when its
    // middle sits within half the row's height of the row's middle.
    List<Integer> order = new ArrayList<>();
    for (int i = 0; i < found.size(); i++) order.add(i);
    order.sort((x, y) -> Float.compare(found.get(x).top() + found.get(x).bottom(), found.get(y).top() + found.get(y).bottom()));
    List<Box> ordered = new ArrayList<>(found.size());
    List<Integer> row = new ArrayList<>();
    float rowMid = 0, rowHalf = 0;
    for (int i : order) {
      Box box = found.get(i);
      float mid = (box.top() + box.bottom()) / 2, half = (box.bottom() - box.top()) / 2;
      if (!row.isEmpty() && Math.abs(mid - rowMid) > Math.min(rowHalf, half)) {
        row(row, found, raw, ordered);
        row.clear();
      }
      if (row.isEmpty()) {
        rowMid = mid;
        rowHalf = half;
      }
      row.add(i);
    }
    row(row, found, raw, ordered);
    return ordered;
  }

  /** One row, left to right. Neighbours that grew into each other meet halfway across their gap. */
  private static void row(List<Integer> row, List<Box> found, List<float[]> raw, List<Box> out) {
    row.sort((x, y) -> Float.compare(raw.get(x)[0], raw.get(y)[0]));
    Box[] boxes = new Box[row.size()];
    for (int k = 0; k < boxes.length; k++) boxes[k] = found.get(row.get(k));
    for (int k = 0; k + 1 < boxes.length; k++) {
      Box a = boxes[k], b = boxes[k + 1];
      if (a.right() <= b.left()) continue;
      float rightOfA = raw.get(row.get(k))[1], leftOfB = raw.get(row.get(k + 1))[0];
      if (leftOfB < rightOfA) continue; // they truly overlap: leave both whole
      float meet = (rightOfA + leftOfB) / 2;
      boxes[k] = new Box(a.left(), a.top(), Math.min(a.right(), meet), a.bottom());
      boxes[k + 1] = new Box(Math.max(b.left(), meet), b.top(), b.right(), b.bottom());
    }
    for (Box x : boxes) out.add(x);
  }

  private static int push(float[] map, int[] label, int[] stack, int top, int i, int id) {
    if (label[i] == 0 && map[i] > DET_THRESH) {
      label[i] = id;
      stack[top++] = i;
    }
    return top;
  }

  /**
   * Greedy CTC over [steps] x [classes] probabilities. Each character keeps the step it was read
   * at, so words get their own boxes within the line.
   */
  static Line decode(float[] probs, int steps, int classes, String[] chars, Box line, float span) {
    StringBuilder text = new StringBuilder();
    List<Word> words = new ArrayList<>();
    StringBuilder word = new StringBuilder();
    int wordFirst = -1, wordLast = -1, last = 0, kept = 0;
    double sure = 0, wordSure = 0;
    int wordCount = 0;
    // [span]: the input's width over the line's own width (more than 1 when it was padded).
    float step = (line.right() - line.left()) * span / Math.max(1, steps);
    for (int t = 0; t < steps; t++) {
      int best = 0;
      float p = probs[t * classes];
      for (int c = 1; c < classes; c++) {
        float q = probs[t * classes + c];
        if (q > p) {
          p = q;
          best = c;
        }
      }
      if (best != 0 && best != last && best < chars.length) {
        String ch = chars[best];
        text.append(ch);
        kept++;
        sure += p;
        if (ch.equals(" ")) {
          if (word.length() > 0) words.add(word(word, wordFirst, wordLast, step, line, wordSure / wordCount));
          word.setLength(0);
          wordCount = 0;
          wordSure = 0;
        } else {
          if (word.length() == 0) wordFirst = t;
          wordLast = t;
          word.append(ch);
          wordCount++;
          wordSure += p;
        }
      }
      last = best;
    }
    if (word.length() > 0) words.add(word(word, wordFirst, wordLast, step, line, wordSure / wordCount));
    String s = text.toString().strip().replaceAll(" {2,}", " ");
    return new Line(s, line, kept == 0 ? 0f : (float) (sure / kept), words);
  }

  private static Word word(CharSequence w, int first, int last, float step, Box line, double sure) {
    float left = line.left() + Math.max(0, first - 0.5f) * step;
    float right = Math.min(line.right(), line.left() + (last + 1.5f) * step);
    return new Word(w.toString(), new Box(left, line.top(), right, line.bottom()), (float) sure);
  }

  private static float[] flat(OnnxTensor tensor) {
    FloatBuffer b = tensor.getFloatBuffer();
    float[] out = new float[b.remaining()];
    b.get(out);
    return out;
  }
}
