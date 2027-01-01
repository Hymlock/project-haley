// Haley controls her own app by voice and from the planner: open a section or
// settings page, choose the chat model, pause or resume the background
// microphone, and change a remembered fact (read back, then the owner's yes).
//
// Voice: a HaleyIntercepts answerer (haley_first_slice.dart) for owner turns
// only. Planner: the app_* actions below, a tool group in TaskExecutor next to
// the document and media tools. Pages are opened by the app's host (the home
// screen registers one); native settings go through haley/app_control. Only
// fixed pages and values are accepted; nothing here sends, deletes or grants.
import 'dart:async';

import 'package:flutter/services.dart';

import 'haley_model_pick_voice.dart';
import 'haley_document_intent.dart';
import 'haley_document_tools.dart';
import 'haley_continuation.dart';
import 'haley_spirit_level_words.dart';
import 'haley_compass_words.dart';
import 'haley_experience.dart';
import '../models/task_step.dart';
import 'haley_intercepts.dart' show HaleyTurnResult;
import 'memory_backend_channel.dart';
import 'owner_memory.dart';

enum AppPage {
  tasks('Tasks and to-do', ['tasks', 'task list', 'to do', 'todo', 'to-do', 'to do list']),
  calendar('Calendar', ['calendar', 'schedule', 'agenda', 'haley calendar', 'local calendar', 'reminders calendar']),
  notes('Notes', ['notes', 'my notes', 'knowledge base', 'haley notes', 'haleys notes']),
  history('Task history', ['history', 'task history', 'past tasks', 'sessions']),
  newChat('New chat', ['new chat', 'fresh chat', 'new conversation']),
  conversation('Conversation history', ['conversation history', 'our conversation', 'chat history', 'what we said']),
  settings('Settings', ['settings', 'app settings']),
  jarvis('Haley settings', ['haley settings', 'jarvis settings', 'assistant settings']),
  starterFiles('Starter files', []),
  smartHome('Smart home settings', ['smart home settings', 'home assistant settings']),
  skills('Taught skills', ['skills', 'my skills', 'taught skills', 'saved skills', 'learned skills', 'macros', 'my macros', 'saved macros', 'macro list', 'macros screen']),
  permissions('Permissions', ['permissions', 'permission settings', 'permission page', 'android default assistant', 'default assistant settings']),
  accounts('Connected accounts', ['connected accounts', 'connected accounts page', 'accounts page', 'connections', 'my connections', 'chat app settings']),
  models('Model selection', ['model selection', 'model choices', 'model settings', 'my models', 'the models', 'model page', 'model screen', 'model list']),
  wake('Wake phrase settings', ['wake settings', 'wake phrase settings', 'wake word settings', 'wake phrase', 'background listening']),
  voice('Voice settings', ['voice settings', 'offline voice', 'local voice', 'speech settings']),
  readiness('Voice check', ['voice check', 'voice readiness']),
  memory('Memory', ['memory', 'my memory', 'memories', 'what you remember']),
  workflows('Workflows', ['workflows', 'my workflows', 'text workflows', 'pipelines', 'trigger settings']),
  documents('Documents', ['documents', 'document screen', 'my documents', 'office editor']),
  pictures('Pictures', ['pictures', 'images', 'my pictures', 'generated pictures', 'generated images']),
  audio('Audio', ['audio', 'recordings', 'generated audio', 'my audio']),
  backup('Backup and restore', ['backup', 'backups', 'backup and restore', 'backup screen', 'backup page']),
  sensors('Sensors', ['sensors', 'my sensors', 'sensor page', 'sensors page', 'sensor hub', 'sensor suite', 'sensors suite', 'sensor screen', 'sensor section', 'sensors section', 'sensor area', 'sensor readings', 'sensor settings', 'sensor charts']),
  spiritLevel('Spirit level', ['spirit level tool', 'bubble level tool']),
  compass('Compass', []),
  // The uses gallery and its measuring tools (B34), named as the gallery names them.
  sensorUses('Ready-made uses', ['ready-made uses', 'ready made uses', 'sensor uses', 'uses gallery', 'sensor uses gallery']),
  lightCheck('Light check', ['light check', 'light meter', 'light level page']),
  metalSweep('Metal and magnet sweep', ['metal and magnet sweep', 'metal sweep', 'magnet sweep', 'metal detector']),
  altimeter('Altitude estimate', ['altitude estimate', 'altimeter', 'altitude tool']),
  chargingPower('Charging power', ['charging power', 'charging speed page', 'charger power']),
  stepCounter('Steps', ['steps page', 'step counter', 'my steps page']),
  move('Bring my Haley over', ['bring my haley over', 'move haley', 'moving haley', 'transfer haley', 'haley move']);

  const AppPage(this.title, this.words);
  final String title;
  final List<String> words;

  bool get isPrivateMemoryView => this == memory || this == conversation;

