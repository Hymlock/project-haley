// "What devices are around", "cast this photo to the TV", "pause the TV", "wake up my PC", "print
// report.pdf", "connect to my headphones": the devices around the phone by voice, the same in
// Haley's screen and on the wake card. What is found and kept is HaleyNearby's, playing is
// HaleyCast's; here is only what was asked, which device is meant, and what she says.
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import 'haley_arrival.dart';
import 'haley_cast.dart';
import 'haley_chat_reply.dart';
import 'haley_document_workspace.dart';
import 'haley_experience.dart';
import 'haley_file_actions.dart';
import 'haley_intercepts.dart' show HaleyTurnResult;
import 'haley_library.dart';
import 'haley_message_attachment.dart';
import 'haley_name_match.dart';
import 'haley_nearby.dart';
import 'haley_storage.dart';
import 'haley_undo.dart';

enum NearbyOp { list, find, connect, pair, rename, room, forget, address, awake, wake, cast, control, print, drive, screen }

/// What was asked: [device] as said, [what] the thing to play or print, the new name, the room or
/// the address; [steer] and [by] for what is playing.
typedef NearbyAsk = ({NearbyOp op, String device, String what, String steer, double by});

/// A file ready for a TV or a printer; [private] is a copy that is thrown away afterwards.
typedef NearbyFile = ({String path, String title, bool private});

class HaleyNearbyVoice {
  HaleyNearbyVoice({HaleyNearby? nearby, HaleyCast? cast, Future<(NearbyFile?, String)> Function(String what)? file, Future<bool> Function()? mayListen,
    HaleyDocumentWorkspace? documents})
      : _given = nearby, _givenCast = cast, _fileFor = file ?? gather, _mayListen = mayListen ?? _radios,
        _documents = documents ?? HaleyDocumentWorkspace.instance;
  static final instance = HaleyNearbyVoice();

  final HaleyNearby? _given;
  final HaleyCast? _givenCast;
  final HaleyDocumentWorkspace _documents;
  final Future<(NearbyFile?, String)> Function(String what) _fileFor;
  final Future<bool> Function() _mayListen;

  HaleyNearby get nearby => _given ?? HaleyNearby.instance;
  HaleyCast get cast => _givenCast ?? HaleyCast.instance;

  /// The owner's switch for listening to Bluetooth around the phone (the sensor record's own).
  static Future<bool> _radios() async {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    return p.getBool('haley_sensor_nearby_radios_allowed') ?? false;
  }

  /// The names kept from before are read once, so [wants] knows them.
  void attach() => nearby.load();

  // ------------------------------------------------------------------ which device

  /// The words for a kind of device, as people say them.
  static const _kinds = <NearbyKind, String>{
    NearbyKind.tv: r'tvs?|television|telly|chromecast|projector|big screen',
    NearbyKind.speaker: r'speakers?|sound ?bar|stereo',
    NearbyKind.printer: r'printers?',
    NearbyKind.computer: r'pcs?|computers?|laptops?|desktop|desktop (?:pc|computer)|macbook|work ?station',
    NearbyKind.storage: r'nas|network drive|file server|server',
    NearbyKind.router: r'routers?|modem',
    NearbyKind.camera: r'(?:security |ip )?cameras?',
    NearbyKind.headphones: r'head ?phones?|ear ?buds?|ear ?phones?|head ?set|air ?pods|buds',
    NearbyKind.car: r'car|truck|car stereo',
    NearbyKind.watch: r'(?:smart ?)?watch|fitness (?:band|tracker)',
    NearbyKind.usb: r'usb devices?',
    NearbyKind.light: r'(?:smart )?(?:lights|bulbs)',
  };
  static final _kindOf = {for (final e in _kinds.entries) e.key: RegExp('^(?:${e.value})\$')};
  static final _endsInKind = {for (final e in _kinds.entries) e.key: RegExp('^(.+) (?:${e.value})\$')};

  static const _bluetoothKinds = {NearbyKind.headphones, NearbyKind.car, NearbyKind.watch, NearbyKind.speaker};

  static String clean(String s) => s
      .toLowerCase()
      .replaceAll('’', "'")
      .trim()
      .replaceFirst(RegExp(r'^(?:(?:hey |ok |okay )?(?:haley|hailey|hayley)[, ]+)?(?:(?:please|can you|could you|will you|would you|i want you to|go ahead and) )*'), '')
      .replaceFirst(RegExp(r'(?:,? please|,? haley)?[.!?]*$'), '')
      .replaceAll(RegExp(r'\s+'), ' ');

