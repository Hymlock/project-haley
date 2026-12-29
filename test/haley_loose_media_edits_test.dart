import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_media_studio.dart';
import 'package:private_agent/services/haley_picture_edits.dart';

/// Role-play wording for sound and picture edits.
void main() {
  test('loose sound edit wording reaches the studio edits', () {
    String? a(String t, {bool active = false}) {
      final x = HaleyMediaStudio.parse(t, active: active);
      return x == null ? null : '${x.action} ${x.a} ${x.b}';
    }
    expect(a('Trim this clip to the first three seconds'), 'trim 0.0 3.0');
    expect(a('Keep only the part between 1.5 and 4 seconds'), 'trim 1.5 4.0');
    expect(a('Remove the pause in the middle from two to four seconds'), 'cut 2.0 4.0');
    expect(a('Fade the last half-second out'), 'fade_out 0.5 null');
    expect(a('Fade it in for the first two seconds'), 'fade_in 2.0 null');
    expect(a('cut the first half a second off the bell', active: true), 'cut_first 0.5 null');
    expect(a('make the chime quieter', active: true), 'quieter null null');
    expect(a('Undo that audio trim', active: true), 'undo null null');
    // A made sound named loosely with nothing open is never guessed.
    expect(a('Make the chime quieter'), 'open_first null null');
    expect(HaleyMediaStudio.parse('edit the second sound from the list')!.n, 2);
    expect(a('remove from two to four seconds'), 'cut 2.0 4.0');
    expect(HaleyMediaStudio.seconds('forty five seconds'), 45);
    // No tail fade for "the first", and "my last sound" never edits another open clip.
    expect(a('fade out the first half a second', active: true), isNot(startsWith('fade_out')));
    expect(a('fade the first second out', active: true), isNot(startsWith('fade_out')));
    expect(a('make my last sound quieter', active: true), 'open_first null null');
  });

  test('a picture edit said by name is answered as a picture edit, never a new picture', () {
    for (final t in ['Straighten the photo', 'Rotate that picture a quarter turn clockwise', 'crop the image square', 'Undo just the last picture edit']) {
      expect(HaleyPictureEditor.namesEdit(t), isTrue, reason: t);
    }
    expect(HaleyPictureEdits.parse('trim the top of the picture but dont crop the sides'), isNull);
    for (final t in ['make a picture of a red car', 'show my last picture', 'what is in this photo', 'turn the volume up', 'draw me a picture of a cow']) {
      expect(HaleyPictureEditor.namesEdit(t), isFalse, reason: t);
    }
  });
}
