// With any card open, every panel request first asks the card layer; an unanswered call left
// that request, and every later one, waiting for ever. Both card calls now end once: with the
// answer, or with a line that says to check before asking again, never routed on (no command twice).
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the card layer calls are bounded and answer once', () {
    final java = File('android/app/src/main/java/com/local/haley/agent/HaleyHeadless.java').readAsStringSync();
    for (final call in ['static void cardWords(', 'static void cardTalk(']) {
      final body = java.substring(java.indexOf(call), java.indexOf('});', java.indexOf(call)));
      expect(body, contains('once(done, CARD_'), reason: call);
      expect(body, isNot(contains('done.accept(r')), reason: call);
    }
    expect(java, contains('Check whether it was done before you ask again.'));
    expect(java, contains('removeCallbacks(timeout)'));
    expect(java, contains('compareAndSet(false, true)'));
    final session = File('android/app/src/main/java/com/local/haley/agent/HaleyAssistantSessionService.java').readAsStringSync();
    expect(session, contains('!HaleyHeadless.WAITED.equals(out)'), reason: 'a timeout closes no card');
  });

  test('Close on a live document with unsaved edits asks on the card, and the card can always be closed', () {
    final s = File('android/app/src/main/java/com/local/haley/agent/HaleyAssistantSessionService.java').readAsStringSync();
    final allow = s.substring(s.indexOf('private boolean allowOfficeCardClose'), s.indexOf('private boolean handleLiveOfficeWords'));
    expect(allow, contains('askOfficeClose(live, card)'));
    expect(allow, contains('if (closingAnyway == card) { closingAnyway = null; return true; }'));
    expect(allow, contains('"Save a copy first"'));
    expect(allow, contains('"Close the card, keep the edits"'));
    expect(allow, contains('"Keep the card open"'));
    expect(allow, contains('if (cardLayer == null) return true;'), reason: 'no layer to ask on: Close still closes');
    expect(allow, contains('officeMenuShade != null && officeMenuShade.getParent() != null) return;'), reason: 'one question, never a second');
  });

  test('a live Office card grows in size, never in scale, and its page follows every size change', () {
    final s = File('android/app/src/main/java/com/local/haley/agent/HaleyAssistantSessionService.java').readAsStringSync();
    final grow = s.substring(s.indexOf('private void resizeCard(View card, boolean bigger)'), s.indexOf('private void large(View card)'));
    expect(grow, contains('live.slot.setLayoutParams(at);'));
    expect(grow, contains('card.setScaleX(1f);'));
    expect(RegExp(r'getScaleX\(\) \* \(').allMatches(s).length, 1, reason: 'bigger/smaller go through resizeCard only');
    expect(s, contains('if (liveOffice != null && liveOffice.card == v) return true;'));
    expect(s, contains('(next.getWidth() != sentW || next.getHeight() != sentH)'));
    expect(s, contains('if (hosted == next && !sizedReady && permitted()'));
  });

  test('every close of a changed card saves or asks: Office save-a-copy works from any card state; code typing is kept', () {
    final s = File('android/app/src/main/java/com/local/haley/agent/HaleyAssistantSessionService.java').readAsStringSync();
    expect(s, contains('if (liveOffice != null && liveOffice.card == card) scale = 1f;'));
    expect(s, contains('c.setScaleX(office ? 1f : sx)'));
    expect(s, contains('if (!openInHaley("office", Long.toString(open), "adopt")) {'));
    expect(s, contains('if (HaleyOfficeHost.screenShows()) { hide(); return; }'));
    expect(s, contains("|| currentOfficeSession(HaleyOfficeHost.openDocument()) != open) return;"));
    expect(s, contains('answer = closedReply(all, out);'));
    expect(s, contains('told = closedReply(shut, told);'));
    expect(s, contains('return closedReply(all, all.size() == 1 ? "Closed it." : "Closed them.");'));
    expect(s, contains('told = closedReply(picked,'));
    expect(File('lib/widgets/haley_studio_panel.dart').readAsStringSync(), contains("'Stop and save the recording, then close'"));
    final code = File('lib/widgets/haley_code_panel.dart').readAsStringSync();
    expect(code, contains("Kept your typing in \$file when the code view closed"));
    // Every way out finishes the word being composed and saves first (Dec 29).
    expect(code, contains('await widget.voice.showFile(() { ws.select(f); return true; });'));
    expect(code, contains('gen == _loadGen'));
    expect(code, contains("runJavaScript('haleyEnd(\$id)')"));
    expect(code, contains("runJavaScriptReturningResult('haleyPeek()')"));
    // Nothing is saved, and the blank editor is never written over a file, before it is shown.
    expect(code, contains('if (!_ready) return !_dirty;'));
    expect(code, contains('if (web == null || !_ready) return false;'));
    final page = File('assets/code_editor/editor.html').readAsStringSync();
    expect(page, contains("readOnly: 'nocursor'"));
    expect(page, contains('c && !c.done'));
    // Taps in the text keep CodeMirror's own handling, right on the phone at human speed (Dec 29).
    expect(File('assets/code_editor/codemirror.js').readAsStringSync(), contains('"touchstart", function () { return input.forceCompositionEnd(); }'));
    expect(page, isNot(contains('forceCompositionEnd')));
    expect(code, isNot(contains("runJavaScriptReturningResult('haleyGet()')")));
    expect(code, contains('if (await voice.leaveCode()) voice.view.value = null;'));
    expect(code, isNot(contains('DropdownButton')), reason: 'a dropdown above the Navigator never opens');
    expect(code, contains('final file = _typedFile ?? ws.currentFile;'));
    expect(code, contains('_keptTyping[key] = typed; // kept first'));
    expect(code, contains("_saving ??= _saveOnce()"));
    expect(code, contains('if (ok && !newer) {'));
    expect(code, contains('ok = await _inOrder(key, () async {'));
    expect(code, contains('if (ok && _keptMark[key] == mark) { _keptTyping.remove(key);'));
    expect(File('lib/services/haley_code_workspace.dart').readAsStringSync(), contains("[relative], at: project);"));
    expect(File('assets/code_editor/editor.html').readAsStringSync(), contains("if (window.HaleyEditor) HaleyEditor.postMessage('text:' + cm.getValue());"));
    expect(File('lib/widgets/haley_studio_panel.dart').readAsStringSync(), contains("!widget.studio.recording && said.startsWith('Saved')"));
  });

  test('the Office keyboard is asked for again a few times for the same tap, never after Done, another tap or focus elsewhere', () {
    final k = File('android/haley-office/src/main/java/dev/offlineoffice/office/OfficeTypingView.kt').readAsStringSync();
    expect(k, contains('confirm(++tap, 0)'));
    expect(k, contains('if (forTap != tap || !armed || !isAttachedToWindow) return@postDelayed'));
    // Focus away for a moment (the Edit surface swap, Dec 30) is checked again, never taken from a field the person chose.
    expect(k, contains('if (!hasFocus() && lostToNobody()) requestFocus()'));
    expect(k, contains('if (tries >= 5) return@postDelayed'));
    expect(k, contains('armed = false\n        tap++'));
  });

  test('a changed document can always be finished with: discard asks twice, and asking with no card brings the choices back', () {
    final s = File('android/app/src/main/java/com/local/haley/agent/HaleyAssistantSessionService.java').readAsStringSync();
    final b = File('android/app/src/haleyOffice/kotlin/com/privateagent/private_agent/HaleyOfficeBridge.kt').readAsStringSync();
    final w = File('lib/services/haley_document_workspace.dart').readAsStringSync();
    expect(s, contains('new MenuItem("?", "Discard the edits", "Asks once more, then closes it without them", () -> askOfficeDiscard(live, card)),'));
    expect(s, contains('new MenuItem("?", "Discard them for good",'));
    expect(s, contains('HaleyOfficeHost.discard(open, closed -> main.post(() -> {'));
    expect(s, contains('if (handleOfficeCloseByName(said)) return;'));
    expect(s.indexOf('if (handleOfficeCloseByName(said)) return;'), lessThan(s.indexOf('askCards(said, () -> { }, () -> {')));
    // By name also while the changed document's card is showing (emulator, Dec 29).
    final byName = s.substring(s.indexOf('private boolean handleOfficeCloseByName(String said) {'));
    expect(byName.substring(0, byName.indexOf('officeCard(session);')), isNot(contains('liveOffice.card.getParent() == cardLayer) return false')));
    // She never sends the owner to a Resume Haley button that may not be on screen.
    expect(w, isNot(contains('tap Resume Haley')));
    expect(b, contains('fun discardForCard(session: Long, done: java.util.function.Consumer<Boolean>): Boolean {'));
    expect(b, contains('else { close(); true }'));
    expect(w, contains('still has unsaved edits, so I kept it open. Say "close \$open" to save a copy '));
    expect(w, isNot(contains("'Save or close the current document before opening another.'")));
  });
}
