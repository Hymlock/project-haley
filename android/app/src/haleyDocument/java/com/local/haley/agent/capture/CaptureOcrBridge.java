package com.local.haley.agent.capture;

import com.local.haley.agent.ocr.OcrTableAdapter;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * Camera capture -> on-device OCR -> the channel map that
 * lib/services/ocr_chart_bridge.dart (OcrChartFlow.start) parses.
 * Android-free. Reads only captures the registry serves for the active
 * workflow, so a capture from an ended workflow is UNKNOWN_CAPTURE.
 *
 * <p>Map: {status, captureId, captureSha256, skewDegrees,
 * rows: [[{text, confidence|null}]], questions: [{kind, row, col, text}]}.
 * Values are plain String/Double/Integer/List/Map so a StandardMessageCodec
 * MethodChannel can carry them unchanged.
 */
public final class CaptureOcrBridge {
  private final OcrTableAdapter adapter;

  public CaptureOcrBridge(DocumentCaptureRegistry registry, OcrTableAdapter.Recognizer recognizer) {
    this.adapter = new OcrTableAdapter(registry, recognizer);
  }

  /** Must not run on the main thread (OCR blocks). */
  public Map<String, Object> read(String captureId, String expectedSha256) {
    return toChannelMap(adapter.read(captureId, expectedSha256));
  }

  public static Map<String, Object> toChannelMap(OcrTableAdapter.Result r) {
    Map<String, Object> m = new LinkedHashMap<>();
    m.put("status", r.status.name());
    m.put("captureId", r.captureId);
    m.put("captureSha256", r.captureSha256);
    m.put("skewDegrees", (double) r.skewDegrees);
    List<Object> rows = new ArrayList<>();
    for (List<OcrTableAdapter.Cell> row : r.rows) {
      List<Object> cells = new ArrayList<>();
      for (OcrTableAdapter.Cell c : row) {
        Map<String, Object> cell = new LinkedHashMap<>();
        cell.put("text", c.text);
        // No engine confidence is sent as null; Dart treats it as low.
        cell.put("confidence", Float.isNaN(c.confidence) ? null : (double) c.confidence);
        cells.add(cell);
      }
      rows.add(cells);
    }
    m.put("rows", rows);
    List<Object> qs = new ArrayList<>();
    for (OcrTableAdapter.Question q : r.questions) {
      Map<String, Object> qm = new LinkedHashMap<>();
      qm.put("kind", q.kind.name());
      qm.put("row", q.row);
      qm.put("col", q.col);
      qm.put("text", q.text);
      qs.add(qm);
    }
    m.put("questions", qs);
    m.put("lines", new ArrayList<Object>(r.lines));
    return m;
  }
}
