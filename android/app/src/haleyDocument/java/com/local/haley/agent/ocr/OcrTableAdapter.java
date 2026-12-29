package com.local.haley.agent.ocr;

import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;

/**
 * Turns local OCR words (HaleyOcr words: text, box, confidence) from an
 * exact app-private camera capture into table rows/cells with provenance.
 * Android-free core; TableTextRecognizer only maps HaleyOcr words to {@link Word}.
 *
 * <p>Refuses: unknown capture, version mismatch, captures not taken in a
 * visible Haley camera session, and rows whose numbers have no label (those
 * need the owner to clarify). A word that straddles two columns is
 * ambiguous and is reported for clarification, never guessed.
 */
public final class OcrTableAdapter {

  public static final class Word {
    public final String text;
    public final float left, top, right, bottom;
    /** The reader's word confidence, or NaN when the engine gave none. */
    public final float confidence;

    public Word(String text, float left, float top, float right, float bottom, float confidence) {
      this.text = text;
      this.left = left;
      this.top = top;
      this.right = right;
      this.bottom = bottom;
      this.confidence = confidence;
    }

    float cx() { return (left + right) / 2; }
    float cy() { return (top + bottom) / 2; }
    float h() { return bottom - top; }
  }

  public static final class Capture {
    public final String id;
    public final String sha256;
    public final boolean fromVisibleCameraSession;

    public Capture(String id, String sha256, boolean fromVisibleCameraSession) {
      this.id = id;
      this.sha256 = sha256;
      this.fromVisibleCameraSession = fromVisibleCameraSession;
    }
  }

  public interface Captures {
    /** Null if unknown. Reads only Haley's own private capture store. */
    Capture current(String id);
  }

  public interface Recognizer {
    /** OCR of exactly this capture's bytes, on device. */
    List<Word> recognize(Capture capture) throws Exception;
  }

  public static final class Cell {
    public final String text;
    public final float confidence;
    public final float left, top, right, bottom;

    Cell(String text, float confidence, float l, float t, float r, float b) {
      this.text = text;
      this.confidence = confidence;
      this.left = l;
      this.top = t;
      this.right = r;
      this.bottom = b;
    }
  }

  /** A clarification the owner must answer; never resolved by guessing. */
  public static final class Question {
    public enum Kind { MISSING_LABEL, STRADDLE, DUPLICATE }
    public final Kind kind;
    /** Table row (1 = first data row). */
    public final int row;
    /** Column, or -1 when unknown (straddle). */
    public final int col;
    public final String text;

    Question(Kind kind, int row, int col, String text) {
      this.kind = kind;
      this.row = row;
      this.col = col;
      this.text = text;
    }

    @Override public String toString() { return text; }
  }

  public enum Status { OK, UNKNOWN_CAPTURE, VERSION_MISMATCH, NOT_FROM_CAMERA, OCR_FAILED,
    NO_TABLE, NEEDS_CLARIFICATION }

  public static final class Result {
    public final Status status;
    public final String captureId;
    public final String captureSha256;
    public final List<List<Cell>> rows;
    /** Questions for NEEDS_CLARIFICATION, spoken-ready via text. */
    public final List<Question> questions;

    /** Rotation (degrees) removed before grouping; cell boxes are in that frame. */
    public final float skewDegrees;

    /**
     * The recognized text as reading-order lines. Also filled for NO_TABLE when
     * words were found, so plain-text documents can still be read and reviewed.
     */
    public final List<String> lines;

    Result(Status s, String id, String sha, List<List<Cell>> rows, List<Question> q, float skew) {
      this(s, id, sha, rows, q, skew, new ArrayList<>());
    }

    Result(Status s, String id, String sha, List<List<Cell>> rows, List<Question> q, float skew,
        List<String> lines) {
      skewDegrees = skew;
      status = s;
      captureId = id;
      captureSha256 = sha;
      this.rows = rows;
      questions = q;
      this.lines = lines;
    }

    static Result fail(Status s) {
      return new Result(s, null, null, new ArrayList<>(), new ArrayList<>(), 0f);
    }
  }

  static final int MAX_WORDS = 2000;
  private final Captures captures;
  private final Recognizer recognizer;

  public OcrTableAdapter(Captures captures, Recognizer recognizer) {
    this.captures = captures;
    this.recognizer = recognizer;
  }

