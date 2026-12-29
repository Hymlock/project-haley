import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// Web requests that can only reach the public internet. The name is looked up here, the address is
/// checked, and the connection goes to that very address, for every hop: a public-looking name that
/// points into the home network, or changes between the check and the connection, gets nothing.
abstract final class HaleyPublicNet {
  static http.Client client({Future<List<InternetAddress>> Function(String host)? lookup}) =>
      IOClient(HttpClient()
        ..findProxy = ((_) => 'DIRECT')
        ..connectionTimeout = const Duration(seconds: 5)
        ..connectionFactory = (url, _, _) async {
          if (url.scheme != 'https') throw const SocketException('Only https is opened here.');
          final to = (await (lookup ?? InternetAddress.lookup)(url.host)).where(isPublic).firstOrNull;
          if (to == null) throw const SocketException('That site is not on the public internet.');
          final plain = await Socket.startConnect(to, url.port);
          // The certificate is still checked against the name that was asked for.
          return ConnectionTask.fromSocket(plain.socket.then((s) => SecureSocket.secure(s, host: url.host)), plain.cancel);
        });

  /// An address anyone on the internet could reach: no home, phone, carrier, test or reserved one.
  static bool isPublic(InternetAddress at) {
    final b = at.rawAddress;
    if (at.type == InternetAddressType.IPv4) {
      final a = b[0], c = b[1];
      return !(a == 0 || a == 10 || a == 127 || a >= 224 ||
          a == 100 && c >= 64 && c < 128 ||
          a == 169 && c == 254 ||
          a == 172 && c >= 16 && c < 32 ||
          a == 192 && (c == 168 || c == 0 && b[2] <= 2 || c == 88 && b[2] == 99) ||
          a == 198 && (c == 18 || c == 19 || c == 51 && b[2] == 100) ||
          a == 203 && c == 0 && b[2] == 113);
    }
    if (at.type != InternetAddressType.IPv6 || b[0] & 0xe0 != 0x20) return false; // only 2000::/3
    if (b[0] == 0x20 && b[1] == 0x02) return false; // 6to4 carries another address inside
    if (b[0] == 0x3f && b[1] == 0xff) return false; // documentation
    return !(b[0] == 0x20 && b[1] == 0x01 && (b[2] < 2 || b[2] == 0x0d && b[3] == 0xb8)); // tunnels, documentation
  }
}
