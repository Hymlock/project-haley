import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_owner_check.dart';
import 'permission_manager_service.dart';

/// What came over, as HaleyMove.kt wrote it when the move went into place.
final class MovedHaley {
  const MovedHaley(this.from, this.had, this.memory, this.settings, this.files, this.keys, this.skipped);
  final String from;

  /// What Android allowed the old copy to do (names of [AppPermissionType]).
  final Set<String> had;
  final bool memory;
  final int settings, files, keys;
  final List<String> skipped;
}

/// "Bring my Haley over": one file sealed with six words, from one copy of Haley to another.
class HaleyMove {
  HaleyMove({MethodChannel? channel, HaleyOwnerCheck? check, PermissionManagerService? permissions})
      : _channel = channel ?? const MethodChannel('haley/move'),
        _check = check,
        _permissions = permissions;
  static HaleyMove instance = HaleyMove();

  /// Offered from the install that brings the new app name (owner, Dec 12); until then nothing
  /// points to it.
  static const ready = bool.fromEnvironment('HALEY_MOVE');
  static const _resultKey = 'haley_move_result_v1', _seenKey = 'haley_move_seen_v1';

  final MethodChannel _channel;
  final HaleyOwnerCheck? _check;
  final PermissionManagerService? _permissions;

  Future<Map<String, Object?>> _ask(String method, [Object? args]) async {
    try {
      return await _channel.invokeMapMethod<String, Object?>(method, args) ?? const {};
    } on Object {
      return const {};
    }
  }

  Future<({int files, int bytes, int keys, bool telegram, bool ready})> about() async {
    final m = await _ask('about');
    int n(String k) => (m[k] as num?)?.toInt() ?? 0;
    return (files: n('files'), bytes: n('bytes'), keys: n('keys'), telegram: m['telegram'] == true, ready: m['ready'] == true);
  }

  /// Everything she knows leaves in one file, so it is the owner who asks. Null when it is; with no
  /// screen lock on the phone there is nothing to ask with.
  Future<String?> owner(String what) => (_check ?? HaleyOwnerCheck.instance).ask(what);

  Future<String?> pick({required bool create}) async {
    try {
      return await _channel.invokeMethod<String>('pick', {'create': create});
    } on Object {
      return null;
    }
  }

  Future<({bool ok, String said})> pack(String uri, String words, {required bool keys, required bool telegram}) async {
    final p = _permissions ?? PermissionManagerService.instance;
    try {
      await p.refresh().timeout(const Duration(seconds: 8));
    } on Object {
      // The list of what to switch on again is then simply longer.
    }
    final r = await _ask('pack', {
      'uri': uri, 'words': words, 'keys': keys, 'telegram': telegram,
      'had': [for (final i in p.permissions) if (i.isGranted) i.type.name],
    });
    if (r['status'] == 'OK') {
      final missed = (r['missed'] as List?) ?? const [];
      return (
        ok: true,
        said: '${r['name']} is written and checked from end to end. Open it in the other Haley and type the six words.'
            '${missed.isEmpty ? '' : ' ${missed.length} thing${missed.length == 1 ? '' : 's'} I could not open stayed here: ${missed.join(', ')}.'}',
      );
    }
    return (
      ok: false,
      said: r['status'] == 'MEMORY'
          ? 'I could not open my memory, so I wrote nothing. Unlock the phone, restart Haley and try again.'
          : 'The file could not be written, so I removed it. Check that there is room where you put it, then try again.',
    );
  }

  Future<({bool ok, String said})> unpack(String uri, String words) async {
    final r = await _ask('unpack', {'uri': uri, 'words': words});
    return switch (r['status']) {
      'OK' => (ok: true, said: 'Everything in the file is checked and ready.'),
      'WRONG_WORDS' => (ok: false, said: 'Those six words do not open this file. Nothing was changed.'),
      'NOT_OURS' => (ok: false, said: 'That is not a file Haley made for moving. Nothing was changed.'),
      'DAMAGED' => (ok: false, said: 'That file is damaged or not all of it is here. Copy it again. Nothing was changed.'),
      'NEWER' => (ok: false, said: 'That file was made by a newer Haley. Update this one first. Nothing was changed.'),
      'NO_ROOM' => (ok: false, said: 'There is not enough free space on the phone. Nothing was changed.'),
      _ => (ok: false, said: 'I could not read that file. Nothing was changed.'),
    };
  }

  Future<({String part, int done, int total})> progress() async {
    final m = await _ask('progress');
    return (part: '${m['part'] ?? ''}', done: (m['done'] as num?)?.toInt() ?? 0, total: (m['total'] as num?)?.toInt() ?? 0);
  }

  /// Starts Haley again; the parts go into place before anything else happens.
  Future<void> restart() => _ask('restart');
  Future<void> discard() => _ask('discard');

  Future<bool> oldStillHere(String from) async {
    try {
      return await _channel.invokeMethod<bool>('installed', from) ?? false;
    } on Object {
      return false;
    }
  }

  Future<void> openOld(String from) => _ask('appPage', from);

  static Future<MovedHaley?> moved() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_resultKey);
      if (raw == null) return null;
      final m = jsonDecode(raw) as Map;
      List<String> texts(String k) => [for (final x in (m[k] as List?) ?? const []) '$x'];
      return MovedHaley('${m['from']}', texts('had').toSet(), m['memory'] == true, (m['settings'] as num?)?.toInt() ?? 0,
          (m['files'] as num?)?.toInt() ?? 0, (m['keys'] as num?)?.toInt() ?? 0, texts('skipped'));
    } on Object {
      return null;
    }
  }

  /// True once after a move: Haley opens on what is left to switch on.
  static Future<bool> justArrived() async {
    if (await moved() == null) return false;
    final p = await SharedPreferences.getInstance();
    if (p.getBool(_seenKey) ?? false) return false;
    await p.setBool(_seenKey, true);
    return true;
  }
}