  public Result read(String captureId, String expectedSha256) {
    Capture c = captures.current(captureId);
    if (c == null) return Result.fail(Status.UNKNOWN_CAPTURE);
    if (!c.sha256.equals(expectedSha256)) return Result.fail(Status.VERSION_MISMATCH);
    if (!c.fromVisibleCameraSession) return Result.fail(Status.NOT_FROM_CAMERA);
    List<Word> words;
    try {
      words = recognizer.recognize(c);
    } catch (Exception e) {
      return Result.fail(Status.OCR_FAILED);
    }
    if (words == null || words.isEmpty() || words.size() > MAX_WORDS) return Result.fail(Status.NO_TABLE);
    // The capture must not have changed while OCR ran.
    Capture after = captures.current(captureId);
    if (after == null || !after.sha256.equals(c.sha256)) return Result.fail(Status.VERSION_MISMATCH);

    // Handheld photos are tilted: find the angle that lines rows up best and
    // work in that frame. Cell boxes are reported in the deskewed frame;
    // Result.skewDegrees maps them back to the photo.
    float skew = estimateSkew(words);
    words = rotate(words, -skew);
    List<List<Word>> lines = groupRows(words);
    List<List<Cell>> rows = new ArrayList<>();
    List<String> text = new ArrayList<>();
    for (List<Word> line : lines) {
      rows.add(mergeCells(line));
      StringBuilder b = new StringBuilder();
      List<Word> ordered = new ArrayList<>(line);
      ordered.sort(Comparator.comparingDouble(Word::cx));
      for (Word w : ordered) {
        if (b.length() > 0) b.append(' ');
        b.append(w.text);
      }
      text.add(b.toString());
    }
    if (rows.size() < 2 || rows.get(0).size() < 2) {
      // Not a table, but the words are real: return them as text for review.
      return new Result(Status.NO_TABLE, c.id, c.sha256, new ArrayList<>(), new ArrayList<>(), skew, text);
    }

    // A second header line ("(mm)" under "Rain") has no digits and no label cell.
    while (rows.size() > 2 && isHeaderContinuation(rows.get(0), rows.get(1))) {
      rows.set(0, mergeHeader(rows.get(0), rows.get(1)));
      rows.remove(1);
    }

    // Column centres come from the header row.
    List<Cell> header = rows.get(0);
    int cols = header.size();
    List<Question> questions = new ArrayList<>();
    List<List<Cell>> table = new ArrayList<>();
    table.add(header);
    for (int r = 1; r < rows.size(); r++) {
      Cell[] placed = new Cell[cols];
      boolean[] conflict = new boolean[cols];
      for (Cell cell : rows.get(r)) {
        int col = columnOf(header, cell, questions, r);
        if (col < 0) continue;
        if (conflict[col]) continue;
        if (placed[col] != null) {
          questions.add(new Question(Question.Kind.DUPLICATE, r, col, "Row " + r + ": two values in column \"" + header.get(col).text + "\" ("
              + placed[col].text + ", " + cell.text + "). Which is right?"));
          // Keep neither: the owner decides, the first one is not a default.
          placed[col] = null;
          conflict[col] = true;
          continue;
        }
        placed[col] = cell;
      }
      List<Cell> out = new ArrayList<>();
      for (int i = 0; i < cols; i++) {
        out.add(placed[i] != null ? placed[i] : new Cell("", Float.NaN, 0, 0, 0, 0));
      }
      boolean hasNumber = false;
      for (int i = 1; i < cols; i++) hasNumber |= out.get(i).text.matches(".*\\d.*");
      if (hasNumber && out.get(0).text.isEmpty()) {
        questions.add(new Question(Question.Kind.MISSING_LABEL, r, 0,
            "Row " + r + " has numbers but no label. What is it?"));
      }
      table.add(out);
    }
    if (!questions.isEmpty()) {
      return new Result(Status.NEEDS_CLARIFICATION, c.id, c.sha256, table, questions, skew, text);
    }
    return new Result(Status.OK, c.id, c.sha256, table, questions, skew, text);
  }

  static final float MAX_SKEW = 6f;

  /** Angle (degrees, -6..6) whose deskewed frame groups words into the fewest, tightest rows. */
  static float estimateSkew(List<Word> words) {
    float best = 0;
    int bestRows = Integer.MAX_VALUE;
    double bestSpread = Double.MAX_VALUE;
    for (int i = 0; i <= 48; i++) {
      float a = -MAX_SKEW + i * 0.25f;
      List<List<Word>> rows = groupRows(rotate(words, -a));
      double spread = 0;
      for (List<Word> r : rows) {
        double mean = 0;
        for (Word w : r) mean += w.cy();
        mean /= r.size();
        for (Word w : r) spread += (w.cy() - mean) * (w.cy() - mean);
      }
      boolean better = rows.size() < bestRows
          || (rows.size() == bestRows && spread < bestSpread - 1e-6)
          || (rows.size() == bestRows && Math.abs(spread - bestSpread) <= 1e-6 && Math.abs(a) < Math.abs(best));
      if (better) {
        best = a;
        bestRows = rows.size();
        bestSpread = spread;
      }
    }
    return best;
  }

