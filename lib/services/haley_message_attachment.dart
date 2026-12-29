// "Send this photo to Sam on Messenger", "text report.pdf to Sam": which pictures or file are
// meant, as private copies made at the read-back, so what goes is what she named. The asking, the
// yes and the hand-over are HaleyMessageRoute's, the same as for words.
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'haley_card_talk.dart';
import 'haley_chat_reply.dart';
import 'haley_file_actions.dart';
import 'haley_files.dart';
import 'haley_photo_search.dart';
import 'haley_picture_board.dart';

/// [what] as said ("this photo", "report.pdf"); [app] as Android labels it; [texted]: said as a text.
typedef AttachmentAsk = ({String what, String name, String body, String? app, bool texted});

/// The copies to send, with [say] naming them in her read-back ("this photo", "report.pdf").
typedef Attached = ({List<String> files, String say});

final class HaleyMessageAttachment {
  HaleyMessageAttachment._();
  static final instance = HaleyMessageAttachment._();

  /// The picture table of this engine (set in haley_pictures.dart).
  HaleyPictureBoard? board;

  /// Injected in tests.
  HaleyFileActions? filesForTest;
  HaleyPhotoSearch? searchForTest;
  final _cards = CardTalk();

  static const most = 10;

  static const _lead = r"(?:(?:hey |ok |okay )?haley,? |(?:can|could|would|will) you |please |i (?:want|need|would like|'d like) (?:you )?to |go ahead and )*";
  static const _says = r'(?:saying|that says|which says|and say|with the (?:message|words|caption)|with the text|captioned)';
  static final _to = RegExp('^$_lead(send|share|forward|text|message) (.+?) (?:to|with) (.+?)(?:,? $_says (.+))?\$', caseSensitive: false);
  // "Send Sam this photo on Discord".
  static final _person = RegExp(
      '^$_lead(send|text|message) (.+?) ((?:this|that|these|those|the|my)(?: .*?)? (?:photos?|pictures?|pics?|images?|selfies?|screenshots?|file))( (?:on|in|over|via|through|using) .+?)?(?:,? $_says (.+))?\$',
      caseSensitive: false);
  static final _picture = RegExp(
      r'^(?:(?:this|that|these|those|the|my|last|latest|newest|most|recent|first|second|third|fourth|both|all|of|\d+|two|three|four|five|six|one) )*(?:photo|picture|pic|image|selfie|screenshot)s?(?: (?:number )?(?:\d+|one|two|three|four|five|six)| of .+)?$',
      caseSensitive: false);
  static final _notAPerson = RegExp(
      r'^(?:(?:the|my|your|a|an) )?(?:trash|bin|recycle bin|drive|google drive|cloud|computer|pc|laptop|printer|folder|.* folder|downloads?|documents|gallery|back|front|left|right|top|bottom|it|that|this|me|you|haley|sd card|library|table|desk|screen)$',
      caseSensitive: false);

  static bool _isFile(String what) => FileRequest.parse('share $what')?.op == 'share';

  /// Reads a request to send a picture or file to someone, or null when [said] is not one.
  static AttachmentAsk? read(String said) {
    final t = said.trim().replaceAll(RegExp(r'\s+'), ' ').replaceAll(RegExp(r'[.!?]+$'), '');
    if (t.isEmpty || t.length > 500) return null;
    String verb, what, name, body;
    var m = _to.firstMatch(t);
    if (m != null && (_picture.hasMatch(m[2]!) || _isFile(m[2]!))) {
      (verb, what, name, body) = (m[1]!, m[2]!, m[3]!, m[4] ?? '');
    } else if ((m = _person.firstMatch(t)) != null && (_picture.hasMatch(m![3]!) || _isFile(m[3]!))) {
      (verb, what, name, body) = (m[1]!, m[3]!, '${m[2]}${m[4] ?? ''}', m[5] ?? '');
    } else {
      return null;
    }
    String? app;
    final on = RegExp(' (?:on|in|over|via|through|using) (?:the )?${HaleyChatReply.spokenNames}(?: app)?\$', caseSensitive: false).firstMatch(name);
    if (on != null) {
      app = HaleyChatReply.named(on[1]!);
      name = name.substring(0, on.start);
    }
    final byText = RegExp(r' (?:by|in|as|over|via) (?:a )?(?:text|sms|text message)$', caseSensitive: false);
    final texted = app == null && (verb.toLowerCase() == 'text' || byText.hasMatch(name));
    name = name.replaceFirst(byText, '').trim();
    // Mail has its own drafts.
    if (name.isEmpty || name.contains('@') || RegExp(r'\be-?mail\b', caseSensitive: false).hasMatch(name)) return null;
    if (_notAPerson.hasMatch(name) || name.split(' ').length > 4) return null;
    return (what: what, name: name, body: body.trim(), app: app, texted: texted);
  }

