import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'haley_work.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:haley_core/link_merge.dart';
import 'package:haley_core/memory_ops.dart';
import 'package:haley_core/link_net.dart';
import 'package:haley_core/link_peer.dart';
import 'package:haley_core/link_store.dart';
import 'package:haley_core/link_wire.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'haley_memory.dart';
import 'haley_forgotten.dart';
import 'owner_memory.dart';

class HaleyPcLink {
  static final instance = HaleyPcLink();
  static const channel = MethodChannel('haley/link');
  Timer? timer;
  static const locks = MethodChannel('haley/queue_locks');
  Future<void> schedule(bool enabled) async {
    require(
      await channel.invokeMethod<bool>('schedule', {'enabled': enabled}) ==
          true,
      'Android could not schedule background sync.',
    );
  }

  bool busy = false;
  Future<Json> network() async {
    final net = await channel.invokeMapMethod<String, dynamic>('network');
    require(net?['locked'] == false, 'Unlock the phone to sync.');
    return net!;
  }

  void start() {
    if (!Platform.isAndroid || timer != null) return;
    OwnerMemory.onLocalChange = () {
      timer?.cancel();
      timer = Timer(const Duration(seconds: 20), () => unawaited(run('auto')));
    };
    unawaited(run('auto'));
  }

  // This is a PC request, not a local app name. Pairing is data-only and
  // does not grant permission to open anything on the remote computer.
  static final _remoteOpen = RegExp(
    r'^(?:(?:hey )?haley[ ,]+|please )*(?:open|show) (?:this|that|it)'
    r'(?: (?:file|document|photo|picture|link))? (?:on|in) (?:my |the )?'
    r'(?:pc|computer|windows pc)(?: please)?[.!?]*$',
    caseSensitive: false,
  );

  static bool wantsRemoteOpen(String words) => _remoteOpen.hasMatch(
        words.trim().replaceAll(RegExp(r'\s+'), ' '),
      );

  static bool wants(String words) => RegExp(
    r'^(?:(?:sync|pair|unpair|revoke)(?: with)? (?:my |the )?(?:pc|computer)|when did you last sync|undo the pc merge|sync on (?:chosen networks only|any wi-?fi|any connection)|(?:allow|block|unblock) this network for sync|turn (?:on|off) (?:roaming|mobile data|charging only) for sync)$',
    caseSensitive: false,
  ).hasMatch(words.trim());
  /// A sync the owner asked for is in the queue card while it runs (owner, Dec 8: everything
  /// with a progress bar). Only the exchange itself, after any pairing code was compared, and with
  /// no PC named; the quiet background sync ('auto') stays out of it.
  @visibleForTesting
  static Future<void> inQueue(String words, bool paired, Future<void> Function() job) =>
      words == 'auto' || !paired ? job() : HaleyWork.show('Syncing with your PC', job);

