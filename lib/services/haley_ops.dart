// What serves each skill, by a fixed id (one-turn design, W3.1).
//
// The skill book says what Haley can do and how people ask for it. This says which piece of her
// does it, so a skill picked by a rule or by the router can be run by its id instead of sending
// the words round every route again. `via` in the skill book stays as help text.
//
// Pure Dart on purpose, like the skill book. test/haley_ops_test.dart fails when a built skill has
// nothing that serves it, when something here serves nothing, or when a shared answerer has no id.
import 'haley_skill_book.dart';

/// What became of a request. One set of results for every way in.
enum TurnState {
  /// Not this one's request; the next may try. Nothing was started.
  notMine,

  /// A question is out, and nothing happens until the owner answers it.
  waiting,
  done,

  /// Refused or stopped before anything left the phone or changed.
  notSent,

  /// It was started and its result could not be confirmed.
  unknown,
  failed,

  /// It answered, and has not been taught to say which of the others it was. Never counted as done
  /// and never tried again elsewhere.
  unreported,
}

final class HaleyOutcome {
  const HaleyOutcome(this.state, {this.op = '', this.skill, this.details = const {}, this.spoken = '', this.choices = const [], this.extra = const {}});
  static const notMine = HaleyOutcome(TurnState.notMine);

  final TurnState state;
  final String op, spoken;
  final String? skill;

  /// What it was done with: a name, a time, a file. Compared by the parity record and tied to a yes.
  final Map<String, Object?> details;
  final List<String> choices;

  /// What the surface shows or opens (today's `launch`, `kind`, `id`, ...).
  final Map<String, Object?> extra;

  /// Only a request that nothing has touched may be offered to another route.
  bool get mayTryNext => state == TurnState.notMine;

  /// Only this teaches her anything.
  bool get worked => state == TurnState.done;

  /// What the card and the screen still read today (a loose map beside the words).
  Map<String, Object?> get asResult => {
        ...extra,
        if (state != TurnState.unreported) 'outcome': state.name,
        if (choices.isNotEmpty) 'choices': choices,
      };

  /// An answer from a route that still returns words and a loose map. The words are never read to
  /// guess the state.
  factory HaleyOutcome.of(String op, String? spoken, Map<String, Object?>? result) {
    if (spoken == null) return notMine;
    final said = result?['outcome'], choices = result?['choices'];
    return HaleyOutcome(
      switch (said) {
        'done' => TurnState.done,
        'waiting' => TurnState.waiting,
        'notSent' => TurnState.notSent,
        'unknown' => TurnState.unknown,
        'failed' => TurnState.failed,
        _ => TurnState.unreported,
      },
      op: op,
      spoken: spoken,
      choices: choices is List ? [for (final c in choices) '$c'] : const [],
      extra: {for (final e in (result ?? const <String, Object?>{}).entries) if (e.key != 'outcome' && e.key != 'choices') e.key: e.value},
    );
  }
}

/// What running a skill does to the owner's things. Every skill states it (a test fails when one
/// does not), so nothing is read out of a skill's name or title.
enum OpEffect {
  /// Looks and says. Nothing is different afterwards.
  read,

  /// Brings something up, or plays it.
  open,

  /// Changes something, and "undo" puts it back.
  change,

  /// Changes something that "undo" does not put back.
  changeForGood,

  /// Something leaves the phone for someone else, or a call goes out.
  send,

  /// Something is gone afterwards.
  delete,

  /// Costs money.
  spend;

  /// Wants the owner's yes to exactly this, before it happens.
  bool get needsYes => this == send || this == delete || this == spend;
}

/// Where a piece of her can run today.
enum OpPlace { both, screenOnly, cardOnly }

final class HaleyOp {
  const HaleyOp(this.id, this.skills, {this.place = OpPlace.both, this.answerer = false});

  final String id;

  /// Skill ids it serves; `files.*` is every skill under that name. Several may share a skill.
  final List<String> skills;
  final OpPlace place;

  /// One of the shared answerers (haley_first_slice.dart), under the same name.
  final bool answerer;

  bool serves(String skill) =>
      skills.any((s) => s.endsWith('*') ? skill.startsWith(s.substring(0, s.length - 1)) : s == skill);
}

