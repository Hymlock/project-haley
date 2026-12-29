// Bridge: OcrTableAdapter.Result (Java, sent over a MethodChannel as a map)
// -> spoken clarification loop -> ChartDataBuilder -> ChartData + summary.
//
// Channel map (Java side builds it from OcrTableAdapter.Result):
//   {status: 'OK'|'NEEDS_CLARIFICATION'|..., captureId, captureSha256,
//    rows: [[{text: String, confidence: double|null}]],
//    questions: [{kind: 'MISSING_LABEL'|'STRADDLE'|'DUPLICATE', row, col, text}]}
//
// Rules:
// - An answer to a clarification only ever fills a row label.
// - Values the OCR could not place (straddle, two values in a cell) are not
//   chosen by voice: "read it back" repeats the source text, "skip" leaves
//   the cell out (a missing-value warning), "retake" ends so the caller can
//   reopen the camera, "cancel" drops everything.
// - Only a number OCR actually read can be corrected (empty cells stay empty).
// - A numeric value changes only by an explicit owner correction naming its
//   row and column ("change Feb rain to 99"), read back and confirmed in a
//   separate turn, and only while the capture id and hash are unchanged.
//   Every correction is listed on the chart as a note.

import 'chart_data.dart';
import 'chart_speech.dart';
import 'haley_questions.dart';

sealed class ChartStep {
  const ChartStep(this.spoken);

  /// What Haley says next.
  final String spoken;
}

final class ChartAsk extends ChartStep {
  const ChartAsk(super.spoken);
}

final class ChartReady extends ChartStep {
  const ChartReady(this.data, super.spoken);
  final ChartData data;
}

final class ChartRefused extends ChartStep {
  const ChartRefused(this.code, super.spoken);
  final String code;
}

final class _Question {
  _Question(this.kind, this.row, this.text);
  final String kind;
  final int row;
  final String text;
}

final class _Correction {
  _Correction(this.row, this.col, this.from, this.to, this.capture);
  final int row;
  final int col;
  final String from;
  final String to;
  final CaptureRef capture;
}

class OcrChartFlow {
  OcrChartFlow(this._currentCapture);

  /// The capture as it is now in Haley's private store (null if gone).
  final Future<CaptureRef?> Function(String id) _currentCapture;

  static const _maxLabel = 40;
  static const _maxNotes = 20;
  static final _sha = RegExp(r'^[0-9a-f]{64}$');
  static final _cancel = RegExp(r'^(cancel|stop|never ?mind)\b');
  static final _skip = RegExp(r'^(skip|leave it( out)?|skip it)\b');
  static final _readBack = RegExp(r'^(read (it|that) back|what does it say|repeat)\b');
  static final _retake = RegExp(r'^(retake|take (it|the photo) again)\b');

  static final _correct = RegExp(r'^(?:change|correct|set|fix)\s+(.+?)\s+to\s+(.+)$', caseSensitive: false);
  static final _controls = RegExp(r'[\u0000-\u001f\u007f\u202a-\u202e\u2066-\u2069]');

  CaptureRef? _capture;
  String _title = '';
  List<List<OcrCell>> _rows = const [];
  final List<String> _notes = [];
  final List<String> _ownerEdits = [];
  static const _maxOwnerEdits = 200;
  final List<_Question> _queue = [];
  _Correction? _pending;

  /// True while a question or a correction read-back awaits the owner.
  bool get awaitingAnswer => _queue.isNotEmpty || _pending != null;

  /// True once a chart was built and can still be corrected.
  bool get hasChart => _capture != null && _queue.isEmpty;

  /// True while a reviewed table is held, chartable or not.
  bool get hasTable => _capture != null && _rows.isNotEmpty && _queue.isEmpty;

  /// The reviewed table as plain text, header first. Empty when none.
  List<List<String>> get rows => [
        for (final r in _rows) [for (final c in r) c.text],
      ];

  /// The source this table came from (null when none).
  CaptureRef? get capture => _capture;

