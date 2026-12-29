import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_public_net.dart';

void main() {
  test('only addresses of the public internet count as public', () {
    for (final a in ['8.8.8.8', '142.250.72.14', '172.32.0.1', '100.63.0.1', '2607:f8b0:4005:80a::200e']) {
      expect(HaleyPublicNet.isPublic(InternetAddress(a)), isTrue, reason: a);
    }
    for (final a in ['127.0.0.1', '10.0.0.2', '192.168.1.1', '172.16.0.1', '172.31.255.1', '169.254.169.254', '100.64.0.1', '0.0.0.0', '198.18.0.1',
      '224.0.0.1', '255.255.255.255', '::1', '::', 'fe80::1', 'fc00::1', 'fd12::1', '::ffff:192.168.1.1', '64:ff9b::c0a8:101', '2002:c0a8:101::1', '2001:db8::1', '2001::1', 'ff02::1']) {
      expect(HaleyPublicNet.isPublic(InternetAddress(a)), isFalse, reason: a);
    }
  });

  test('a public name that points into the home network is never connected to', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    var reached = 0;
    server.listen((s) { reached++; s.destroy(); });
    addTearDown(server.close);
    final client = HaleyPublicNet.client(lookup: (_) async => [InternetAddress.loopbackIPv4]);
    addTearDown(client.close);
    await expectLater(client.get(Uri.parse('https://public.example.com:${server.port}/')), throwsA(anything));
    await expectLater(client.get(Uri.parse('http://public.example.com:${server.port}/')), throwsA(anything));
    expect(reached, 0);
  });
}
