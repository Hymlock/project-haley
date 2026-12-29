import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_model_vault_screen.dart';
import 'package:private_agent/services/haley_model_vault.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Owner, Dec 12: no pop-up before anything is looked at; the vault itself names the models,
/// their sizes and why, and only the owner's tap downloads.
void main() {
  const choices = MethodChannel('haley/models');
  const channel = MethodChannel('test/model_vault_guide');
  final downloads = <String>[];
  final picks = <Object?>[];
  var online = true, takes = true, here = false;
  var flux = 2000000000;

  Future<void> open(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    downloads.clear();
    picks.clear();
    flux = 2000000000;
    takes = true;
    await tester.binding.setSurfaceSize(const Size(400, 4000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    bus.setMockMethodCallHandler(choices, (call) async {
      if (call.method == 'pick' || call.method == 'take') {
        picks.add(call.arguments);
        return takes;
      }
      if (call.method != 'list') return true;
      return [
        {'job': 'speech', 'id': 'nemotron', 'name': 'Nemotron Speech', 'blocked': 'Needs about 4 GB of memory. This phone has 3.'},
        {'job': 'speech', 'id': 'small', 'name': 'Small recogniser', 'slot': 'primary', 'slotAuto': true, 'recommended': true},
        {'job': 'chat', 'id': 'gemma', 'name': 'Gemma', 'blocked': 'Needs a 64-bit phone.'},
        {'job': 'chat', 'id': 'online', 'name': 'Online model', 'online': true, 'recommended': true},
        {'job': 'picture', 'id': 'sdxs', 'name': 'SDXS', 'slot': 'primary', 'recommended': true},
        {'job': 'picture', 'id': 'flux2-klein', 'name': 'FLUX', 'slot': 'secondary'},
      ];
    });
    bus.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'scan') return {'access': true, 'found': []};
      if (call.method == 'download') downloads.add('${(call.arguments as Map)['id']}');
      if (call.method != 'status') return null;
      return {
        'online': online,
        'freeBytes': 80000000000,
        'ramBytes': 2900000000,
        'items': [
          {'id': 'small-encoder', 'title': 'Small', 'size': 70000000, 'present': here},
          {'id': 'sdxs', 'title': 'SDXS', 'size': 500000000, 'present': here},
          {'id': 'flux', 'title': 'FLUX', 'size': flux, 'present': here},
        ],
      };
    });
    addTearDown(() {
      bus.setMockMethodCallHandler(choices, null);
      bus.setMockMethodCallHandler(channel, null);
    });
    await tester.pumpWidget(MaterialApp(
      home: HaleyModelVaultScreen(autoScan: true, vault: ModelVaultService(channel: channel, onlineAllowed: () => true)),
    ));
    await tester.pumpAndSettle();
  }

  for (final on in [false, true]) {
    testWidgets('first setup names every model, its size and why, with no pop-up and no download (online: $on)', (tester) async {
      online = on;
      await open(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(downloads, isEmpty);
      expect(find.text('Hearing you: Small recogniser'), findsOneWidget);
      expect(find.text('70 MB to download.'), findsOneWidget);
      expect(find.textContaining('Nemotron Speech: Needs about 4 GB of memory. This phone has 3.'), findsOneWidget);
      expect(find.textContaining('No model for this can run on this phone (Needs a 64-bit phone)'), findsOneWidget);
      expect(find.text('Connect an online model'), findsOneWidget);
      expect(find.textContaining('turns on Online features'), on ? findsNothing : findsOneWidget);
      expect(find.text('Download all suggested models (570 MB)'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('downloading the suggestions sends no model-selection action', (tester) async {
    online = true;
    await open(tester);
    await tester.tap(find.byKey(const ValueKey('guide-download-suggested')));
    await tester.pumpAndSettle();
    expect(downloads, ['small-encoder', 'sdxs']);
    expect(picks, isEmpty, reason: 'Download changes only the available files');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the walk-through changes a pick, skips a job, and refuses what cannot run here', (tester) async {
    online = true;
    await open(tester);
    Future<void> tap(String key) async {
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pumpAndSettle();
    }

    await tap('guide-walk');
    expect(find.text('Step 1 of 4'), findsOneWidget);
    expect(find.text('Online AI providers'), findsOneWidget);
    expect(find.textContaining('This phone needs one for: conversation.'), findsOneWidget);
    await tap('guide-next');
    await tap('guide-speech-nemotron'); // blocked: stays on the suggestion
    await tap('guide-speech-none');
    await tap('guide-next');
    await tap('guide-next');
    await tap('guide-picture-flux2-klein');
    await tap('guide-next');
    expect(downloads, isEmpty);
    expect(find.text('Hearing you: none for now'), findsOneWidget);
    await tap('guide-download-picked');
    expect(downloads, ['flux']);
    expect(picks, isEmpty, reason: 'a custom download also leaves picks untouched');
    await tap('guide-save');
    expect(picks, [{'job': 'picture', 'slot': 'primary', 'id': 'flux2-klein'}, {'job': 'picture', 'slot': 'secondary', 'id': 'sdxs'}],
        reason: 'the model it replaces stands in after it');
    await tester.pumpWidget(const SizedBox());
  });

  Future<void> toReviewWithFlux(WidgetTester tester) async {
    for (final key in ['guide-walk', 'guide-next', 'guide-next', 'guide-next', 'guide-picture-flux2-klein', 'guide-next']) {
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pumpAndSettle();
    }
  }

  testWidgets('with every file here a changed pick is saved, with no download, and a refusal is said', (tester) async {
    here = true;
    addTearDown(() => here = false);
    online = false;
    await open(tester);
    await toReviewWithFlux(tester);
    expect(find.textContaining('Nothing to download'), findsWidgets);
    takes = false;
    await tester.tap(find.byKey(const ValueKey('guide-save')));
    await tester.pumpAndSettle();
    expect(find.textContaining('did not keep this choice: Pictures: FLUX'), findsOneWidget);
    takes = true;
    await tester.tap(find.byKey(const ValueKey('guide-save')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Saved.'), findsOneWidget);
    expect(picks.reversed.take(2), [{'job': 'picture', 'slot': 'secondary', 'id': 'sdxs'}, {'job': 'picture', 'slot': 'primary', 'id': 'flux2-klein'}]);
    expect(downloads, isEmpty);
    expect((await SharedPreferences.getInstance()).getBool('haley_online_allowed'), isNot(true));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a download that grew after the button was drawn waits for a new tap', (tester) async {
    online = true;
    await open(tester);
    await toReviewWithFlux(tester);
    flux = 3000000000; // the phone's answer changes; the page still shows 2.1 GB
    await tester.tap(find.byKey(const ValueKey('guide-download-picked')));
    await tester.pumpAndSettle();
    expect(downloads, isEmpty);
    expect(find.textContaining('nothing was downloaded'), findsOneWidget);
    expect(picks, isEmpty, reason: 'a download turned down leaves every choice as it was');
    await tester.pumpWidget(const SizedBox());
  });
}
