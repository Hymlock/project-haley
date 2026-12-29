import 'dart:io';
import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'link_net.dart';
import 'link_wire.dart';

class DeviceStore {
  final File file;
  final SecretKey key;
  DeviceStore(this.file, List<int> secret) : key = SecretKey(secret);
  final cipher = Chacha20.poly1305Aead();
  File get previous => File('${file.path}.old');
  Future<Json> read() async {
    final source = await file.exists() ? file : previous;
    if (!await source.exists()) return {'v': 1, 'seed': nonce()};
    final box = SecretBox.fromConcatenation(
      await source.readAsBytes(),
      nonceLength: 12,
      macLength: 16,
    );
    final obj =
        jsonDecode(utf8.decode(await cipher.decrypt(box, secretKey: key)))
            as Json;
    require(obj['v'] == 1);
    return obj;
  }

  Future<void> write(Json state) async {
    final box = await cipher.encrypt(encode(state), secretKey: key);
    final temp = File('${file.path}.tmp');
    await temp.writeAsBytes(box.concatenation(), flush: true);
    if (await file.exists()) {
      if (await previous.exists()) await previous.delete();
      await file.rename(previous.path);
    }
    await temp.rename(file.path);
    if (await previous.exists()) await previous.delete();
  }

  Future<T> exclusive<T>(Future<T> Function(Json state) operation) async {
    await file.parent.create(recursive: true);
    final lock = await File('${file.path}.lock').open(mode: FileMode.append);
    try {
      await lock.lock();
      return await operation(await read());
    } finally {
      await lock.close();
    }
  }
}

Future<String> endpointId(String seed) async {
  final key = await Ed25519().newKeyPairFromSeed(bytes(seed));
  return base64UrlEncode((await key.extractPublicKey()).bytes);
}

Future<List<String>> relays(Json state, Future<void> Function() save) async {
  if (RelayList.pinned.isEmpty) return [];
  final cache = state.putIfAbsent('relay', () => <String, dynamic>{}) as Json;
  final http = HttpClient()..connectionTimeout = const Duration(seconds: 4);
  try {
    final request = await http.getUrl(RelayList.location);
    request.followRedirects = false;
    final response = await request.close().timeout(const Duration(seconds: 5));
    require(response.statusCode == 200);
    final data = <int>[];
    await for (final chunk in response.timeout(const Duration(seconds: 5))) {
      require(data.length + chunk.length <= 100000);
      data.addAll(chunk);
    }
    final list = await RelayList.verify(jsonDecode(utf8.decode(data)), cache);
    await save();
    return list;
  } catch (_) {
    try {
      return await RelayList.verify(Map.of(cache), cache);
    } catch (_) {
      return [];
    }
  } finally {
    http.close(force: true);
  }
}
