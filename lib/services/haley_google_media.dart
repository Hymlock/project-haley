// Google Drive and YouTube in the owner's connected Google account (plan "Google Drive when
// Online is on", "YouTube when Online is on"), through the googleapis clients with the account's
// own sign-in. Drive: search by name or words, download into Haley's library (Documents/Haley/
// Drive), upload a library file after a yes. YouTube: the owner's playlists and subscriptions,
// played in the YouTube app. All requests go through package:http, so HaleyOnlineGate applies.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:googleapis/drive/v3.dart' as drive;
import 'package:googleapis/youtube/v3.dart' as yt;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'haley_filing.dart';
import 'haley_library.dart' show LibraryKind;
import 'haley_storage.dart';
import 'haley_accounts.dart';

typedef DriveHit = ({String id, String name, String type, DateTime? modified});
typedef YouTubeList = ({String id, String title});

/// Adds the account's access token to every request.
class _Bearer extends http.BaseClient {
  _Bearer(this._token, this._inner, this._usable);
  final String _token;
  final http.Client _inner;

  /// Asked before every request: a switch or a disconnect stops the rest at once.
  final Future<bool> Function() _usable;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (!await _usable()) throw http.ClientException('the account is off', request.url);
    request.headers['Authorization'] = 'Bearer $_token';
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

class HaleyGoogleMedia {
  HaleyGoogleMedia({HaleyAccounts? accounts, http.Client Function()? web, Future<Directory> Function()? library})
      : _accounts = accounts ?? HaleyAccounts.instance,
        _web = web ?? http.Client.new,
        _library = library ?? _driveFolder;

  static final HaleyGoogleMedia instance = HaleyGoogleMedia();
  final HaleyAccounts _accounts;
  final http.Client Function() _web;
  final Future<Directory> Function() _library;

  /// Documents in the owner's folder when the phone lets Haley write there, else Haley's own folder.
  static Future<Directory> _driveFolder() async {
    final lib = haleyLibraryVoice.lib;
    try {
      final d = Directory('${lib.storageRoot.path}/${await lib.placeFor(LibraryKind.documents, '')}');
      final probe = File('${d.path}/.haley');
      await probe.writeAsString('');
      await probe.delete();
      return d;
    } on FileSystemException {
      final own = Directory('${(await getApplicationDocumentsDirectory()).path}/Drive');
      await own.create(recursive: true);
      return own;
    }
  }

  /// The signed-in Google client, or why there is none.
  Future<({http.Client? client, String? error, ConnectedAccount? account})> _client({ConnectedAccount? expected}) async {
    final why = await _accounts.blocked();
    if (why != null) return (client: null, error: why, account: null);
    final google = await _accounts.able('drive');
    if (google.isEmpty) return (client: null, error: 'No Google account is connected. Connect one in Permissions.', account: null);
    if (expected != null && (expected.secretName != google.first.secretName || expected.at != google.first.at)) {
      return (client: null, error: 'The account changed. Ask again.', account: null);
    }
    final token = await _accounts.accessToken(google.first);
    if (token == null) {
      return (client: null, error: await _accounts.whyNoToken(google.first), account: null);
    }
    return (client: _Bearer(token, _web(), () => _accounts.usable(google.first)), error: null, account: google.first);
  }

  /// Drive files whose name or text has [words], newest first.
  Future<({List<DriveHit> hits, String? error})> search(String words, {int limit = 5}) async {
    final c = await _client();
    if (c.client == null) return (hits: const <DriveHit>[], error: c.error);
    try {
      final q = words.replaceAll("'", r"\'");
      final r = await drive.DriveApi(c.client!).files.list(
            q: "(name contains '$q' or fullText contains '$q') and trashed = false",
            pageSize: limit,
            orderBy: 'modifiedTime desc',
            $fields: 'files(id,name,mimeType,modifiedTime)',
          );
      return (
        hits: [
          for (final f in r.files ?? const <drive.File>[])
            if (f.id != null) (id: f.id!, name: f.name ?? 'Untitled', type: f.mimeType ?? '', modified: f.modifiedTime),
        ],
        error: null,
      );
    } on Object {
      return (hits: const <DriveHit>[], error: 'Google Drive did not answer just now.');
    } finally {
      c.client!.close();
    }
  }

