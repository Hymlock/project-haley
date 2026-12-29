import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'link_wire.dart';

enum NetworkMode { chosen, wifi, any }

class ConnectionPolicy {
  NetworkMode mode = NetworkMode.any;
  bool mobile = true, roaming = false, charging = false;
  final chosen = <String>{}, blocked = <String>{};
  ConnectionPolicy();
  ConnectionPolicy.read(Json json) {
    mode = NetworkMode.values.byName(json['mode']);
    mobile = json['mobile'];
    roaming = json['roaming'];
    charging = json['charging'];
    chosen.addAll((json['chosen'] as List).cast<String>());
    blocked.addAll((json['blocked'] as List).cast<String>());
  }
  Json get state => {
    'mode': mode.name,
    'mobile': mobile,
    'roaming': roaming,
    'charging': charging,
    'chosen': chosen.toList(),
    'blocked': blocked.toList(),
  };
  bool allows(Json network) {
    final name = network['name'];
    if (network['connected'] != true ||
        blocked.contains(name) ||
        blocked.isNotEmpty && (name == null || name == ''))
      return false;
    if (charging && network['charging'] != true) return false;
    if (!mobile && network['mobile'] != false ||
        !roaming && network['roaming'] != false)
      return false;
    return switch (mode) {
      NetworkMode.any => true,
      NetworkMode.wifi => network['wifi'] == true,
      NetworkMode.chosen => chosen.contains(name),
    };
  }

  String? command(String words, String? current) {
    final t = words.toLowerCase().replaceAll('wi-fi', 'wifi').trim();
    if (!t.contains('sync')) return null;
    if (t == 'sync on any connection') {
      mode = NetworkMode.any;
    } else if (t == 'sync on any wifi') {
      mode = NetworkMode.wifi;
    } else if (t == 'sync on chosen networks only') {
      mode = NetworkMode.chosen;
    } else if ({
      'block this network for sync',
      'allow this network for sync',
      'unblock this network for sync',
    }.contains(t)) {
      if (current == null || current.isEmpty)
        return 'I cannot identify this network.';
      if (t.startsWith('block')) {
        blocked.add(current);
      } else if (t.startsWith('unblock')) {
        blocked.remove(current);
      } else {
        chosen.add(current);
      }
      if (blocked.contains(current)) return 'This network is blocked for sync.';
    } else {
      final match = RegExp(
        r'^turn (on|off) (mobile data|roaming|charging only) for sync$',
      ).firstMatch(t);
      if (match == null) return null;
      final on = match[1] == 'on';
      switch (match[2]) {
        case 'mobile data':
          mobile = on;
        case 'roaming':
          roaming = on;
        case 'charging only':
          charging = on;
      }
    }
    return 'Updated sync settings.';
  }
}

class RelayList {
  static const pinned = String.fromEnvironment('HALEY_RELAY_ED25519');
  static final location = Uri.https('hymlock.github.io', '/relays.json');
  static Future<List<String>> verify(
    Json envelope,
    Json cache, {
    String key = pinned,
  }) async {
    final raw = envelope['payload'] as String;
    require(raw.length <= 65536 && key.isNotEmpty);
    final pub = SimplePublicKey(bytes(key), type: KeyPairType.ed25519);
    require(
      await Ed25519().verify(
        utf8.encode('haley-relays-v1\n$raw'),
        signature: Signature(
          base64Url.decode(envelope['signature']),
          publicKey: pub,
        ),
      ),
    );
    final p = jsonDecode(raw) as Json;
    final serial = p['serial'] as int;
    require(p['schema'] == 1 && serial > 0 && serial >= (cache['serial'] ?? 0));
    if (serial == cache['serial']) require(raw == cache['payload']);
    final now = DateTime.now().toUtc();
    require(
      !DateTime.parse(p['issuedAt']).isAfter(now) &&
          DateTime.parse(p['expiresAt']).isAfter(now),
    );
    final urls = (p['relays'] as List).cast<String>().toList();
    require(
      urls.length <= 16 &&
          urls.every((s) {
            final u = Uri.parse(s);
            return u.scheme == 'https' &&
                u.host.isNotEmpty &&
                u.userInfo.isEmpty &&
                !u.hasQuery &&
                !u.hasFragment;
          }),
    );
    cache
      ..clear()
      ..addAll({
        'serial': serial,
        'payload': raw,
        'signature': envelope['signature'],
      });
    return urls;
  }
}