  static String _bare(String s) => s.trim().replaceFirst(RegExp(r'^(?:the|my|our|a|an|this) '), '');
  static NearbyKind? kindIn(String said) => _kindOf.entries.where((e) => e.value.hasMatch(_bare(said))).firstOrNull?.key;

  /// The devices [said] can mean, best first: its name, the room with the kind ("bedroom TV"), or every one of that kind.
  List<NearbyDevice> match(String said, [bool Function(NearbyDevice d)? fits]) {
    final all = [for (final d in nearby.devices) if (fits == null || fits(d)) d];
    final t = _bare(said);
    final exact = [for (final d in all) if (HaleyNameMatch.score(t, d.name) >= HaleyNameMatch.sureScore) d];
    if (exact.isNotEmpty) return exact;
    for (final e in _endsInKind.entries) {
      final where = e.value.firstMatch(t)?[1];
      if (where == null) continue;
      final there = [for (final d in all) if (d.kind == e.key && d.room.isNotEmpty && HaleyNameMatch.score(where, d.room) >= HaleyNameMatch.sureScore) d];
      if (there.isNotEmpty) return there;
    }
    final kind = kindIn(t);
    if (kind != null) return [for (final d in all) if (d.kind == kind) d];
    final close = {for (final (name, _) in HaleyNameMatch.rank(t, [for (final d in all) d.name])) name};
    return [for (final d in all) if (close.contains(d.name)) d];
  }

  /// Surely a device of ours: by name or room, or a kind of which one is known.
  bool _known(String said, [bool Function(NearbyDevice d)? fits]) {
    final t = _bare(said);
    final m = match(said, fits);
    return m.isNotEmpty && (kindIn(t) != null || m.any((d) => HaleyNameMatch.score(t, d.name) >= HaleyNameMatch.sureScore || (d.room.isNotEmpty && t.contains(d.room.toLowerCase()))));
  }

  // ------------------------------------------------------------------ what was asked

  static NearbyAsk _ask(NearbyOp op, {String device = '', String what = '', String steer = '', double by = 0}) =>
      (op: op, device: device.trim(), what: what.trim(), steer: steer, by: by);

  static final _list = RegExp(
      r"^(?:what|which|show(?: me)?|list|find|scan for|look for|search for|are there any|do i have any)(?: are| is|'s)?(?: all)?(?: the| my)? ?"
      r"(devices?|things|bluetooth devices?|tvs?|speakers?|printers?|computers?|usb devices?|cameras?)(?: do (?:i|we) have)?(?: can you (?:see|find))?(?: are| is)?"
      r"(?: there)?(?: (connected|paired|nearby|around|around me|around here|around the house|at home|available|online|plugged in|(?:connected )?(?:on|to|in) (?:my|the|this) (?:phone|network|home network|wi-?fi|house)))?$");
  static final _plugged = RegExp(r"^(?:what(?:'s| is)|what do i have|is (?:anything|something)) (?:plugged in|connected)(?: (?:to (?:my|the) phone|by usb|over usb|right now|now))*$");
  static final _drive = RegExp(r"^(?:open|show(?: me)?|browse|what(?:'s| is) on) (?:the |my )?((?:usb|flash|thumb|pen) ?(?:drive|stick|disk)?|usb storage|sd card|memory card)$");
  static final _screen = RegExp(r'^(?:cast|mirror|share|show|put|send|stream) (?:my |the |this )?(?:phone(?:\x27s)? )?screen(?: (?:to|on|onto|with) (?:the |my )?.+)?$|^screen ?(?:cast|mirror)(?:ing)?$|^start (?:screen ?)?(?:casting|mirroring)(?: my screen)?$');
  static final _pair = RegExp(r'^(?:pair|connect|add|set up)(?: to| with)? (?:a |my |another )?(?:new )?(?:bluetooth )(?:device|speaker|head ?phones|headset|keyboard|mouse|controller)$|^pair (?:a |my |with )?(?:new )?(.+)$');
  static final _connect = RegExp(r'^(connect|reconnect|disconnect)(?: my phone)?(?: to| with| from)? (?:the |my )?(.+?)(?: (?:by|over|via|with|through) bluetooth)?$');
  static final _find = RegExp(r"^(?:find|locate|where(?:'s| is| are)|look for|i (?:lost|can'?t find)) (?:the |my )(.+)$");
  static final _rename = RegExp(r'^(?:rename|change the name of) (.+?) (?:to|as) (?:the )?(.+)$');
  static final _call = RegExp(r'^(?:call|name) ((?:the|my|this) .+?)(?: from now on)?$');
  static final _room = RegExp(r'^(?:put )?((?:the|my|this) .+?)(?: is)? in (?:the |my )?(.+?)(?: room)?$');
  static final _forget = RegExp(r'^(?:forget|remove)(?: about)? (.+?)(?: from (?:my|the) (?:device )?list| from my devices)?$');
  static final _address = RegExp(r"^(?:the |my )?(?:mac|wake|network|hardware) address (?:of|for) (.+?) is (.+)$|^(.+?)(?:'s|s')? (?:mac|wake|network|hardware) address is (.+)$");
  static final _awake = RegExp(r'^is (.+?) (on|awake|up|running|online|reachable|connected)(?: right now| now)?$');
  static final _wake = RegExp(r'^(wake up|wake|turn on|switch on|start|boot up|boot|power on|power up) (.+?)(?: up)?$');
  static final _cast = RegExp(r'^(cast|beam|stream|play|show|put|throw|send|display|open)(?: me)? (.+) (?:to|on|onto|over to|through|up on) (.+?)$');
  static final _bareCast = RegExp(r'^(?:cast|beam) (.+)$');
  static final _print = RegExp(r'^print(?: out| off)?(?: a copy of)? (.+?)(?: (?:on|to|with) ((?:the |my ).*))?$');

