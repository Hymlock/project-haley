// Host verifier for lib/services/routine_memory.dart. Offline, synthetic
// fixtures only. Run: dart run tool/verify_routine_memory.dart
import 'dart:io';

import 'package:private_agent/services/routine_memory.dart';

var _passed = 0;
void check(bool ok, String what) {
  if (!ok) throw StateError('FAILED: $what');
  _passed++;
  stdout.writeln('ok  $what');
}

void refuses(String code, void Function() f, String what) {
  try {
    f();
  } on RoutinePolicyError catch (e) {
    check(e.code == code, '$what (refused: ${e.code})');
    return;
  }
  throw StateError('FAILED: $what (not refused)');
}

void main() {
  final dir = Directory.systemTemp.createTempSync('haley-routines-');
  final path = '${dir.path}/memory/routines.json';
  var now = 1000;
  int clock() => now++;
  final grants = {
    'media.generated.read',
    'folder:covers',
    'folder:wallpapers',
    'device.audio',
    'device.display',
    'notes.write',
  };

  try {
    var mem = RoutineMemory.open(path, clock: clock);

    // --- Allowlist and teach gates ------------------------------------
    refuses('not_allowlisted', () => RoutineStep('adb_shell', {'cmd': 'pm list'}),
        'raw shell step is not representable');
    refuses('not_allowlisted', () => RoutineStep('ui_tap_xy', {'x': 1, 'y': 2}),
        'coordinate tap is not representable');
    refuses('not_allowlisted',
        () => RoutineStep('app_install_apk', {'apk_path': '/x.apk'}),
        'package install is not representable');
    refuses('bad_param', () => RoutineStep('open_app', {'package': 'x; rm -rf'}),
        'open_app rejects non-package text');
    refuses('bad_param', () => RoutineStep('set_volume', {'level': 3}),
        'volume level is bounded');
    refuses('bad_param',
        () => RoutineStep('export_generated_image',
            {'selector': 'latest', 'folderGrant': 'covers', 'path': '/sdcard'}),
        'unknown parameters (raw path) rejected');

    // --- Permission-gated features: SMS and scoped accessibility ---------
    refuses('system_ui',
        () => RoutineStep('a11y_tap_node',
            {'package': 'com.android.settings', 'text': 'Allow'}),
        'accessibility never automates Settings');
    refuses('system_ui',
        () => RoutineStep('a11y_tap_node',
            {'package': 'com.google.android.permissioncontroller', 'text': 'Allow'}),
        'accessibility never clicks permission dialogs');
    refuses('bad_param',
        () => RoutineStep('a11y_tap_node',
            {'package': 'org.example.music', 'x': 10, 'y': 20}),
        'accessibility step has no coordinates');
    refuses('bad_param',
        () => RoutineStep('send_sms', {'number': '5551234', 'body': 'hi'}),
        'SMS needs a picked contact grant, not a raw number');
    final smsGrants = {'sms.send', 'contact:mom', 'a11y.control:org.example.music'};
    final gated = RoutineMemory.open('${dir.path}/gated.json', clock: clock);
    refuses('not_granted', () => gated.teach(
          name: 'Text mom home',
          phrases: ['tell mom I am home'],
          observed: [
            const ObservedStep('send_sms',
                {'contactGrant': 'mom', 'body': 'Home safe.'}, succeeded: true),
          ],
          grantedNow: {'contact:mom'},
          ownerApproved: true,
        ), 'SMS routine needs Android SMS permission granted');
    final sms = gated.teach(
      name: 'Text mom home',
      phrases: ['tell mom I am home'],
      observed: [
        const ObservedStep('send_sms',
            {'contactGrant': 'mom', 'body': 'Home safe.'}, succeeded: true),
        const ObservedStep('a11y_tap_node',
            {'package': 'org.example.music', 'viewId': 'play'}, succeeded: true),
      ],
      grantedNow: smsGrants,
      ownerApproved: true,
    );
    final smsPlan = gated.decide('let mom know I am home', smsGrants);
    check(smsPlan is ReplayPlan && smsPlan.needsConfirmation,
        'granted SMS + accessibility routine replays with confirmation');
    refuses('capability_expansion', () => gated.correct(sms.id,
          steps: [RoutineStep('send_sms', {'contactGrant': 'boss', 'body': 'x'})],
          note: 'new recipient'), 'cannot retarget SMS to an unapproved contact');
    check(gated.decide('let mom know I am home', {'contact:mom', 'sms.send'})
            is BlockedRoutine,
        'turning off accessibility for that app blocks the routine');

    const exportLatestPng =ObservedStep('export_generated_image',
        {'selector': 'latest', 'folderGrant': 'covers', 'format': 'png'},
        succeeded: true);
    const speakDone =
        ObservedStep('speak', {'text': 'Saved to Covers.'}, succeeded: true);

    refuses('not_approved', () => mem.teach(
          name: 'Save cover art',
          phrases: ['save the latest generated image to the covers folder'],
          observed: [exportLatestPng],
          grantedNow: grants,
          ownerApproved: false,
        ), 'teach needs owner approval');
    refuses('unsuccessful', () => mem.teach(
          name: 'Save cover art',
          phrases: ['save the latest generated image to the covers folder'],
          observed: [
            const ObservedStep('export_generated_image',
                {'selector': 'latest', 'folderGrant': 'covers'},
                succeeded: false),
          ],
          grantedNow: grants,
          ownerApproved: true,
        ), 'failed steps cannot be taught');
    refuses('not_granted', () => mem.teach(
          name: 'Save cover art',
          phrases: ['save the latest generated image to the covers folder'],
          observed: [exportLatestPng],
          grantedNow: {'media.generated.read'},
          ownerApproved: true,
        ), 'teach refuses capabilities not granted now');
    check(mem.routines.isEmpty && !File(path).existsSync(),
        'refused teaches left nothing on disk');

    final cover = mem.teach(
      name: 'Save cover art',
      phrases: ['save the latest generated image to the covers folder'],
      observed: [exportLatestPng, speakDone],
      grantedNow: grants,
      ownerApproved: true,
    );
    check(cover.approvedCapabilities.containsAll(
            {'media.generated.read', 'folder:covers'}) &&
        !cover.approvedCapabilities.contains('folder:wallpapers'),
        'approval is exactly the capabilities used');

    final quiet = mem.teach(
      name: 'Quiet reading',
      phrases: ['dim the screen and mute for reading'],
      observed: [
        const ObservedStep('set_brightness', {'level': 0.3}, succeeded: true),
        const ObservedStep('set_volume', {'level': 0}, succeeded: true),
      ],
      grantedNow: grants,
      ownerApproved: true,
    );
    refuses('duplicate', () => mem.teach(
          name: 'save cover art',
          phrases: ['x'],
          observed: [speakDone],
          grantedNow: grants,
          ownerApproved: true,
        ), 'duplicate names refused');

    // --- Correct: format and explicit target ---------------------------
    final corrected = mem.correct(
      cover.id,
      steps: [
        RoutineStep('export_generated_image',
            {'selector': 'latest', 'folderGrant': 'covers', 'format': 'jpg'}),
        RoutineStep('speak', {'text': 'Saved a JPEG to Covers.'}),
      ],
      note: 'owner wants JPEG',
    );
    check(corrected.revisions.length == 2 &&
        corrected.current.steps.first.params['format'] == 'jpg',
        'correction creates revision 2 with jpg');
    refuses('capability_expansion', () => mem.correct(
          cover.id,
          steps: [
            RoutineStep('export_generated_image',
                {'selector': 'latest', 'folderGrant': 'wallpapers'}),
          ],
          note: 'retarget',
        ), 'retarget to an unapproved folder is refused (no expansion)');
    refuses('capability_expansion', () => mem.correct(
          quiet.id,
          steps: [RoutineStep('create_note', {'title': 'x', 'body': ''})],
          note: 'add note',
        ), 'adding a new capability kind is refused');
    check(mem.routines.firstWhere((r) => r.id == cover.id).revisions.length == 2,
        'refused correction did not create a revision');

    // --- Restart offline ----------------------------------------------
    mem = RoutineMemory.open(path, clock: clock);
    check(mem.routines.length == 2, 'routines survive restart');

    final plan = mem.decide('put my newest artwork in covers', grants);
    check(plan is ReplayPlan && plan.routine.id == cover.id,
        'new phrasing finds the taught routine after restart');
    plan as ReplayPlan;
    check(plan.revision.number == 2 &&
        plan.steps.first.params['format'] == 'jpg',
        'replay uses the corrected revision');
    check(plan.needsConfirmation, 'mutating replay needs confirmation');
    check(plan.steps.every((s) => cover.approvedCapabilities.containsAll(s.capabilities)),
        'replayed steps stay inside original approval');

    final q = mem.decide('make it darker and silence it for reading', grants);
    check(q is ReplayPlan && q.routine.id == quiet.id && !q.needsConfirmation,
        'second routine matches by meaning, no confirmation for settings');
    check(mem.decide('what is the weather tomorrow', grants) is NoRoutine,
        'unrelated request does not replay');

    // --- Ambiguity ------------------------------------------------------
    mem.teach(
      name: 'Save wallpaper art',
      phrases: ['save the latest generated image to the wallpapers folder'],
      observed: [
        const ObservedStep('export_generated_image',
            {'selector': 'latest', 'folderGrant': 'wallpapers'},
            succeeded: true),
      ],
      grantedNow: grants,
      ownerApproved: true,
    );
    final amb = mem.decide('save the latest generated image', grants);
    check(amb is ClarifyRoutine && amb.candidates.length == 2,
        'two close routines produce a clarification, not a guess');
    amb as ClarifyRoutine;
    check(mem.resolveClarification(amb, 'banana', grants) == null,
        'unclear clarification answer asks again');
    check(mem.resolveClarification(amb, '7', grants) == null,
        'out-of-range number asks again');
    final picked = mem.resolveClarification(
        amb, amb.candidates.indexWhere((r) => r.id == cover.id) == 0 ? '1' : '2',
        grants);
    check(picked is ReplayPlan && picked.routine.id == cover.id,
        'numbered answer resolves exactly the chosen routine');
    final specific = mem.decide('save the newest picture to covers', grants);
    check(specific is ReplayPlan && specific.routine.id == cover.id,
        'naming the target removes the ambiguity');

    // --- Revocation -----------------------------------------------------
    final revoked = {...grants}..remove('folder:covers');
    final blocked = mem.decide('put my newest artwork in covers', revoked);
    check(blocked is BlockedRoutine &&
        blocked.missingCapabilities.contains('folder:covers'),
        'revoked folder blocks the whole plan before any step');
    final stillOk = mem.decide('dim the screen and mute for reading', revoked);
    check(stillOk is ReplayPlan, 'unrelated routine unaffected by revocation');

    // --- Forget ---------------------------------------------------------
    check(mem.forget(cover.id), 'forget succeeds');
    check(!mem.forget(cover.id), 'second forget reports nothing to forget');
    mem = RoutineMemory.open(path, clock: clock);
    final after = mem.decide('put my newest artwork in covers', grants);
    check(after is! ReplayPlan || after.routine.name != 'Save cover art',
        'forgotten routine never replays after restart');
    final raw = File(path).readAsStringSync();
    check(!raw.contains('Save cover art') &&
        !raw.contains('Saved a JPEG') &&
        !raw.contains('covers folder'),
        'forgotten routine and all revisions are purged from disk');
    check(!File('$path.tmp').existsSync(), 'no temp file left behind');

    // Clarification captured before forget must not resurrect it.
    final amb2 = ClarifyRoutine(List.of(amb.candidates));
    final res = mem.resolveClarification(
        amb2, amb.candidates.indexWhere((r) => r.id == cover.id) == 0 ? '1' : '2',
        grants);
    check(res is NoRoutine, 'stale clarification cannot replay a forgotten routine');

    // --- Corrupt / tampered store fails closed --------------------------
    File(path).writeAsStringSync(raw.replaceFirst('"device.display"', '"shell.root"'));
    mem = RoutineMemory.open(path, clock: clock);
    check(mem.routines.isEmpty, 'tampered capability set fails closed');
    check(dir.listSync(recursive: true).any((f) => f.path.contains('.corrupt-')),
        'tampered file is quarantined, not deleted');
    File(path).writeAsStringSync('{not json');
    check(RoutineMemory.open(path, clock: clock).routines.isEmpty,
        'corrupt JSON fails closed');

    stdout.writeln('\nAll $_passed routine-memory checks passed.');
  } finally {
    dir.deleteSync(recursive: true);
  }
}
