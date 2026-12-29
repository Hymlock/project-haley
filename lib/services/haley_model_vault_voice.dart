// Voice for Model Vault. Voice opens the screen and reports; it never starts a
// multi-gigabyte download or an import by itself. Those stay on a tap.
import 'dart:async';

import 'package:flutter/material.dart';

import '../app.dart';
import '../screens/settings/haley_model_vault_screen.dart';
import 'haley_intercepts.dart';
import 'haley_experience.dart';
import 'haley_model_vault.dart';
import 'haley_internet_offer.dart';
import 'haley_interpreter_languages.dart';
import 'haley_model_choices.dart';
import 'haley_translation.dart';

enum ModelVaultAsk { open, find, status, languages }

final class ModelVaultVoice {
  ModelVaultVoice({ModelVaultService? vault, void Function(bool find)? open,
      void Function(String? language)? openLanguages, Future<List<InterpreterLanguage>> Function()? languages,
      Future<bool> Function()? getVoices})
      : _vault = vault ?? ModelVaultService.instance,
        _open = open ?? _openScreen,
        _openLanguages = openLanguages ?? _openLanguageList,
        _languages = languages ?? _readLanguages,
        _getVoices = getVoices ?? InterpreterLanguages.getVoices;

  static final instance = ModelVaultVoice();

  final ModelVaultService _vault;
  final void Function(bool find) _open;
  final void Function(String? language) _openLanguages;
  final Future<List<InterpreterLanguage>> Function() _languages;
  final Future<bool> Function() _getVoices;

  // The Languages list under Translation (owner, Dec 18: reachable by voice too).
  static final _names = HaleyTranslation.languages.keys.join('|');
  // Whole phrases about the interpreter's languages only: "what are the most spoken languages"
  // or "add a voice note" are other requests (review sweep, Dec 19).
  static final _languageWords = RegExp('^(?:(?:hey )?haley )?(?:please )?(?:'
      '(?:open|show(?: me)?|list|check)(?: my| the| your)? (?:interpreter )?(?:languages|language packs?|language list)(?: (?:for|at) (?:$_names))?|'
      '(?:which|what) languages (?:can|do) (?:you|haley) (?:translate|speak|interpret|hear)(?: offline)?|'
      '(?:get|add|download|install) (?:an? |the )?(?:offline )?(?:$_names) (?:offline )?voice'
      ')(?: please| now)?\$');
  static final _getVoice = RegExp(r'\b(get|add|download|install)\b.*\bvoice\b');

  static final _find = RegExp(r'\b(find|import|look for|search for)\b.*\b(model|models|gguf)\b( files?)?');
  static final _status = RegExp(r'\b(are|is) (my|the|your) (models?|brain files?) (ready|there|installed|set up)\b|\bmodel (status|check)\b|\bwhich models\b(?! (?:can|will|would) )|'
      r'\b(what|which) (model|models|model files?)\b.*\bmissing\b|\bmissing (a |any )(model|models)\b');
  // "Open model selection" is the page of that name (HaleyAppControl), never this one (owner's phone, Dec 12).
  static final _setup = RegExp(
      r'\b(set up|setup|download|install)\b.*\b(models?|brain files?|offline brain)\b|\bmodel (vault|setup|manager)\b');