  static const _it = r'(?:it|that|this|the (?:video|movie|song|music|sound|picture|photo|recording|clip|playback)|playing|playback|casting)';
  static final _steer = RegExp('^(pause|stop|resume|unpause|continue|play|end)(?: $_it)?(?: (?:again )?(?:on|to) )? ?(?:the |my )?(.*)\$');
  static final _louder = RegExp(r'^(?:turn (up|down) (?:the )?(?:volume (?:on|of) )?(?:the |my )?(.+?)(?: volume)?|turn (?:the |my )?(.+?)(?: volume)? (up|down)|(?:make )?(?:it )?(louder|quieter) on (?:the |my )?(.+)|volume (up|down) on (?:the |my )?(.+))$');
  static final _volume = RegExp(r'^(?:set|turn|put) (?:the )?(?:volume (?:on|of) )?(?:the |my )?(.+?)(?: volume)? to (\d{1,3})(?: ?%| percent)?$|^(mute|unmute) (?:the |my )?(.+)$');
  static final _seek = RegExp(r'^(skip|skip ahead|skip forward|fast forward|go forward|go back|rewind|skip back)(?: (\d+) ?(seconds?|minutes?))? on (?:the |my )?(.+)$');

  static final _picture = RegExp(r'\b(?:photos?|pictures?|pics?|images?|selfies?|screenshots?)\b');
  static final _made = RegExp(r'^(?:(?:the|my|this|that|last|latest|newest|most recent|recent) )*(song|sound|sound effect|recording|voice memo|video|movie|clip|document|note)$');
  static bool _pointed(String what) => RegExp(r'^(?:this|that|it|these|this one|that one)$').hasMatch(what);
  static bool _file(String what) {
    final r = FileRequest.parse('share $what');
    return r != null && r.op == 'share';
  }

  static final _openDoc = RegExp(r'^(?:this|that|(?:the )?(?:open|current)) (?:document|pdf|note)$');

  static bool _thing(String what) => _openDoc.hasMatch(what) || _pointed(what) || _picture.hasMatch(what) || _made.hasMatch(what) || _file(what);