  Future<String> run(
    String words, {
    String? remote,
    Approval? approve,
    void Function(Json, ConnectionPolicy, Json)? show,
  }) async {
    if (busy) return 'Sync is busy. Try again shortly.';
    busy = true;
    String? token;
    try {
      final file = File(
        '${(await getApplicationSupportDirectory()).path}/haley/link/store.enc',
      );
      if (words == 'auto' &&
          !await file.exists() &&
          !await File('${file.path}.old').exists())
        return 'Not paired.';
      token = await locks.invokeMethod<String>('acquire', {'name': 'pc_link'});
      if (token == null) return 'Sync is already running.';
      final net = await network();
      final vault = DeviceStore(
        file,
        bytes((await channel.invokeMethod<String>('deviceKey'))!),
      );
      return await vault.exclusive((state) async {
        final policy = state['policy'] == null
            ? ConnectionPolicy()
            : ConnectionPolicy.read(state['policy']);
        Future<void> save() async {
          state['policy'] = policy.state;
          await vault.write(state);
        }

        final t = words.trim().toLowerCase();
        final peer = LinkPeer(
          await endpointId(state['seed']),
          state,
          save,
          (next) => _apply(next, state),
          approve ?? (_) async => false,
        );
        state.putIfAbsent('links', () => <String, dynamic>{});
        // An interrupted undo has already unpaired; finish restoring before any
        // pairing or network check can short-circuit, and never rebase it on live edits.
        if (state['pendingUndo'] == true) await peer.recover();
        if (show != null) {
          show(state, policy, net);
          return peer.links.isEmpty ? 'Not paired' : 'Paired';
        }
        final change = policy.command(t, net['name']);
        if (change != null) {
          await save();
          return change;
        }
        if (t == 'when did you last sync')
          return state['last'] == null
              ? 'No completed sync yet.'
              : 'Last sync: ${state['last']}';
        if (t.startsWith('unpair') || t.startsWith('revoke')) {
          if (remote == null && peer.links.length != 1)
            return 'Choose the PC in Sync settings.';
          await peer.revoke(remote ?? peer.links.keys.single);
          if (peer.links.isEmpty) await schedule(false);
          return 'PC revoked.';
        }
        if (t == 'undo the pc merge') {
          if (!state.containsKey('undo')) return 'There is no merge to undo.';
          await peer.undo();
          await schedule(false);
          return 'Unpaired and restored the pre-merge snapshot.';
        }
        if (t.startsWith('pair') && (remote == null || approve == null))
          return 'Open Sync with my PC in Settings to compare codes on both devices.';
        if (peer.links.isEmpty && remote == null)
          return 'Pair a PC in Settings first.';
        if (!policy.allows(net))
          return 'Waiting for an allowed connection or charging.';
        if (state['pending'] != null && state['pendingUndo'] != true) {
          // A local turn can land while a peer reply is in flight. Rebase on the
          // current snapshot before retrying, retaining local erases and edits.
          final pending = SyncReplica.read(state['pending']);
          await _collect(state, pending);
          state['pending'] = pending.state;
          await peer.recover();
        }
        final list = await relays(state, save);
        Exchange exchange(String id) => (msg) async {
          final current = await network();
          require(
            policy.allows(current) && current['network'] == net['network'],
          );
          final reply = await channel.invokeMethod<Uint8List>('exchange', {
            'seed': Uint8List.fromList(bytes(state['seed'])),
            'remote': Uint8List.fromList(bytes(id)),
            'network': current['network'],
            'relays': list,
            'frame': Uint8List.fromList(encode(msg)),
          });
          await network();
          return frame(reply!);
        };
        if (remote != null) {
          await peer.pair(remote, exchange(remote));
          await schedule(true);
        }
        Future<void> syncing() async {
          for (final id in peer.links.keys.toList()) {
            await _collect(state, peer.replica);
            await save();
            await peer.sync(id, exchange(id));
          }
        }
        await inQueue(words, peer.links.isNotEmpty, syncing);
        state['last'] = DateTime.now().toLocal().toString().split('.').first;
        await save();
        return 'Sync complete.';
      });
    } on FormatException catch (e) {
      return e.message;
    } catch (_) {
      return 'Sync paused. Check that the PC is online and both devices are unlocked.';
    } finally {
      try {
        if (token != null)
          await locks.invokeMethod<void>('release', {
            'name': 'pc_link',
            'token': token,
          });
      } finally {
        busy = false;
      }
    }
  }

