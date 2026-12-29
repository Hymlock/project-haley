import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../app.dart';
import '../services/haley_card_order.dart';
import '../services/haley_card_talk.dart';
import '../services/haley_code_reader.dart';
import '../services/haley_file_actions.dart';
import '../services/haley_files_view.dart';
import '../services/haley_document_tools.dart' show HaleyDocumentTools;
import '../services/haley_experience.dart';
import '../services/haley_first_slice.dart' show answerSharedFile;
import '../services/haley_headless_turn.dart' show HaleyHeadlessTurn;
import '../services/haley_picture_text.dart';
import '../services/haley_picture_board.dart' show AllCards, BoardLayout, DockEdge;
import '../services/haley_pictures.dart';
import '../services/haley_undo.dart';
import '../services/haley_wake_photo_review.dart';
import '../theme/app_theme.dart';
import 'haley_picture_board_overlay.dart';
import 'haley_screen_help_card.dart';
import 'haley_picture_viewer.dart';

/// Haley's card layer over Home and other apps (owner, Dec 7: "everything that works in the
/// app needs to work the same way with the app minimized or closed"). It is the same work
/// table as inside Haley (HaleyPictureBoardOverlay, HaleyPictureBoard, the one picture menu and
/// full-screen viewer), run by the background engine and drawn on a see-through surface in
/// the wake panel (HaleyCardSurface.java). Nothing here is a second copy of the cards.
///
/// The native side gives it pictures and words over haley/card_host; it answers with the
/// areas that take touches, so taps anywhere else still reach the panel and the app below.
class HaleyCardHost {
  HaleyCardHost._();
  static const channel = MethodChannel('haley/card_host');

  /// The cards back to front, for the one card order the wake panel shares (HaleyCardFocus.java).
  static const focusChannel = MethodChannel('haley/card_focus');
  static bool _served = false;
  static void Function()? _replay;

  /// Starts the layer in this engine. Cheap to call again.
  static void serve() {
    if (_served) return;
    _served = true;
    // This engine has no assistant: its pictures and edits use the library directly.
    pictureCardEngine = true;
    channel.setMethodCallHandler(handle);
    haleyPictureBoard.onAllCards = tellPanel;
    haleyPictureBoard.coordinateOrganize = true;
    runApp(const HaleyCardHostApp());
  }

  /// An All cards command on this layer (its menu, voice, or the panel's own menu): the panel
  /// does the same to its native cards (sound, song, recording, code, document, queue). The
  /// panel acts on its own cards only when told here, so nothing is done twice.
  static void tellPanel(AllCards act, DockEdge edge, BoardLayout layout) => unawaited(
      channel.invokeMethod<void>('allCards', {'act': act.name, 'edge': edge.name, 'layout': layout.name, 'group': ?HaleyUndo.instance.group}).catchError((Object _) {}));

  /// Anything else open over the cards (a file, a menu, an edit sheet) closes the same ways as a
  /// full-screen picture.
  static String? _closeOver(String words) {
    final nav = PrivateAgentApp.navigatorKey.currentState;
    if (nav == null || !nav.canPop() || viewerAsk(words)?.act != ViewerAct.close) return null;
    nav.popUntil((r) => r.isFirst);
    return 'Closed.';
  }

  static Rect? _readRect(Object? input) {
    if (input is! List || input.length != 4 || input.any((v) => v is! num || !v.isFinite)) return null;
    final v = input.cast<num>().map((x) => x.toDouble()).toList();
    final rect = Rect.fromLTRB(v[0], v[1], v[2], v[3]);
    return rect.isEmpty ? null : rect;
  }