  /// What [said] asks of the devices around the phone, or null when it is something else. Words that
  /// other features also use are taken only with a device that is known, or while something is cast.
  NearbyAsk? parse(String said) {
    final t = clean(said);
    if (t.isEmpty || t.length > 200) return null;
    RegExpMatch? m;
    if (cast.active) {
      bool there(String where) => const {'', 'cast', 'casting', 'tv', 'television', 'speaker', 'speakers', 'chromecast', 'screen', 'big screen'}.contains(where) || _known(where, (d) => d.plays);
      if ((m = _steer.firstMatch(t)) != null) {
        final where = m![2]!.trim(), op = m[1]!;
        // A bare "pause" is the phone's own music; "stop casting" and "pause the TV" are this.
        if ((where.isNotEmpty || t.contains('cast')) && there(where)) {
          return _ask(NearbyOp.control, steer: switch (op) { 'pause' => 'pause', 'stop' || 'end' => 'stop', _ => 'resume' });
        }
      }
      if ((m = _louder.firstMatch(t)) != null && there(m![2] ?? m[3] ?? m[6] ?? m[8] ?? '-')) {
        final up = const {'up', 'louder'}.contains(m[1] ?? m[4] ?? m[5] ?? m[7]);
        return _ask(NearbyOp.control, steer: 'louder', by: up ? 0.1 : -0.1);
      }
      if ((m = _volume.firstMatch(t)) != null && there(m![1] ?? m[4]!)) {
        return _ask(NearbyOp.control, steer: 'volume', by: m[3] == 'mute' ? 0 : m[3] == 'unmute' ? 0.3 : (int.parse(m[2]!) / 100).clamp(0, 1).toDouble());
      }
      if ((m = _seek.firstMatch(t)) != null && there(m![4]!)) {
        final n = (int.tryParse(m[2] ?? '') ?? 30) * ((m[3] ?? '').startsWith('minute') ? 60 : 1);
        return _ask(NearbyOp.control, steer: 'seek', by: (RegExp(r'back|rewind').hasMatch(m[1]!) ? -n : n).toDouble());
      }
    }
    if (_screen.hasMatch(t)) return _ask(NearbyOp.screen);
    if ((m = _list.firstMatch(t)) != null) {
      final kind = m![1]!, where = m[2] ?? '';
      // "Show me things" is nobody's question about devices.
      if (kind != 'things' || where.isNotEmpty) return _ask(NearbyOp.list, device: kind, what: where);
    }
    if (_plugged.hasMatch(t)) return _ask(NearbyOp.list, device: t.contains('connected') ? 'devices' : 'usb devices', what: 'connected');
    if ((m = _drive.firstMatch(t)) != null) return _ask(NearbyOp.drive, what: m![1]!);
    if ((m = _address.firstMatch(t)) != null) {
      final who = m![1] ?? m[3]!, value = m[2] ?? m[4]!;
      if (HaleyNearby.mac(value).isNotEmpty) return _ask(NearbyOp.address, device: who, what: value);
    }
    if ((m = _pair.firstMatch(t)) != null) {
      final what = m![1];
      if (what == null || kindIn(what) != null || RegExp(r'^(?:bluetooth )?device$').hasMatch(what)) return _ask(NearbyOp.pair);
    }
    bool bluetooth(NearbyDevice d) => d.service('bluetooth') != null;
    if ((m = _connect.firstMatch(t)) != null) {
      final what = m![2]!;
      if (_bluetoothKinds.contains(kindIn(what)) || _known(what, bluetooth)) return _ask(NearbyOp.connect, device: what, what: m[1]!);
    }
    if ((m = _find.firstMatch(t)) != null) {
      final what = m![1]!, kind = kindIn(what);
      // A car is found by where it was parked, which is not this.
      if ((_bluetoothKinds.contains(kind) && kind != NearbyKind.car) || _known(what, (d) => bluetooth(d) && d.kind != NearbyKind.car)) return _ask(NearbyOp.find, device: what);
    }
    if ((m = _rename.firstMatch(t)) != null && _known(m![1]!)) return _ask(NearbyOp.rename, device: m[1]!, what: _asSaid(said, m[2]!));
    if ((m = _call.firstMatch(t)) != null) {
      // "Call the printer Bob": the longest start that is a device of ours, and the rest is its name.
      final words = m![1]!.split(' ');
      for (var i = words.length - 1; i >= 2; i--) {
        final who = words.take(i).join(' ');
        if (_known(who)) return _ask(NearbyOp.rename, device: who, what: _asSaid(said, words.skip(i).join(' ').replaceFirst(RegExp(r'^the '), '')));
      }
    }
    if ((m = _room.firstMatch(t)) != null && _known(m![1]!, (d) => d.onNetwork)) return _ask(NearbyOp.room, device: m[1]!, what: m[2]!);
    if ((m = _forget.firstMatch(t)) != null && _known(m![1]!)) return _ask(NearbyOp.forget, device: m[1]!);
    if ((m = _awake.firstMatch(t)) != null) {
      // A TV in standby still answers, so "is the TV on" is not for this to say.
      final kind = kindIn(m![1]!), sleeps = const {NearbyKind.computer, NearbyKind.storage, NearbyKind.printer};
      final on = const {'on', 'awake', 'up', 'running'}.contains(m[2]);
      if (sleeps.contains(kind) || _known(m[1]!, (d) => d.onNetwork && (!on || sleeps.contains(d.kind))) || (m[2] == 'connected' && _known(m[1]!, bluetooth))) {
        return _ask(NearbyOp.awake, device: m[1]!, what: m[2]!);
      }
    }
    if ((m = _wake.firstMatch(t)) != null) {
      final who = m![2]!;
      bool canSleep(NearbyDevice d) => d.kind == NearbyKind.computer || d.kind == NearbyKind.storage || d.mac.isNotEmpty;
      // "Turn on the computer" may be a smart plug: only with a computer that is known.
      if ((m[1]!.startsWith('wake') && kindIn(who) == NearbyKind.computer) || _known(who, (d) => d.onNetwork && canSleep(d))) return _ask(NearbyOp.wake, device: who);
    }
    if ((m = _print.firstMatch(t)) != null && _thing(m![1]!)) return _ask(NearbyOp.print, what: m[1]!);
    if ((m = _cast.firstMatch(t)) != null) {
      final where = m![3]!, kind = kindIn(where);
      final plays = kind == NearbyKind.tv || kind == NearbyKind.speaker || _known(where, (d) => d.plays) || _endsInKind[NearbyKind.tv]!.hasMatch(_bare(where));
      if (plays && (_thing(m[2]!) || const {'cast', 'beam'}.contains(m[1]))) return _ask(NearbyOp.cast, device: where, what: m[2]!);
    }
    if ((m = _bareCast.firstMatch(t)) != null && _thing(m![1]!)) return _ask(NearbyOp.cast, device: 'tv', what: m[1]!);
    return null;
  }