abstract final class HaleyOps {
  static const all = <HaleyOp>[
    // The shared answerers.
    HaleyOp('undo', ['voice.undo', 'files.undo', 'studio.undo_redo'], answerer: true),
    HaleyOp('undo_nothing', ['voice.undo'], answerer: true),
    HaleyOp('given', ['file.shared', 'media.describe'], answerer: true),
    HaleyOp('learned_meaning', ['phone.learned_meaning'], answerer: true),
    HaleyOp('pc_link', ['pc.link'], answerer: true),
    HaleyOp('own_settings', ['app.own_setting'], answerer: true),
    HaleyOp('modes', ['phone.modes'], answerer: true),
    HaleyOp('message_missing', ['phone.messages', 'phone.email'], answerer: true),
    HaleyOp('studio_canvas_edit', [
      'studio.bypass', 'studio.undo_redo', 'studio.node.in.document',
      'studio.node.in.file', 'studio.node.in.scan', 'studio.node.ai.describe',
      'studio.node.ai.image', 'studio.node.ai.audio', 'studio.node.out.play',
      'studio.node.tool.notes', 'studio.node.out.file', 'studio.node.pic.rotate',
    ], answerer: true),
    HaleyOp('scratchpad_open', ['code.scratchpad'], answerer: true, place: OpPlace.cardOnly),
    HaleyOp('code_run', ['code.run'], answerer: true),
    HaleyOp('studio_trigger_request', ['workflow.triggers'], answerer: true),
    HaleyOp('memory_day_recall', ['memory.day_history'], answerer: true),
    HaleyOp('starter_files', ['memory.starter_files'], answerer: true),
    HaleyOp('personality_review', ['personality.evolve'], answerer: true, place: OpPlace.cardOnly),
    HaleyOp('learning_index', ['memory.learned'], answerer: true),
    HaleyOp('local_clock', ['phone.status'], answerer: true),
    HaleyOp('app_install', ['phone.install_app'], answerer: true),
    HaleyOp('dictation', ['phone.dictate'], answerer: true),
    HaleyOp('redmagic', ['phone.redmagic'], answerer: true),
    HaleyOp('file_drop', ['pc.file_drop'], answerer: true),
    HaleyOp('web_download', ['online.download'], answerer: true),
    HaleyOp('multitask_help', ['talk.multi'], answerer: true),
    HaleyOp('who_made_me', ['talk.chat'], answerer: true),
    HaleyOp('screen_move', ['phone.scroll'], answerer: true),
    HaleyOp('nearby', ['near.*'], answerer: true),
    HaleyOp('message_files', ['phone.send_files'], answerer: true, place: OpPlace.screenOnly),
    HaleyOp('photo_trash', ['media.delete_photos'], answerer: true),
    HaleyOp('photo_search', ['media.photo_search', 'media.phone_photos'], answerer: true),
    HaleyOp('sensor_record', ['phone.sensor_record', 'phone.sensor_inventory'], answerer: true),
    HaleyOp('code_reader', ['pic.qr_scan'], answerer: true),
    HaleyOp('online_context', ['online.context'], answerer: true),
    HaleyOp('personal_export', ['export.personal'], answerer: true),
    HaleyOp('circle', ['screen.circle'], answerer: true),
    HaleyOp('live_camera', ['camera.*', 'phone.camera_shot', 'phone.solver'], answerer: true),
    HaleyOp('document_find', ['doc.find_current'], answerer: true),
    HaleyOp('pdf_page', ['doc.pdf_page'], answerer: true),
    HaleyOp('files', ['files.*', 'file.new_text', 'file.find', 'file.folders', 'file.space'], answerer: true),
    HaleyOp('output_history', ['file.output_history', 'media.list'], answerer: true),
    HaleyOp('screenshot', ['phone.screenshot'], answerer: true),
    HaleyOp('shared_files', ['file.shared'], answerer: true, place: OpPlace.screenOnly),
    HaleyOp('read_aloud', ['media.read_aloud', 'media.read_book', 'online.read_page'], answerer: true),
    HaleyOp('document_copy', ['doc.save_copy'], answerer: true),
    HaleyOp('document_translation', ['doc.translate_pdf'], answerer: true),
    HaleyOp('calendar permissions', ['plan.calendar'], answerer: true, place: OpPlace.screenOnly),
    HaleyOp('app control', ['app.open_page', 'app.model', 'app.model_status', 'app.mic', 'sensor.spirit_level', 'sensor.compass_display', 'voice.readiness', 'voice.wake_setup', 'models.selection', 'online.provider_keys', 'backup.*', 'memory.starter_files'],
        answerer: true, place: OpPlace.screenOnly),
    HaleyOp('recording_notes', ['studio.notes'], answerer: true),
    HaleyOp('media_studio', [
      'studio.record', 'studio.stop_recording', 'studio.list', 'studio.delete', 'studio.load', 'studio.play', 'studio.video', 'studio.trim', 'studio.cut',
      'studio.fade', 'studio.normalize', 'studio.edit_last', 'studio.gain', 'studio.loop', 'studio.undo_redo', 'studio.cancel_edit', 'studio.convert',
      'studio.join', 'studio.extract_audio', 'studio.speed', 'studio.rename',
    ], answerer: true),
    HaleyOp('media_control', ['phone.media_control', 'phone.media_in_app', 'phone.media_sleep_timer', 'phone.media_modes'], answerer: true),
    HaleyOp('standard_commands', [
      'plan.place_reminder', 'plan.reminder', 'plan.alarm', 'plan.timer', 'plan.math', 'plan.calendar', 'plan.world_clock', 'phone.parking', 'phone.settings', 'phone.night_light', 'phone.call_answer', 'phone.dnd', 'phone.maps', 'phone.lock',
      'talk.repeat', 'talk.help', 'app.theme', 'online.browse', 'phone.open_app', 'phone.advanced',
    ], answerer: true),
    HaleyOp('dictionary', ['talk.dictionary'], answerer: true),
    HaleyOp('otp_type', ['phone.otp_type'], answerer: true, place: OpPlace.screenOnly),
    HaleyOp('coding', ['code.web_*', 'code.voice_edit', 'code.explain_fix', 'code.save'], answerer: true),
    HaleyOp('companion', ['phone.contacts', 'phone.clipboard', 'phone.call_answer', 'phone.notifications'], answerer: true),
    HaleyOp('call', ['phone.call'], answerer: true, place: OpPlace.cardOnly),
    HaleyOp('smart_home', ['online.home'], answerer: true),
    HaleyOp('notification_digest', ['phone.digest', 'phone.notifications'], answerer: true),
    HaleyOp('library', ['file.library', 'file.library_delete', 'file.space', 'file.delete'], answerer: true),
    HaleyOp('translation', ['talk.translate'], answerer: true),
    HaleyOp('picture_question', ['media.ask_picture', 'media.describe'], answerer: true),
    HaleyOp('picture_board', ['media.picture_board', 'media.all_cards', 'media.viewer'], answerer: true, place: OpPlace.screenOnly),
    HaleyOp('picture_edit', ['studio.img2img', 'media.picture_edit', 'media.picture_adjust', 'pic.crop_rotate'], answerer: true),
    HaleyOp('media_play_any', ['phone.media_control'], answerer: true),

    // Shared code that each surface still reaches in its own order.
    HaleyOp('facts', ['phone.status', 'phone.sensors', 'phone.sonar', 'plan.world_clock']),
    HaleyOp('account', ['online.mail_account', 'online.drive', 'online.youtube_account', 'online.accounts', 'online.connectors', 'phone.connections', 'online.telegram']),
    HaleyOp('messages', ['phone.messages', 'phone.chat_apps', 'phone.send_files']),
    HaleyOp('documents', ['doc.*', 'sheet.*', 'file.delete', 'pic.qr_make', 'knowledge.search']),
    HaleyOp('memory', ['memory.save', 'memory.forget', 'memory.recall', 'app.memory_edit']),
    HaleyOp('lists', ['plan.todo', 'plan.notes', 'plan.calendar', 'plan.finance', 'online.search']),
    HaleyOp('web', ['online.search', 'online.place_hours', 'online.radar', 'online.home']),
    HaleyOp('internet_offer', ['online.turn_on']),
    HaleyOp('taught_skill', ['workflow.teach', 'phone.shortcut', 'phone.name_choice', 'phone.open_app', 'phone.home_close', 'phone.shell']),
    HaleyOp('runs', ['queue.*', 'talk.multi', 'plan.braindump']),
    HaleyOp('long_job', ['media.picture', 'media.sound', 'media.music']),
    HaleyOp('model_vault', ['models.import', 'models.status', 'online.models']),
    HaleyOp('pipeline_studio', [
      'studio.node.*', 'studio.open', 'studio.run', 'studio.queue', 'studio.results', 'studio.templates', 'studio.manage', 'studio.bypass', 'studio.reuse', 'studio.triggers',
      'workflow.run', 'workflow.list', 'workflow.build', 'workflow.triggers',
    ]),
    HaleyOp('email', ['phone.email', 'doc.email_draft']),
    HaleyOp('look', ['look.*']),
    HaleyOp('details', ['speech.*']),
    HaleyOp('listening', ['talk.stop', 'voice.stop_listening', 'voice.false_wake', 'voice.start_listening', 'voice.interrupt', 'voice.panel_input']),
    HaleyOp('torch', ['phone.torch']),
    HaleyOp('screen_goal', ['phone.do_on_screen', 'phone.navigate', 'phone.pick_item', 'phone.type_field', 'online.browse', 'phone.home_close', 'phone.open_app']),
    HaleyOp('talk', ['talk.chat', 'online.conversation', 'online.tools', 'code.write']),

    // On her own screen only, today.
    HaleyOp('personality', ['personality.*'], place: OpPlace.screenOnly),
    HaleyOp('form_fill', ['online.form'], answerer: true),
    HaleyOp('copilot', ['phone.bubble']),
    HaleyOp('gestures', ['phone.gestures']),
    HaleyOp('security', ['phone.security'], place: OpPlace.screenOnly),
    HaleyOp('screen_look', ['media.screen_look', 'media.describe', 'doc.chart_from_photo', 'doc.photo_chart_draft']),
    HaleyOp('scratchpad', ['code.scratchpad', 'code.run'], place: OpPlace.screenOnly),
    HaleyOp('permissions', ['phone.permission']),
    HaleyOp('owner_actions', ['media.phone_sound', 'talk.voice', 'slides.edit'], answerer: true),
  ];

