import 'package:flutter/services.dart';

import 'haley_undo.dart';
import 'settings_service.dart';

/// One model for one job, as the phone reports it (haley/models).
class ModelChoice {
  const ModelChoice({
    required this.job,
    required this.id,
    required this.name,
    required this.note,
    required this.present,
    required this.wired,
    required this.bytes,
    required this.folder,
    required this.slot,
    required this.inUse,
    this.recommended = false,
    this.ownBytes = 0,
    this.alsoLost = const [],
    this.downloads = const [],
    this.online = false,
    this.blocked = '',
    this.auto = false,
    this.own = false,
    this.fits = false,
  });

  /// This phone was checked and can run it.
  final bool fits;

  /// [slot] is this phone's own order, not a pick of the owner's.
  final bool auto;

  /// A model the owner added.
  final bool own;

  /// Why this model cannot run on this phone, in plain words; empty when it can.
  final String blocked;

  /// A model reached over the internet; it has no files on the phone.
  final bool online;

  /// Bytes of this model's own files that are on the phone now (what a delete frees).
  final int ownBytes;

  /// Other models that share a file with this one and stop working when it is deleted.
  final List<String> alsoLost;

  /// Model Vault downloads that bring this model's files; empty when it has no download yet.
  final List<String> downloads;

  /// Its place in the job and who chose it, the same words everywhere it is shown.
  String get placeWords => slot.isEmpty ? '' : '${HaleyModelChoices.slotNames[slot]} · ${auto ? 'Automatic' : 'Your choice'}';

  static String sized(int bytes) => bytes <= 0
      ? ''
      : bytes >= 1 << 30
          ? '${(bytes / (1 << 30)).toStringAsFixed(1)} GB'
          : '${(bytes / (1 << 20)).round()} MB';


  final String job, id, name, note, folder;

  /// '' or primary, secondary, fallback.
  final String slot;
  final bool present, wired, inUse;

  /// The model of its job that suits this phone best (memory and graphics chip).
  final bool recommended;
  final int bytes;

  String get size => bytes <= 0
      ? ''
      : bytes >= 1 << 30
          ? '${(bytes / (1 << 30)).toStringAsFixed(1)} GB'
          : '${(bytes / (1 << 20)).round()} MB';
}

/// The owner's model picks: Primary, Secondary and Fallback for each job.
class HaleyModelChoices {
  HaleyModelChoices._();
  static final HaleyModelChoices instance = HaleyModelChoices._();
  static const _channel = MethodChannel('haley/models');

  static const slots = ['primary', 'secondary', 'fallback'];
  /// Jobs whose online model is not the chat provider's own choice of model.
  static const ownService = {'speech', 'picture', 'sound', 'song'};

  static const slotNames = {'primary': 'Primary', 'secondary': 'Secondary', 'fallback': 'Fallback'};

  /// Jobs in the order shown, with the owner's words for each.
  static const jobs = {
    'speech': 'Hearing you',
    'chat': 'Conversation',
    'agent': 'Tools and steps',
    'route': 'Understanding requests (router)',
    'picture': 'Pictures',
    'vision': 'Photo and camera understanding',
    'sound': 'Sounds',
    'song': 'Songs',
    'translate': 'Translation',
    'languages': 'Hearing other languages',
    'voice': 'Speaking voice',
    'wake': 'Wake word',
    'search': 'Memory search',
  };

  String root = '';
  bool compare = false;

  /// What this phone does on its own and what goes online; empty on a phone with room for everything.
  String summary = '';

  /// What else can do [job] on this phone, in words, without changing anything; '' off Android.
  Future<String> offer(String job) async {
    try {
      return (await _channel.invokeMethod<String>('offer', {'job': job}))?.trim() ?? '';
    } on PlatformException {
      return '';
    } on MissingPluginException {
      return '';
    }
  }

  /// The id of the model a job uses now, or '' (also off Android and in tests).
  Future<String> first(String job) async {
    try {
      return await _channel.invokeMethod<String>('first', job) ?? '';
    } on PlatformException {
      return '';
    } on MissingPluginException {
      return '';
    }
  }

  /// The ids of every model that can do [job] now, in the order to try them; empty off Android.
  Future<List<String>> line(String job) async {
    try {
      return await _channel.invokeListMethod<String>('line', job) ?? const [];
    } on Object {
      return const [];
    }
  }