  /// A name keeps the capitals it was written with.
  static String _asSaid(String said, String part) {
    final at = said.toLowerCase().lastIndexOf(part);
    final name = at < 0 ? part : said.substring(at, at + part.length);
    return name.isEmpty ? name : name[0].toUpperCase() + name.substring(1);
  }

  bool wants(String said) => parse(said) != null;

  /// Not on a locked phone: what the owner has, and anything that shows or prints something of theirs.
  /// Steering what is already playing and waking a PC are fine.
  bool private(String said) => !const {NearbyOp.control, NearbyOp.wake, NearbyOp.awake}.contains(parse(said)?.op);

  // ------------------------------------------------------------------ the answers

  static const off = 'Looking on your home network is off. Turn on Devices on my home network in Permissions, under What Haley may do.';

  Future<HaleyTurnResult?> answer(String said) async {
    final ask = parse(said);
    if (ask == null) return null;
    final r = await run(ask);
    return r == null ? null : HaleyTurnResult(r);
  }

  Future<String?> run(NearbyAsk ask) async {
    await nearby.load(again: true);
    return switch (ask.op) {
      NearbyOp.list => _listed(ask),
      NearbyOp.find => _on(ask.device, _where, fits: (d) => d.service('bluetooth') != null),
      NearbyOp.connect => _connected(ask),
      NearbyOp.pair => _page('bluetooth', "Here is Android's Bluetooth page. Put the new device in pairing mode, then tap it in the list."),
      NearbyOp.screen => _page('cast', "I opened Android's Cast settings. Choose a display there to start mirroring."),
      NearbyOp.drive => _openDrive(ask.what),
      NearbyOp.rename => _on(ask.device, (d) async =>
          await nearby.note(d, name: ask.what) ? 'Okay, ${d.found} is now called ${ask.what}.' : 'I could not save that name.'),
      NearbyOp.room => _on(ask.device, (d) async =>
          await nearby.note(d, room: ask.what) ? 'Okay, ${d.name} is in the ${ask.what}.' : 'I could not save that.', fits: (d) => d.onNetwork),
      NearbyOp.forget => _on(ask.device, (d) async =>
          await nearby.forget(d) ? 'I forgot ${d.name}. If it is still there, it shows up again the next time I look.' : 'I could not forget it.'),
      NearbyOp.address => _on(ask.device, (d) async =>
          await nearby.note(d, wake: HaleyNearby.mac(ask.what)) ? 'Okay, I will wake ${d.name} with that address.' : 'I could not save that address.'),
      NearbyOp.awake => _on(ask.device, _isAwake),
      NearbyOp.wake => _on(ask.device, _wakeUp, fits: (d) => d.onNetwork || d.mac.isNotEmpty),
      NearbyOp.cast => _castIt(ask),
      NearbyOp.control => cast.steer(ask.steer, ask.by),
      NearbyOp.print => _printIt(ask.what),
    };
  }