  String? get cardScreenReason => switch (this) {
    permissions => 'Android shows permission and default assistant controls on the phone screen.',
    readiness => 'The voice check uses the microphone and results on Haley’s screen.',
    voice => 'Haley’s voice settings and previews are on her screen.',
    wake => 'The wake card has its own microphone. Wake phrase setup is on Haley’s screen.',
    workflows => 'Automatic triggers stay in the main app so a workflow cannot start twice.',
    spiritLevel => 'The live bubble uses the phone screen.',
    compass => 'The live compass uses the phone screen.',
    lightCheck || metalSweep || altimeter || chargingPower || stepCounter => 'The live reading uses the phone screen.',
    documents => 'The Office editor has its own window on Haley\'s screen.',
    pictures => 'The full picture view and Android picker need Haley’s screen.',
    backup => 'The backup passphrase is typed on Haley’s screen, never spoken.',
    move => 'Copying data from the old Haley needs a file and a private review on the screen.',
    _ => null,
  };

  /// The page the owner named, or null. Longest name wins ("wake settings" over "settings").
  static AppPage? named(String text) {
    final t = ' ${text.toLowerCase().replaceAll(RegExp(r"[^a-z0-9 -]"), ' ').replaceAll(RegExp(r'\s+'), ' ').trim()} ';
    AppPage? best;
    var len = 0;
    for (final p in values) {
      if (p == AppPage.starterFiles) continue; // Explicit owner view request only.
      for (final w in [p.name.toLowerCase(), ...p.words]) {
        if (w.length > len && t.contains(' $w ')) {
          best = p;
          len = w.length;
        }
      }
    }
    return best;
  }
}

/// What the app shows; the home screen implements it at startup.
abstract interface class HaleyAppHost {
  /// Opens the page; false when it cannot be shown now (no screen in front).
  Future<bool> openPage(AppPage page);
}

/// Optional host for opening a search in Haley's settings without changing a setting.
abstract interface class HaleySettingHost {
  Future<bool> openSetting(String title);
}

sealed class AppCommand {
  const AppCommand();
}

final class OpenPage extends AppCommand {
  const OpenPage(this.page, {this.setting});
  final AppPage page;
  final String? setting;
}

final class ChooseModel extends AppCommand {
  const ChooseModel(this.id);

  /// nemotron, gemma, auto, or other (switch to the one not in use).
  final String id;
}

final class ChatModelStatus extends AppCommand {
  const ChatModelStatus();
}

final class SetVoicePace extends AppCommand {
  const SetVoicePace(this.direction);
  final String direction;
}

final class SearchLocalMemory extends AppCommand {
  const SearchLocalMemory(this.query);
  final String query;
}

abstract interface class HaleyMemorySearchHost {
  Future<bool> openLocalMemorySearch(String query);
}

final class WakeListeningStatus extends AppCommand {
  const WakeListeningStatus();
}

final class SetMic extends AppCommand {
  const SetMic(this.pause);
  final bool pause;
}

final class ToolOutcome {
  const ToolOutcome(this.ok, this.note, {this.waitForOwner = false});
  final bool ok;
  final String note;
  final bool waitForOwner;
}

class HaleyAppControl {
  HaleyAppControl({MethodChannel? channel, Future<OwnerMemory> Function()? memory})
      : _channel = channel ?? const MethodChannel('haley/app_control'),
        _memoryOpener = memory;

  static final instance = HaleyAppControl();

  final MethodChannel _channel;
  final Future<OwnerMemory> Function()? _memoryOpener;
  OwnerMemory? _memory;

  /// Set by the home screen while it is alive.
  HaleyAppHost? host;

  String? _pendingChallenge;
  MemorySource _pendingSource = MemorySource.ownerVoice;

  static const actions = <String>{
    'app_switch_tab',
    'app_open_settings',
    'app_swap_model',
    'app_set_mic_paused',
    'app_patch_memory',
  };

  /// Compact planner block.
  static const prompt = "Haley app actions (Haley's own app only):\n"
      '- app_switch_tab {"section": "tasks|calendar|notes|history|new chat"}\n'
      '- app_open_settings {"page": "settings|haley settings|permissions|wake|voice|memory|workflows|documents|pictures|audio"}\n'
      '- app_swap_model {"model": "gemma|nemotron|auto|other"}\n'
      '- app_set_mic_paused {"paused": true|false}  // background wake microphone\n'
      '- app_patch_memory {"subject": "<what>", "value": "<new value>"}  // reads back; owner says yes';

  static final _localModelStatus = RegExp(
    r'^(?:what|which) (?:local |offline )?(?:chat )?model (?:is active|is selected|are (?:you|we) using|am i using|will you use)(?: now)?$',
  );
  static final _explicitModelChange = RegExp(
    r'^(?:use|(?:switch|change|swap) to) (?:the )?(gemma|nemotron|other|auto|automatic)(?: (?:chat )?model)?(?: instead)?$',
  );

  static AppCommand? matchHomeModel(String text) {
    final t = text.toLowerCase().trim()
        .replaceFirst(RegExp(r'^(?:(?:hey )?haley[ ,]+|please )+'), '')
        .replaceFirst(RegExp(r'[.!?]+$'), '').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (_localModelStatus.hasMatch(t)) return const ChatModelStatus();
    if (RegExp(r'^let (?:haley|you) (?:pick|choose) the model$').hasMatch(t)) return const ChooseModel('auto');
    final id = _explicitModelChange.firstMatch(t)?.group(1);
    if (id == 'automatic') return const ChooseModel('auto');
    return id == null ? null : ChooseModel(id);
  }