  /** Rotates word centres by deg (boxes keep their size); deg 0 returns the input. */
  static List<Word> rotate(List<Word> words, float deg) {
    if (deg == 0) return words;
    double r = Math.toRadians(deg), cos = Math.cos(r), sin = Math.sin(r);
    List<Word> out = new ArrayList<>(words.size());
    for (Word w : words) {
      float cx = w.cx(), cy = w.cy();
      float nx = (float) (cx * cos - cy * sin), ny = (float) (cx * sin + cy * cos);
      float hw = (w.right - w.left) / 2, hh = (w.bottom - w.top) / 2;
      out.add(new Word(w.text, nx - hw, ny - hh, nx + hw, ny + hh, w.confidence));
    }
    return out;
  }

  static List<List<Word>> groupRows(List<Word> words) {
    List<Word> sorted = new ArrayList<>(words);
    sorted.sort(Comparator.comparingDouble(Word::cy));
    List<List<Word>> rows = new ArrayList<>();
    for (Word w : sorted) {
      List<Word> last = rows.isEmpty() ? null : rows.get(rows.size() - 1);
      if (last != null) {
        float cy = 0, h = 0;
        for (Word x : last) {
          cy += x.cy();
          h += x.h();
        }
        cy /= last.size();
        h /= last.size();
        if (Math.abs(w.cy() - cy) < 0.5f * h) {
          last.add(w);
          continue;
        }
      }
      List<Word> row = new ArrayList<>();
      row.add(w);
      rows.add(row);
    }
    return rows;
  }

  /** Joins words separated by less than one word-height into one cell. */
  static List<Cell> mergeCells(List<Word> line) {
    List<Word> ws = new ArrayList<>(line);
    ws.sort(Comparator.comparingDouble(w -> w.left));
    List<Cell> cells = new ArrayList<>();
    StringBuilder text = null;
    float conf = 0, l = 0, t = 0, r = 0, b = 0;
    for (Word w : ws) {
      if (text != null && w.left - r < 0.8f * w.h()) {
        text.append(' ').append(w.text);
        conf = minConf(conf, w.confidence);
        r = Math.max(r, w.right);
        t = Math.min(t, w.top);
        b = Math.max(b, w.bottom);
        continue;
      }
      if (text != null) cells.add(new Cell(text.toString(), conf, l, t, r, b));
      text = new StringBuilder(w.text);
      conf = w.confidence;
      l = w.left;
      t = w.top;
      r = w.right;
      b = w.bottom;
    }
    if (text != null) cells.add(new Cell(text.toString(), conf, l, t, r, b));
    return cells;
  }

  private static float minConf(float a, float b) {
    if (Float.isNaN(a)) return b;
    if (Float.isNaN(b)) return a;
    return Math.min(a, b);
  }

  static boolean isHeaderContinuation(List<Cell> header, List<Cell> next) {
    boolean[] used = new boolean[header.size()];
    for (Cell c : next) {
      if (c.text.matches(".*\\d.*")) return false;
      int col = columnOf(header, c, null, 0);
      if (col < 1 || used[col]) return false;
      used[col] = true;
    }
    return true;
  }

  static List<Cell> mergeHeader(List<Cell> header, List<Cell> next) {
    List<Cell> out = new ArrayList<>(header);
    for (Cell c : next) {
      int col = columnOf(header, c, null, 0);
      Cell h = out.get(col);
      out.set(col, new Cell(h.text + " " + c.text, minConf(h.confidence, c.confidence),
          Math.min(h.left, c.left), Math.min(h.top, c.top), Math.max(h.right, c.right),
          Math.max(h.bottom, c.bottom)));
    }
    return out;
  }

  /** Column whose header span contains the cell centre; -1 if ambiguous or none. */
  private static int columnOf(List<Cell> header, Cell cell, List<Question> questions, int row) {
    float cx = (cell.left + cell.right) / 2;
    int best = -1;
    int overlaps = 0;
    for (int i = 0; i < header.size(); i++) {
      Cell h = header.get(i);
      float lo = i == 0 ? Float.NEGATIVE_INFINITY : (header.get(i - 1).right + h.left) / 2;
      float hi = i == header.size() - 1 ? Float.POSITIVE_INFINITY : (h.right + header.get(i + 1).left) / 2;
      if (cx >= lo && cx < hi) best = i;
      // Spilling a few pixels past a midpoint (right-aligned numbers) is not a straddle.
      float overlap = Math.min(cell.right, hi) - Math.max(cell.left, lo);
      if (overlap > 0.25f * (cell.right - cell.left)) overlaps++;
    }
    if (overlaps > 1) {
      if (questions == null) return -1;
      questions.add(new Question(Question.Kind.STRADDLE, row, -1,
          "Row " + row + ": \"" + cell.text + "\" spans two columns. Which column is it?"));
      return -1;
    }
    return best;
  }
}