  Future<List<ModelChoice>> list() async {
    await SettingsService.instance.syncOnlineReady();
    final raw = await _channel.invokeMethod<List<Object?>>('list') ?? const [];
    final out = <ModelChoice>[];
    for (final r in raw) {
      final m = (r as Map).cast<String, Object?>();
      if ((m['job'] as String? ?? '').isEmpty) {
        root = m['root'] as String? ?? '';
        compare = m['compare'] == true;
        cleared = m['cleared'] == true;
        summary = m['summary'] as String? ?? '';
        continue;
      }
      out.add(ModelChoice(
        job: m['job'] as String,
        id: m['id'] as String,
        name: m['name'] as String? ?? '',
        note: m['note'] as String? ?? '',
        present: m['present'] == true,
        wired: m['wired'] == true,
        bytes: (m['bytes'] as num?)?.toInt() ?? 0,
        folder: m['folder'] as String? ?? '',
        slot: m['slot'] as String? ?? '',
        inUse: m['inUse'] == true,
        recommended: m['recommended'] == true,
        ownBytes: (m['ownBytes'] as num?)?.toInt() ?? 0,
        alsoLost: [for (final n in (m['alsoLost'] as List? ?? const [])) '$n'],
        downloads: [for (final n in (m['downloads'] as List? ?? const [])) '$n'],
        online: m['online'] == true,
        blocked: m['blocked'] as String? ?? '',
        auto: m['slotAuto'] == true,
        own: m['own'] == true,
        fits: m['blocked'] == '',
      ));
    }
    return out;
  }

  /// A re-run cleared the owner's choices and nothing was chosen since: they can be put back.
  bool cleared = false;

  bool _inside = false;

  /// One choice of the owner, whatever it took: "undo" puts every place back exactly as it was.
  Future<bool> _asOne(Future<bool> Function() run) async {
    if (_inside) return run();
    _inside = true;
    try {
      final was = await _picks(), ok = await run();
      if (was != null) HaleyUndo.instance.did(() => _back(was));
      return ok;
    } finally {
      _inside = false;
    }
  }

  /// Every choice as it stands, and putting exactly that back, for an Undo on the page.
  Future<Map<String, String>?> picksNow() => _picks();
  Future<bool> putBack(Map<String, String> was) async => (await _back(was)).how == 'done';

  Future<Map<String, String>?> _picks() async {
    try {
      return await _channel.invokeMapMethod<String, String>('picks');
    } on Object {
      return null; // a build without it: nothing to put back
    }
  }

  Future<Undone> _back(Map<String, String> was) async {
    final now = await _picks();
    if (await _channel.invokeMethod<bool>('putBack', was) != true) return const Undone.failed('I could not put your model choices back.');
    return Undone.done('Your model choices are back as they were.', redo: now == null ? null : () => _back(now));
  }

  Future<bool> _pick(String job, String slot, String id) async =>
      await _channel.invokeMethod<bool>('pick', {'job': job, 'slot': slot, 'id': id}) == true;

  /// The walkthrough's suggestion for [job], downloaded there: it leads when it is here. The job stays
  /// automatic, so nothing counts as picked by hand (HaleyModelCatalog.take).
  Future<bool> take(String job, String id) => _asOne(() async => await _channel.invokeMethod<bool>('take', {'job': job, 'id': id}) == true);

  /// Makes [id] do [job] now. What did it before stays next in line, so nothing the job could
  /// fall back on is lost (an online model is only used from a slot).
  Future<bool> change(String job, String id, List<ModelChoice> all) => _asOne(() => _change(job, id, all));
  Future<bool> _change(String job, String id, List<ModelChoice> all) async {
    final of = [for (final m in all) if (m.job == job) m];
    final first = of.where((m) => m.slot == 'primary' && !m.auto).firstOrNull ?? of.where((m) => m.inUse).firstOrNull;
    final before = [?first, for (final s in slots.skip(1)) ...of.where((m) => m.slot == s && !m.auto && m != first)];
    final line = [id, for (final m in before) if (m.id != id) m.id].take(slots.length).toList();
    for (var i = 0; i < line.length; i++) {
      if (!await _pick(job, slots[i], line[i])) return false;
    }
    return true;
  }

