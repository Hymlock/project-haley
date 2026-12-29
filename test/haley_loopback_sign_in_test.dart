// Sign-in that comes back to a page on the phone itself: the code is taken only with the right
// state, traded with the PKCE verifier, and the service's errors are said in plain words.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_appauth/flutter_appauth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:private_agent/services/haley_accounts.dart';

void main() {
  final request = AuthorizationTokenRequest(
    'client-1',
    'unused://auth',
    serviceConfiguration: const AuthorizationServiceConfiguration(
        authorizationEndpoint: 'https://login.example/authorize', tokenEndpoint: 'https://login.example/token'),
    scopes: const ['openid', 'offline_access'],
    promptValues: const ['select_account'],
  );

  Future<String> get(String url) async {
    final c = HttpClient();
    final r = await (await c.getUrl(Uri.parse(url))).close();
    final body = await utf8.decodeStream(r);
    c.close();
    return body;
  }

  test('the code comes back to the phone, a wrong state is refused, and the tokens are traded with PKCE', () async {
    late Uri page;
    Map<String, String>? form;
    final flow = LoopbackSignIn(
      open: (p) async {
        page = p;
        final back = p.queryParameters['redirect_uri']!;
        expect(back, matches(RegExp(r'^http://localhost:\d+$')));
        () async {
          // Someone else's reply first: not taken.
          await get('$back/?code=stolen&state=wrong');
          expect(await get('$back/?code=abc&state=${p.queryParameters['state']}'), contains('Almost done.'));
        }();
        return true;
      },
      post: (url, f) async {
        form = f;
        return http.Response(jsonEncode({'access_token': 'at', 'refresh_token': 'rt', 'id_token': 'id', 'expires_in': 3600, 'scope': 'openid'}), 200);
      },
    );
    final r = await flow.run(request);
    expect(r.refreshToken, 'rt');
    expect(r.accessToken, 'at');
    expect(form!['code'], 'abc');
    expect(form!['redirect_uri'], page.queryParameters['redirect_uri']);
    expect(page.queryParameters['prompt'], 'select_account');
    expect(page.queryParameters['code_challenge'],
        base64UrlEncode(sha256.convert(ascii.encode(form!['code_verifier']!)).bytes).replaceAll('=', ''));
  });

  test('a refusal is said in plain words', () async {
    final flow = LoopbackSignIn(open: (p) async {
      get('${p.queryParameters['redirect_uri']}/?error=access_denied&state=${p.queryParameters['state']}');
      return true;
    });
    expect(() => flow.run(request), throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'it was declined on the sign-in page')));
  });

  test('nobody finishing is a plain timeout', () async {
    final flow = LoopbackSignIn(open: (p) async => true, wait: const Duration(milliseconds: 200));
    expect(() => flow.run(request), throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'it took too long')));
  });
}
