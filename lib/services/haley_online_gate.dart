import 'dart:async';
import 'dart:io';

import 'haley_lookups.dart';
import 'settings_service.dart';
import 'smart_home_service.dart';

/// Haley is offline first. The app may hold the internet permission, but no Dart network
/// connection opens until the owner turns on "Online features" in Permissions. This covers
/// every HttpClient, package:http client and WebSocket in the app, including old Jarvis
/// services, so a forgotten feature can't go online on its own.
class HaleyOnlineGate extends HttpOverrides {
  static const blockedMessage = 'Haley online features are off. Turn them on in Permissions.';

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.connectionFactory = (Uri uri, String? proxyHost, int? proxyPort) {
      // The owner's own Home Assistant on the home network is not online (smart home
      // settings say a local hub works offline): only that one host, only when local.
      if (!SettingsService.instance.onlineAllowed && !homeHub(uri.host)) {
        return Future<ConnectionTask<Socket>>.error(const SocketException(blockedMessage));
      }
      if (HaleyLookups.refuses(uri.host) case final why?) {
        return Future<ConnectionTask<Socket>>.error(SocketException(why));
      }
      final host = proxyHost ?? uri.host;
      final port = proxyPort ?? (uri.hasPort ? uri.port : (uri.scheme == 'https' || uri.scheme == 'wss' ? 443 : 80));
      if (proxyHost == null && (uri.scheme == 'https' || uri.scheme == 'wss')) {
        return SecureSocket.startConnect(host, port, context: context)
            .then((task) => task as ConnectionTask<Socket>);
      }
      return Socket.startConnect(host, port);
    };
    return client;
  }

  /// True for the configured Home Assistant host when it is a home-network address.
  static bool homeHub(String host) {
    final s = SettingsService.instance;
    if (!s.smartHomeEnabled) return false;
    final url = s.homeAssistantUrl.trim();
    if (url.isEmpty || !SmartHomeService.isLocalAddress(url)) return false;
    final hub = Uri.tryParse(url.contains('://') ? url : 'http://$url')?.host.toLowerCase() ?? '';
    return hub.isNotEmpty && hub == host.toLowerCase();
  }
}