  Future<HaleyTurnResult?> answerHomeModel(String text, {required bool direct}) async {
    final c = matchHomeModel(text);
    if (c == null) return null;
    if (c is ChooseModel && !direct) {
      return HaleyTurnResult('Ask me to switch the model on its own so I know which one you want.');
    }
    return HaleyTurnResult((await _do(c)).note);
  }

  static final _verbOpen = RegExp(r'^(?:please\s+|haley\s*,?\s+)*(?:open|show(?: me)?|go to|take me to|bring up|pull up|switch to|start)\s+(?:the\s+|my\s+)?(.+?)(?:\s+(?:page|screen|tab|section))?[.!?]*$',
      caseSensitive: false);
  static final _model = RegExp(
      r'\b(?:switch|change|swap|use|pick|choose|try)\s+(?:to\s+)?(?:the\s+|a\s+|an\s+|my\s+|your\s+)?(other|different|another|new|gemma|nemotron)\b.*\bmodel\b|\b(?:use|switch to|change to|swap to)\s+(?:the\s+)?(gemma|nemotron)\b|\b(?:switch|change|swap)\s+(?:the\s+|my\s+|your\s+|her\s+)?(?:chat\s+|language\s+|ai\s+)?model\b|\b(?:let\s+haley|let\s+you)\s+(?:pick|choose)\s+the\s+model\b|\b(?:automatic|auto)\s+model\b',
      caseSensitive: false);
  static final _micPause = RegExp(
      r'^(?:(?:pause|mute|turn off) (?:the |your )?(?:mic|microphone|background listening|wake (?:word|phrase))|stop listening (?:in the background|for the wake (?:word|phrase)))$',
      caseSensitive: false);
  static final _micResume = RegExp(
      r'^(?:(?:resume|unpause|unmute|turn on) (?:the |your )?(?:mic|microphone|background listening|wake (?:word|phrase)|listening)|start listening again|listen again)$',
      caseSensitive: false);

  // Asked for by what it does, with no "open" (emulator, Dec 12: "bring my Haley over" went to the
  // chat model). The page asks for the file and the words; nothing happens by voice alone.
  static final _lead = RegExp(r"^(?:(?:hey |ok(?:ay)? )?haley[ ,]+|please |(?:can|could|will|would) you |i(?: want|'d like| would like| need) (?:you )?to |let'?s |help me )+", caseSensitive: false);
  static final _trail = RegExp(r'(?:[ ,]+(?:please|now|for me))*[.!?]*$', caseSensitive: false);
  static const _hers = r"(?:(?:my |your |the |all )*(?:haley(?:'?s)?(?: (?:memory|memories|settings|skills|workflows|data))?|memory|memories|settings|skills|workflows)|yourself|everything you know)";
  static final _backup = RegExp('^(?:back ?up $_hers|(?:make|create|save|do) (?:a |an? new )?back ?up(?: (?:of|for) $_hers)?|restore (?:(?:my |the |a |your )*back ?up|$_hers)(?: from (?:(?:my |a |the |your )*back ?up)(?: file)?)?|import (?:my |the |a )*back ?up)\$', caseSensitive: false);
  static final _move = RegExp(r'^(?:bring|move|transfer|import|carry) (?:my |the |your )?(?:old |other )?(?:haley|yourself)(?: over| across| in)?(?: (?:here|(?:to|into|from|onto) (?:the |my |a |an )?(?:new |old |other |another )?(?:haley|app|copy|phone|one|install)))?$', caseSensitive: false);

  static AppPage? sealedPage(String said) {
    final deed = said.trim().replaceAll('’', "'").replaceAll(RegExp(r'\s+'), ' ').replaceFirst(_lead, '').replaceFirst(_trail, '');
    if (_backup.hasMatch(deed)) return AppPage.backup;
    if (_move.hasMatch(deed)) return AppPage.move;
    // Opens the review only; never replay the erase words or type ERASE.
    if (RegExp(r'^(?:(?:open|show) (?:the )?erase review|erase (?:all )?(?:(?:my|your|the) )?haley data)$',
        caseSensitive: false).hasMatch(deed)) return AppPage.settings;
    return null;
  }

  static final _pageWord = RegExp(r'\b(?:page|screen|section)s?\b', caseSensitive: false);
  static final _otherDeed = RegExp(
      r"\b(?:not|don'?t|never|close|leave|exit|hide|delete|remove|clear|lock|read|back|off|on|in|from|why|how|what|who|when|where|which|is|are|was|does|did|share|send|print|make|add)\b",
      caseSensitive: false);

  /// One of her pages called a page, in any wording: "pull up my models page", "get me the memory
  /// screen", "can I have a look at my skills page" (owner's phone, Dec 12). Only when little else is
  /// said; what is asked for ON a page stays with whoever does it.
  static AppPage? pageNamed(String said) {
    final words = said.trim().replaceFirst(_lead, '').replaceFirst(_trail, '');
    if (!_pageWord.hasMatch(words) || _otherDeed.hasMatch(words) || words.split(RegExp(r'\s+')).length > 9) return null;
    final page = AppPage.named(words.replaceAll(_pageWord, ' ')) ?? AppPage.named(words);
    return page == AppPage.calendar ? null : page;
  }

