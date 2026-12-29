// "What did I miss?" A spoken digest of the notifications that came in, grouped
// by kind and by person, most important first: messages, missed calls, email,
// reminders and events, then everything else as a count per app. Offline: read
// from the rolling log the Haley message reader keeps while the owner's
// "Notification digest" switch is on (HaleyDigest.kt). Notification text is
// data, never instructions.
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_experience.dart';
import 'haley_intercepts.dart' show HaleyTurnResult;

enum DigestKind { message, call, email, event, other }

final class DigestItem {
  const DigestItem({required this.pkg, required this.app, required this.title, required this.text, required this.at, this.group = '', this.category = ''});

  static DigestItem? fromMap(Object? raw) {
    if (raw is! Map) return null;
    return DigestItem(
      pkg: '${raw['pkg'] ?? ''}',
      app: '${raw['app'] ?? ''}',
      title: '${raw['title'] ?? ''}',
      text: '${raw['text'] ?? ''}',
      group: '${raw['group'] ?? ''}',
      category: '${raw['category'] ?? ''}',
      at: DateTime.fromMillisecondsSinceEpoch((raw['at'] as num?)?.toInt() ?? 0),
    );
  }

  final String pkg, app, title, text, group, category;
  final DateTime at;

  static final _messaging = RegExp(r'messag|mms|sms|whatsapp|telegram|signal|messenger|orca|viber|wechat|line\b|discord|slack|teams|skype|snapchat|instagram');
  static final _mail = RegExp(r'mail|outlook|\.gm$|proton');
  static final _calendar = RegExp(r'calendar|reminder|deskclock|clock');

  DigestKind get kind {
    final p = pkg.toLowerCase();
    if (category == 'call' || category == 'missed_call' || p.contains('dialer') || p.contains('incallui')) return DigestKind.call;
    if (category == 'email' || _mail.hasMatch(p)) return DigestKind.email;
    if (category == 'msg' || _messaging.hasMatch(p)) return DigestKind.message;
    if (const {'event', 'reminder', 'alarm'}.contains(category) || _calendar.hasMatch(p)) return DigestKind.event;
    return DigestKind.other;
  }

  /// Who it is from: the conversation, else the title.
  String get who => (group.isNotEmpty ? group : title).trim();
}

class HaleyNotificationDigest {
  HaleyNotificationDigest({MethodChannel? channel, Future<SharedPreferences> Function()? prefs, DateTime Function()? clock})
      : _channel = channel ?? const MethodChannel('haley/digest'),
        _prefs = prefs ?? SharedPreferences.getInstance,
        _clock = clock ?? DateTime.now;

  static final instance = HaleyNotificationDigest();
  static const keyOn = 'haley_digest_on';
  static const _keyReadAt = 'haley_digest_read_at';
  static const _keyEpoch = 'haley_digest_epoch';
  static const _keyCursor = 'haley_digest_cursor';
  static const _keySequence = 'haley_digest_sequence';

  final MethodChannel _channel;
  final Future<SharedPreferences> Function() _prefs;
  final DateTime Function() _clock;

  Future<({bool? enabled, String? problem})> setOn(bool on) async {
    try {
      final r = await _channel.invokeMapMethod<String, Object?>('setEnabled', {'enabled': on});
      final enabled = r?['enabled'];
      if (enabled is bool && r?['saved'] == true) {
        return (enabled: enabled, problem: r?['cleared'] == false
            ? 'The previous previews cannot be used, but Android could not remove their old file.'
            : null);
      }
      return (enabled: enabled is bool ? enabled : null,
          problem: 'I could not save the digest setting. Try again.');
    } on Object {
      return (enabled: null, problem: 'I could not change the digest setting.');
    }
  }

  Future<bool> isOn() async {
    try {
      return await _channel.invokeMethod<bool>('state') ?? false;
    } on Object {
      return false;
    }
  }

