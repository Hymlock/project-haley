// The one picture work table and picture editor in the app, wired to the
// private picture library that the image panel already uses.
import 'package:flutter/services.dart' show MethodChannel, Uint8List;
import 'package:shared_preferences/shared_preferences.dart';
import 'haley_headless_turn.dart';
import 'haley_online_photo_review.dart';
import 'haley_wake_photo_review.dart';
import '../pipeline_studio/studio_services.dart';
import 'haley_image_voice_intent.dart';
import 'haley_picture_board.dart';
import 'haley_photo_search.dart';
import 'haley_message_attachment.dart';
import 'haley_photo_trash.dart';
import 'haley_picture_edits.dart';
import 'jarvis_service.dart';
import 'wake_image_tool.dart';

final HaleyPictureBoard haleyPictureBoard = _makeBoard();

/// True in the engine without a window (the wake card's layer, HaleyCardHost.serve): there
/// the board and the editor reach the private picture library through their own
/// [WakeImageTool] on the same channel, and never start Haley's assistant (JarvisService).
bool pictureCardEngine = false;
WakeImageTool? _cardLibrary;
WakeImageTool get _library => pictureCardEngine ? (_cardLibrary ??= WakeImageTool()) : JarvisService.instance.wakeImages;

/// Keeps a picture in the private library, from either engine.
Future<bool> keepPicture(Uint8List bytes, String label) => _library.keepEdited(bytes, label);

// Nothing here touches JarvisService until it is used, so building the voice
// routes (and host tests) does not start the assistant.
HaleyPictureBoard _makeBoard() {
  final board = HaleyPictureBoard(
    recent: (n) async {
      final images = _library;
      final got = await images.recent(n);
      if (got.isNotEmpty) images.dismiss(); // the cards take over from the single-picture panel
      return got;
    },
    keep: (bytes, label) => _library.keepEdited(bytes, label),
    makeAnother: (prompt) async {
      final said = await JarvisService.instance.wakeImages.run(GenerateLocalImage(prompt));
      return said.isEmpty ? 'Making another one.' : said;
    },
    // Gemma's vision, through the same model manager the studio uses.
    describe: (bytes, question) => HaleyStudioServices().describeImage(StudioImage(bytes, 'picture'), question),
    onlineReview: (image, question, active) async =>
        pictureCardEngine
            ? HaleyWakePhotoReview.review(image, question, active,
                sameSource: () => HaleyPhotoSearch.mayReadDisplayedPhoto(image))
            : reviewOnlinePhoto(image, question, active,
                sameSource: () => HaleyPhotoSearch.mayReadDisplayedPhoto(image)),
  );
  // Photo search hits are cards on the same table.
  HaleyPhotoSearch.showOnTable = (pictures) async {
    board.add(pictures);
    // Photos deleted from the other engine's table go from this one too.
    const MethodChannel('haley/media_library').setMethodCallHandler((call) async {
      if (call.method == 'trashed' && call.arguments is List) {
        HaleyPhotoTrash.instance.trashed([for (final u in call.arguments as List) '$u']);
      }
    });
  };
  HaleyPhotoSearch.clearTable = board.closeAll;
  // "Send this photo to Sam".
  HaleyMessageAttachment.instance.board = board;
  // "Delete these photos": the phone's own, to Android's trash after a yes.
  HaleyPhotoTrash.instance
    ..board = board
    ..fromPanel = pictureCardEngine;
  board.deletesPhotos = HaleyPhotoTrash.instance.wants;
  // The messy-table switch is kept across restarts.
  board.saveAutoDock = (on) => SharedPreferences.getInstance().then((p) => p.setBool('haley_card_auto_dock', on));
  SharedPreferences.getInstance().then((p) => board.autoDock = p.getBool('haley_card_auto_dock') ?? true).catchError((Object _) => true);
  // The router is told when picture cards are open, so "this", "next" and "close them" are
  // read against the picture skills.
  HaleyHeadlessTurn.routerScreen = () {
    final n = board.cards.value.length;
    return n == 0
        ? (label: 'home screen', skills: const <String>[])
        : (label: n == 1 ? 'a picture card is open' : '$n picture cards are open',
            skills: const ['media.picture_board', 'media.picture_edit', 'media.picture_adjust', 'media.viewer', 'media.all_cards', 'media.phone_photos']);
  };
  return board;
}

bool _attached = false;

/// Called once by the work table overlay: while the table is open, a newly
/// made picture joins it as a card instead of opening the single-picture
/// panel ("make four cats" fills the table).
void attachPictureTable() {
  if (_attached) return;
  _attached = true;
  final images = JarvisService.instance.wakeImages;
  images.presentation.addListener(() {
    final shown = images.presentation.value?.bytes;
    final board = haleyPictureBoard;
    // Every picture she makes or opens becomes a card over the screen and stays until the
    // owner closes it (owner, Dec 6: it said "added to your private image library" and showed
    // nothing). The single-picture panel could be cleared by the conversation ending.
    if (shown == null) return;
    if (board.cards.value.any((c) => identical(c.bytes, shown))) return;
    board.add([(bytes: shown, label: images.surface?.label ?? 'Picture')]);
    images.dismiss();
  });
}

final haleyPictureEditor = HaleyPictureEditor(
  changer: AndroidPictureChanger(),
  engine: AndroidPictureEngine(),
  // On the wake card only a card on the layer can be edited (no single-picture panel there).
  surface: () => haleyPictureBoard.surface ?? (pictureCardEngine ? null : JarvisService.instance.wakeImages.surface),
);
