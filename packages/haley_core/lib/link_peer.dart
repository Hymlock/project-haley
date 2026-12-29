import 'link_wire.dart';
import 'link_merge.dart';
import 'memory_ops.dart';

typedef Approval = Future<bool> Function(String code);
typedef Apply = Future<void> Function(SyncReplica next);

// The encrypted inventory covers a sorted interval. Keep its cursor off
// the wire outside the box. Only a previous session ID is echoed in hello.
typedef _Range = ({Json known, String? end});

_Range _range(SyncReplica replica, String? after) {
  final all = replica.inventory;
  final keys =
      all.keys.where((k) => after == null || k.compareTo(after) > 0).toList()
        ..sort();
  final known = <String, dynamic>{};
  var bytes = 2;
  for (final k in keys) {
    bytes += encode({k: all[k]}).length;
    if (bytes > 1000000) return (known: known, end: known.keys.last);
    known[k] = all[k];
  }
  return (known: known, end: null);
}

String? _earlier(String? a, String? b) =>
    a == null || b != null && b.compareTo(a) < 0 ? b : a;

// Reserve room for the inventory, JSON wrapper and encryption expansion.
// A phone episode is at most 2 MiB. Never split an individual record.
Json _page(SyncReplica replica, Json known, String? after, String? end) {
  final source = replica.delta(known);
  final page = <String, dynamic>{
    'v': 1,
    'dead': [],
    'forgotten': [],
    'erased': [],
    'records': [],
  };
  var left = 4900000;
  for (final kind in const ['dead', 'forgotten', 'erased', 'records']) {
    for (final item in source[kind] as List) {
      final String key = kind == 'records' ? item['id'] : '${kind[0]}:$item';
      if (after != null && key.compareTo(after) <= 0 ||
          end != null && key.compareTo(end) > 0)
        continue;
      final size = encode(item).length + 1;
      require(size <= 4900000, 'One sync record exceeds the page budget');
      if (size > left) return page..['more'] = true;
      (page[kind] as List).add(item);
      left -= size;
    }
  }
  return page;
}

class LinkPeer {
  LinkPeer(this.id, this.store, this.save, this.apply, this.approve);
  final String id;
  final Json store;
  final Future<void> Function() save;
  final Apply apply;
  final Approval approve;
  final limit = RateLimit(30, const Duration(minutes: 1));
  final attempts = RateLimit(3, const Duration(minutes: 5));
  final pending = <String, ({Pairing pair, String commitment})>{};
  final sessions = <String, ({String peer, Session session})>{};
  final _continuations = <String, ({String sid, String? after})>{};
  DateTime? until;
  Json get links => store.putIfAbsent('links', () => <String, dynamic>{});
  Json get revoked => store.putIfAbsent('revoked', () => <String, dynamic>{});
  SyncReplica get replica =>
      SyncReplica.read(store['data'] ?? SyncReplica().state);
  void offer() {
    pending.clear();
    until = DateTime.now().add(const Duration(minutes: 5));
  }

  Future<void> revoke(String remote) async {
    revoked[remote] = true;
    links.remove(remote);
    pending.remove(remote);
    _continuations.remove(remote);
    sessions.removeWhere((_, s) => s.peer == remote);
    await save();
  }

  Future<void> merge(Json delta) async {
    final next = replica;
    next.merge(delta);
    store.putIfAbsent('undo', () => replica.state);
    store['pending'] = next.state;
    // The whole envelope is stored, so every retry presents the identical op.
    store['pendingOp'] = MemoryOp(kind: MemoryOpKind.merge).toJson();
    await save();
    await recover();
  }

  Future<void> recover() async {
    if (store['pending'] == null) return;
    final next = SyncReplica.read(store['pending']);
    // Rebase on whatever this device saved meanwhile; merging is idempotent. An undo
    // must not rebase: that would merge current data back over the snapshot.
    final restoring = store['pendingUndo'] == true;
    if (!restoring) next.merge(replica.state);
    await apply(next);
    if (!restoring) next.merge(replica.state);
    store['data'] = next.state;
    store.remove('pending');
    store.remove('pendingUndo');
    // Finalized here; the memory store may now release the op's pinned receipt.
    final done = store.remove('pendingOp');
    if (done is Map)
      store['ackOps'] = [
        ...?(store['ackOps'] as List?)?.cast<String>(),
        done['id'] as String,
      ];
    await save();
  }

  Future<void> undo() async {
    final next = replica.undo(store['undo'] as Json);
    for (final peer in links.keys.toList()) {
      await revoke(peer);
    }
    store['pending'] = next.state;
    store['pendingOp'] = MemoryOp(kind: MemoryOpKind.undo).toJson();
    store['pendingUndo'] = true;
    store.remove('undo');
    await save();
    await recover();
  }