  /// What the owner asked the app to do, or null when the turn is not for app control.
  static final _memorySearch = RegExp(
      r"^(?:(?:hey )?haley[ ,]+|please |(?:can|could) you )*(?:search|look through) "
      r"(?:my |your |our |haley's )?(?:memory|memories|conversation history|(?:past |saved )?conversations) for (.+?)"
      r"(?: please)?[.!?]*$", caseSensitive: false);

  static bool wantsLocalMemorySearch(String text) => _memorySearch.hasMatch(text.trim());

  static final _wakeSetup = RegExp(
    r"^(?:change|set|choose|train|record) (?:(?:a|an|my|your|the|new|custom|different) )*wake (?:word|phrase)(?: to [\p{L}\p{N}' -]{1,40})?$",
    caseSensitive: false, unicode: true,
  );
  static bool wantsWakePhraseSetup(String text) => _wakeSetup.hasMatch(
      text.trim().replaceAll(RegExp(r'\s+'), ' ').replaceFirst(_lead, '').replaceFirst(_trail, ''));

  /// A fresh conversation, however it is put: "start a new chat", "forget our conversation and
  /// start over", "let's change the subject", "clear the chat", "wipe what we talked about", "begin
  /// a fresh conversation". Owner, Dec 30: "forget our conversation and start a new chat" went to
  /// the screen agent. Only the conversation's context is meant, never memory or history: "forget
  /// my address" and "delete my chat history" are not this.
  static bool wantsFreshChat(String text) {
    final t = text.toLowerCase().replaceAll(RegExp("[’']"), '').replaceAll(RegExp(r'[^a-z ]'), ' ').replaceAll(RegExp(r' +'), ' ').trim()
        .replaceFirst(RegExp(r'^(?:hey |ok |okay )?(?:haley )?(?:please |can you |could you |would you |lets |let us |i want to |id like to |i would like to )*'), '');
    if (RegExp(r'(?:history|memory|memories|log|logs|messages? (?:to|from)|whatsapp|discord|messenger|sms|text messages?)').hasMatch(t)) return false;
    const thing = r'(?:(?:the|this|our|my|a|an|that) )?(?:(?:new|fresh|clean|whole|current) )?(?:chat|conversation|convo|discussion|context|topic|subject|slate|thread|what we (?:talked|were talking|said|discussed)(?: about)?)';
    final clause = RegExp('^(?:(?:start|begin|open|make|have)(?: up)?(?: a| an)? (?:new|fresh|clean|another)(?: chat| conversation| convo| topic| thread)|(?:new|fresh)(?: chat| conversation| convo| topic)|(?:forget|clear|reset|wipe|erase|end|drop|close|restart|refresh|change)(?: out)? $thing|start (?:over|again|fresh)(?: with (?:a )?(?:new|fresh) (?:chat|conversation))?|wipe the slate(?: clean)?|clean slate)(?: please)?\$');
    final parts = t.split(RegExp(r' (?:and then|and|then) '));
    return parts.isNotEmpty && parts.every((p) => clause.hasMatch(p.trim()));
  }

