import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel, Uint8List;

import '../app.dart';
import 'haley_ask.dart';
import 'haley_experience.dart';
import 'haley_multi_request.dart';
import 'haley_name_match.dart';
import 'haley_vision_provider.dart';

// A wake/remote or multi-step request cannot authorize an upload. An app
// request still needs this separate, foreground review of the exact pixels.
typedef ReviewVisiblePhoto = Future<String?> Function(
  Uint8List image, String question, bool Function() active, {
    Future<bool> Function()? sameSource,
  }
);

Future<String?> reviewOnlinePhoto(
  Uint8List image, String question, bool Function() samePicture, {
    Future<bool> Function()? sameSource,
  }
) async {
  final ask = HaleyAsk.current, root = HaleyAsk.root;
  final nav = PrivateAgentApp.navigatorKey.currentState;
  if (nav == null || ask == null || root == null ||
      ask.surface != AskSurface.screen || root.surface != AskSurface.screen ||
      (HaleyMultiRequest.split(root.words)?.length ?? 1) != 1 ||
      !const {AskSource.ownerTyped, AskSource.ownerTap, AskSource.ownerVoice}.contains(root.source)) return null;
  var stayedInFront = WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  final lifecycle = AppLifecycleListener(onStateChange: (state) {
    if (state != AppLifecycleState.resumed) stayedInFront = false;
  });
  bool active() => stayedInFront && nav.mounted && !HaleyExperience.locked &&
      samePicture() && HaleyNameMatch.instance.isLatestRequest(ask.turn);
  Future<bool> unlocked() async {
    try {
      if (await const MethodChannel('haley/headless_inbox').invokeMethod<bool>('unlocked') != true) return false;
      return active() && (sameSource == null || await sameSource()) && active();
    } on Object {
      return false;
    }
  }
  try {
    return await const HaleyVisionProvider().describeReviewedPhoto(image, question,
      active: active, unlocked: unlocked, review: (review) async {
        if (!active()) return false;
        return await showDialog<bool>(
          context: nav.context,
          builder: (ctx) => AlertDialog(
            title: Text('Send this photo to ${review.provider}?'),
            content: SingleChildScrollView(child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Image.memory(review.photo, height: 140, fit: BoxFit.contain),
                Text(review.question),
                const SizedBox(height: 8),
                Text('${review.model}\n${review.destination}\nOnly this photo and question will be sent. Your provider may charge for it.'),
              ],
            )),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Keep on phone')),
              FilledButton(onPressed: () => Navigator.of(ctx).pop(active()), child: const Text('Send this photo')),
            ],
          ),
        ) == true;
      },
    );
  } finally {
    lifecycle.dispose();
  }
}