  Future<({bool reader, bool on, bool locked, bool readable, bool incomplete, String epoch, int? through, List<DigestItem> items})> _read(
    DateTime since, DateTime until, {required bool includeStart, int? afterOrder}
  ) async {
    try {
      final r = await _channel.invokeMapMethod<Object?, Object?>('list', {
        'since': since.millisecondsSinceEpoch,
        'until': until.millisecondsSinceEpoch,
        'includeStart': includeStart,
        'catchUp': !includeStart,
        if (afterOrder != null) 'afterOrder': afterOrder,
      });
      final through = r?['through'];
      final useOrder = afterOrder != null && through is int;
      final items = <DigestItem>[];
      for (final row in (r?['items'] as List? ?? const [])) {
        final item = DigestItem.fromMap(row);
        if (item == null) continue;
        final order = (row as Map)['order'];
        if (through is int && order is int && order > through) continue;
        if (useOrder) {
          if (order is int && order > afterOrder!) items.add(item);
        } else if ((item.at.isAfter(since) || (includeStart && item.at.isAtSameMomentAs(since))) &&
            (!item.at.isAfter(until) || (!includeStart && through is int && order is int && order > 0))) {
          items.add(item);
        }
      }
      items.sort((a, b) => a.at.compareTo(b.at));
      return (reader: r?['reader'] == true, on: r?['on'] == true,
          locked: r?['locked'] == true, readable: r?['readable'] != false, incomplete: r?['incomplete'] == true,
          epoch: (r?['epoch'] as String?) ?? '', through: through is int && through >= 0 ? through : null, items: items);
    } on PlatformException {
      return (reader: false, on: false, locked: false, readable: false, incomplete: false, epoch: '', through: null, items: const <DigestItem>[]);
    } on MissingPluginException {
      return (reader: false, on: false, locked: false, readable: false, incomplete: false, epoch: '', through: null, items: const <DigestItem>[]);
    }
  }
  static String _clean(String t) => t
      .toLowerCase()
      .replaceAll('’', "'")
      .replaceAll(RegExp(r'[?!.,]+$'), '')
      .replaceFirst(RegExp(r'^(?:hey\s+)?haley[\s,]+'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static final _cue = RegExp(
      r"^(?:what (?:did i|have i) miss(?:ed)?(?: today| this morning| overnight| while i was away)?|catch me up|anything new|(?:do i have )?(?:any|anything) (?:new )?(?:notifications|updates|messages|texts)|(?:give me |read me )?(?:a |my )?(?:notification )?(?:digest|summary of (?:my )?notifications)|summari[sz]e my notifications|(?:read|check|go through|show)(?: me)? (?:my |the )?(?:new )?notifications|what are my notifications)$");
  static final _from = RegExp(r"^(?:did|has) (.{2,40}?) (message|text|messaged|texted|write|written|call|called|email|emailed)(?: me)?(?: today)?$|^any (messages|texts|emails) from (.{2,40})$");

  static bool wants(String text) {
    final t = _clean(text);
    return _cue.hasMatch(t) || _from.hasMatch(t);
  }

  static const _unlock = HaleyTurnResult('Unlock your phone first to read your notifications.');
  static const _off = HaleyTurnResult('The notification digest is off. Turn it on in Permissions and I will start keeping track from then.');
  static const _reader = HaleyTurnResult('I need the Haley message reader for that. Turn on notification access for Haley in Permissions.');
  static const _changed = HaleyTurnResult('The notification digest setting changed. Ask again for the current digest.');

  /// Native access can change without changing a Flutter preference. Check
  /// again after reloading preferences and again after consuming a catch-up.
  Future<HaleyTurnResult?> _guard(String epoch) async {
    try {
      final r = await _channel.invokeMapMethod<String, Object?>('validate');
      if (HaleyExperience.locked || r?['locked'] == true) return _unlock;
      if (r?['reader'] != true) return _reader;
      if (r?['on'] != true) return _off;
      if (((r?['epoch'] as String?) ?? '') != epoch) return _changed;
      return null;
    } on Object {
      return const HaleyTurnResult('I could not verify notification access. Ask again to retry.');
    }
  }

  Future<HaleyTurnResult?> _consume(String epoch, int? after, int through, DateTime now) async {
    try {
      final r = await _channel.invokeMapMethod<String, Object?>('consume', {
        'epoch': epoch, 'afterOrder': after, 'through': through, 'at': now.millisecondsSinceEpoch,
      });
      if (HaleyExperience.locked || r?['locked'] == true) return _unlock;
      if (r?['reader'] != true) return _reader;
      if (r?['on'] != true) return _off;
      if ((r?['epoch'] as String?) != epoch) return _changed;
      if (r?['saved'] == true) return null;
      return const HaleyTurnResult('I could not mark that notification catch-up. Ask again for the current digest.');
    } on Object {
      return const HaleyTurnResult('I could not mark that notification catch-up. Ask again for the current digest.');
    }
  }

  Future<HaleyTurnResult?> answer(String text) async {
    final t = _clean(text);
    if (!wants(t)) return null;
    if (HaleyExperience.locked) return _unlock;
    final p = await _prefs();
    await p.reload();
    if (HaleyExperience.locked) return _unlock;
    if (!(p.getBool(keyOn) ?? false)) return _off;

    final now = _clock();
    final today = DateTime(now.year, now.month, now.day);
    final fm = _from.firstMatch(t);
    final person = fm?.group(1) ?? fm?.group(4);
    final word = fm?.group(2) ?? fm?.group(3);
    final kind = word == null ? null : word.startsWith('call')
        ? DigestKind.call : word.startsWith('email') ? DigestKind.email : DigestKind.message;
    final morning = person == null && t.endsWith(' this morning');
    final overnight = person == null && t.endsWith(' overnight');
    final date = person != null || t.endsWith(' today') || morning || overnight;
    final epoch = p.getString(_keyEpoch) ?? '';
    int? cursor() {
      if (epoch.isEmpty) return p.getInt(_keyReadAt);
      final stored = p.getString(_keyCursor) ?? '';
      final prefix = '$epoch:';
      return stored.startsWith(prefix) ? int.tryParse(stored.substring(prefix.length)) : null;
    }
    final sequence = p.getString(_keySequence) ?? '';
    final sequencePrefix = '$epoch:';
    final afterOrder = !date && sequence.startsWith(sequencePrefix)
        ? int.tryParse(sequence.substring(sequencePrefix.length)) : null;
    final readAt = cursor();
    final since = overnight ? DateTime(now.year, now.month, now.day - 1, 18)
        : date ? today : readAt != null ? DateTime.fromMillisecondsSinceEpoch(readAt)
        : now.subtract(const Duration(hours: 12));
    final bound = morning ? DateTime(now.year, now.month, now.day, 12)
        : overnight ? DateTime(now.year, now.month, now.day, 6) : null;
    final until = bound != null && !bound.isAfter(now)
        ? bound.subtract(const Duration(milliseconds: 1)) : now;
    final r = await _read(since, until, includeStart: date, afterOrder: afterOrder);
    if (HaleyExperience.locked || r.locked) return _unlock;
    if (!r.reader) return _reader;
    if (!r.on) return _off;
    if (!r.readable) return const HaleyTurnResult('I could not read the saved notification digest. Try again later.');
    // A named or time-bound lookup does not consume the unread digest.
    await p.reload();
    if (HaleyExperience.locked) return _unlock;
    if (!(p.getBool(keyOn) ?? false)) return _off;
    if (r.epoch != epoch || (p.getString(_keyEpoch) ?? '') != epoch) return _changed;
    final initial = await _guard(epoch);
    if (initial != null) return initial;
    if (!date && r.through != null) {
      final settled = await _consume(epoch, afterOrder, r.through!, now);
      if (settled != null) return settled;
    } else if (!date && (cursor() ?? 0) < now.millisecondsSinceEpoch) {
      // Compatibility with an older native channel; it has no storage order.
      if (epoch.isEmpty) {
        await p.setInt(_keyReadAt, now.millisecondsSinceEpoch);
      } else {
        await p.setString(_keyCursor, '$epoch:${now.millisecondsSinceEpoch}');
      }
      await p.reload();
      final settled = await _guard(epoch);
      if (settled != null) return settled;
    }
    if (HaleyExperience.locked) return _unlock;
    if (!(p.getBool(keyOn) ?? false)) return _off;
    if ((p.getString(_keyEpoch) ?? '') != epoch) return _changed;
    final label = morning ? 'This morning' : overnight ? 'Overnight' : date ? 'Today' : afterOrder != null && r.through != null ? 'Since your last catch-up' : null;
    final answer = person != null && kind != null ? fromPerson(r.items, person, kind)
        : summarize(r.items, since: since, now: now, label: label);
    return HaleyTurnResult(
      r.incomplete ? '$answer Some notifications could not be saved.' : answer,
      result: const {'privateRead': true},
    );
  }
  static String _clip(String s, [int n = 90]) {
    final one = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return one.length <= n ? one : '${one.substring(0, n).trimRight()}…';
  }

  static String _plural(int n, String one, [String? many]) => '$n ${n == 1 ? one : (many ?? '${one}s')}';

  static String _when(DateTime since, DateTime now) {
    if (now.difference(since).inHours >= 20) return 'In the last day';
    final h = since.hour % 12 == 0 ? 12 : since.hour % 12;
    final m = since.minute == 0 ? '' : ':${since.minute.toString().padLeft(2, '0')}';
    return 'Since $h$m ${since.hour < 12 ? 'AM' : 'PM'}';
  }

  /// The spoken digest, most important first.
  static String summarize(List<DigestItem> items, {required DateTime since, required DateTime now, String? label}) {
    final window = label ?? _when(since, now);
    if (items.isEmpty) return 'No saved notifications ${window.toLowerCase()}.';
    final parts = <String>[];
    final byKind = <DigestKind, List<DigestItem>>{};
    for (final i in items.reversed) {
      byKind.putIfAbsent(i.kind, () => []).add(i); // newest first
    }

    String people(List<DigestItem> list, {bool quote = true}) {
      final byWho = <String, List<DigestItem>>{};
      for (final i in list) {
        byWho.putIfAbsent(i.who.isEmpty ? i.app : i.who, () => []).add(i);
      }
      final ranked = byWho.entries.toList()..sort((a, b) => b.value.length.compareTo(a.value.length));
      final shown = ranked.take(3).map((e) {
        final latest = e.value.first;
        final count = e.value.length > 1 ? '${e.value.length} from ' : '';
        final app = latest.app.isNotEmpty && latest.app != e.key ? ' on ${latest.app}' : '';
        final said = quote && latest.text.isNotEmpty ? ': "${_clip(latest.text)}"' : '';
        return '$count${e.key}$app$said';
      }).join('; ');
      final rest = ranked.length > 3 ? ', and ${_plural(ranked.length - 3, 'other')}' : '';
      return '$shown$rest';
    }

    final msgs = byKind[DigestKind.message];
    if (msgs != null) parts.add('${_plural(msgs.length, 'message')}. ${people(msgs)}.');
    final calls = byKind[DigestKind.call];
    if (calls != null) parts.add('${_plural(calls.length, 'call notice')}: ${people(calls, quote: false)}.');
    final mail = byKind[DigestKind.email];
    if (mail != null) {
      final subjects = mail.take(3).map((m) => '${m.title.isEmpty ? m.app : m.title}${m.text.isEmpty ? '' : ', "${_clip(m.text, 60)}"'}').join('; ');
      parts.add('${_plural(mail.length, 'email')}: $subjects${mail.length > 3 ? ', and more' : ''}.');
    }
    final events = byKind[DigestKind.event];
    if (events != null) parts.add('${_plural(events.length, 'reminder')}: ${events.take(3).map((e) => _clip(e.title.isEmpty ? e.text : e.title, 60)).join('; ')}.');
    final other = byKind[DigestKind.other];
    if (other != null) {
      final apps = <String, int>{};
      for (final o in other) {
        apps[o.app] = (apps[o.app] ?? 0) + 1;
      }
      final ranked = apps.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
      parts.add('And ${_plural(other.length, 'other notification')} from ${ranked.take(4).map((e) => '${e.key}${e.value > 1 ? ' (${e.value})' : ''}').join(', ')}${ranked.length > 4 ? ', and more' : ''}.');
    }
    return '$window: ${parts.join(' ')}';
  }

  static String _nameKey(String raw) => raw.toLowerCase().trim()
      .replaceFirst(RegExp(r'^my '), '').replaceAll(RegExp(r'\s+'), ' ');

  static String fromPerson(List<DigestItem> items, String name, DigestKind kind) {
    final n = _nameKey(name);
    final hits = items.where((i) {
      if (i.kind != kind) return false;
      final title = _nameKey(i.title);
      if (title == n) return true;
      // A generic call banner may put the caller in its entire text field.
      // A conversation title, subject fragment, or body mention is not a sender.
      return kind == DigestKind.call &&
          const {'missed call', 'incoming call', 'call'}.contains(title) && _nameKey(i.text) == n;
    }).toList();
    final type = kind == DigestKind.call ? 'call notice' : kind == DigestKind.email ? 'email' : 'message';
    final display = name.split(' ').map((w) => w.isEmpty ? w : w[0].toUpperCase() + w.substring(1)).join(' ');
    if (hits.isEmpty) return 'I found no $type from $display in today’s saved notifications.';
    final latest = hits.last;
    final preview = kind == DigestKind.call || latest.text.isEmpty ? '' : ': "${_clip(latest.text, 140)}"';
    return 'Yes, ${_plural(hits.length, type)} from $display today. Latest on ${latest.app}$preview.';
  }
}