  static AppCommand? match(String text) {
    final t = text.trim();
    if (t.isEmpty) return null;
    if (_memorySearch.firstMatch(t) case final memory?) {
      // Claim the request even if the terms are too long or empty. It must
      // not become a web search for a possibly private value.
      final q = memory[1]!.trim().replaceFirst(RegExp(r'^the +', caseSensitive: false), '');
      return SearchLocalMemory(q.length <= 120 ? q : '');
    }
    if (t.length > 200) return null;
    if (wantsWakePhraseSetup(t)) return const OpenPage(AppPage.wake);
    if (wantsFreshChat(t)) return const OpenPage(AppPage.newChat);
    // Without a subject or new value, open the existing editor rather than
    // asking a model to infer a change. Phrased corrections still use memory.
    if (RegExp(r'^(?:edit|manage) (?:my |your |the )?(?:memory|memories)$',
        caseSensitive: false).hasMatch(t.replaceAll(RegExp(r'\s+'), ' ')
            .replaceFirst(_lead, '').replaceFirst(_trail, ''))) {
      return const OpenPage(AppPage.memory);
    }
    if (wantsResumeDocument(t)) return const OpenPage(AppPage.documents);
    if (wantsSpiritLevel(t)) return const OpenPage(AppPage.spiritLevel);
    if (wantsCompass(t)) return const OpenPage(AppPage.compass);
    // A request to grant app access goes to the existing user-controlled
    // Permissions screen. Matching it never changes a switch or grants access.
    if (RegExp(
      r'^(?:please )?(?:set up (?:my |your |haley(?:s)? )?permissions|'
      r'(?:allow|enable|grant) (?:the )?(?:camera|microphone|location|calendar|contacts|notifications|photos) permission)'
      r'[.!?]*$',
      caseSensitive: false,
    ).hasMatch(t)) {
      return const OpenPage(AppPage.permissions);
    }
    // This explicit prefix cannot turn on a setting or run a similarly named task.
    final setting = RegExp(
      r'^(?:please )?(?:find|show me|open) (?:the )?setting (.{1,100}?)[.!?]*$',
      caseSensitive: false,
    ).firstMatch(t)?.group(1)?.trim();
    if (setting != null && setting.isNotEmpty) {
      return OpenPage(AppPage.settings, setting: setting);
    }
    final model = matchHomeModel(t);
    if (model != null) return model;
    if (RegExp(r"^(?:are you listening(?: now)?|are you listening for (?:your name|the wake phrase)|"
        r"is (?:the |your )?wake (?:microphone|listener) (?:on|listening|active))[?.!]*$",
        caseSensitive: false).hasMatch(t)) {
      return const WakeListeningStatus();
    }
    final pace = RegExp(r'^(?:please )?(?:speak|talk) (?:(slower|faster)|at (?:the )?normal speed)(?: please)?[?.!]*$',
        caseSensitive: false).firstMatch(t);
    if (pace != null) return SetVoicePace(pace[1]?.toLowerCase() ?? 'normal');
    final mic = t.replaceAll(RegExp(r'\s+'), ' ').replaceFirst(_lead, '').replaceFirst(_trail, '').trim();
    if (_micResume.hasMatch(mic)) return const SetMic(false);
    if (_micPause.hasMatch(mic)) return const SetMic(true);
    final m = _model.firstMatch(t);
    if (m != null) {
      final id = (m.group(1) ?? m.group(2) ?? '').toLowerCase();
      if (RegExp(r'\b(auto|automatic|pick|choose)\b', caseSensitive: false).hasMatch(t) && id.isEmpty) {
        return const ChooseModel('auto');
      }
      // No model named ("change my chat model"): Model selection opens and the owner picks. A guess
      // changed the model on each try, so the planner flipped it back and forth (Dec 30).
      if (id != 'gemma' && id != 'nemotron') return const OpenPage(AppPage.models);
      return ChooseModel(id);
    }
    // "Run the model picker again": the model page opens, where Re-run asks before it
    // replaces the owner's choices (owner, Dec 8). Nothing changes by voice alone.
    if (RegExp(r'\b(?:re-?run|run|redo)\b.*\bmodel picker\b|\bpick (?:the )?(?:best )?models? again\b',
        caseSensitive: false).hasMatch(t)) {
      return const OpenPage(AppPage.models);
    }
    final sealed = sealedPage(t);
    if (sealed != null) return OpenPage(sealed);
    if (RegExp(r'^(?:please )?(?:change|pick|choose) (?:your|haley.?s|a different) voice[.!?]*$|^use a different voice[.!?]*$', caseSensitive: false).hasMatch(t)) {
      return const OpenPage(AppPage.voice);
    }
    final o = _verbOpen.firstMatch(t);
    if (o != null) {
      final target = o.group(1)!.trim();
      final page = AppPage.named(target);
      // "Open my calendar" means the phone's calendar app (owner, Dec 7). Haley's own
      // calendar sheet opens only when it is named as hers ("Haley's calendar", "local calendar").
      if (page == AppPage.calendar && !RegExp(r"\b(?:haley'?s?|local|reminders?)\b", caseSensitive: false).hasMatch(target)) {
        return null;
      }
      // Only a short page name: "show me my notes about the garage" stays with notes search.
      if (page != null && (target.toLowerCase() == page.title.toLowerCase() || target.split(RegExp(r"\s+")).length <= 3)) return OpenPage(page);
    }
    final meant = pageNamed(t) ?? _pageMeant(t);
    return meant == null ? null : OpenPage(meant);
  }

  static final _aPage = RegExp(r'\b(?:page|screen|tab|section|menu|settings|permissions)\b');
  static const _nothingMore = {
    'please', 'haley', 'haleys', 'hey', 'ok', 'okay', 'can', 'could', 'would', 'will', 'you', 'your', 'i', 'id', 'im', 'like', 'want', 'wanna', 'need', 'to', 'let', 'lets',
    'me', 'us', 'my', 'the', 'a', 'up', 'out', 'for', 'on', 'over', 'back', 'in', 'into', 'now', 'again', 'just', 'quickly', 'real', 'quick', 'page', 'screen', 'tab', 'section', 'menu',
    'see', 'look', 'looking', 'at', 'view', 'check', 'open', 'show', 'pull', 'bring', 'get', 'go', 'take', 'jump', 'head', 'switch', 'put', 'give', 'display', 'launch',
    'load', 'start', 'visit', 'navigate', 'find', 'where', 'wheres', 'is', 'are',
  };

  /// One of her pages and nothing else in the sentence, however it is put: "pull up my models page",
  /// "let me see the permissions screen", "where is your voice page". No verb has to be known for it.
  static AppPage? _pageMeant(String said) {
    final t = said.toLowerCase().replaceAll(RegExp("[’']"), '').replaceAll(RegExp('[^a-z0-9 -]'), ' ').replaceAll(RegExp(' +'), ' ').trim();
    if (!_aPage.hasMatch(t) || RegExp(r'\bon (?:the |my )?screen$').hasMatch(t)) return null;
    final page = AppPage.named(t);
    // The calendar is the phone's own app unless it is named as hers (above).
    if (page == null || page == AppPage.calendar) return null;
    final names = [page.name.toLowerCase(), ...page.words]..sort((a, b) => b.length.compareTo(a.length));
    final rest = ' $t '.replaceFirst(' ${names.firstWhere((n) => ' $t '.contains(' $n '))} ', ' ');
    return rest.trim().split(' ').every((w) => w.isEmpty || _nothingMore.contains(w)) ? page : null;
  }