  Future<Json> receive(String remote, Json msg) async {
    final now = DateTime.now();
    require(
      limit.allow(now) &&
          msg['v'] == 1 &&
          !revoked.containsKey(remote) &&
          remote != id,
    );
    bytes(remote);
    switch (msg['op']) {
      case 'commit':
        require(
          until?.isAfter(now) == true &&
              !links.containsKey(remote) &&
              attempts.allow(now),
        );
        final pair = Pairing(remote, id, await Ephemeral.create());
        pending[remote] = (pair: pair, commitment: msg['commit']);
        return {'v': 1, ...pair.reveal};
      case 'reveal':
        final p = pending.remove(remote)!;
        final code = await p.pair.compare(
          msg,
          onPhone: false,
          commitment: p.commitment,
        );
        require(await approve(code).timeout(const Duration(seconds: 60)));
        require(
          !revoked.containsKey(remote) &&
              until?.isAfter(DateTime.now()) == true &&
              !links.containsKey(remote),
        );
        final proof = await p.pair.confirm('pc');
        final link = await p.pair.finish('phone', msg['proof']);
        require(!revoked.containsKey(remote) && until != null);
        until = null;
        pending.clear();
        links[remote] = link;
        await save();
        return {'v': 1, 'proof': proof};
      case 'hello':
        final link = links[remote] as String;
        final local = await Ephemeral.create();
        final sid = nonce();
        sessions.removeWhere(
          (_, s) => s.peer == remote || s.session.expires.isBefore(now),
        );
        final session = await Session.create(
          local,
          msg['e'],
          link,
          remote,
          id,
          sid,
          onPhone: false,
        );
        final previous = _continuations.remove(remote);
        final resume = msg['resume'];
        require(resume == null || previous != null && previous.sid == resume);
        final after = resume == null ? null : previous!.after;
        final range = _range(replica, after);
        require(
          range.end == null || msg['pages'] == true,
          'Update both devices for paged sync',
        );
        _continuations[remote] = (sid: sid, after: after);
        sessions[sid] = (peer: remote, session: session);
        return {
          'v': 1,
          'sid': sid,
          'e': local.public,
          'box': await session.seal('inventory', {
            'v': 1,
            'known': range.known,
            'end': range.end,
            'after': after,
            'pages': true,
          }),
        };
      case 'sync':
        final s = sessions[msg['sid']];
        require(s != null && s.peer == remote && links.containsKey(remote));
        sessions.remove(msg['sid']);
        final request = await s!.session.open('upload', msg['box']);
        require(links.containsKey(remote) && !revoked.containsKey(remote));
        final cursor = _continuations[remote];
        require(cursor != null && cursor.sid == msg['sid']);
        final end = request['end'] as String?;
        await merge(request['delta']);
        require(links.containsKey(remote) && !revoked.containsKey(remote));
        final page = _page(replica, request['known'], cursor!.after, end);
        final repeat = request['delta']['more'] == true || page['more'] == true;
        final more = repeat || end != null;
        require(
          !more || request['pages'] == true,
          'Update both devices for paged sync',
        );
        if (more) {
          _continuations[remote] = (
            sid: cursor.sid,
            after: repeat ? cursor.after : end,
          );
        } else {
          _continuations.remove(remote);
        }
        return {
          'v': 1,
          'box': await s.session.seal('download', page..['more'] = more),
        };
      default:
        throw const FormatException('Unsupported operation');
    }
  }

  Future<void> pair(String remote, Exchange send) async {
    require(
      !revoked.containsKey(remote) &&
          !links.containsKey(remote) &&
          attempts.allow(DateTime.now()),
    );
    final p = Pairing(id, remote, await Ephemeral.create());
    final reply = await send({'v': 1, 'op': 'commit', 'commit': p.commitment});
    final code = await p.compare(reply, onPhone: true);
    require(await approve(code).timeout(const Duration(seconds: 60)));
    final result = await send({
      'v': 1,
      'op': 'reveal',
      ...p.reveal,
      'proof': await p.confirm('phone'),
    });
    final secret = await p.finish('pc', result['proof']);
    require(!revoked.containsKey(remote));
    links[remote] = secret;
    await save();
  }

  Future<void> sync(String remote, Exchange send) async {
    final secret = links[remote] as String;
    String? resume;
    final window = Stopwatch()..start();
    var rounds = 0;
    while (true) {
      // Two requests per round. Leave headroom for pairing and retries
      // under the receiver's unchanged 30 requests per minute limit.
      if (rounds == 12) {
        final rest = const Duration(seconds: 61) - window.elapsed;
        if (rest > Duration.zero) await Future<void>.delayed(rest);
        window.reset();
        rounds = 0;
      }
      require(links[remote] == secret);
      rounds++;
      final local = await Ephemeral.create();
      final reply = await send({
        'v': 1,
        'op': 'hello',
        'pages': true,
        'e': local.public,
        if (resume != null) 'resume': resume,
      });
      final s = await Session.create(
        local,
        reply['e'],
        secret,
        id,
        remote,
        reply['sid'],
        onPhone: true,
      );
      final inventory = await s.open('inventory', reply['box']);
      require(links[remote] == secret);
      final current = replica;
      final after = inventory['after'] as String?;
      final range = _range(current, after);
      final end = _earlier(range.end, inventory['end'] as String?);
      final upload = _page(current, inventory['known'], after, end);
      require(
        inventory['pages'] == true || end == null && upload['more'] != true,
        'Update both devices for paged sync',
      );
      final result = await send({
        'v': 1,
        'op': 'sync',
        'sid': reply['sid'],
        'box': await s.seal('upload', {
          'v': 1,
          'delta': upload,
          'known': range.known,
          'end': end,
          'pages': true,
        }),
      });
      final delta = await s.open('download', result['box']);
      require(links[remote] == secret);
      await merge(delta);
      if (delta['more'] != true) return;
      resume = reply['sid'];
    }
  }
}
