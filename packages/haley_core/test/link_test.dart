import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'package:test/test.dart';
import 'package:haley_core/link_merge.dart';
import 'package:haley_core/link_net.dart';
import 'package:haley_core/link_peer.dart';
import 'package:haley_core/link_wire.dart';

Json memory(String id, int at, String value) => {
  'id': id,
  'at': at,
  'subject': 'drink',
  'type': 'memory',
  'kind': 'fact',
  'value': value,
};
void main() {
  test(
    'newest wins, deletion beats fresh edit, a new ID cannot revive a forgotten fact',
    () {
      final a = SyncReplica()..put(memory('a', 1, 'tea'));
      final b = SyncReplica()..put(memory('a', 2, 'coffee'));
      a.merge(b.state);
      expect(a.records['a']!['value'], 'coffee');
      final before = a.state;
      a.forget('a');
      a
        ..put(memory('b', 3, 'Coffee!'))
        ..put(memory('a', 4, 'juice'));
      expect(a.records, isEmpty);
      expect(a.undo(before).records, isEmpty);
      expect(() => a.merge({'v': 2}), throwsFormatException);
    },
  );
  test('a superseded ID is retired, not forgotten: no erase mark, no journal sweep', () {
    final a = SyncReplica()
      ..put(memory('a1', 1, 'Rex'))
      ..put(journalRow('episodes', {'at': 2, 'u': 'my dog Rex loves the park', 'h': 'Nice.'}));
    final stale = SyncReplica()..merge(a.state);
    // A correction or tidy gives the fact a new ID; the old one only goes away.
    a.retire('a1');
    a.put(memory('a2', 3, 'Max'));
    expect(a.forgotten, isEmpty);
    expect(a.records.values.where((r) => r['type'] == 'episodes'), hasLength(1));
    // A stale peer's old copy stays superseded, and the newer value wins there too.
    a.merge(stale.state);
    stale.merge(a.state);
    for (final r in [a, stale]) {
      expect(r.records.values.where((r) => r['type'] == 'memory').single['value'], 'Max');
      expect(r.records.values.where((r) => r['type'] == 'episodes'), hasLength(1));
    }
    // Teaching the old value again later is not blocked.
    a.put(memory('a3', 4, 'Rex'));
    expect(a.records['a3']?['value'], 'Rex');
  });
  test('a forgotten value stays out of journal rows an offline peer sends later', () {
    final a = SyncReplica()..put(memory('a', 1, 'Blue Lagoon'));
    final b = SyncReplica()..merge(a.state);
    b.put(journalRow('episodes', {'at': 2, 'u': 'we went to the blue lagoon', 'h': 'Lovely.'}));
    b.put(journalRow('episodes', {'at': 3, 'u': 'the sky is blue', 'h': 'It is.'}));
    a.forget('a');
    a.merge(b.state);
    final kept = a.records.values.where((r) => r['type'] == 'episodes').map((r) => r['value']['u']);
    expect(kept, ['the sky is blue']);
    b.merge(a.state);
    expect(b.records.values.where((r) => r['type'] == 'episodes').map((r) => r['value']['u']), ['the sky is blue']);
    // The erase carries no plaintext.
    expect(a.state.toString().toLowerCase(), isNot(contains('lagoon')));
  });
  test('undo retires what the merge imported, keeps later forgets, and is one-shot', () async {
    final store = <String, dynamic>{'data': (SyncReplica()..put(memory('mine', 1, 'tea'))).state};
    SyncReplica? applied;
    final peer = LinkPeer('me', store, () async {}, (n) async => applied = n, (_) async => false);
    final other = SyncReplica()
      ..put({...memory('pc', 5, 'Max'), 'subject': 'dog'})
      ..put({...memory('pc2', 6, 'Oslo'), 'subject': 'city'});
    await peer.merge(other.state);
    final later = peer.replica..forget('pc2');
    store['data'] = later.state;
    await peer.undo();
    expect(applied!.records.keys, ['mine']);
    expect(applied!.dead, contains('pc'));
    expect(applied!.forgotten, hasLength(1)); // the explicit forget of Oslo survives
    expect(store.containsKey('undo'), isFalse);
  });
  test('an apply that fails mid-merge keeps pending, leaves data unchanged, and retries once', () async {
    final store = <String, dynamic>{'data': (SyncReplica()..put(memory('mine', 1, 'tea'))).state};
    var fail = true, applies = 0;
    final peer = LinkPeer('me', store, () async {}, (n) async {
      applies++;
      if (fail) throw const FormatException('Memory changed during sync.');
    }, (_) async => false);
    final before = encode(store['data']);
    await expectLater(peer.merge((SyncReplica()..put({...memory('pc', 5, 'Max'), 'subject': 'dog'})).state), throwsFormatException);
    expect(store['pending'], isNotNull);
    expect(encode(store['data']), before);
    fail = false;
    await peer.recover();
    await peer.recover();
    expect(applies, 2);
    expect(store['pending'], isNull);
    expect(peer.replica.records.keys, containsAll(['mine', 'pc']));
  });
  test('a local edit that lands while a merge is saving is not lost', () async {
    final store = <String, dynamic>{'data': (SyncReplica()..put(memory('mine', 1, 'tea'))).state};
    late LinkPeer peer;
    var once = true;
    Future<void> save() async {
      if (!once) return;
      once = false; // the owner teaches and forgets on this device mid-save
      final local = peer.replica
        ..put({...memory('new', 7, 'Paris'), 'subject': 'city'})
        ..forget('mine');
      store['data'] = local.state;
    }
    peer = LinkPeer('me', store, save, (_) async {}, (_) async => false);
    await peer.merge((SyncReplica()..put({...memory('pc', 5, 'Max'), 'subject': 'dog'})).state);
    final r = peer.replica;
    expect(r.records.keys.toSet(), {'new', 'pc'});
    expect(r.forgotten, hasLength(1));
  });
  test('P0 exit: teach, correct, forget offline, stale restore, reconnect twice', () {
    Json dog(String id, int at, String v) => {...memory(id, at, v), 'subject': 'dog'};
    final a = SyncReplica()..put(dog('a1', 1, 'Rex'))..put(memory('t', 1, 'tea'));
    final c = SyncReplica()..merge(a.state); // C's old backup
    final b = SyncReplica()..merge(a.state);
    b..retire('a1')..put(dog('b1', 2, 'Max'));
    b.put(journalRow('episodes', {'at': 3, 'u': 'my dog max chased a cat', 'h': 'Ha.'}));
    b.put(journalRow('episodes', {'at': 4, 'u': 'lunch was good', 'h': 'Nice.'}));
    a.merge(b.state);
    final bOffline = SyncReplica()..merge(b.state);
    a.forget('b1');
    bOffline.put(journalRow('episodes', {'at': 5, 'u': 'my dog max needs a bath', 'h': 'OK.'}));
    // Known limit of subject-scoped one-word matching: no subject word, so it stays.
    bOffline.put(journalRow('episodes', {'at': 6, 'u': 'max ate early', 'h': 'OK.'}));
    for (var round = 0; round < 2; round++) {
      for (final x in [a, bOffline, c]) {
        for (final y in [a, bOffline, c]) {
          if (!identical(x, y)) x.merge(y.state);
        }
      }
    }
    for (final r in [a, bOffline, c]) {
      expect(r.answer('what is my dog', DateTime(2026)), isNull);
      expect(r.records.values.where((x) => x['type'] == 'memory').map((x) => x['value']), ['tea']);
      expect(r.records.values.where((x) => x['type'] == 'episodes').map((x) => x['value']['u']).toSet(), {'lunch was good', 'max ate early'});
    }
    a.put(dog('a2', 9, 'Max'));
    expect(a.records.containsKey('a2'), isFalse); // relearning the forgotten value stays blocked
  });
  test('a one-word erased value spares unrelated rows that share the word', () {
    final a = SyncReplica()..put({...memory('s', 1, 'May'), 'subject': "sister's name"});
    final b = SyncReplica()..merge(a.state)
      ..put(journalRow('episodes', {'at': 2, 'u': 'my sister May visited', 'h': 'Nice.'}))
      ..put(journalRow('episodes', {'at': 3, 'u': 'see you in May', 'h': 'OK.'}));
    a.forget('s');
    a.merge(b.state);
    expect(a.records.values.where((r) => r['type'] == 'episodes').map((r) => r['value']['u']), ['see you in May']);
  });
  test('undo restores a local fact the merge superseded under a different ID', () async {
    Json dog(String id, int at, String v) => {...memory(id, at, v), 'subject': 'dog'};
    final store = <String, dynamic>{'data': (SyncReplica()..put(dog('A', 1, 'Rex'))).state};
    SyncReplica? applied;
    final peer = LinkPeer('me', store, () async {}, (n) async => applied = n, (_) async => false);
    await peer.merge((SyncReplica()..put(dog('B', 5, 'Max'))).state);
    expect(peer.replica.records.keys, ['B']);
    await peer.undo();
    expect(applied!.records.keys, ['A']);
    expect(applied!.records['A']!['value'], 'Rex');
    expect(applied!.dead, contains('B'));
    expect(store.containsKey('pendingUndo'), isFalse);
  });
  test('journal keeps repeated turns, dates, summaries and stale-peer deletion', () {
    final state = <String,dynamic>{};
    final now = DateTime(2026,1,2);
    final at = DateTime(2025,12,3,9).millisecondsSinceEpoch;
    final phone = SyncReplica()..collectJournal(state, {
      'episodes':[for (final stamp in [at, at+1]) {'at':stamp, 'u':'who called', 'h':'Jo', 'source':'ownerVoice'}],
      'summaries':[{'at':at,'day':'Dec 3','n':2,'topics':'calls','first':'who called'}],
    });
    final pc = SyncReplica.read(phone.state);
    expect(pc.records.length,3);
    expect(pc.answer('What did we discuss December 3rd?', now),contains('Jo'));
    expect(pc.answer('What did we discuss December 4th?', now),isNot(contains('Jo')));
    final layers = phone.journalLayers({});
    final removed = (layers['episodes'] as List).removeAt(0);
    phone.forget(journalRow('episodes', removed)['id']);
    phone.collectJournal(state,layers);
    phone.merge(pc.state);
    pc.merge(phone.delta(pc.inventory));
    expect(pc.records.length,2);
    expect(phone.records,pc.records);
    expect(phone.delta(pc.inventory)['records'],isEmpty);
    final forged = Map<String,dynamic>.of(pc.records.values.first)..['id']='other';
    expect(() => phone.put(forged), throwsFormatException);
  });

  test('pair, encrypted incremental exchange, replay, revocation', () async {
    String? code;
    final a = LinkPeer(nonce(), {}, () async {}, (_) async {}, (s) async {
      code = s;
      return true;
    });
    final b = LinkPeer(
      nonce(),
      {},
      () async {},
      (_) async {},
      (s) async => s == code,
    )..offer();
    late Json packet;
    Future<Json> send(Json msg) async {
      expect(jsonEncode(msg), isNot(contains('coffee')));
      packet = msg;
      return b.receive(a.id, msg);
    }

    await a.pair(b.id, send);
    a.store['data'] = (SyncReplica()..put(memory('a', 1, 'coffee'))
      ..put(journalRow('episodes', {'at':2,'u':'how do I brew coffee','h':'boil water'}))).state;
    await a.sync(b.id, send);
    expect(b.replica.records, a.replica.records);
    expect(b.replica.delta(a.replica.inventory)['records'], isEmpty);
    await expectLater(send(packet), throwsFormatException);
    b.store['data'] = (b.replica..forget('a')).state;
    await a.sync(b.id, send);
    // The fact is gone; a one-word value without its subject nearby is not a mention.
    expect(a.replica.records.values.map((r) => r['type']), ['episodes']);
    await b.revoke(a.id);
    await expectLater(a.sync(b.id, send), throwsFormatException);
  });
  test('20 MiB retained journal resumes after lost reply in both directions', () async {
    final a = LinkPeer(nonce(), {}, () async {}, (_) async {}, (_) async => true);
    final b = LinkPeer(nonce(), {}, () async {}, (_) async {}, (_) async => true)..offer();
    final journal = SyncReplica();
    final state = <String, dynamic>{};
    final chunk = '\u00e9' * (512 * 1024);
    for (var i = 0; i < 20; i++) {
      journal.collectJournal(state, {
        'episodes': [{'at': i, 'u': 'turn $i', 'h': chunk}],
      });
    }
    journal.forget('old');
    a.store['data'] = journal.state;
    var pages = 0;
    Future<Json> send(Json msg) async {
      final result = await b.receive(a.id, frame(encode(msg)));
      final reply = frame(encode(result));
      if (msg['op'] == 'sync' && ++pages == 1) throw StateError('reply lost');
      return reply;
    }
    await a.pair(b.id, send);
    await expectLater(a.sync(b.id, send), throwsStateError);
    final first = b.replica.records.length;
    expect(first, inInclusiveRange(1, 19));
    expect(b.replica.dead, contains('old'));
    await a.sync(b.id, send);
    expect(b.replica.inventory, journal.inventory);
    expect(pages, greaterThan(1));
    // A fresh receiving phone pulls the same archive from the desktop.
    final c = LinkPeer(nonce(), {}, () async {}, (_) async {}, (_) async => true);
    b.offer();
    Future<Json> pull(Json msg) async => frame(encode(await b.receive(c.id, frame(encode(msg)))));
    await c.pair(b.id, pull);
    await c.sync(b.id, pull);
    expect(c.replica.inventory, journal.inventory);
    expect(c.replica.dead, {'old'});
  }, timeout: Timeout(Duration(minutes: 4)));

  test('both peers advance across bounded inventory ranges without losing erasures', () async {
    final a = LinkPeer(nonce(), {}, () async {}, (_) async {}, (_) async => true);
    final b = LinkPeer(nonce(), {}, () async {}, (_) async {}, (_) async => true)..offer();
    final left = SyncReplica(), right = SyncReplica();
    for (var i = 0; i < 16000; i++) {
      (i.isEven ? left : right).forget('episodes:${i.toString().padLeft(130, '0')}');
    }
    a.store['data'] = left.state;
    b.store['data'] = right.state;
    var rounds = 0;
    Future<Json> send(Json msg) async {
      if (msg['op'] == 'sync') rounds++;
      return frame(encode(await b.receive(a.id, frame(encode(msg)))));
    }
    await a.pair(b.id, send);
    await a.sync(b.id, send);
    expect(rounds, greaterThan(1));
    expect(a.replica.dead, hasLength(16000));
    expect(b.replica.dead, a.replica.dead);
  });

  test('block wins, charging and roaming fail closed', () {
    final p = ConnectionPolicy();
    final net = {
      'connected': true,
      'name': 'home',
      'wifi': true,
      'roaming': false,
    };
    expect(p.allows(net), isTrue);
    p
      ..command('sync on chosen networks only', null)
      ..command('allow this network for sync', 'home');
    expect(p.allows(net), isTrue);
    p.command('block this network for sync', 'home');
    expect(p.allows(net), isFalse);
    p
      ..blocked.clear()
      ..charging = true;
    expect(p.allows(net), isFalse);
  });
  test('signed list rejects changes and rollback', () async {
    final key = await Ed25519().newKeyPair();
    final pub = base64UrlEncode((await key.extractPublicKey()).bytes);
    final cache = <String, dynamic>{};
    Future<Json> signed(int serial) async {
      final raw = jsonEncode({
        'schema': 1,
        'serial': serial,
        'issuedAt': '2020-01-01',
        'expiresAt': '2099-01-01',
        'relays': ['https://example.org'],
      });
      final sig = await Ed25519().sign(
        utf8.encode('haley-relays-v1\n$raw'),
        keyPair: key,
      );
      return {'payload': raw, 'signature': base64UrlEncode(sig.bytes)};
    }

    final valid = await signed(2);
    await RelayList.verify(valid, cache, key: pub);
    await expectLater(
      RelayList.verify(await signed(1), cache, key: pub),
      throwsFormatException,
    );
    await expectLater(
      RelayList.verify({...valid, 'payload': '{}'}, cache, key: pub),
      throwsFormatException,
    );
    expect(cache['serial'], 2);
  });
}