  /// Saves one Drive file into Haley's library. Google Docs, Sheets and Slides come as PDF.
  /// Returns the saved path, or why not.
  Future<({String? path, String? error})> download(DriveHit hit) async {
    final c = await _client();
    if (c.client == null) return (path: null, error: c.error);
    try {
      final api = drive.DriveApi(c.client!);
      final native = hit.type.startsWith('application/vnd.google-apps.');
      final media = native
          ? await api.files.export(hit.id, 'application/pdf', downloadOptions: drive.DownloadOptions.fullMedia)
          : await api.files.get(hit.id, downloadOptions: drive.DownloadOptions.fullMedia) as drive.Media;
      if (media == null) return (path: null, error: 'Drive would not hand over ${hit.name}.');
      final name = _safe(native && !hit.name.toLowerCase().endsWith('.pdf') ? '${hit.name}.pdf' : hit.name);
      final out = File('${(await _library()).path}/$name');
      final sink = out.openWrite();
      await media.stream.pipe(sink);
      if (HaleyFiling.serving) await haleyLibraryVoice.lib.record(out, LibraryKind.documents, source: 'Google Drive').then((_) {}, onError: (Object _) {});
      return (path: out.path, error: null);
    } on Object {
      return (path: null, error: 'I could not download ${hit.name} from Drive just now.');
    } finally {
      c.client!.close();
    }
  }

  /// The words in one Drive file, read into memory only: Google Docs, Sheets and Slides, and text
  /// files. Nothing is saved on the phone.
  Future<({String? text, String? error})> read(DriveHit hit, {int chars = 24000}) async {
    const google = 'application/vnd.google-apps.';
    final as = switch (hit.type) {
      '${google}document' || '${google}presentation' => 'text/plain',
      '${google}spreadsheet' => 'text/csv',
      _ => null,
    };
    final plain = hit.type.startsWith('text/') ||
        const {'application/json', 'application/xml', 'application/csv', 'application/rtf'}.contains(hit.type);
    if (as == null && !plain) {
      return (text: null, error: 'I can read Google Docs, Sheets, Slides and text files there, and ${hit.name} is another kind. I can download it for you instead.');
    }
    final c = await _client();
    if (c.client == null) return (text: null, error: c.error);
    try {
      final api = drive.DriveApi(c.client!);
      final media = as != null
          ? await api.files.export(hit.id, as, downloadOptions: drive.DownloadOptions.fullMedia)
          : await api.files.get(hit.id, downloadOptions: drive.DownloadOptions.fullMedia) as drive.Media;
      if (media == null) return (text: null, error: 'Drive would not hand over ${hit.name}.');
      final bytes = <int>[];
      await for (final part in media.stream) {
        bytes.addAll(part);
        if (bytes.length > chars * 4) break; // enough for the request
      }
      final text = utf8.decode(bytes, allowMalformed: true).replaceAll('\uFEFF', '').trim();
      if (text.isEmpty) return (text: null, error: '${hit.name} has no text in it.');
      return (text: text.length > chars ? text.substring(0, chars) : text, error: null);
    } on Object {
      return (text: null, error: 'I could not read ${hit.name} from Drive just now.');
    } finally {
      c.client!.close();
    }
  }

  static String _safe(String name) => name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');

  /// Uploads one file to the top of the owner's Drive. Only after the owner's yes.
  /// Null when it is there, otherwise why not.
  Future<String?> upload(File file, {ConnectedAccount? expected}) async {
    final c = await _client(expected: expected);
    if (c.client == null) return c.error;
    try {
      final length = await file.length();
      await drive.DriveApi(c.client!).files.create(
            drive.File()..name = file.uri.pathSegments.last,
            uploadMedia: drive.Media(file.openRead(), length),
            $fields: 'id',
          );
      return null;
    } on Object {
      return 'Drive did not take ${file.uri.pathSegments.last}, so it was not uploaded.';
    } finally {
      c.client!.close();
    }
  }

  /// The owner's own YouTube playlists or subscriptions.
  Future<({List<YouTubeList> items, String? error})> youtube({required bool subscriptions, int limit = 25}) async {
    final c = await _client();
    if (c.client == null) return (items: const <YouTubeList>[], error: c.error);
    try {
      final api = yt.YouTubeApi(c.client!);
      if (subscriptions) {
        final r = await api.subscriptions.list(['snippet'], mine: true, maxResults: limit);
        return (
          items: [
            for (final s in r.items ?? const <yt.Subscription>[])
              if (s.snippet?.resourceId?.channelId != null)
                (id: s.snippet!.resourceId!.channelId!, title: s.snippet?.title ?? 'A channel'),
          ],
          error: null,
        );
      }
      final r = await api.playlists.list(['snippet'], mine: true, maxResults: limit);
      return (
        items: [
          for (final p in r.items ?? const <yt.Playlist>[])
            if (p.id != null) (id: p.id!, title: p.snippet?.title ?? 'A playlist'),
        ],
        error: null,
      );
    } on Object {
      return (items: const <YouTubeList>[], error: 'YouTube did not answer just now.');
    } finally {
      c.client!.close();
    }
  }

  static Uri playlistLink(String id) => Uri.parse('https://www.youtube.com/playlist?list=$id');
  static Uri channelLink(String id) => Uri.parse('https://www.youtube.com/channel/$id');
}
