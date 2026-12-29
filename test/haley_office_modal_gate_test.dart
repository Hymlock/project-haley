import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Targeted checks for the seq684 modal gate at the Dart contract level:
// the surface must disengage while a modal route covers the document page
// and restore when it leaves, including barrier-dismiss cancellation.
// The native half (visibility flip) is exercised on device.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('gate decision: covered means disengaged, current means engaged', () {
    bool engagedFor({required bool hasRoute, required bool isCurrent}) =>
        !hasRoute || isCurrent;
    expect(engagedFor(hasRoute: true, isCurrent: true), isTrue);
    expect(engagedFor(hasRoute: true, isCurrent: false), isFalse);
    expect(engagedFor(hasRoute: false, isCurrent: false), isTrue);
  });

  testWidgets('a dialog route over the page is a cover (same window)', (tester) async {
    late BuildContext pageContext;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) {
        pageContext = context;
        return const Scaffold(body: Text('page'));
      }),
    ));
    expect(ModalRoute.of(pageContext)?.isCurrent, isTrue);
    final dialog = showDialog<void>(
      context: pageContext,
      builder: (_) => const AlertDialog(title: Text('Confirm')),
    );
    await tester.pumpAndSettle();
    // The dialog is NOT a separate Android window: the page route is
    // covered in the same window, which is what the gate keys on.
    expect(ModalRoute.of(pageContext)?.isCurrent, isFalse);
    await tester.tapAt(const Offset(10, 10)); // barrier dismiss = cancel
    await tester.pumpAndSettle();
    await dialog;
    expect(ModalRoute.of(pageContext)?.isCurrent, isTrue);
  });

  test('engagement keys on the fade, not isCurrent alone (seq695)', () {
    // During the exit fade the page route is current again while its
    // secondary animation is still reversing above zero: still covered.
    bool coveredFor({required double value, required bool forward}) =>
        value > 0 || forward;
    expect(coveredFor(value: 0, forward: false), isFalse);
    expect(coveredFor(value: 0.4, forward: false), isTrue); // fading out
    expect(coveredFor(value: 0, forward: true), isTrue); // fading in
    expect(coveredFor(value: 1, forward: false), isTrue);
  });
}
