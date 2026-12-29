import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/chart_data.dart';
import 'package:private_agent/services/ocr_chart_bridge.dart';

void check(bool ok, String what) {
  if (!ok) {
    fail(what);
  }
}

final sha = 'ab' * 32;

Map<String, Object?> cell(String t, [double? c = 0.96]) => {
  'text': t,
  'confidence': c,
};

Map<String, Object?> result({
  String status = 'OK',
  String? id = 'cap1',
  String? capSha,
  bool dropLabel = false,
  List<Map<String, Object?>> questions = const [],
  double? febConf = 0.96,
}) => {
  'status': status,
  'captureId': id,
  'captureSha256': capSha ?? sha,
  'rows': [
    [cell('Month'), cell('Rain (mm)'), cell('Temp')],
    [cell('Jan'), cell('1,204.5'), cell('4.5 °C')],
    [cell('Feb'), cell('98 ± 3', febConf), cell('-1.5 °C')],
    [
      cell(dropLabel ? '' : 'Mar', dropLabel ? null : 0.96),
      cell('77'),
      cell('7 °C'),
    ],
  ],
  'questions': questions,
};

void main() {
  test('OCR chart clarification, corrections and capture identity', () async {
    var current = CaptureRef('cap1', sha);
    final flow = OcrChartFlow((id) async => id == current.id ? current : null);

    var s = await flow.start(result(), title: 'Weather notebook');
    check(
      s is ChartReady &&
          s.data.series.length == 2 &&
          s.data.capture.sha256 == sha,
      'clean OCR result becomes chart data citing the exact photo',
    );
    check(
      s.spoken.contains('Jan: 1204.5 mm') &&
          s.spoken.contains('Feb: minus 1.5 °C'),
      'spoken summary reads the values with units',
    );

    s = await flow.start(result(febConf: null), title: 't');
    check(
      s is ChartReady && s.data.series.first.points[1].lowConfidence,
      'a cell with no engine confidence is flagged low, not trusted',
    );

    final label = {
      'kind': 'MISSING_LABEL',
      'row': 3,
      'col': 0,
      'text': 'Row 3 has numbers but no label. What is it?',
    };
    s = await flow.start(
      result(
        status: 'NEEDS_CLARIFICATION',
        dropLabel: true,
        questions: [label],
      ),
      title: 't',
    );
    check(
      s is ChartAsk && s.spoken.contains('no label') && flow.awaitingAnswer,
      'missing label is asked',
    );
    s = await flow.answer('42');
    check(
      s is ChartAsk && flow.awaitingAnswer,
      'a number is not accepted as a label',
    );
    s = await flow.answer('Ma\u202erch');
    check(
      s is ChartReady && s.data.series.first.points[2].label == 'Ma rch',
      'owner answer fills the label (control and bidi characters stripped)',
    );

    final straddle = {
      'kind': 'STRADDLE',
      'row': 2,
      'col': -1,
      'text': 'Row 2: "123" spans two columns. Which column is it?',
    };
    s = await flow.start(
      result(
        status: 'NEEDS_CLARIFICATION',
        questions: [straddle, label],
        dropLabel: true,
      ),
      title: 't',
    );
    check(
      s is ChartAsk && s.spoken.contains('skip'),
      'straddled value: offered skip or cancel only',
    );
    s = await flow.answer('put it in rain');
    check(
      s is ChartAsk && s.spoken.contains('will not guess'),
      'voice cannot place an unplaced value',
    );
    s = await flow.answer('skip');
    check(
      s is ChartAsk && s.spoken.contains('no label'),
      'after skip, the next question follows',
    );
    s = await flow.answer('March');
    check(s is ChartReady, 'all questions answered gives a chart');

    s = await flow.start(
      result(
        status: 'NEEDS_CLARIFICATION',
        dropLabel: true,
        questions: [label],
      ),
      title: 't',
    );
    s = await flow.answer('cancel');
    check(
      s is ChartRefused && s.code == 'cancelled' && !flow.awaitingAnswer,
      'cancel drops everything',
    );

    s = await flow.start(
      result(
        status: 'NEEDS_CLARIFICATION',
        dropLabel: true,
        questions: [label],
      ),
      title: 't',
    );
    current = CaptureRef('cap1', 'cd' * 32);
    s = await flow.answer('March');
    check(
      s is ChartRefused && s.code == 'changed',
      'photo changed during the questions: refused',
    );
    current = CaptureRef('cap1', sha);

    s = await flow.start(result(id: 'gone'), title: 't');
    check(
      s is ChartRefused && s.code == 'changed',
      'photo deleted before charting: refused',
    );

    s = await flow.start(result(status: 'NOT_FROM_CAMERA'), title: 't');
    check(
      s is ChartRefused && s.code == 'not_camera',
      'adapter refusals are spoken, not charted',
    );
    s = await flow.start(result(capSha: 'xyz'), title: 't');
    check(
      s is ChartRefused && s.code == 'no_capture',
      'result without an exact photo hash refused',
    );
    s = await flow.start(result(status: 'NEEDS_CLARIFICATION'), title: 't');
    check(
      s is ChartRefused && s.code == 'bad_result',
      'clarification status without a question refused',
    );
    s = await flow.start(
      result(
        status: 'NEEDS_CLARIFICATION',
        questions: [
          {...label, 'row': 9},
        ],
      ),
      title: 't',
    );
    check(
      s is ChartRefused && s.code == 'bad_result',
      'question about a row that does not exist refused',
    );
    s = await flow.start({
      ...result(),
      'rows': [
        [cell('a')],
        'junk',
      ],
    }, title: 't');
    check(
      s is ChartRefused && s.code == 'bad_result',
      'malformed rows refused',
    );
    s = await flow.answer('March');
    check(
      s is ChartRefused && s.code == 'nothing_pending',
      'stray answer with nothing pending refused',
    );

    final mixed = result();
    (mixed['rows'] as List)[2] = [cell('Feb'), cell('98 in'), cell('-1.5 °C')];
    s = await flow.start(mixed, title: 't');
    check(
      s is ChartRefused && s.code == 'mixed_units',
      'builder refusals (mixed units) pass through',
    );

    // Owner corrections: explicit row + column, read back, fresh-turn yes.
    s = await flow.start(result(), title: 't');
    var c = await flow.handle('change Feb rain to 99');
    check(
      c is ChartAsk &&
          c.spoken.contains('from 98 ± 3 to 99') &&
          flow.awaitingAnswer,
      'correction is read back with old and new value before changing',
    );
    s = await flow.answer('no');
    check(
      s is ChartRefused && s.code == 'not_changed',
      'anything but yes leaves the value',
    );
    c = await flow.handle('Change Feb Rain to 99');
    s = await flow.answer('yes but no');
    check(
      s is ChartRefused && s.code == 'not_changed',
      'a compound yes cannot approve a correction',
    );
    c = await flow.handle('Change Feb Rain to 99');
    s = await flow.answer('yes');
    check(
      s is ChartReady &&
          s.data.series.first.points[1].value == 99 &&
          !s.data.series.first.points[1].lowConfidence &&
          s.data.warnings.any(
            (w) => w.contains(
              'Owner corrected "Feb", "Rain (mm)" from "98 ± 3" to "99"',
            ),
          ),
      'confirmed correction changes only that cell and is noted on the chart',
    );
    c = await flow.handle('change Feb temp to 2 plus or minus 0.5 °C');
    s = await flow.answer('yes');
    check(
      s is ChartReady &&
          s.data.series[1].points[1].value == 2 &&
          s.data.series[1].points[1].uncertainty == 0.5,
      'spoken "plus or minus" becomes a source-stated uncertainty',
    );
    c = await flow.handle('change Feb rain to ninety');
    s = await flow.answer('yes');
    check(
      s is ChartRefused &&
          s.spoken.contains('kept the old value') &&
          flow.hasChart,
      'an unparseable correction is refused and the old value kept',
    );
    check(
      await flow.handle('what is the weather') == null,
      'other speech is not a correction',
    );
    c = await flow.handle('change April rain to 5');
    check(
      c is ChartAsk && c.spoken.contains('could not find'),
      'unknown row is asked, not guessed',
    );

    final gap = result();
    (gap['rows'] as List)[1] = [cell('Jan'), cell(''), cell('4.5 °C')];
    s = await flow.start(gap, title: 't');
    c = await flow.handle('change Jan rain to 5');
    check(
      c is ChartAsk &&
          c.spoken.contains('leave it empty') &&
          !flow.awaitingAnswer,
      'an empty cell is not filled by a correction (would look like OCR)',
    );
    final twin = result();
    (twin['rows'] as List)[3] = [cell('Feb'), cell('77'), cell('7 °C')];
    s = await flow.start(twin, title: 't');
    c = await flow.handle('change Feb rain to 1');
    check(
      c is ChartAsk && c.spoken.contains('rows 2, 3') && !flow.awaitingAnswer,
      'two rows with the same name: refuses to pick one',
    );

    s = await flow.start(result(), title: 't');
    c = await flow.handle('change Jan rain to 5');
    current = CaptureRef('cap1', 'ee' * 32);
    s = await flow.answer('yes');
    check(
      s is ChartRefused && s.code == 'changed' && !flow.hasChart,
      'photo changed before the correction was confirmed: nothing changed',
    );
    current = CaptureRef('cap1', sha);

    s = await flow.start(
      result(
        status: 'NEEDS_CLARIFICATION',
        dropLabel: true,
        questions: [label],
      ),
      title: 't',
    );
    current = CaptureRef('other', sha);
    s = await flow.answer('March');
    check(
      s is ChartRefused && s.code == 'changed' && !flow.awaitingAnswer,
      'photo deleted while a question was pending: refused',
    );
    current = CaptureRef('cap1', sha);

    s = await flow.start(
      result(status: 'NEEDS_CLARIFICATION', questions: [straddle]),
      title: 't',
    );
    s = await flow.answer('read it back');
    check(
      s is ChartAsk && s.spoken.contains('"123" spans two columns'),
      'read it back repeats the source text',
    );
    s = await flow.answer('retake');
    check(
      s is ChartRefused && s.code == 'retake' && !flow.awaitingAnswer,
      'retake ends so the camera can reopen',
    );
  });
}