  /// Goals for the planner's app tool group: a plain command, or a goal that names Haley's own controls.
  static bool wantsGoal(String goal) =>
      match(goal) != null ||
      RegExp(r"\b(?:chat model|the model|microphone|mic|haley'?s? (?:app|settings|screen)|settings page|tab|section)\b",
              caseSensitive: false)
          .hasMatch(goal);

  /// Voice (HaleyIntercepts): a waiting memory read-back is answered first.
  bool wants(String text) => _pendingChallenge != null || match(text) != null;

  /// View only; neither a named action string nor the planner can export or edit these.
  Future<HaleyTurnResult> openStarterFiles() async =>
      HaleyTurnResult((await _do(const OpenPage(AppPage.starterFiles))).note);

  /// Recovery phrases only open the same fixed review page; the protected inputs are
  /// never accepted as part of this route. The card brings the app forward first.
  Future<HaleyTurnResult?> answerSealedPage(String text, {required bool withoutScreen}) async {
    final page = sealedPage(text);
    if (page == null) return null;
    if (withoutScreen) {
      final reason = page == AppPage.settings
          ? 'Erasing Haley requires typing ERASE on the About Haley screen. Nothing was erased.'
          : page.cardScreenReason;
      return HaleyTurnResult('${reason == null ? "" : "$reason "}Opening ${page.title}.',
          result: {'launch': 'haley-app', 'words': 'open ${page.title.toLowerCase()}'});
    }
    return HaleyTurnResult((await _do(OpenPage(page))).note);
  }