  /// Sets one place; an empty [id] makes it automatic again. The other places stay as they are: one
  /// the owner never set stays automatic (HaleyModelCatalog.places).
  ///
  /// The one way a place changes: the page, Model Vault and the voice all come here.
  Future<bool> place(String job, String slot, String id, List<ModelChoice> all) => _asOne(() => _place(job, slot, id, all));
  Future<bool> _place(String job, String slot, String id, List<ModelChoice> all) async {
    if (slot == 'primary' && id.isNotEmpty) return _change(job, id, all);
    final of = [for (final m in all) if (m.job == job) m];
    final moved = of.where((m) => m.id == id).firstOrNull, stood = of.where((m) => m.slot == slot).firstOrNull;
    if (!await _pick(job, slot, id)) return false;
    if (moved == null || stood == null || stood.id == id) return true;
    // They change places. A Primary that moves down always leaves one behind.
    return moved.slot == 'primary' || moved.slot.isNotEmpty && !moved.auto && !stood.auto ? _pick(job, moved.slot, stood.id) : true;
  }

  /// Each of [of] first in its own job, as one change.
  Future<bool> lead(List<ModelChoice> of, List<ModelChoice> all) => _asOne(() async {
        for (final m in of) {
          if (!await _change(m.job, m.id, all)) return false;
        }
        return true;
      });

  /// The jobs the online model can do here where a choice keeps another model first. Choosing an online
  /// model offers it for these; every other job it can do already follows it by itself.
  static List<ModelChoice> heldFromOnline(List<ModelChoice> all) =>
      [for (final m in all) if (m.online && m.present && m.blocked.isEmpty && m.slot != 'primary') m];

  /// The other jobs the model chosen for one job can do here, where it is not first yet: every job
  /// with an online entry for an online model, else the jobs done by the same model file.
  static List<ModelChoice> alsoDoes(ModelChoice chosen, List<ModelChoice> all) => [
        for (final m in all)
          if (m.job != chosen.job && m.present && m.blocked.isEmpty && m.slot != 'primary' &&
              (chosen.online || m.online ? chosen.online && m.online : chosen.folder.isEmpty ? m.name == chosen.name : m.folder == chosen.folder)) m,
      ];

  /// The jobs among [of] where the owner chose another Primary themselves.
  static List<String> replaced(List<ModelChoice> of, List<ModelChoice> all) => [
        for (final m in of)
          if (all.any((o) => o.job == m.job && o.slot == 'primary' && !o.auto)) jobs[m.job] ?? m.job,
      ];

  /// This one job follows the best order for this phone again; the others keep their picks.
  Future<bool> automatic(String job) => _asOne(() async {
        var ok = true;
        for (final s in slots) {
          ok = await _pick(job, s, '') && ok;
        }
        return ok;
      });

  /// Clears the owner's picks so every job follows the best order for this phone again.
  /// Call only after the owner confirmed.
  Future<bool> rerunPicker() => _asOne(_rerun);

  /// What a re-run would change, naming each job: said and shown before the owner answers.
  Future<String> rerunWords() async {
    List<Object?>? plan;
    try {
      plan = await _channel.invokeListMethod<Object?>('rerunPlan');
    } on Object {
      plan = null;
    }
    if (plan == null) return 'Your own choices are replaced.';
    final moves = <String>[], stays = <String>[];
    for (final r in plan) {
      final m = (r as Map).cast<String, Object?>(), from = '${m['from']}', to = '${m['to']}', job = jobs[m['job']] ?? '${m['job']}';
      if (from == to) {
        stays.add('$job stays $to');
      } else {
        moves.add('$job goes from ${from.isEmpty ? 'nothing' : from} to ${to.isEmpty ? 'nothing' : to}');
      }
    }
    if (moves.isEmpty && stays.isEmpty) return 'You have made no choices of your own, so nothing changes.';
    return '${[...moves, ...stays].join('. ')}. All your places become automatic. You can undo it.';
  }

  /// Puts back what the last re-run cleared.
  Future<bool> putBackCleared() => _asOne(() async {
        try {
          return await _channel.invokeMethod<bool>('putBackCleared') == true;
        } on Object {
          return false;
        }
      });

  Future<bool> _rerun() async {
    try {
      return await _channel.invokeMethod<bool>('rerunPicker') == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Deletes one model's own files. Call only after the owner confirmed. Bytes freed, or -1.
  Future<int> delete(String job, String id) async =>
      (await _channel.invokeMethod<num>('delete', {'job': job, 'id': id}))?.toInt() ?? -1;

  Future<void> setCompare(bool on) => _channel.invokeMethod<void>('compare', on);
}
