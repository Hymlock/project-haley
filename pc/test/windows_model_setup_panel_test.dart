import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/local_text_session.dart';
import 'package:haley_pc/main.dart';
import 'package:haley_pc/windows_model_selection.dart';
import 'package:haley_pc/windows_model_setup_panel.dart';

class _Job implements LocalTextJob {
  final done = Completer<String>();
  bool cancelled = false;
  @override
  Future<String> get answer => done.future;
  @override
  void cancel() => cancelled = true;
}

class _Backend implements LocalTextBackend {
  _Job? job;
  @override
  LocalTextJob start(String prompt) => job = _Job();
}

void main() {
  testWidgets(
    'recheck recovers a returning saved model without editing setup',
    (t) async {
      var present = false;
      var reads = 0;
      var writes = 0;
      var picker = 0;
      var activated = 0;
      final backend = _Backend();
      await t.pumpWidget(
        HaleyApp(
          setup: WindowsModelSetupPanel(
            selection: WindowsModelSelection(
              read: () async {
                reads++;
                return 'saved external model';
              },
              persist: (_) async {
                writes++;
              },
              verify: (_) async => present,
            ),
            pick: () async {
              picker++;
              return null;
            },
            backendFor: (_) {
              activated++;
              return backend;
            },
          ),
        ),
      );
      await t.pumpAndSettle();
      final recheck = find.text('Recheck saved model');
      expect(recheck, findsOneWidget);
      await t.tap(recheck);
      await t.pumpAndSettle();
      expect(recheck, findsOneWidget);
      expect(activated, 0);
      present = true;
      await t.tap(recheck);
      await t.pumpAndSettle();
      expect(find.text('Local model ready.'), findsOneWidget);
      expect(recheck, findsNothing);
      expect(reads, 3);
      expect(writes, 0);
      expect(picker, 0);
      expect(activated, 1);
      expect(backend.job, isNull);
    },
  );

  testWidgets('cancelling the picker keeps the saved model failure visible', (
    t,
  ) async {
    var writes = 0;
    var verifications = 0;
    String? choice;
    await t.pumpWidget(
      HaleyApp(
        setup: WindowsModelSetupPanel(
          selection: WindowsModelSelection(
            read: () async => 'missing saved model',
            persist: (_) async {
              writes++;
            },
            verify: (_) async {
              verifications++;
              return false;
            },
          ),
          pick: () async => choice,
          backendFor: (_) => throw StateError('Unverified model cannot run'),
        ),
      ),
    );
    await t.pumpAndSettle();
    final button = find.text('Choose local model');
    expect(find.textContaining('Saved model not available'), findsOneWidget);
    await t.tap(button);
    await t.pumpAndSettle();
    expect(find.textContaining('Saved model not available'), findsOneWidget);
    expect(verifications, 1);
    choice = 'bad candidate';
    await t.tap(button);
    await t.pumpAndSettle();
    expect(
      find.textContaining('That model could not be verified'),
      findsOneWidget,
    );
    expect(
      find.textContaining('previous selection was not changed'),
      findsNothing,
    );
    expect(writes, 0);
    expect(verifications, 2);
  });

  testWidgets('voice status reflects configuration without starting speech', (
    t,
  ) async {
    final chat = _Backend();
    final speech = _Backend();
    var dictations = 0;
    await t.pumpWidget(
      HaleyApp(
        setup: WindowsModelSetupPanel(
          selection: WindowsModelSelection(
            read: () async => null,
            persist: (_) async {},
            verify: (_) async => true,
          ),
          pick: () async => 'synthetic-model',
          backendFor: (_) => chat,
          speech: speech,
          dictate: () {
            dictations++;
            return _Job();
          },
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('Offline model status'));
    await t.pumpAndSettle();
    expect(
      find.text('Configured. Dictate works without a chat model.'),
      findsOneWidget,
    );
    expect(
      find.text('Configured. Set up local chat to read replies.'),
      findsOneWidget,
    );
    expect(find.text('Dictate'), findsOneWidget);
    await t.ensureVisible(find.text('Choose local model'));
    await t.tap(find.text('Choose local model'));
    await t.pumpAndSettle();
    expect(
      find.text('Configured. Dictate adds an editable draft.'),
      findsOneWidget,
    );
    expect(
      find.text('Configured. Read aloud checks local voice files before use.'),
      findsOneWidget,
    );
    expect(
      find.text('Not connected in this Windows preview.'),
      findsNWidgets(4),
    );
    expect(chat.job, isNull);
    expect(speech.job, isNull);
    expect(dictations, 0);
  });

  testWidgets('normal shell sets up offline chat without a preview argument', (
    t,
  ) async {
    String? saved;
    String? nextChoice;
    final backend = _Backend();
    final selection = WindowsModelSelection(
      read: () async => saved,
      persist: (path) async => saved = path,
      verify: (path) async => path == 'synthetic-model',
    );
    await t.pumpWidget(
      HaleyApp(
        setup: WindowsModelSetupPanel(
          selection: selection,
          pick: () async => nextChoice,
          backendFor: (_) => backend,
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('Local model not available'), findsOneWidget);
    expect(find.text('Ask'), findsNothing);
    expect(backend.job, isNull);
    await t.tap(find.text('Choose local model'));
    await t.pumpAndSettle();
    expect(saved, isNull);

    nextChoice = 'synthetic-model';
    await t.tap(find.text('Choose local model'));
    await t.pumpAndSettle();
    expect(saved, nextChoice);
    expect(find.text('Local model ready.'), findsOneWidget);
    expect(backend.job, isNull);

    nextChoice = 'rejected-model';
    await t.tap(find.text('Change local model'));
    await t.pumpAndSettle();
    expect(
      find.textContaining('previous selection was not changed'),
      findsOneWidget,
    );
    expect(saved, 'synthetic-model');

    await t.enterText(find.byType(TextField), 'Synthetic');
    await t.tap(find.text('Ask'));
    await t.pump();
    expect(
      t
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'Change local model'),
          )
          .onPressed,
      isNull,
    );
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(backend.job!.cancelled, isTrue);
    expect(find.text('Cancelled'), findsOneWidget);
    final change = find.widgetWithText(OutlinedButton, 'Change local model');
    expect(t.widget<OutlinedButton>(change).onPressed, isNull);
    backend.job!.done.complete('stale reply');
    await t.pumpAndSettle();
    expect(t.widget<OutlinedButton>(change).onPressed, isNotNull);
    expect(find.text('stale reply'), findsNothing);
  });

  testWidgets('timeout keeps both controls locked until the old job exits', (
    t,
  ) async {
    final backend = _Backend();
    final selection = WindowsModelSelection(
      read: () async => 'synthetic-model',
      persist: (_) async {},
      verify: (_) async => true,
    );
    await t.pumpWidget(
      HaleyApp(
        setup: WindowsModelSetupPanel(
          selection: selection,
          pick: () async => null,
          backendFor: (_) => backend,
        ),
      ),
    );
    await t.pumpAndSettle();
    final input = find.byType(TextField);
    final ask = find.widgetWithText(FilledButton, 'Ask');
    final change = find.widgetWithText(OutlinedButton, 'Change local model');
    await t.enterText(input, 'Slow synthetic request');
    await t.tap(ask);
    await t.pump();
    final old = backend.job!;
    await t.pump(const Duration(seconds: 45));
    await t.pump();
    expect(old.cancelled, isTrue);
    expect(find.text('The request timed out.'), findsOneWidget);
    final stopping = find.text(
      'Waiting for the local model to stop before you can ask again.',
    );
    expect(stopping, findsOneWidget);
    expect(t.widget<FilledButton>(ask).onPressed, isNull);
    expect(t.widget<OutlinedButton>(change).onPressed, isNull);
    await t.enterText(input, 'New synthetic request');
    expect(backend.job, same(old));
    old.done.completeError(StateError('private diagnostic'));
    await t.pumpAndSettle();
    expect(find.textContaining('private diagnostic'), findsNothing);
    expect(stopping, findsNothing);
    expect(t.widget<FilledButton>(ask).onPressed, isNotNull);
    expect(t.widget<OutlinedButton>(change).onPressed, isNotNull);
    await t.tap(ask);
    await t.pump();
    expect(backend.job, isNot(same(old)));
    backend.job!.done.complete('Fresh reply');
    await t.pumpAndSettle();
    expect(find.text('Fresh reply'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('picker rejection explains recovery and keeps offline chat', (
    t,
  ) async {
    final backend = _Backend();
    var verifies = 0;
    var saves = 0;
    var code = 'model_path_too_long';
    final selection = WindowsModelSelection(
      read: () async => 'synthetic-model',
      persist: (_) async {
        saves++;
      },
      verify: (_) async {
        verifies++;
        return true;
      },
    );
    await t.pumpWidget(
      HaleyApp(
        setup: WindowsModelSetupPanel(
          selection: selection,
          pick: () async => throw PlatformException(
            code: code,
            message: 'private diagnostic',
          ),
          backendFor: (_) => backend,
        ),
      ),
    );
    await t.pumpAndSettle();
    final change = find.text('Change local model');
    await t.tap(change);
    await t.pumpAndSettle();
    expect(find.textContaining('shorter local folder'), findsOneWidget);
    expect(
      find.textContaining('previous selection was not changed'),
      findsOneWidget,
    );
    code = 'model_not_local';
    await t.tap(change);
    await t.pumpAndSettle();
    expect(find.textContaining('GGUF file stored on this PC'), findsOneWidget);
    expect(find.textContaining('private diagnostic'), findsNothing);
    expect(selection.verifiedPath, 'synthetic-model');
    expect(verifies, 1);
    expect(saves, 0);
    await t.enterText(find.byType(TextField), 'Synthetic');
    await t.tap(find.text('Ask'));
    await t.pump();
    backend.job!.done.complete('Existing model still works');
    await t.pumpAndSettle();
    expect(find.text('Existing model still works'), findsOneWidget);
  });

  testWidgets(
    'model status distinguishes verified text from unavailable roles',
    (t) async {
      final backend = _Backend();
      final selection = WindowsModelSelection(
        read: () async => null,
        persist: (_) async {},
        verify: (_) async => true,
      );
      await t.pumpWidget(
        HaleyApp(
          setup: WindowsModelSetupPanel(
            selection: selection,
            pick: () async => 'synthetic-private-path',
            backendFor: (_) => backend,
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Offline model status'));
      await t.pumpAndSettle();
      expect(find.textContaining('No verified model.'), findsOneWidget);
      expect(find.text('Speech recognition'), findsOneWidget);
      expect(
        find.text('Not connected in this Windows preview.'),
        findsNWidgets(6),
      );
      await t.ensureVisible(find.text('Choose local model'));
      await t.tap(find.text('Choose local model'));
      await t.pumpAndSettle();
      expect(find.textContaining('Qwen3 4B'), findsOneWidget);
      expect(
        find.text('Not connected in this Windows preview.'),
        findsNWidgets(6),
      );
      expect(find.textContaining('synthetic-private-path'), findsNothing);
      expect(backend.job, isNull);
    },
  );

  testWidgets('normal setup stays keyboard reachable at doubled text', (
    t,
  ) async {
    await t.binding.setSurfaceSize(const Size(640, 360));
    addTearDown(() => t.binding.setSurfaceSize(null));
    int picks = 0;
    final selection = WindowsModelSelection(
      read: () async => null,
      persist: (_) async {},
      verify: (_) async => true,
    );
    await t.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(2)),
        child: HaleyApp(
          setup: WindowsModelSetupPanel(
            selection: selection,
            pick: () async {
              picks++;
              return 'synthetic-model';
            },
            backendFor: (_) => _Backend(),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final choose = find.text('Choose local model');
    expect(MediaQuery.textScalerOf(t.element(choose)).scale(14), 28);
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(picks, 1);
    final ready = find.text('Local model ready.');
    expect(ready, findsOneWidget);
    expect(
      find.ancestor(
        of: ready,
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.liveRegion == true,
        ),
      ),
      findsOneWidget,
    );
    await t.ensureVisible(find.text('Ask'));
    expect(find.text('Ask').hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('changing the local model keeps the unsent draft', (t) async {
    final old = _Backend();
    final next = _Backend();
    String? saved;
    await t.pumpWidget(
      HaleyApp(
        setup: WindowsModelSetupPanel(
          selection: WindowsModelSelection(
            read: () async => 'old',
            persist: (path) async => saved = path,
            verify: (path) async => true,
          ),
          pick: () async => 'next',
          backendFor: (path) => path == 'old' ? old : next,
        ),
      ),
    );
    await t.pumpAndSettle();
    final input = find.byType(TextField);
    const draft = 'An unsent synthetic draft';
    await t.enterText(input, draft);
    await t.tap(find.text('Change local model'));
    await t.pumpAndSettle();
    expect(saved, 'next');
    expect(t.widget<TextField>(input).controller!.text, draft);
    expect(old.job, isNull);
    expect(next.job, isNull);

    await t.tap(find.text('Ask'));
    await t.pump();
    expect(next.job, isNotNull);
    expect(old.job, isNull);
    next.job!.done.complete('Reply from the second model');
    await t.pumpAndSettle();
    expect(find.text('Reply from the second model'), findsOneWidget);
  });
}