  /// Requests two answerers both understand, and which one has them: (has it, gives way, why). The
  /// list in haley_first_slice.dart keeps this order; a test fails when it does not, and when two
  /// answerers want the same request and no row here says whose it is (review change 2).
  static const ties = <(String, String, String)>[
    ('redmagic', 'smart_home', 'the phone\'s own fan where it has one; a fan in the house goes on to the other'),
    ('read_aloud', 'live_camera', 'reading a document aloud is the reader, not the camera'),
    ('live_camera', 'read_aloud', 'asked to take a picture first, it is taken, then read'),
    ('live_camera', 'output_history', 'a new picture is taken, an old one is not looked for'),
    ('circle', 'media_control', 'a selected screen region takes the generic question'),
    ('live_camera', 'media_control', 'recording video is the camera, not a player'),
    ('live_camera', 'standard_commands', 'her own camera, not the phone app'),
    ('undo', 'standard_commands', 'what she did last, before the back key'),
    ('standard_commands', 'smart_home', 'the notification shade is the phone, not a blind at home'),
    ('learned_meaning', 'photo_search', 'the owner picked what "my photos" means'),
    ('learned_meaning', 'output_history', 'the owner picked what "my photos" means'),
    ('learned_meaning', 'files', 'the owner picked what "my pictures" means'),
    ('learned_meaning', 'app control', 'the owner picked what "my pictures" means'),
    ('photo_search', 'output_history', 'the phone photos, unless she made it'),
    ('photo_search', 'library', 'the phone photos, by what is in them'),
    ('document_find', 'files', 'this document means the exact open source, not a global file search'),
    ('files', 'output_history', 'a folder by its name'),
    ('files', 'app control', 'a folder by its name'),
    ('files', 'library', 'a file by its name or words'),
    ('output_history', 'app control', 'the list itself, not the page'),
    ('output_history', 'picture_board', 'the one last made, on the board or not'),
    ('output_history', 'media_studio', 'the one last made is found first, then opened'),
    ('output_history', 'media_play_any', 'her own sounds before a music search'),
    ('media_control', 'media_play_any', 'the player in use before a search'),
    ('read_aloud', 'media_play_any', 'her own books before a music search'),
    ('screenshot', 'read_aloud', 'the picture is taken first, and the reading is part of it'),
  ];