  /// Owner edit typed on screen or confirmed by voice. Any cell, including a
  /// label or an empty cell, may change; every edit is listed on the chart
  /// so nothing looks as if it came from the source. The table is kept even
  /// when it cannot be charted (the chart is optional).
  Future<ChartStep> edit(int row, int col, String text) async {
    final value = _clean(text);
    if (!hasTable || row < 0 || row >= _rows.length || col < 0 ||
        col >= _rows.first.length || value.length > ChartDataBuilder.maxCell) {
      return const ChartRefused('bad_edit', 'That cell is not in the table.');
    }
    if (_ownerEdits.length >= _maxOwnerEdits) {
      return const ChartRefused('too_many_edits', 'Too many edits; save a copy and reopen it.');
    }
    final r = List.of(_rows[row]);
    while (r.length <= col) {
      r.add(const OcrCell('', confidence: 1.0));
    }
    final from = _clean(r[col].text);
    if (from == value) return _finish();
    r[col] = OcrCell(value);
    _rows = [for (var i = 0; i < _rows.length; i++) i == row ? r : _rows[i]];
    _ownerEdits.add(row == 0
        ? 'header "$from" to "$value"'
        : '"${_clean(r[0].text)}" "${_clean(_rows.first[col].text)}" from "$from" to "$value"');
    return _finish();
  }

  /// Removes one data row (never the header).
  Future<ChartStep> removeRow(int row) async {
    if (!hasTable || row < 1 || row >= _rows.length || _rows.length <= 2) {
      return const ChartRefused('bad_edit', 'That row can not be removed.');
    }
    if (_ownerEdits.length >= _maxOwnerEdits) {
      return const ChartRefused('too_many_edits', 'Too many edits; save a copy and reopen it.');
    }
    final label = _clean(_rows[row].isEmpty ? '' : _rows[row][0].text);
    _rows = [for (var i = 0; i < _rows.length; i++) if (i != row) _rows[i]];
    _ownerEdits.add('removed row "$label"');
    return _finish();
  }

  Future<ChartStep> start(Object? raw, {required String title}) async {
    _reset();
    if (raw is! Map) return _refuse('bad_result', 'I could not read the table result.');
    final status = raw['status'];
    switch (status) {
      case 'OK' || 'NEEDS_CLARIFICATION':
        break;
      case 'UNKNOWN_CAPTURE':
        return _refuse('unknown_capture', 'I can not find that photo any more.');
      case 'VERSION_MISMATCH':
        return _refuse('changed', 'That photo changed while I was reading it. Take it again.');
      case 'NOT_FROM_CAMERA':
        return _refuse('not_camera', 'I only read tables from photos taken in my camera view.');
      case 'NO_TABLE':
        return _refuse('no_table', 'I could not find a table in that photo.');
      default:
        return _refuse('ocr_failed', 'Reading the photo failed. Try again with more light.');
    }
    final id = raw['captureId'], sha = raw['captureSha256'];
    if (id is! String || id.isEmpty || sha is! String || !_sha.hasMatch(sha)) {
      return _refuse('no_capture', 'The table result did not say which photo it came from.');
    }
    final rows = raw['rows'];
    if (rows is! List || rows.length < 2 || rows.length > ChartDataBuilder.maxRows + 1) {
      return _refuse('bad_result', 'The table is empty or too large.');
    }
    final parsed = <List<OcrCell>>[];
    for (final r in rows) {
      if (r is! List || r.isEmpty || r.length > ChartDataBuilder.maxSeries + 1) {
        return _refuse('bad_result', 'The table shape is not usable.');
      }
      final cells = <OcrCell>[];
      for (final c in r) {
        if (c is! Map || c['text'] is! String) return _refuse('bad_result', 'A cell was unreadable.');
        final conf = c['confidence'];
        // No engine confidence is not proof of a good read: treat it as low.
        final v = conf is num && conf.isFinite ? conf.toDouble().clamp(0.0, 1.0) : 0.0;
        cells.add(OcrCell(c['text'] as String, confidence: v));
      }
      parsed.add(cells);
    }
    final qs = raw['questions'] is List ? raw['questions'] as List : const [];
    for (final q in qs) {
      if (q is! Map || q['kind'] is! String || q['row'] is! int || q['text'] is! String) {
        return _refuse('bad_result', 'A clarification question was malformed.');
      }
      final row = q['row'] as int;
      if (row < 1 || row >= parsed.length) return _refuse('bad_result', 'A question named a missing row.');
      _queue.add(_Question(q['kind'] as String, row, q['text'] as String));
    }
    if (status == 'NEEDS_CLARIFICATION' && _queue.isEmpty) {
      return _refuse('bad_result', 'The table needs clarification but gave no question.');
    }
    _capture = CaptureRef(id, sha);
    _title = title;
    _rows = parsed;
    return _queue.isEmpty ? _finish() : ChartAsk(_prompt(_queue.first));
  }

