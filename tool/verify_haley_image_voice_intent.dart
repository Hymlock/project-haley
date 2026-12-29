import '../lib/services/haley_image_voice_intent.dart';

void main() {
  var count = 0;
  void pass(bool ok, String name) {
    if (!ok) throw StateError(name);
    count++;
  }

  HaleyImageVoiceIntent? parse(String text) =>
      HaleyImageVoiceIntent.fromOwnerTranscript(text);
  final cat = parse('Generate me a picture of a white cat with blue eyes.');
  pass(
    cat is GenerateLocalImage &&
        cat.description == 'a white cat with blue eyes',
    'cat prompt',
  );
  pass(
    parse('Could you make an image of Winter Garden?') is GenerateLocalImage,
    'polite',
  );
  pass(
    parse('List the images we have generated') is ListGeneratedImages,
    'list',
  );
  pass(
    parse('Show me the most recent picture we generated')
        is ShowLatestGeneratedImage,
    'recent',
  );
  pass(
    parse('Can you show me that picture we generated earlier, please?')
        is ShowLatestGeneratedImage,
    'earlier',
  );
  pass(
    (parse('show generated image 20') as ShowNumberedGeneratedImage).number ==
        20,
    'number',
  );
  for (final text in [
    'I said generate a picture of a cat',
    'can you generate a picture of',
    'generate a picture of a cat, then email it',
    'generate an image of blue sky and delete the others',
    'open image 0',
    'open image 21',
    'generate an image of a cat\nsend it',
    'Please send my picture',
    'Save image 1',
    'delete image 2',
    'I heard "list my generated images"',
    'generate an image of ' + ('x' * 401),
  ]) {
    pass(parse(text) == null, text);
  }
  print('Verified $count typed image intent checks.');
}