  /// What needs her screen today, and why. This list may only get shorter (review change 5).
  static const needsScreen = <String, String>{
    'message_files': 'the card has its own route for messages (HaleyMessageRoute), asked earlier',
    'shared_files': 'the list is told on the card; opening one needs the reader on her screen',
    'calendar permissions': 'Android shows its permission window only over a screen',
    'app control': 'her pages are her screen; the card opens her on the right one',
    'otp_type': 'typed only while her screen has the owner in front of it',
    'picture_board': 'the card has its own board in the wake layer',
    'personality': 'her personality page shows what changed before it is kept',
    'security': 'sentry is armed from her screen, and then watches without it',
    'scratchpad': 'code is edited on her code screen',
  };

  static const _r = OpEffect.read, _o = OpEffect.open, _c = OpEffect.change, _g = OpEffect.changeForGood;
  static const _s = OpEffect.send, _d = OpEffect.delete, _p = OpEffect.spend;

  /// What each skill does, the usual one first. One that can do several names them all, and the
  /// words of the request say which (see [effectsOf]). Each skill is written out, so a new one
  /// cannot take over a neighbour's answer unseen.
  static const _effects = <(List<OpEffect>, String)>[
    ([_r], 'media.ask_picture code.explain_fix files.access files.archive files.browse files.list files.stat files.search files.storage '
        'doc.list doc.read doc.find_current media.list media.describe media.screen_look personality.versions speech.details memory.recall memory.day_history '
        'workflow.list studio.results studio.list phone.sensors phone.sonar phone.status phone.solver phone.sensor_record phone.sensor_inventory '
        'online.place_hours online.search online.radar models.status pic.qr_scan voice.readiness app.model_status '
        'file.find knowledge.search online.read_page phone.digest phone.connections online.youtube_account media.phone_photos '
        'media.photo_search screen.circle camera.live_look camera.live_translate file.output_history talk.repeat talk.help talk.translate '
        'talk.chat online.conversation plan.math plan.world_clock talk.dictionary code.write'),
    ([_o], 'files.open doc.open doc.pdf_page voice.wake_setup doc.choose_resume doc.email_draft media.picture_board media.all_cards media.read_aloud media.read_book studio.open studio.play studio.video studio.load studio.loop '
        'code.scratchpad code.web_preview phone.shortcut phone.open_app phone.home_close phone.navigate phone.scroll phone.maps phone.permission phone.media_control '
        'phone.media_in_app phone.learned_meaning app.open_page sensor.spirit_level sensor.compass_display online.browse talk.stop voice.panel_input phone.lock'),
    ([_c], 'files.export export.personal studio.img2img code.save files.zip files.unzip files.copy files.move files.rename files.mkdir files.trash files.restore files.undo '
        'sheet.set_cell sheet.new doc.write file.new_text doc.edit_text slides.edit doc.save_copy doc.translate_pdf doc.chart_from_photo doc.capture '
        'doc.folder_ops doc.batch_files file.folders media.picture media.picture_adjust media.picture_edit media.sound media.music pic.crop_rotate pic.qr_make media.phone_sound '
        'online.context memory.save memory.forget memory.starter_files app.memory_edit personality.evolve personality.undo look.match look.learn speech.variety speech.short backup.make '
        'workflow.build studio.templates studio.bypass studio.reuse studio.triggers workflow.triggers workflow.teach '
        'phone.name_choice phone.modes phone.parking phone.torch phone.settings phone.night_light phone.media_sleep_timer phone.media_modes phone.dnd plan.reminder plan.place_reminder plan.alarm plan.timer plan.braindump '
        'talk.voice app.theme app.model app.mic voice.interrupt voice.stop_listening voice.false_wake voice.start_listening voice.undo online.turn_on '
        'phone.bubble phone.gestures phone.dictate camera.live_capture camera.live_flash phone.camera_shot code.voice_edit code.web_project code.web_edit code.web_history '
        'studio.record studio.notes studio.stop_recording studio.delete studio.trim studio.cut studio.fade studio.normalize studio.edit_last studio.gain '
        'studio.undo_redo studio.cancel_edit studio.convert studio.join studio.extract_audio studio.speed studio.rename'),
    // Made, joined or restored in a way one "undo" does not take back.
    ([_g], 'pc.link backup.move backup.restore phone.install_app phone.shell phone.call_answer queue.row queue.dismiss studio.queue studio.run workflow.run code.run online.download '
        'online.provider_keys online.models models.import online.telegram phone.otp_type'),
    ([_r, _c], 'plan.todo plan.notes plan.calendar plan.finance file.shared near.devices phone.security app.own_setting memory.learned phone.advanced phone.redmagic pc.file_drop'),
    ([_c, _r], 'online.home phone.contacts'),
    ([_r, _g], 'online.accounts'),
    ([_s], 'files.share phone.call phone.send_files'),
    ([_s, _r], 'phone.messages phone.chat_apps'),
    ([_r, _s, _d], 'phone.notifications'),
    ([_r, _s], 'phone.email online.mail_account online.drive'),
    ([_r, _s, _d, _p, _g], 'online.connectors online.tools'),
    ([_c, _s], 'doc.photo_chart_draft phone.clipboard phone.screenshot'),
    ([_o, _c, _s], 'media.viewer'),
    ([_o, _s], 'near.cast'),
    ([_d], 'files.deleteForever file.delete file.library_delete media.delete_photos'),
    ([_r, _d], 'file.space file.library'),
    ([_c, _d], 'models.selection studio.manage'),
    // In other apps anything can be behind a button.
    ([_g, _s, _d, _p], 'phone.do_on_screen phone.pick_item phone.type_field online.form talk.multi'),
  ];