  /// Runs [act] on the device meant: at once when there is one, by asking when there are several, and
  /// after a look around when it is not known yet.
  Future<String> _on(String said, Future<String> Function(NearbyDevice d) act, {bool Function(NearbyDevice d)? fits}) async {
    var all = match(said, fits);
    if (all.isEmpty) {
      await nearby.look();
      all = match(said, fits);
    }
    if (all.isEmpty) {
      final who = _bare(said);
      return await nearby.on() ? 'I do not see a device like $who. Check that it is on and on the same Wi-Fi.' : 'I do not know a device like $who. $off';
    }
    if (all.length == 1) return act(all.single);
    final names = HaleyNameMatch.unique([for (final d in all) d.name]);
    return HaleyNameMatch.instance.choose('device', _bare(said), names, (name) async {
      final at = names.indexOf(name);
      return at < 0 ? 'I could not find $name any more.' : act(all[at]);
    });
  }

  static String _and(List<String> s) => s.length < 2 ? s.join() : '${s.sublist(0, s.length - 1).join(', ')} and ${s.last}';

  Future<String> _listed(NearbyAsk ask) async {
    final home = await nearby.on();
    final now = await nearby.look();
    final kind = kindIn(ask.device), tooth = ask.device.contains('bluetooth'), usb = ask.device.startsWith('usb');
    final joined = ask.what.contains('connected') || ask.what.contains('paired');
    bool fits(NearbyDevice d) => usb
        ? d.ids.any((i) => i.startsWith('usb:'))
        : tooth ? d.service('bluetooth') != null : kind == null || d.kind == kind;
    String named(NearbyDevice d) =>
        '${d.name}${kind == null && d.kind != NearbyKind.other && !d.name.toLowerCase().contains(d.kind.label.toLowerCase()) ? ' (${d.kind.label})' : ''}'
        '${d.room.isEmpty ? '' : ' in the ${d.room}'}';
    List<String> names(bool Function(NearbyDevice d) which) => [for (final d in now) if (fits(d) && which(d)) named(d)];
    final network = names((d) => d.onNetwork);
    final connected = names((d) => d.service('bluetooth') != null && d.connected == true);
    final paired = names((d) => d.service('bluetooth') != null && d.connected != true);
    final plugged = names((d) => d.ids.any((i) => i.startsWith('usb:')));
    final parts = [
      if (network.isNotEmpty) 'On your home network: ${_and(network.take(12).toList())}${network.length > 12 ? ' and ${network.length - 12} more' : ''}.',
      if (connected.isNotEmpty) 'Connected by Bluetooth: ${_and(connected)}.',
      if (plugged.isNotEmpty) 'Plugged in: ${_and(plugged)}.',
      if (paired.isNotEmpty && (tooth || joined || kind != null)) 'Paired but not connected: ${_and(paired.take(8).toList())}.',
    ];
    final what = kind?.many ?? (tooth ? 'Bluetooth devices' : 'devices');
    final elsewhere = !home && !tooth && !usb;
    if (parts.isEmpty) return elsewhere ? 'I found no $what on Bluetooth or USB. $off' : usb ? 'Nothing is plugged into the phone.' : 'I found no $what right now.';
    return '${parts.join(' ')}${elsewhere ? ' $off' : ''}';
  }

  Future<String> _where(NearbyDevice d) async {
    if (!await _mayListen()) {
      return d.connected == true
          ? '${d.name} is connected, so it is within reach of the phone. To say how close, turn on Nearby Wi-Fi and Bluetooth in Permissions.'
          : '${d.name} is not connected now. To listen for it, turn on Nearby Wi-Fi and Bluetooth in Permissions.';
    }
    final all = await nearby.heard();
    if (all == null) return 'I could not listen for it. Check that Bluetooth is on and that Haley may use Nearby devices.';
    final strength = all.entries.where((e) => d.ids.contains(e.key)).firstOrNull?.value;
    if (strength == null) {
      return d.connected == true
          ? '${d.name} is connected, so it is within reach, but it does not say how close. Play something on it to hear it.'
          : 'I do not hear ${d.name}. It may be off, in its case, or out of reach. Walk around and ask again.';
    }
    return strength >= -55
        ? '${d.name} is very close, within a step or two.'
        : strength >= -72 ? '${d.name} is near, about in this room. Walk around and ask again: I will say when it is very close.'
        : '${d.name} is there but far off or behind something. Walk around and ask again.';
  }

