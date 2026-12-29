import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_code_voice.dart';
import 'package:private_agent/services/haley_code_workspace.dart';
import 'package:private_agent/services/haley_first_slice.dart';

import 'haley_both_ways.dart';

final class RegisterCodeFixture {
  RegisterCodeFixture(this.root, {required this.undo}) {
    workspace = HaleyCodeWorkspace(
      root: root,
      model: (_, request) async {
        modelCalls++;
        expect(request, contains('make the heading blue'));
        return jsonEncode({
          'edits': [
            {
              'file': 'style.css',
              'find': 'header h1 {\n  color: #222222;',
              'replace': 'header h1 {\n  color: blue;',
            },
          ],
        });
      },
    );
    voice = HaleyCodeVoice(workspace);
  }

  final Directory root;
  final bool undo;
  late final HaleyCodeWorkspace workspace;
  late final HaleyCodeVoice voice;
  late String original;
  int modelCalls = 0;
  void Function() _restoreStandIn = () {};

  Future<void> seed(HaleyBothWays h, String side) async {
    await workspace.create('Test Orchard $side');
    original = (await workspace.read('style.css'))!;
    workspace.autoKeep = undo;
    if (undo) {
      expect(await voice.answer('make the heading blue'), startsWith('Done'));
      expect(await workspace.read('style.css'), contains('color: blue;'));
    }
    modelCalls = 0;
    final standIn = answererForTest;
    _restoreStandIn = () {
      answererForTest = standIn;
    };
    answererForTest = null;
    h.coding = voice;
    h.installHandlers();
  }

  Future<String> verify(HaleyBothWays h, String side) async {
    if (undo) {
      expect(h.spoken, startsWith('Undone:'), reason: side);
      expect(await workspace.read('style.css'), original, reason: side);
      expect(modelCalls, 0, reason: side);
    } else {
      expect(h.spoken, contains('Say yes'), reason: side);
      expect(await workspace.read('style.css'), original, reason: side);
      expect(
        workspace.pending?.diff['style.css'],
        contains('+   color: blue;'),
        reason: side,
      );
      expect(modelCalls, 1, reason: side);
      await voice.answer('no');
    }
    _restoreStandIn();
    h.coding = null;
    h.installHandlers();
    return undo ? 'web-edit-undo' : 'web-edit-review';
  }
}
