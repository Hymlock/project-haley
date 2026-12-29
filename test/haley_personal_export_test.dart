import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_exports.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_personal_export.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// B26: "export my personal data" by voice asks first, exports only on a yes, never while locked.
class _Exports implements HaleyExports {
  int runs = 0;
  bool? consented;
  @override
  Set<String>? only;
  @override
  Future<String> export({Future<bool> Function()? confirmPersonal, Set<String>? only, String? approvedFolder}) async {
    runs++;
    this.only = only;
    consented = await confirmPersonal?.call();
    return 'Copied 3 files to Documents/Haley/Exports/today.';
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Exports exports;
  final p = HaleyPersonalExport.instance;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    exports = _Exports();
    HaleyExports.instanceForTest = exports;
    HaleyQuestions.instance.clear();
  });
  tearDown(() => HaleyExports.instanceForTest = null);

  test('the request reaches its own route on the app and on the wake card', () {
    for (final onCard in [false, true]) {
      final list = firstSliceAnswerers(withoutScreen: onCard);
      for (final said in ['export my personal data', 'Export my encrypted data.', "export Haley's private data", 'export my memories']) {
        expect(list.firstWhere((a) => a.wants(said)).answerer.name, 'personal_export', reason: '$said (card: $onCard)');
      }
    }
    expect(p.wants('export everything'), isFalse);
  });

  test('asks with the warning, and no keeps everything private', () async {
    expect(await p.answer('export my personal data'), contains('Passwords, keys, tokens and sign-ins are left out'));
    expect(exports.runs, 0);
    expect(await p.answer('no'), 'Personal data stayed private.');
    expect(exports.runs, 0);
    expect(p.wants('yes'), isFalse);
  });

  test('yes runs the confirmed personal export once', () async {
    await p.answer('export my encrypted data');
    expect(await p.answer('yes'), startsWith('Copied 3 files'));
    expect((exports.runs, exports.consented, exports.only), (1, true, null));
    await p.answer('export my memories');
    await p.answer('yes');
    expect(exports.only, {'Memories'});
    await p.answer('export my notes and memories');
    await p.answer('yes');
    expect(exports.only, {'Memories', 'Notes and knowledge', 'Personal notes'});
    expect(p.wants('yes'), isFalse);
  });

  test('another request drops the question; a later yes does nothing', () async {
    await p.answer('export my personal data');
    HaleyQuestions.instance.clear();
    expect(p.wants('yes'), isFalse);
    expect(exports.runs, 0);
  });
}
