import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_internet_offer.dart';
import 'package:private_agent/services/haley_intercepts.dart';
import 'package:private_agent/services/haley_model_vault_voice.dart';
import 'package:private_agent/services/settings_service.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'model setup from wake reviews the exact same request in the app, without downloading',
    () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      await verifyModelSetup(h);
    },
  );
}

Future<void> verifyModelSetup(HaleyBothWays h) async {
  final routes = HaleyIntercepts.instance!;
  HaleyIntercepts.instance = HaleyIntercepts(
    models: routes.models,
    workflows: routes.workflows,
    pipeline: routes.pipeline,
    runWorkflow: routes.runWorkflow,
    extra: [...routes.extra, modelVaultAnswerer()],
  );
  final settings = SettingsService.instance;
  final onlineBefore = settings.onlineAllowed;
  await settings.setOnlineAllowed(false);
  var statusCalls = 0, downloadCalls = 0;
  h.answers['com.local.haley/model_vault.status'] = (_) {
    statusCalls++;
    return {
      'online': false,
      'ramBytes': 8 << 30,
      'freeBytes': 20 << 30,
      'items': [
        {'id': 'gemma', 'title': 'Synthetic chat model', 'size': 1 << 30},
        {'id': 'gemma-vision', 'title': 'Synthetic sidecar', 'size': 1 << 29},
      ],
    };
  };
  h.answers['com.local.haley/model_vault.download'] = (_) {
    downloadCalls++;
    return null;
  };
  try {
    const words = 'download the chat model';
    await h.card(words, unlocked: false);
    expect(h.result['launch'], isNull);
    expect(statusCalls, 0);
    await h.card(words);
    expect((h.result['launch'], h.result['words']), ('haley-app', words));
    expect(
      statusCalls,
      0,
      reason: 'wake only requests showing the foreground review',
    );
    await h.screen(h.result['words']! as String);
    expect(
      h.spoken,
      allOf(
        contains('Opening Model Vault'),
        contains('online features are off'),
      ),
    );
    expect((statusCalls, downloadCalls), (1, 0));
    expect(settings.onlineAllowed, isFalse);
    expect(HaleyInternetOffer.instance.pending, words);
    await h.screen('no', fresh: false);
    expect((statusCalls, downloadCalls), (1, 0));
    expect(settings.onlineAllowed, isFalse);
    expect(HaleyInternetOffer.instance.pending, isNull);
  } finally {
    HaleyIntercepts.instance = routes;
    h.answers.remove('com.local.haley/model_vault.status');
    h.answers.remove('com.local.haley/model_vault.download');
    await HaleyInternetOffer.instance.answer('no');
    await settings.setOnlineAllowed(onlineBefore);
  }
}
