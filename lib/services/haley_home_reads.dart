import '../models/task_step.dart';
import 'haley_chat_reply.dart';
import 'haley_document_tools.dart';
import 'haley_file_actions.dart';
import 'haley_message_route.dart';
import 'inbox_service.dart';

/// The owner's documents, texts and email notifications, asked for in plain words: the same reading on
/// her own screen and the wake card. Never sends their text to a model or history.
class HaleyHomeReads {
  static final _documents = RegExp(
    r"^(?:(?:list|show(?: me)?) (?:all )?(?:my |the )?(documents|files)( in (?:my|the) (?:approved |haley )?folder)?|what (documents|files) do i have)[.!?]*$",
    caseSensitive: false,
  );
  static final _email = RegExp(
    r"^(?:(?:check|read|show)(?: me)? (?:my |the )?(?:(?:new|recent|unread|last|latest|newest) )?(?:e-?mails?|(?:e-?mail )?inbox)|(?:any|do i have any) (?:(?:new|recent|important) )?e-?mails?)[.!?]*$",
    caseSensitive: false,
  );

  static Future<String?> _shared(bool files) async {
    final api = HaleyFileActions.instance;
    try {
      if (!files) return await api.read(const FileRequest('list', 'Documents'));
      final docs = await api.files.entries('Documents');
      final downloads = await api.files.entries('Download');
      String count(List<Object?> l) => '${l.length} item${l.length == 1 ? '' : 's'}';
      return 'Download has ${count(downloads)} and Documents has ${count(docs)}. '
          'Say what is in my downloads, or search my files for a name.';
    } on Object {
      return null;
    }
  }

  // One text is "my last text"; "read the message" is whatever is on the screen.
  static final _messages = RegExp(
    r'^(?:(?:read|check|show)(?: me)? (?:my |the )?|(?:do i have )?any )(?:(?:new|recent|unread|last|latest|newest) )*'
    r'(?:texts|text messages|messages|sms|(?<=(?:last|latest|newest|any new) )(?:text|text message|message))[.!?]*$',
    caseSensitive: false,
  );
  static final _one = RegExp(r'\b(?:last|latest|newest) (?:text|text message|message|e-?mail)[.!?]*$', caseSensitive: false);
  static final _chat = RegExp(r'^(?:read|check|show|any|do i have any)\b.{0,40}\b(?:messages?|chats?|dms?)[.!?]*$', caseSensitive: false);

  static String? _chatApp(String said) => _chat.hasMatch(said) ? HaleyChatReply.appIn(said) : null;

  static bool wantsMessages(String said) {
    final text = said.trim().replaceAll(RegExp(r'\s+'), ' ');
    return _messages.hasMatch(text) || _chatApp(text) != null;
  }

  static bool notificationRead(String said) => wantsEmail(said) || wantsMessages(said);

  static bool wantsEmail(String said) =>
      _email.hasMatch(said.trim().replaceAll(RegExp(r'\s+'), ' '));

  /// Read and said at once, where nothing else has to be checked in between.
  static Future<String?> answer(String said) async {
    final read = await HaleyHomeReads.read(said);
    return read == null ? null : say(read);
  }

  /// Now it is said: "reply to that" is about this from here on.
  static String say(ReadOut read) {
    if (read.last.isNotEmpty) HaleyMessageRoute.lastRead = read.last;
    return read.spoken;
  }

  /// The last look before it is said: the phone still unlocked, the same visit.
  static Future<ReadOut> still(Future<ReadOut> reading) async {
    final visit = HaleyDocumentTools.sessionGeneration;
    final read = await reading;
    return await InboxService.instance.unlocked() && visit == HaleyDocumentTools.sessionGeneration
        ? read : const ReadOut('That message request ended. Ask again with the phone unlocked.');
  }

  static Future<ReadOut?> read(String said) async {
    final text = said.trim().replaceAll(RegExp(r'\s+'), ' ');
    final match = _documents.firstMatch(text);
    if (match != null) {
      final files = (match[1] ?? match[3])?.toLowerCase() == 'files';
      // "In my approved folder" names that folder: never answered from shared storage.
      final explicit = match[2] != null;
      try {
        final result = await HaleyDocumentTools.instance.run(
          TaskStep(action: files ? 'folder_list' : 'doc_list'),
        );
        // No approved folder: with all-files access the phone's own Documents and Download
        // folders answer instead (the file manager, Dec 8).
        if (result.noFolder && !explicit) return ReadOut(await _shared(files) ?? result.note);
        return ReadOut(result.note == 'Files: '
            ? 'There are no documents in your approved Haley folder.'
            : result.note);
      } on Object {
        // A failure is not a missing grant: say so, and do not answer for another folder.
        return const ReadOut('I could not read your approved Haley folder. Check folder access in Permissions.');
      }
    }
    final one = _one.hasMatch(text) ? 1 : 5;
    if (wantsMessages(text)) return still(InboxService.instance.messages(limit: one, app: _chatApp(text)));
    return wantsEmail(text) ? still(InboxService.instance.emails(limit: one)) : null;
  }
}