  Future<String> _connected(NearbyAsk ask) async {
    if (nearby.devices.isEmpty || match(ask.device, (d) => d.service('bluetooth') != null).isNotEmpty) await nearby.look();
    final d = match(ask.device, (d) => d.service('bluetooth') != null).firstOrNull, leave = ask.what == 'disconnect';
    if (d != null && d.connected == !leave) return '${d.name} is ${leave ? 'not connected' : 'already connected'}.';
    final who = d?.name ?? 'it';
    return _page('bluetooth', leave
        ? "Android lets only you disconnect a device. Here is its Bluetooth page: tap $who."
        : "Android lets only you connect a device. Here is its Bluetooth page: tap $who and it connects.");
  }

  Future<String> _page(String page, String say) async =>
      await HaleyArrival.open(() => nearby.openPage(page)) ? say : "I could not open Android's page for that.";

  Future<String> _openDrive(String what) async {
    final now = await nearby.look();
    final drives = [for (final d in now) if (d.service('drive') != null) d];
    final card = what.contains('card');
    if (drives.isEmpty) return card ? 'There is no memory card in the phone.' : 'No USB drive is plugged in, or Android cannot read it.';
    Future<String> open(NearbyDevice d) => _page('drive:${d.service('drive')!.control}', 'Here is ${d.name}.');
    if (drives.length == 1) return open(drives.single);
    final names = HaleyNameMatch.unique([for (final d in drives) d.name]);
    return HaleyNameMatch.instance.choose('drive', what, names, (n) => open(drives[names.indexOf(n)]));
  }

  Future<String> _isAwake(NearbyDevice d) async {
    if (!d.onNetwork) return '${d.name} is ${d.connected == true ? 'connected' : 'not connected'}.';
    if (!await nearby.on()) return off;
    if (await nearby.address() == null) return 'The phone is not on your home Wi-Fi, so I cannot tell.';
    return await nearby.awake(d) ? 'Yes, ${d.name} is on.' : '${d.name} does not answer. It is off, asleep, or not on this Wi-Fi.';
  }

  Future<String> _wakeUp(NearbyDevice d) async {
    if (!await nearby.on()) return off;
    if (await nearby.address() == null) return 'The phone is not on your home Wi-Fi, so I cannot wake ${d.name} from here.';
    final address = await nearby.wakeAddress(d);
    if (address.isEmpty) {
      return 'I do not know the hardware address that wakes ${d.name} yet. I learn it when it is on and I look around, '
          'or you can type it on its page under Devices around me.';
    }
    if (await nearby.awake(d)) return '${d.name} is already on.';
    if (!await nearby.wake(address)) return 'I could not send the wake signal to ${d.name}.';
    HaleyUndo.instance.cannot('I cannot put ${d.name} back to sleep from here.');
    return 'I sent ${d.name} the wake signal. Give it a minute, then ask me if it is on. '
        'It only works when waking over the network is turned on in that computer.';
  }

  Future<String?> _castBlocked() async {
    const locked = 'Unlock your phone first, then ask again.';
    if (HaleyExperience.locked) return locked;
    final allowed = await nearby.on();
    if (HaleyExperience.locked) return locked;
    return allowed ? null : off;
  }