  static final Map<String, List<OpEffect>> _bySkill = {
    for (final (does, skills) in _effects)
      for (final s in skills.split(' ')) s: does,
  };

  /// Every skill named above, as written (the test looks for one named twice).
  static List<String> get effectRows => [for (final (_, skills) in _effects) ...skills.split(' ')];

  /// Every effect [skill] can have; empty when it has not said (a test fails then).
  static List<OpEffect> effects(String skill) =>
      _bySkill[skill] ?? (skill.startsWith('studio.node.') ? const [OpEffect.change] : const []);

  static final _sends = RegExp(r"\b(?:send|sent|text|message|reply|respond|answer|tell|let \S+ know|e-?mail|mail|write to|forward|share|post|upload|print|call|dial|ring)\b");
  static final _deletes = RegExp(r'\b(?:delete|remove|erase|wipe|clear|clean|empty|get rid of|throw (?:away|out)|trash)\b');
  static final _spends = RegExp(r'\b(?:buy|order|pay|purchase|check ?out|subscribe|book|rent|tip|donate)\b');
  static final _looks = RegExp(r"^(?:(?:please|haley|hey|can you|could you) )*(?:read|check|show|list|find|look|search|see|open|what|what's|whats|who|when|where|which|how|is|are|any|do i|did|have i|has)\b");