  /// A voice command about the current chart, e.g. "change Feb rain to 99".
  /// Null when it is not one (the caller tries other handlers).
  Future<ChartStep?> handle(String transcript) async {
    if (!hasChart || _pending != null) return null;
    final m = _correct.firstMatch(_clean(transcript));
    if (m == null) return null;
    final target = m.group(1)!.toLowerCase();
    final value = _clean(m.group(2)!);
    final header = _rows.first;
    final hits = <(int, int)>[];
    for (var r = 1; r < _rows.length; r++) {
      final label = _clean(_rows[r][0].text).toLowerCase();
      if (label.isEmpty) continue;
      for (var c = 1; c < header.length; c++) {
        final name = _seriesName(header[c].text);
        if (target == '$label $name' || target == '$label ${_clean(header[c].text).toLowerCase()}') {
          hits.add((r, c));
        }
      }
    }
    if (hits.isEmpty) {
      return const ChartAsk('I could not find that row and column. Say the row name, then the '
          'column name, for example: change January rain to 99.');
    }
    if (hits.length > 1) {
      return ChartAsk('More than one row is called that (rows ${hits.map((h) => h.$1).join(', ')}). '
          'I will not pick one. Rename a row first or retake the photo.');
    }
    if (value.isEmpty || value.length > ChartDataBuilder.maxCell) {
      return const ChartAsk('Say the new value, for example 99 or 98 plus or minus 3.');
    }
    final (r, c) = hits.single;
    final from = c < _rows[r].length ? _clean(_rows[r][c].text) : '';
    if (!RegExp(r'\d').hasMatch(from)) {
      // Only an observed number can be corrected. Adding a value would look
      // like it came from the photo, so the cell stays empty.
      return const ChartAsk('That cell has no number in the photo, so I will leave it empty. '
          'I only correct values I actually read.');
    }
    final to = value.replaceAll(RegExp(r'\s*plus or minus\s*'), ' ± ');
    _pending = _Correction(r, c, from, to, _capture!);
    final rowName = _clean(_rows[r][0].text);
    final colName = _clean(header[c].text);
    return ChartAsk('Change $rowName, $colName from $from to $to? '
        'Say yes to change it, or no.');
  }