  /// What the native side asks of the card layer.
  @visibleForTesting
  static Future<Object?> handle(MethodCall call) async {
    final args = call.arguments is Map ? Map<Object?, Object?>.from(call.arguments as Map) : const <Object?, Object?>{};
    if (const {'wants', 'talk', 'words'}.contains(call.method) && args['words'] is String && HaleyCodeReader.onCard.claims(args['words'] as String)) {
      return call.method == 'wants' ? false : null;
    }
    switch (call.method) {
      case 'showPicture':
        final bytes = args['bytes'];
        if (bytes is! Uint8List) return false;
        final label = args['label'] is String && (args['label'] as String).isNotEmpty ? args['label'] as String : 'Picture';
        haleyPictureBoard.show(bytes, label);
        return true;
      case 'count':
        return haleyPictureBoard.cards.value.length;
      case 'wants':
        final words = args['words'];
        return words is String && haleyPictureBoard.wants(words);
      case 'talk':
        // Every open card at once, the panel's own too: {words, cards: [{key, kind, docked,
        // folded}], order, top, full}. Nothing that is not wholly a card command is taken.
        final words = args['words'];
        if (words is! String) return null;
        final open = HaleyPictureViewer.handleAll(words) ?? _closeOver(words);
        if (open != null) return {'say': open, 'panel': const <Object?>[]};
        if (args['full'] == true && viewerAsk(words)?.act == ViewerAct.close) {
          return {'say': 'Closed full screen.', 'panel': [{'act': 'closeFull'}]};
        }
        // The panel's own cards are part of the same request: one "undo" brings all of it back.
        HaleyUndo.instance.group = args['group'] as String?;
        final done = haleyPictureBoard.command(
          words,
          panel: [
            for (final c in args['cards'] is List ? args['cards'] as List : const [])
              if (c is Map) CardRef('${c['key']}', '${c['kind']}', docked: c['docked'] == true, folded: c['folded'] == true,
                  playing: c['playing'] == true, paused: c['paused'] == true, copies: c['copies'] != false, bounds: _readRect(c['bounds']),
                  subtype: c['subtype'] is String ? c['subtype'] as String : null),
          ],
          order: [for (final k in args['order'] is List ? args['order'] as List : const []) '$k'],
          top: args['top'] as String?,
          blocked: [for (final r in args['blocked'] is List ? args['blocked'] as List : const [])
            if (_readRect(r) case final rect?) rect],
          coordinated: true,
        );
        HaleyUndo.instance.group = null;
        return done == null ? null : {'say': done.say, 'panel': done.panel, if (done.quiet) 'quiet': true};
      case 'words':
        final words = args['words'];
        if (words is! String) return null;
        final onPicture = HaleyPictureViewer.handleVoice(words) ?? _closeOver(words);
        if (onPicture != null) return onPicture;
        // The Files card in front: its list words are answered here, so the layer never
        // reads "open the second one" as a card or as a tap on the app underneath (B25).
        if (HaleyFilesView.showing && HaleyFilesView.words(FileRequest.plainAsk(words)) != null) {
          final ask = FileRequest.parse(words);
          if (ask != null) return (await answerSharedFile(ask, withoutScreen: true)).spoken;
        }
        // "Read the text in this picture" on the card in front: the on-phone text reader, the
        // same as in the app, never the picture model or an online review (32-bit phones too).
        if (HaleyPictureText.wants(words)) {
          bool locked() => HaleyExperience.locked || !HaleyHeadlessTurn.cardUnlocked;
          if (locked()) return 'Unlock your phone to read a picture.';
          final card = haleyPictureBoard.front;
          if (card == null || card.filesPath != null || card.minimized) {
            return 'Choose a picture first, then ask me to read it.';
          }
          // A lock or a closed panel during the read ends it, even if both come back before it finishes.
          final epoch = HaleyHeadlessTurn.lockEpoch, session = HaleyDocumentTools.sessionGeneration;
          final read = await HaleyPictureText.read(card, stillActive: () => !locked() &&
              epoch == HaleyHeadlessTurn.lockEpoch && session == HaleyDocumentTools.sessionGeneration &&
              identical(haleyPictureBoard.front, card));
          return read.spoken;
        }
        if (!haleyPictureBoard.wants(words)) return null;
        return haleyPictureBoard.answer(words, allowOnlineReview: true);
      case 'photoReply':
        // The wake panel's answer to a photo read-back: only its own receipt, once.
        return HaleyWakePhotoReview.reply(args['token'], args['yes'] == true);
      case 'replay':
        _replay?.call();
        return true;
      case 'closeAll':
        haleyPictureBoard.closeAll();
        return true;
      case 'docked':
        // For the panel's menu: Undock all shows only while something is docked.
        return haleyPictureBoard.docks.length;
      case 'allCards':
        // The wake panel's own hold menu (owner, Dec 8): the same All cards commands for the
        // cards on this layer. {act: close|dock|undock|organize, edge: left|top|right|bottom,
        // layout: grid|sideBySide|stack|byType|byTime}; answers what Haley says.
        final act = AllCards.values.asNameMap()[args['act']];
        if (act == null) return null;
        return haleyPictureBoard.allCards(act,
            edge: DockEdge.values.asNameMap()[args['edge']] ?? DockEdge.left,
            layout: BoardLayout.values.asNameMap()[args['layout']] ?? BoardLayout.grid);
    }
    throw MissingPluginException(call.method);
  }
}