  /// What [skill] would do for these words. A skill with one effect has that one. With several,
  /// the words must name sending, deleting or paying for it to count, unless that is what the skill
  /// is usually for: then only words that plainly ask to look take it away. A skill that never
  /// said what it does counts as all of them.
  static Set<OpEffect> effectsOf(String skill, String words) {
    final can = effects(skill);
    if (can.isEmpty) return OpEffect.values.toSet();
    if (can.length == 1) return {can.single};
    final said = words.toLowerCase().trim();
    // "Read my messages", "check my email": the thing being looked at is not the verb.
    final verbs = _looks.hasMatch(said) ? said.replaceAll(RegExp(r"\b(?:texts?|messages?|e-?mails?|mail|calls?|posts?|orders?)\b"), ' ') : said;
    final named = {
      if (can.contains(OpEffect.send) && _sends.hasMatch(verbs)) OpEffect.send,
      if (can.contains(OpEffect.delete) && _deletes.hasMatch(verbs)) OpEffect.delete,
      if (can.contains(OpEffect.spend) && _spends.hasMatch(verbs)) OpEffect.spend,
    };
    if (named.isNotEmpty) return named;
    if (can.contains(OpEffect.read) && _looks.hasMatch(said)) return {OpEffect.read};
    return can.first.needsYes ? {can.first} : {for (final e in can) if (!e.needsYes) e};
  }

  static final Map<String, HaleyOp> byId = {for (final o in all) o.id: o};

  /// What serves [skill], the first choice first.
  static List<HaleyOp> serving(HaleySkill skill) => [for (final o in all) if (o.serves(skill.id)) o];
}
