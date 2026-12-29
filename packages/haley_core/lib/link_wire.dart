import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart' as hash;
import 'package:cryptography/cryptography.dart';

typedef Json = Map<String, dynamic>;
typedef Exchange = Future<Json> Function(Json);
const maxFrame = 8388608;
List<int> randomBytes(int count) {
  final r = Random.secure();
  return List.generate(count, (_) => r.nextInt(256));
}

String nonce() => base64UrlEncode(randomBytes(32));
List<int> encode(Object value) => utf8.encode(jsonEncode(value));
void require(bool valid, [String reason = 'Invalid sync message']) {
  if (!valid) throw FormatException(reason);
}

Json frame(List<int> bytes) {
  require(bytes.length <= maxFrame);
  final data = jsonDecode(utf8.decode(bytes)) as Json;
  require(data['v'] == 1, 'Unsupported sync version');
  return data;
}

List<int> bytes(String text) {
  final result = base64Url.decode(text);
  require(result.length == 32 && base64UrlEncode(result) == text);
  return result;
}

Future<SecretKey> derive(SecretKey key, List<int> salt, Object context) => Hkdf(
  hmac: Hmac.sha256(),
  outputLength: 32,
).deriveKey(secretKey: key, nonce: salt, info: encode(['haley/1', context]));

class Ephemeral {
  final SimpleKeyPair pair;
  final String public;
  Ephemeral._(this.pair, this.public);
  static Future<Ephemeral> create() async {
    final pair = await X25519().newKeyPair();
    return Ephemeral._(
      pair,
      base64UrlEncode((await pair.extractPublicKey()).bytes),
    );
  }

  Future<SecretKey> shared(String remote) async {
    final secret = await X25519().sharedSecretKey(
      keyPair: pair,
      remotePublicKey: SimplePublicKey(bytes(remote), type: KeyPairType.x25519),
    );
    require((await secret.extractBytes()).any((b) => b != 0));
    return secret;
  }
}

class Pairing {
  final String phone, pc;
  final Ephemeral local;
  final String salt = nonce();
  final DateTime deadline = DateTime.now().add(const Duration(minutes: 2));
  bool _opened = false, _confirmed = false;
  late final SecretKey _key;
  late final List<int> _transcript;
  Pairing(this.phone, this.pc, this.local) {
    bytes(phone);
    bytes(pc);
    require(phone != pc);
  }
  String get commitment => hash.sha256
      .convert(encode(['commit', phone, pc, local.public, salt]))
      .toString();
  Json get reveal => {'e': local.public, 'r': salt};
  Future<String> compare(
    Json other, {
    required bool onPhone,
    String? commitment,
  }) async {
    require(!_opened && DateTime.now().isBefore(deadline));
    _opened = true;
    final e = other['e'] as String, r = other['r'] as String;
    bytes(r);
    if (!onPhone)
      require(
        commitment ==
            hash.sha256.convert(encode(['commit', phone, pc, e, r])).toString(),
      );
    final ordered = onPhone
        ? [local.public, salt, e, r]
        : [e, r, local.public, salt];
    _transcript = encode(['haley-pair-v1', phone, pc, ...ordered]);
    _key = await derive(
      await local.shared(e),
      hash.sha256.convert(_transcript).bytes,
      'pair',
    );
    final digits = hash.sha256
        .convert(_transcript)
        .bytes
        .take(8)
        .fold<int>(0, (n, b) => (n * 256 + b) % 1000000);
    return digits.toString().padLeft(6, '0');
  }

  Future<String> confirm(String role) async {
    require(!_confirmed && DateTime.now().isBefore(deadline));
    _confirmed = true;
    return base64UrlEncode(
      (await Hmac.sha256().calculateMac([
        ..._transcript,
        ...utf8.encode(role),
      ], secretKey: _key)).bytes,
    );
  }

  Future<String> finish(String role, String proof) async {
    require(_confirmed && DateTime.now().isBefore(deadline));
    _confirmed = false;
    final expected = await Hmac.sha256().calculateMac([
      ..._transcript,
      ...utf8.encode(role),
    ], secretKey: _key);
    require(expected == Mac(bytes(proof)), 'Pairing confirmation failed');
    return base64UrlEncode(await _key.extractBytes());
  }
}

class Session {
  final SecretKey key;
  final List<int> context;
  final DateTime expires = DateTime.now().add(const Duration(seconds: 30));
  final _used = <String>{};
  Session._(this.key, this.context);
  static Future<Session> create(
    Ephemeral local,
    String other,
    String link,
    String phone,
    String pc,
    String sid, {
    required bool onPhone,
  }) async {
    bytes(sid);
    final info = [
      'sync',
      phone,
      pc,
      sid,
      ...(onPhone ? [local.public, other] : [other, local.public]),
    ];
    return Session._(
      await derive(await local.shared(other), bytes(link), info),
      encode(info),
    );
  }

  Future<SecretKey> _consume(String direction) async {
    require(
      DateTime.now().isBefore(expires) && _used.add(direction),
      'Expired or repeated message',
    );
    return derive(key, context, direction);
  }

  Future<String> seal(String direction, Json data) async {
    final plain = encode(data);
    require(plain.length < 6000000);
    final box = await Chacha20.poly1305Aead().encrypt(
      plain,
      secretKey: await _consume(direction),
      aad: context,
    );
    return base64UrlEncode(box.concatenation());
  }

  Future<Json> open(String direction, String cipher) async {
    require(cipher.length <= maxFrame);
    final box = SecretBox.fromConcatenation(
      base64Url.decode(cipher),
      nonceLength: 12,
      macLength: 16,
    );
    return frame(
      await Chacha20.poly1305Aead().decrypt(
        box,
        secretKey: await _consume(direction),
        aad: context,
      ),
    );
  }
}

class RateLimit {
  final int limit;
  final Duration window;
  final _times = <DateTime>[];
  RateLimit(this.limit, this.window);
  bool allow(DateTime now) {
    _times.removeWhere((t) => now.difference(t) >= window);
    if (_times.length >= limit) return false;
    _times.add(now);
    return true;
  }
}