  Future<HaleyTurnResult?> answer(String text, {bool withoutScreen = false, bool launchAllowed = true}) async {
    if (_pendingChallenge != null) return HaleyTurnResult(await _answerMemory(text));
    final sealed = sealedPage(text);
    if (sealed != null) {
      if (withoutScreen && !launchAllowed) return const HaleyTurnResult('Unlock your phone to open that private review.');
      return answerSealedPage(text, withoutScreen: withoutScreen);
    }
    final c = match(text);
    if (c == null) return null;
    if (c is OpenPage && c.page == AppPage.newChat) {
      const private = {'privateRead': true};
      if (HaleyExperience.locked || !launchAllowed) {
        return const HaleyTurnResult('Unlock your phone to start a new chat.', result: private);
      }
      if (Zone.current[HaleyDocumentTools.turnKey] != null ||
          Zone.current[#haleyScreenSeveralSteps] == true) {
        return const HaleyTurnResult('Ask for a new chat separately.', result: private);
      }
      final opened = withoutScreen ? true : await host?.openPage(AppPage.newChat) == true;
      if (!opened || HaleyExperience.locked || !await HaleyChatBoundary.startNew()) {
        return const HaleyTurnResult('I could not start a new chat right now.', result: private);
      }
      return const HaleyTurnResult('Started a new chat. Your saved history is unchanged.', result: private);
    }
    if (wantsWakePhraseSetup(text)) {
      if (HaleyExperience.locked || !launchAllowed) {
        return const HaleyTurnResult('Unlock your phone to set up a new wake phrase.');
      }
      const steps = 'If background wake is running, stop it here first. Enter the new phrase and tap Test phrase to record a trial. Your wake phrase has not changed.';
      if (withoutScreen) {
        return const HaleyTurnResult('Opening Wake phrase settings. $steps',
            result: {'launch': 'haley-app', 'words': 'open wake phrase settings'});
      }
      final opened = await _do(const OpenPage(AppPage.wake));
      return HaleyTurnResult(opened.ok ? 'Opened Wake phrase settings. $steps' : opened.note);
    }
    if (c is OpenPage && c.page.isPrivateMemoryView) {
      if (HaleyExperience.locked || !launchAllowed) {
        return HaleyTurnResult('Unlock your phone to open ${c.page.title}.');
      }
      if (withoutScreen) {
        return switch (c.page) {
          AppPage.conversation => const HaleyTurnResult('Opening Conversation history.',
              result: {'launch': 'haley-app', 'words': 'open conversation history'}),
          _ => const HaleyTurnResult('Opening Memory so you can review or edit it.',
              result: {'launch': 'haley-app', 'words': 'open memory'}),
        };
      }
      return HaleyTurnResult((await _do(c)).note);
    }
    if (c is SearchLocalMemory) {
      if (HaleyExperience.locked || !launchAllowed) {
        return const HaleyTurnResult('Unlock your phone to search your local memory.', result: {'privateRead': true});
      }
      if (Zone.current[HaleyDocumentTools.turnKey] != null ||
          Zone.current[#haleyScreenSeveralSteps] == true) {
        return const HaleyTurnResult('Ask to search your local memory separately.', result: {'privateRead': true});
      }
      if (c.query.isEmpty) {
        return const HaleyTurnResult('Use a shorter search in the Memory hub. Nothing was sent online.', result: {'privateRead': true});
      }
      if (withoutScreen) {
        return HaleyTurnResult('Opening your local memory search.',
            result: {'launch': 'haley-app', 'words': text, 'privateRead': true});
      }
      return HaleyTurnResult((await _do(c)).note, result: const {'privateRead': true});
    }
    if (c is SetVoicePace && (HaleyExperience.locked || (withoutScreen && !launchAllowed))) {
      return const HaleyTurnResult('Unlock your phone to change my reply speed.');
    }
    if (withoutScreen && c is OpenPage && c.setting == null && c.page.cardScreenReason != null) {
      if (!launchAllowed) return const HaleyTurnResult('Unlock your phone to open that screen.');
      return HaleyTurnResult('${c.page.cardScreenReason} Opening ${c.page.title}.',
        result: {'launch': 'haley-app', 'words': text});
    }
    if (wantsResumeDocument(text)) {
      if (!launchAllowed) {
        return const HaleyTurnResult('Unlock your phone to choose your document.');
      }
      final opened = await _do(c);
      return HaleyTurnResult(opened.ok
          ? 'Opened Documents. Choose the résumé file you want to open.'
          : opened.note);
    }
    return HaleyTurnResult((await _do(c)).note);
  }

  /// Planner actions.
  Future<ToolOutcome> run(TaskStep step) async {
    final p = step.params;
    String str(String k) => (p[k] ?? '').toString().trim();
    switch (step.action) {
      case 'app_switch_tab':
      case 'app_open_settings':
        final page = AppPage.named(str(step.action == 'app_switch_tab' ? 'section' : 'page'));
        if (page == null) return const ToolOutcome(false, 'Haley has no page by that name.');
        if (page == AppPage.newChat) return const ToolOutcome(false, 'Ask directly to start a new chat.');
        return _do(OpenPage(page));
      case 'app_swap_model':
        final id = str('model').toLowerCase();
        if (!const {'gemma', 'nemotron', 'auto'}.contains(id)) {
          // Which one is the owner's to pick: the page opens, and the task waits for them.
          final opened = await _do(const OpenPage(AppPage.models));
          return ToolOutcome(opened.ok, opened.ok ? 'Model selection is open. Pick the chat model you want there.' : opened.note,
              waitForOwner: true);
        }
        return _do(ChooseModel(id));
      case 'app_set_mic_paused':
        final v = p['paused'];
        return _do(SetMic(v == true || '$v'.toLowerCase() == 'true'));
      case 'app_patch_memory':
        return _patchMemory(str('subject'), str('value'), MemorySource.ownerTyped);
    }
    return ToolOutcome(false, 'Unknown app action ${step.action}.');
  }

  Future<ToolOutcome> _do(AppCommand c) async {
    switch (c) {
      case OpenPage(:final page, :final setting):
        final h = host;
        if (setting != null) {
          if (h is HaleySettingHost && await (h as HaleySettingHost).openSetting(setting)) {
            return const ToolOutcome(true, 'I opened the matching Settings view.');
          }
          return const ToolOutcome(false, "I couldn't open Settings right now. Bring Haley to the front and ask again.");
        }
        if (h == null || !await h.openPage(page)) {
          return ToolOutcome(false, "I can't open ${page.title} right now. Bring Haley to the front and ask again.");
        }
        return ToolOutcome(true, 'Opened ${page.title}.');
      case ChatModelStatus():
        final info = await _invoke<Map<Object?, Object?>>('models');
        final next = info?['chat'];
        final pref = info?['preferred'];
        if ((!const {'gemma', 'nemotron', 'bundled'}.contains(next) && !'$next'.startsWith('own-')) ||
            !const {'gemma', 'nemotron', 'auto'}.contains(pref)) {
          return const ToolOutcome(false, 'I could not read the offline chat model selection.');
        }
        final preference = pref == 'auto' ? 'Automatic' : _modelName(pref as String);
        final resident = info?['residentChat'];
        final loaded = resident is String && (const {'gemma', 'nemotron', 'bundled', 'installed'}.contains(resident) || resident.startsWith('own-'))
            ? 'Loaded offline chat model: ${_modelName(resident)}.'
            : 'I do not have a verified offline chat model loaded right now.';
        return ToolOutcome(true, '$loaded Offline chat preference: $preference. '
            'Next offline chat candidate: ${_modelName(next as String)}.');
      case ChooseModel(:final id):
        return _chooseModel(id);
      case SetVoicePace(:final direction):
        final value = await _invoke<int>('setVoicePace', {'direction': direction});
        return value == null || value < 70 || value > 130
            ? const ToolOutcome(false, 'I could not change the speed of my on-device replies.')
            : ToolOutcome(true, value == 100
                ? 'My on-device replies are set to normal speed.'
                : 'My on-device replies are set to $value percent of normal speed.');
      case SearchLocalMemory(:final query):
        final h = host;
        final ok = h is HaleyMemorySearchHost && await (h as HaleyMemorySearchHost).openLocalMemorySearch(query);
        return ok
            ? const ToolOutcome(true, 'I opened your local memory results.')
            : const ToolOutcome(false, 'I could not open local memory search here. Nothing was sent online.');
      case WakeListeningStatus():
        final r = await _invoke<String>('wakeListening');
        return switch (r) {
          'LISTENING' => const ToolOutcome(true, 'The background microphone is listening for the wake phrase.'),
          'PAUSED' => const ToolOutcome(true, 'Listening for the wake phrase is paused.'),
          'OFF' => const ToolOutcome(true, 'Listening for the wake phrase is off.'),
          'BLOCKED' => const ToolOutcome(true, 'I am not listening for the wake phrase right now. Check microphone access, that I am your default assistant, and Wake phrase settings.'),
          'WAITING' => const ToolOutcome(true, 'Wake listening is enabled, but the background microphone is not receiving audio right now.'),
          'NOT_RUNNING' => const ToolOutcome(true, 'Wake listening is enabled, but the background listener is not running.'),
          _ => const ToolOutcome(false, 'I could not check the background microphone right now.'),
        };
      case SetMic(:final pause):
        final r = await _invoke<String>('mic', {'pause': pause});
        return switch (r) {
          'PAUSED' => const ToolOutcome(true, 'The background microphone is paused. Tap Resume in the notification, or ask me here, to listen again.'),
          'LISTENING' => const ToolOutcome(true, 'I am listening for the wake phrase again.'),
          'RESUMING' => const ToolOutcome(true, 'I asked Android to resume listening for the wake phrase.'),
          'WAITING' => const ToolOutcome(false, 'Wake is on, but I am not receiving audio yet.'),
          'BLOCKED' => const ToolOutcome(false, 'Android is not letting me listen right now. Check Wake phrase settings.'),
          'NOT_RUNNING' || 'NEEDS_WAKE_SCREEN' => const ToolOutcome(false, 'Wake is not listening yet. Wake from other apps needs me as your default assistant; then open Wake phrase settings and tap Start.'),
          'LOCKED' => const ToolOutcome(false, 'Unlock your phone to change wake listening.'),
          'PAUSED_NOW' => const ToolOutcome(false, 'Wake is paused now, but I could not save that pause.'),
          'PAUSE_HELD' => const ToolOutcome(false, 'I could not resume wake. It is still paused.'),
          'ALREADY' => ToolOutcome(true, pause ? 'The background microphone is already paused.' : 'I am already listening.'),
          'OFF' => const ToolOutcome(true, 'Background listening is off, so the microphone is not in use. Turn it on in Wake phrase settings.'),
          _ => const ToolOutcome(false, 'The microphone control is not available in this build.'),
        };
    }
  }

  static String _modelName(String id) => switch (id) {
        'gemma' => 'Gemma',
        'nemotron' => 'Nemotron',
        'bundled' => 'the built-in model',
        'installed' => 'an installed local model',
        _ when id.startsWith('own-') => 'a model you added',
        _ => 'automatic choice',
      };

  Future<ToolOutcome> _chooseModel(String id) async {
    final info = await _invoke<Map<Object?, Object?>>('models');
    if (info == null) return const ToolOutcome(false, 'Model choice is not available in this build.');
    final present = <String>{
      for (final m in (info['models'] as List? ?? const []).whereType<Map>())
        if (m['present'] == true) '${m['id']}',
    };
    var want = id;
    if (want == 'other') {
      final now = '${info['chat']}';
      final others = present.where((m) => m != now).toList();
      if (others.isEmpty) {
        return ToolOutcome(true, present.isEmpty
            ? 'Only the built-in model is on this phone. Model Vault can add Gemma or Nemotron.'
            : 'Only ${_modelName(present.first)} is available as a candidate for the next offline chat.');
      }
      want = others.first;
    }
    if (want != 'auto' && !present.contains(want)) {
      return ToolOutcome(false, '${_modelName(want)} is not on this phone yet. Model Vault can set it up.');
    }
    if (info['locked'] == true) return const ToolOutcome(false, 'Unlock your phone before changing the chat model.');
    // The same places as Model selection, with its offer and its way back.
    final said = await HaleyModelPickVoice.instance.use('chat', want);
    if (said != null) return ToolOutcome(true, said);
    final r = await _invoke<String>('setModel', {'id': want});
    if (r == 'LOCKED') return const ToolOutcome(false, 'Unlock your phone before changing the offline chat model.');
    if (r != 'OK') return const ToolOutcome(false, 'I could not change the model.');
    return ToolOutcome(true, want == 'auto'
        ? 'I will pick the chat model for this phone by myself again.'
        : 'Selected ${_modelName(want)} for the next offline chat, if it passes verification when loaded.');
  }

  Future<OwnerMemory> _mem() async =>
      _memory ??= await (_memoryOpener?.call() ?? OwnerMemory.openBackend(ChannelMemoryBackend()));

  Future<ToolOutcome> _patchMemory(String subject, String value, MemorySource source) async {
    if (subject.isEmpty || value.isEmpty) return const ToolOutcome(false, 'app_patch_memory needs subject and value.');
    final m = await _mem();
    // A fact already kept is changed; a new one is remembered. Both read back first.
    var ask = await m.handle('change my $subject to $value', source);
    if (m.pendingChallenge == null) ask = await m.handle('remember that my $subject is $value', source);
    final challenge = m.pendingChallenge;
    if (ask == null || challenge == null) return ToolOutcome(false, ask ?? 'I could not start that memory change.');
    _pendingChallenge = challenge;
    _pendingSource = source;
    return ToolOutcome(true, ask, waitForOwner: true);
  }

  Future<String> _answerMemory(String text) async {
    final challenge = _pendingChallenge;
    _pendingChallenge = null;
    final m = await _mem();
    return m.answer(text, source: _pendingSource, challenge: challenge, dedicatedTurn: true);
  }

  /// A new goal, cancel or Emergency Stop drops a waiting read-back.
  void cancelPending() => _pendingChallenge = null;
  bool get hasPending => _pendingChallenge != null;

  Future<T?> _invoke<T>(String method, [Object? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}