  Future<ChartStep> answer(String transcript) async {
    final t = _clean(transcript);
    final lower = t.toLowerCase();
    final pending = _pending;
    if (pending != null) {
      _pending = null;
      if (!HaleyReply.isYes(lower, verbs: const {'change'})) return const ChartRefused('not_changed', 'Left it as it was.');
      final now = await _currentCapture(pending.capture.id);
      if (_capture == null ||
          now == null ||
          now.id != pending.capture.id ||
          now.sha256 != pending.capture.sha256 ||
          _capture!.sha256 != pending.capture.sha256) {
        _reset();
        return const ChartRefused('changed', 'That photo changed or is gone, so I changed nothing.');
      }
      final before = _rows;
      final row = List.of(_rows[pending.row]);
      row[pending.col] = OcrCell(pending.to);
      _rows = [for (var i = 0; i < _rows.length; i++) i == pending.row ? row : _rows[i]];
      if (_notes.length >= _maxNotes) {
        _rows = before;
        return const ChartRefused('too_many_edits', 'Too many corrections; retake the photo.');
      }
      final note = 'Owner corrected "${_clean(row[0].text)}", "${_clean(_rows.first[pending.col].text)}" '
          'from "${pending.from}" to "${pending.to}".';
      _notes.add(note);
      var step = await _finish();
      if (step is ChartReady &&
          !step.data.series.any((s) => s.points.any((p) => p.row == pending.row && p.col == pending.col))) {
        // The new text did not read as a number: never drop the old value for it.
        step = ChartRefused('unreadable', 'I could not read "${pending.to}" as a number.');
      }
      if (step is ChartRefused && step.code != 'changed') {
        _rows = before;
        _notes.removeLast();
        return ChartRefused(step.code, '${step.spoken} I kept the old value.');
      }
      return step;
    }
    if (_queue.isEmpty) return const ChartRefused('nothing_pending', 'I was not waiting for an answer.');
    if (_cancel.hasMatch(lower)) {
      _reset();
      return const ChartRefused('cancelled', 'Cancelled. Nothing was charted.');
    }
    if (_retake.hasMatch(lower)) {
      _reset();
      return const ChartRefused('retake', 'Okay, take the photo again.');
    }
    final q = _queue.first;
    if (_readBack.hasMatch(lower)) return ChartAsk('The photo says: ${q.text}');
    // A question can go stale if the photo is lost while we wait.
    final now = await _currentCapture(_capture!.id);
    if (now == null || now.sha256 != _capture!.sha256) {
      _reset();
      return const ChartRefused('changed', 'That photo changed or is gone, so I did not chart it.');
    }
    if (q.kind == 'MISSING_LABEL') {
      if (t.isEmpty || t.length > _maxLabel || RegExp(r'^[-+\d.,\s%]+$').hasMatch(t)) {
        return ChartAsk('I need a short name for row ${q.row}, not a number. ${q.text}');
      }
      final row = List.of(_rows[q.row]);
      row[0] = OcrCell(t);
      _rows = [for (var i = 0; i < _rows.length; i++) i == q.row ? row : _rows[i]];
    } else {
      if (!_skip.hasMatch(lower)) {
        return const ChartAsk('I will not guess where that value goes. Say read it back, skip to '
            'leave it out, retake, or cancel.');
      }
      // Skipped: the cell is already empty, so it becomes a missing-value warning.
    }
    _queue.removeAt(0);
    return _queue.isEmpty ? _finish() : ChartAsk(_prompt(_queue.first));
  }

  void cancel() => _reset();

  String _prompt(_Question q) => q.kind == 'MISSING_LABEL'
      ? q.text
      : '${q.text} I can not place it for you: say read it back, skip, retake, or cancel.';

  Future<ChartStep> _finish() async {
    final cap = _capture!;
    final now = await _currentCapture(cap.id);
    if (now == null || now.id != cap.id || now.sha256 != cap.sha256) {
      _reset();
      return const ChartRefused('changed', 'That photo changed or is gone, so I did not chart it.');
    }
    try {
      final edits = _ownerEdits.isEmpty
          ? const <String>[]
          : [
              'Owner edited ${_ownerEdits.length} item${_ownerEdits.length == 1 ? '' : 's'}: '
                  '${_ownerEdits.take(5).join('; ')}${_ownerEdits.length > 5 ? '; …' : ''}.',
            ];
      final data = ChartDataBuilder.build(
          capture: cap, title: _title, rows: _rows, notes: [..._notes, ...edits]);
      return ChartReady(data, describeChart(data));
    } on ChartDataError catch (e) {
      return ChartRefused(e.code, e.message);
    }
  }

  static String _clean(String s) =>
      s.replaceAll(_controls, ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

  /// Header name without its "(unit)" part, lower case.
  static String _seriesName(String header) =>
      _clean(header).replaceFirst(RegExp(r'\s*[\(\[][^\)\]]*[\)\]]\s*$'), '').toLowerCase();

  ChartRefused _refuse(String code, String spoken) {
    _reset();
    return ChartRefused(code, spoken);
  }

  void _reset() {
    _queue.clear();
    _notes.clear();
    _ownerEdits.clear();
    _pending = null;
    _capture = null;
    _rows = const [];
    _title = '';
  }
}