  Future<void> _collect(Json state, SyncReplica local) async {
    final memory = await HaleyMemory.instance.memory();
    require(memory != null && await memory.refresh(), 'Memory is unavailable.');
    state['memoryVersion'] = memory!.syncVersion;
    local.merge({
      'v': 1,
      'records': [],
      'forgotten': memory.forgottenFacts.toList(),
      'dead': memory.forgottenIds.toList(),
      'erased': memory.erasedMarks.toList(),
    });
    final live = memory.live;
    final ids = live.map((e) => e.id).toSet();
    for (final id in List<String>.from(state['seen'] ?? [])) {
      if (!ids.contains(id)) local.retire(id);
    }
    for (final m in live) {
      local.put({
        'id': m.id,
        'type': 'memory',
        'kind': m.kind.name,
        'subject': m.subject,
        'value': m.value,
        'at': m.updatedMs,
      });
    }
    state['seen'] = ids.toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final k in portable) {
      final value = prefs.get(k);
      final id = 'setting:$k';
      if (value != null &&
          validSetting(k, value) &&
          value != local.records[id]?['value']) {
        local.put({
          'id': id,
          'type': 'setting',
          'subject': k,
          'value': value,
          'at': now,
        });
      }
    }
    local.collectJournal(state, memory.layers);
    // Retire the legacy twenty-message cache. It has no stable turn IDs or erase marks.
    for (final row in local.records.values.where((r) => r['type'] == 'history').toList()) {
      local.forget(row['id']);
    }
    state['data'] = local.state;
  }

  /// Live facts a merge removes. Only a fact whose erase mark arrived is erased
  /// (history swept, relearning blocked); a superseded or tidied ID is retired
  /// to past values like a local tidy.
  @visibleForTesting
  static ({List<String> erase, List<String> retire}) removals(
      Iterable<MemoryEntry> live, SyncReplica next) {
    final erase = <String>[], retire = <String>[];
    for (final e in live) {
      if (!next.dead.contains(e.id) ||
          next.records.values.any((r) => r['type'] == 'memory' && r['subject'] == e.subject)) continue;
      (next.forgotten.contains(fact(e.subject, e.value)) ? erase : retire).add(e.subject);
    }
    return (erase: erase, retire: retire);
  }

  Future<void> _apply(SyncReplica next, Json state) async {
    await network();
    final memory = await HaleyMemory.instance.memory();
    require(memory != null && await memory.refresh());
    final all = next.records.values;
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final key = await HaleyForgotten.key();
    final denied = await HaleyForgotten.records();
    require(key != null || denied.isEmpty);
    for (final r in all.where((r) => r['type'] == 'memory').toList()) {
      if (key != null &&
          HaleyForgotten.wasForgotten(key, denied, r['subject'], r['value']))
        next.forget(r['id']);
    }
    final facts = all.where((r) => r['type'] == 'memory').toList();
    final gone = removals(memory!.live, next);
    final result = await memory.commitChanges(
      source: MemorySource.ownerTyped,
      expectedVersion: state['memoryVersion'],
      layers: next.journalLayers(memory.layers, episodeBudget: HaleyMemory.historyBytes),
      forgotten: next.forgotten,
      dead: next.dead,
      wiped: next.erased,
      // Same id on every retry: after a crash past this commit, the store's receipt
      // turns the replay into a no-op and only the settings below run again.
      op: state['pendingOp'] is Map ? MemoryOp.fromJson(state['pendingOp'] as Map) : null,
      ack: List<String>.from(state['ackOps'] ?? const []),
      erase: gone.erase,
      forget: gone.retire,
      adopt: {
        for (final r in facts)
          r['subject'] as String: (
            id: r['id'] as String,
            updated: r['at'] as int,
          ),
      },
      upserts: [
        for (final r in facts)
          (
            subject: r['subject'] as String,
            value: r['value'] as String,
            kind: MemoryKind.values.byName(r['kind']),
            source: 'pc',
          ),
      ],
    );
    require(result == null, result ?? 'Memory changed.');
    state.remove('ackOps'); // released in that commit
    state['memoryVersion'] = memory.syncVersion;
    state['seen'] = memory.live.map((e) => e.id).toList();
    for (final r in all.where((r) => r['type'] == 'setting')) {
      final k = r['subject'] as String;
      final value = r['value'];
      require(portable.contains(k));
      require(await switch (value) {
        bool v => prefs.setBool(k, v),
        int v => prefs.setInt(k, v),
        String v => prefs.setString(k, v),
        _ => throw const FormatException('Unsupported setting'),
      });
    }
  }
}