class HaleyCardHostApp extends StatelessWidget {
  const HaleyCardHostApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        navigatorKey: PrivateAgentApp.navigatorKey,
        debugShowCheckedModeBanner: false,
        color: Colors.transparent,
        // Her menus and sheets over other apps wear the same dark look as inside Haley.
        theme: AppTheme.dark().copyWith(scaffoldBackgroundColor: Colors.transparent, canvasColor: Colors.transparent),
        home: const _HostPage(),
      );
}

class _HostPage extends StatefulWidget {
  const _HostPage();
  @override
  State<_HostPage> createState() => _HostPageState();
}

class _HostPageState extends State<_HostPage> {
  final _layer = GlobalKey();
  String _sent = '';
  bool _pending = false;
  late final HaleyCardOrder _order;

  @override
  void initState() {
    super.initState();
    haleyPictureBoard.cards.addListener(_report);
    _order = HaleyCardOrder(haleyPictureBoard,
        (ids) => unawaited(HaleyCardHost.focusChannel.invokeMethod<void>('order', ids).catchError((Object _) {})));
    HaleyCardHost._replay = () {
      _sent = '';
      _order.replay();
      _report();
      SchedulerBinding.instance.scheduleFrame();
    };
    SchedulerBinding.instance.addPersistentFrameCallback((_) => _report());
  }

  @override
  void dispose() {
    haleyPictureBoard.cards.removeListener(_report);
    _order.dispose();
    super.dispose();
  }

  /// After each frame: the areas that take touches, in physical pixels of this surface. While
  /// anything is open above the cards (a menu, a sheet, the full-screen viewer) it is the whole
  /// surface, so that layer is on top and fully usable.
  void _report() {
    if (_pending) return;
    _pending = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _pending = false;
      if (!mounted) return;
      final ratio = View.of(context).devicePixelRatio;
      final nav = PrivateAgentApp.navigatorKey.currentState;
      final rects = <double>[];
      final size = MediaQuery.sizeOf(context);
      if (nav != null && nav.canPop()) {
        rects.addAll([0, 0, size.width * ratio, size.height * ratio]);
      } else {
        void visit(Element e) {
          final w = e.widget;
          if (w is HaleyTouchArea) {
            final box = e.renderObject;
            if (box is RenderBox && box.hasSize && box.attached) {
              final corners = [
                box.localToGlobal(Offset.zero),
                box.localToGlobal(Offset(box.size.width, 0)),
                box.localToGlobal(Offset(0, box.size.height)),
                box.localToGlobal(Offset(box.size.width, box.size.height)),
              ];
              double l = corners.first.dx, t = corners.first.dy, r = l, b = t;
              for (final c in corners) {
                if (c.dx < l) l = c.dx;
                if (c.dx > r) r = c.dx;
                if (c.dy < t) t = c.dy;
                if (c.dy > b) b = c.dy;
              }
              rects.addAll([l * ratio, t * ratio, r * ratio, b * ratio]);
            }
            return;
          }
          e.visitChildren(visit);
        }

        (_layer.currentContext as Element?)?.visitChildren(visit);
      }
      final key = rects.map((v) => v.round()).join(',');
      if (key == _sent) return;
      _sent = key;
      unawaited(HaleyCardHost.channel.invokeMethod<void>('areas', rects).catchError((Object _) {}));
    });
  }

  @override
  Widget build(BuildContext context) => Material(
        type: MaterialType.transparency,
        child: KeyedSubtree(key: _layer, child: Stack(fit: StackFit.expand, children: [
          HaleyPictureBoardOverlay(board: haleyPictureBoard, attach: false),
          const HaleyScreenHelpCard(),
        ])),
      );
}

/// Marks a part of the card layer that takes touches when it is drawn over other apps.
class HaleyTouchArea extends SingleChildRenderObjectWidget {
  const HaleyTouchArea({super.key, super.child});
  @override
  RenderObject createRenderObject(BuildContext context) => RenderProxyBox();
}