  /// Copies what [what] names. Without files, [say] is why, ready to speak.
  Future<Attached> gather(String what) async {
    final file = FileRequest.parse('share $what');
    if (!_picture.hasMatch(what) && file != null) return _file(file);
    final (cards, why) = await _pictures(what.toLowerCase());
    if (cards.isEmpty) return (files: const <String>[], say: why ?? 'Which photo? Say show my last photo, then send this photo.');
    if (cards.length > most) return (files: const <String>[], say: 'That is ${cards.length} pictures. I can hand over $most at a time. Say which ones.');
    final files = <String>[];
    for (final c in cards) {
      // A phone photo goes as it is on the phone; one she made or edited goes as it is shown.
      final phone = HaleyPhotoSearch.source[c.bytes];
      final r = await HaleyChatReply.instance.stage(phone == null ? {'bytes': c.bytes, 'name': _name(c)} : {'photo': phone.id});
      if (r.file.isEmpty) {
        await HaleyChatReply.instance.unstage(files);
        return (files: const <String>[], say: 'Nothing was sent. ${HaleyChatReply.why(r.status)}');
      }
      files.add(r.file);
    }
    final kind = cards.every((c) => HaleyPhotoSearch.source[c.bytes] != null) ? 'photo' : 'picture';
    if (files.length > 1) return (files: files, say: 'these ${files.length} ${kind}s');
    return (files: files, say: board!.inOrder.length > 1 ? '$kind ${board!.numberOf(cards.single)}' : 'this $kind');
  }

  Future<Attached> _file(FileRequest ask) async {
    final FileRequest found;
    try {
      found = await (filesForTest ?? HaleyFileActions.instance).resolve(ask);
    } on StateError catch (e) {
      return (files: const <String>[], say: e is FileNameNotFound && e.close.isNotEmpty
          ? '${e.message} The closest is ${e.close.first}.' : e.message);
    } on Object {
      return (files: const <String>[], say: 'I could not look through your files. Check that Haley has file access.');
    }
    try {
      final copy = await (filesForTest?.files ?? HaleyFiles.instance).channel.invokeMethod<String>('stage', {'path': found.path});
      if (copy != null && copy.isNotEmpty) return (files: [copy], say: found.path.split('/').last);
    } on PlatformException catch (e) {
      return (files: const <String>[], say: 'Nothing was sent. ${e.message ?? 'I could not open that file.'}');
    } on MissingPluginException {
      // Said below.
    }
    return (files: const <String>[], say: 'Nothing was sent. I could not open that file.');
  }

  /// The open pictures [what] names, by the words every card command uses, or the phone's own put on the table first.
  Future<(List<PictureCard>, String?)> _pictures(String what) async {
    final b = board;
    if (b == null) return (const <PictureCard>[], null);
    List<PictureCard> open() => [for (final c in b.inOrder) if (c.filesPath == null) c];
    final said = what.replaceAll(RegExp(r'\b(?:pics?|images?|selfies?|screenshots?)\b'), what.endsWith('s') ? 'pictures' : 'picture');
    final newest = RegExp(r'\b(?:last|latest|newest|recent)\b').hasMatch(what);
    final search = searchForTest ?? HaleyPhotoSearch.instance;
    if (!newest && !what.contains(' of ') && open().isNotEmpty) {
      final front = b.front == null ? null : 'l:${b.front!.id}';
      final plan = _cards.plan('close $said', b.cardRefs, front);
      _cards.forget();
      final keys = {for (final j in plan?.jobs ?? const <CardJob>[]) for (final c in j.cards) c.key};
      final cards = [for (final c in open()) if (keys.contains('l:${c.id}')) c];
      if (cards.isNotEmpty) return (cards, null);
      return (const <PictureCard>[], 'Which one? Say it with its number, like send photo two.');
    }
    // "Screenshot" is an album of its own; every other word here means the phone's photos.
    final phone = newest ? said.replaceAll('picture', 'photo') : said;
    final show = [if (newest) 'show $phone', 'find $phone'].where(search.wants).firstOrNull;
    final album = what.contains('screenshot');
    if (!album && show == null) return (const <PictureCard>[], null);
    final before = {for (final c in open()) c.id};
    final r = await search.answer(album ? 'show my screenshots album' : show!);
    final cards = [for (final c in open()) if (!before.contains(c.id)) c];
    if (album && cards.isNotEmpty) return (what.endsWith('s') ? cards : [cards.first], null); // newest first
    if (cards.length > 1 && show!.startsWith('find')) return (const <PictureCard>[], '${r?.spoken ?? ''} Say which to send, like send photo one.');
    return (cards, r?.spoken);
  }

  static String _name(PictureCard c) {
    final b = c.bytes;
    final ext = _is(b, const [0x89, 0x50]) ? 'png' : _is(b, const [0x47, 0x49]) ? 'gif' : _is(b, const [0x52, 0x49]) ? 'webp' : 'jpg';
    // What a picture was made from can be private words: the other person only gets the picture.
    return 'picture.$ext';
  }

  static bool _is(Uint8List b, List<int> mark) => b.length > mark.length && b[0] == mark[0] && b[1] == mark[1];
}