  static ModelVaultAsk? parse(String text) {
    final t = text.toLowerCase().replaceAll(RegExp(r"[^a-z0-9' ]"), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (_languageWords.hasMatch(t)) return ModelVaultAsk.languages;
    if (_status.hasMatch(t)) return ModelVaultAsk.status;
    if (_find.hasMatch(t)) return ModelVaultAsk.find;
    if (_setup.hasMatch(t)) return ModelVaultAsk.open;
    return null;
  }

  bool wants(String text) => parse(text) != null;

  Future<String?> handle(String text) async {
    final ask = parse(text);
    if (ask == null) return null;
    if (HaleyExperience.locked) return _locked;
    if (ask == ModelVaultAsk.languages) return _aboutLanguages(text);
    final s = await _vault.status();
    if (HaleyExperience.locked) return _locked;
    if (!s.available) return 'Model Vault is not in this build.';
    switch (ask) {
      case ModelVaultAsk.languages: // answered above
      case ModelVaultAsk.status:
        return describe(s);
      case ModelVaultAsk.find:
        _open(true);
        return 'Opening Model Vault and looking for model files on your phone. Nothing is copied until you tap yes.';
      case ModelVaultAsk.open:
        _open(false);
        final pending = s.pendingDownloads(s.recommended);
        if (pending.isEmpty) {
          final supported = s.recommended.map(s.item).whereType<ModelVaultItem>().where((i) => i.blocked.isEmpty);
          if (supported.isNotEmpty && supported.every((i) => i.present && i.verified && !i.busy)) {
            return 'Opening Model Vault. The suggested local files are verified. ${describe(s)}';
          }
          return 'Opening Model Vault. ${describe(s)}';
        }
        final size = vaultSize(s.bytesToFetch(pending.map((i) => i.id)));
        if (!s.online) {
          // Downloads stay on a tap; going online is offered by voice, then the vault opens again.
          return 'Opening Model Vault. Setup needs $size. ${HaleyInternetOffer.instance.offer(text, lead: 'Downloading needs the internet, and my online features are off.')} '
              'Or import files you already have.';
        }
        return 'Opening Model Vault. Setup needs $size. Tap Download all suggested models to start, or Walk me through it to choose.';
    }
  }

  static final _homeWords = RegExp(
    r'^(?:please )?(?:'
    r'(?<status>what models? (?:are installed|do i have)|which models(?: are installed| do i have)?|'
    r'(?:list|show me|show) (?:my |the )?installed models?(?: files?)?|(?:check )?(?:my |the )?model (?:status|check)|'
    r'are (?:my|the|your) (?:models|brain files) (?:ready|there|installed|set up)|'
    r'(?:what|which) models? (?:(?:is|are) missing|(?:am i|are you|is haley) missing)|am i missing (?:a|any) models?)|'
    r'(?:open|show(?: me)?|go to) (?:my |the )?(?:model vault|model manager)|'
    r'(?:set up|download|install|find|import|scan for) (?:my |the )?(?:chat |offline )?models?(?: files)?(?: on my phone)?'
    r')$',
  );

  static const _locked = 'Unlock your phone to check or change your models.';

  /// Empty: that is a page on her own screen.
  Future<String?> answerFromHome(String text, {bool Function()? current}) async {
    bool allowed() => !HaleyExperience.locked && (current?.call() ?? true);
    final words = text.toLowerCase().trim()
        .replaceFirst(RegExp(r'^(?:hey )?haley[ ,]+'), '')
        .replaceFirst(RegExp(r'[.!?]+$'), '').replaceAll(RegExp(r'\s+'), ' ').trim();
    final ask = _homeWords.firstMatch(words);
    if (ask == null) return null;
    if (!allowed()) return _locked;
    if (ask.namedGroup('status') == null) return ''; // her own page: the card opens it
    final snapshot = await _vault.inventory();
    if (!allowed()) return _locked;
    if (!snapshot.available) return 'I could not read the Model Vault inventory.';
    final verified = [for (final model in snapshot.items) if (model.present && model.verified) model.title];
    final unchecked = [for (final model in snapshot.items) if (model.present && !model.verified) model.title];
    return [
      if (verified.isNotEmpty) 'Verified files: ${verified.join(', ')}.',
      if (unchecked.isNotEmpty) 'Present but not verified: ${unchecked.join(', ')}.',
      if (verified.isEmpty && unchecked.isEmpty) 'No external model files are in place in Model Vault.',
      if (snapshot.missing.isNotEmpty) 'Missing: ${snapshot.missingWords}. Open Model Vault to get ${snapshot.missing.length == 1 ? 'it' : 'them'}.',
    ].join(' ');
  }

  static String describe(ModelVaultStatus s) {
    final ready = [for (final i in s.items) if (i.blocked.isEmpty && i.present && i.verified && !i.busy) i.title];
    final unchecked = [for (final i in s.items) if (i.blocked.isEmpty && i.present && !i.verified && !i.busy) i.title];
    final busy = [for (final i in s.items) if (i.blocked.isEmpty && i.busy) i.title];
    final blocked = [for (final i in s.items) if (i.blocked.isNotEmpty) i.title];
    final parts = <String>[
      if (ready.isNotEmpty) 'Verified local files: ${ready.join(', ')}.',
      if (unchecked.isNotEmpty) 'Present but not verified: ${unchecked.join(', ')}.',
      if (ready.isEmpty && unchecked.isEmpty && busy.isEmpty) 'No big model files are in place yet.',
      if (busy.isNotEmpty) 'In progress: ${busy.join(', ')}.',
      if (blocked.isNotEmpty) 'Not supported on this phone: ${blocked.join(', ')}.',
      if (s.missing.isNotEmpty) 'Missing: ${s.missingWords}. Say "open model vault" to get ${s.missing.length == 1 ? 'it' : 'them'}.',
    ];
    return parts.join(' ');
  }

  Future<String> _aboutLanguages(String text) async {
    final t = text.toLowerCase();
    final all = await _languages();
    if (HaleyExperience.locked) return _locked;
    InterpreterLanguage? named;
    for (final l in all) {
      if (RegExp('\\b${RegExp.escape(l.name.toLowerCase())}\\b').hasMatch(t)) named = l;
    }
    _openLanguages(named?.name);
    if (named == null) {
      final ready = all.where((l) => l.ready).length;
      return 'Opening Languages in Model Vault. $ready of ${all.length} languages are ready to speak.';
    }
    final line = '${named.name}: ${named.state}. ${named.detail}';
    if (_getVoice.hasMatch(t) && named.translates && named.voice == LanguageVoice.none) {
      return await _getVoices()
          ? '$line I opened Android\'s voice installer: pick ${named.name} there.'
          : '$line This phone has no voice installer to open.';
    }
    return line;
  }

  static Future<List<InterpreterLanguage>> _readLanguages() async {
    try {
      return await InterpreterLanguages.read(await HaleyModelChoices.instance.list());
    } on Object {
      return const [];
    }
  }

  static void _openLanguageList(String? language) {
    final nav = PrivateAgentApp.navigatorKey.currentState;
    if (nav == null) return;
    unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => HaleyModelVaultScreen(language: language ?? ''))));
  }

  static void _openScreen(bool find) {
    final nav = PrivateAgentApp.navigatorKey.currentState;
    if (nav == null) return;
    unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => HaleyModelVaultScreen(autoScan: find))));
  }
}

/// The voice-route answerer for Model Vault (see HaleyIntercepts.extra).
({bool Function(String text) wants, TurnAnswerer answerer}) modelVaultAnswerer() => (
      wants: ModelVaultVoice.instance.wants,
      answerer: TurnAnswerer('model-vault', (t) async {
        final r = await ModelVaultVoice.instance.handle(t);
        return r == null ? null : HaleyTurnResult(r);
      }),
    );