  Future<String?> _castIt(NearbyAsk ask) async {
    if (await _castBlocked() case final String reason) return reason;
    var receivers = match(ask.device, (d) => d.plays);
    if (receivers.isEmpty) {
      await nearby.look();
      if (await _castBlocked() case final String reason) return reason;
      receivers = match(ask.device, (d) => d.plays);
      if (receivers.length == 1 && !_file(ask.what)) {
        // Do not resolve a different current or recent item after discovery.
        return 'I found ${receivers.single.name}. Ask again using that name so I use the item you mean now.';
      }
    }
    if (receivers.isEmpty) {
      return 'I do not see a device like ${_bare(ask.device)}. Check that it is on and on the same Wi-Fi.';
    }
    if (receivers.length > 1) {
      final names = HaleyNameMatch.unique([for (final d in receivers.take(6)) d.name]);
      return 'I found ${_and(names)}. Ask again with the exact device name and the item to cast.';
    }
    final d = receivers.single;
    final (file, why) = await _fileFor(ask.what);
    Future<void> drop() async {
      if (file != null && file.private) await HaleyChatReply.instance.unstage([file.path]);
    }
    if (await _castBlocked() case final String reason) {
      await drop();
      return reason;
    }
    if (file == null) return why;
    final thing = CastThing.of(file.path, title: file.title, done: drop, blocked: _castBlocked);
    if (thing == null) {
      await drop();
      return 'A TV cannot play ${file.title}. It takes videos, music and pictures.';
    }
    final wrong = await cast.play(d, thing);
    if (wrong.isNotEmpty) return wrong;
    HaleyUndo.instance.did(() async => await cast.steer('stop') == null ? const Undone.gone() : Undone.done('I stopped it on ${d.name}.'));
    final purpose = thing.kind == CastKind.picture ? 'display' : 'playback';
    return '${d.name} accepted ${thing.title} for $purpose.';
  }

  Future<String?> _printIt(String what) async {
    if (_openDoc.hasMatch(what)) return (await _documents.printOpenOriginal()).spoken;
    final (file, why) = await _fileFor(what);
    if (file == null) return why;
    final r = await nearby.printFile(file.path, file.title, temporary: file.private);
    if (r != 'OK' && file.private) await HaleyChatReply.instance.unstage([file.path]);
    return switch (r) {
      'OK' => "Here is ${file.title} in Android's print window. Pick the printer and tap Print.",
      'LOCKED' => 'Unlock your phone first, then ask again.',
      'GONE' => 'I could not open ${file.title}.',
      'KIND' => 'I can print PDFs, pictures and plain text. ${file.title} is something else: save it as a PDF first.',
      _ => "Android's print window did not open.",
    };
  }

  // ------------------------------------------------------------------ what "this", "my last video" and "report.pdf" are

  /// The file meant, or null with why, ready to speak.
  static Future<(NearbyFile?, String)> gather(String what) async {
    if (_openDoc.hasMatch(what)) {
      return (null, 'Choose the exact file or say its name. I will not substitute a different document.');
    }
    final made = _made.firstMatch(what)?[1];
    if (made != null) {
      final kind = switch (made) {
        'song' => LibraryKind.songs,
        'sound' || 'sound effect' => LibraryKind.sounds,
        'recording' || 'voice memo' => LibraryKind.recordings,
        'document' || 'note' => LibraryKind.documents,
        _ => LibraryKind.videos,
      };
      final all = [...await haleyLibraryVoice.lib.items(kind)]..sort((a, b) => b.modified.compareTo(a.modified));
      if (all.isEmpty) return (null, 'I have no $made of yours in my library. Say the name of the file, like trip.mp4.');
      return ((path: all.first.file.path, title: all.first.name, private: false), '');
    }
    final pointed = _pointed(what);
    if (_picture.hasMatch(what) || (pointed && !_file(what))) {
      final got = await HaleyMessageAttachment.instance.gather(pointed ? 'this photo' : what);
      if (got.files.isEmpty) {
        return (null, pointed ? 'What should I use? Say the name of a file, like report.pdf, or my last photo.' : got.say.replaceFirst('Nothing was sent. ', ''));
      }
      // One at a time; the copies of the rest are not needed.
      await HaleyChatReply.instance.unstage(got.files.skip(1).toList());
      return ((path: got.files.first, title: got.files.length > 1 ? 'the first picture' : got.say, private: true), '');
    }
    final ask = FileRequest.parse('share $what');
    if (ask == null || ask.op != 'share') return (null, 'What should I use? Say the name of a file, like trip.mp4, or my last photo.');
    try {
      final found = await HaleyFileActions.instance.resolve(ask);
      final f = File('/storage/emulated/0/${found.path}');
      if (!await f.exists()) return (null, 'I could not open ${found.path.split('/').last}. Check that Haley has file access.');
      return ((path: f.path, title: found.path.split('/').last, private: false), '');
    } on StateError catch (e) {
      return (null, e is FileNameNotFound && e.close.isNotEmpty ? '${e.message} The closest is ${e.close.first}.' : e.message);
    } on Object {
      return (null, 'I could not look through your files. Check that Haley has file access.');
    }
  }
}
