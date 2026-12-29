import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'haley_loading.dart';
import 'haley_symbol.dart';
import '../theme/app_theme.dart';
import '../services/haley_owner_check.dart';

/// Settings, "About Haley": the open-source licences and the privacy policy (legal sweep, Dec 9).
/// Flutter lists its packages' licences by itself; the notices below are for what Flutter
/// cannot see: Haley's own GPL-3.0 licence, the Jarvis code it grew from, and native engines
/// and models bundled in the APK.
class HaleyAboutCard extends StatelessWidget {
  const HaleyAboutCard({super.key});

  static const notices = <(String, List<String>, String)>[
    ('Haley', ['Haley'], 'assets/haley/license_gpl3.txt'),
    ('Jarvis (the app Haley grew from)', ['Jarvis'], 'assets/haley/license_jarvis_mit.txt'),
    ('QuickJS-ng', ['QuickJS-ng'], 'assets/haley/license_quickjs_ng.txt'),
    ('sa3.cpp', ['sa3.cpp'], 'assets/haley/license_sa3_cpp.txt'),
    ('Stable Audio', ['Stable Audio'], 'assets/haley/license_stable_audio.txt'),
    ('Bundled models and voices', ['Models and voices'], 'assets/haley/license_models.txt'),
    ('Native libraries', ['Native libraries'], 'assets/haley/license_native.txt'),
    ('Office engine', ['Office engine'], 'assets/haley/license_office_engine.txt'),
    ('Licence texts', ['Licence texts'], 'assets/haley/license_texts.txt'),
  ];

  /// The same policy and the terms, as published on the web. Opened only by the owner's tap.
  static final privacyUrl = Uri.parse('https://hymlock.github.io/haley/privacy/');
  static final termsUrl = Uri.parse('https://hymlock.github.io/haley/terms/');

  static bool _registered = false;

  /// Adds Haley's own notices to Flutter's licence list, once.
  static void registerLicenses({AssetBundle? bundle}) {
    if (_registered) return;
    _registered = true;
    final b = bundle ?? rootBundle;
    LicenseRegistry.addLicense(() async* {
      for (final (_, packages, asset) in notices) {
        yield LicenseEntryWithLineBreaks(packages, await b.loadString(asset));
      }
    });
  }

  static const legalese = 'Haley is free software under the GNU General Public License, version 3. '
      'You may copy, change and share it under that licence. Its full source is published with each release. '
      'Models are separate files under their own licences.';

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTileTheme.merge(
        minLeadingWidth: 44, // the symbol's width, so every title starts on one line
        child: Column(
        children: [
          const ListTile(
            leading: HaleySymbol(size: 44),
            title: Text('Haley', style: TextStyle(fontWeight: FontWeight.w800)),
            subtitle: Text('Your own assistant, on your phone'),
          ),
          ListTile(
            leading: const Icon(Icons.gavel_rounded),
            title: const Text('Open-source licences'),
            subtitle: const Text('GPL-3.0, and every library, engine and model notice'),
            onTap: () {
              registerLicenses();
              showLicensePage(context: context, applicationName: 'Haley', applicationIcon: const Padding(padding: EdgeInsets.all(8), child: HaleySymbol(size: 56)), applicationLegalese: legalese);
            },
          ),
          ListTile(
            leading: const Icon(Icons.privacy_tip_outlined),
            title: const Text('Privacy'),
            subtitle: const Text('What stays on the phone and what can go online'),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const _PrivacyPage())),
          ),
          ListTile(
            leading: Icon(Icons.delete_forever_rounded, color: Theme.of(context).colorScheme.error),
            title: const Text('Erase everything'),
            subtitle: const Text('Deletes all of Haley\'s data on this phone and the keys that protect it'),
            onTap: () => confirmErase(context),
          ),
        ],
        ),
      ),
    );
  }
}

/// The owner types ERASE; only then is the screen-only channel called. Android ends the app
/// when it is done, so a returned answer means it failed.
Future<void> confirmErase(BuildContext context, {MethodChannel channel = const MethodChannel('haley/erase')}) async {
  final typed = TextEditingController();
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, set) => AlertDialog(
        title: const Text('Erase everything?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('This deletes Haley\'s memory, notes, to-dos, history, settings, saved keys, '
                'pictures, sounds and documents in her own storage, and downloaded models. '
                'It cannot be undone. Files you saved to shared folders such as Downloads stay. '
                'Haley closes when it is done.'),
            const SizedBox(height: 12),
            TextField(
              controller: typed,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Type ERASE to confirm'),
              onChanged: (_) => set(() {}),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: typed.text.trim() == 'ERASE' ? () => Navigator.pop(c, true) : null,
            child: const Text('Erase'),
          ),
        ],
      ),
    ),
  );
  if (ok != true) return;
  if (await HaleyOwnerCheck.instance.stops('Erase everything on this phone') case final why?) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(why)));
    return;
  }
  String told;
  try {
    final r = await channel.invokeMethod<Object?>('eraseEverything', {'confirm': 'ERASE'});
    final keys = r is Map && r['keys'] == true;
    told = keys
        ? 'Haley\'s keys are deleted, so her sealed data can no longer be opened, but Android did not clear the rest. '
            'Finish in Android Settings, Apps, Haley, Storage, Clear storage.'
        : 'Android did not erase Haley\'s data. Use Android Settings, Apps, Haley, Storage, Clear storage.';
  } on Object {
    told = 'I could not erase from here. Use Android Settings, Apps, Haley, Storage, Clear storage.';
  }
  if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(told)));
}

Future<void> _openPage(BuildContext context, Uri url) async {
  var opened = false;
  try {
    opened = await launchUrl(url, mode: LaunchMode.externalApplication);
  } on PlatformException {
    // No browser took it: the address below still says where the page is.
  }
  if (!opened && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No browser opened. The page is at $url')));
  }
}

class _PrivacyPage extends StatelessWidget {
  const _PrivacyPage();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Privacy')),
      body: FutureBuilder<String>(
        future: rootBundle.loadString('assets/haley/privacy.md'),
        builder: (context, s) => s.hasData
            ? SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SelectableText(s.data!.replaceAll(RegExp(r'^#+ ', multiLine: true), '').replaceAll('**', '')),
                    const SizedBox(height: 16),
                    for (final (label, url) in [
                      ('Privacy policy on the web', HaleyAboutCard.privacyUrl),
                      ('Terms on the web', HaleyAboutCard.termsUrl),
                    ])
                      TextButton.icon(
                        icon: const Icon(Icons.open_in_new_rounded),
                        label: Text(label),
                        onPressed: () => _openPage(context, url),
                      ),
                  ],
                ),
              )
            : const HaleyLoading('Opening Privacy'),
      ),
    );
  }
}
