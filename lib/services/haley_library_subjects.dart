// What a thing Haley made is about, from the words it was asked for with: its name
// ("Deer In Snow") and the folder it belongs in (Animals). Word lists only, so it works offline
// and gives the same answer every time.
import 'haley_library.dart';

abstract final class HaleySubjects {
  static const filler = {
    'a', 'an', 'the', 'of', 'with', 'and', 'in', 'on', 'at', 'to', 'for', 'me', 'my', 'please', 'make', 'create',
    'generate', 'draw', 'paint', 'picture', 'image', 'photo', 'song', 'sound', 'some', 'that', 'is', 'about', 'haley',
  };
  static const _small = {'a', 'an', 'the'};

  static String stem(String w) => w.length > 4 && w.endsWith('ies')
      ? '${w.substring(0, w.length - 3)}y'
      : w.length > 4 && RegExp(r'(?:ch|sh|x|ss)es$').hasMatch(w)
          ? w.substring(0, w.length - 2)
          : w.length > 3 && w.endsWith('s') && !w.endsWith('ss')
              ? w.substring(0, w.length - 1)
              : w;

  static List<String> _said(String text) => [
        for (final w in text.toLowerCase().replaceAll(RegExp(r'[^a-z0-9 ]'), ' ').split(RegExp(r'\s+')))
          if (w.isNotEmpty) stem(w),
      ];

  /// The words that say something, singular.
  static Set<String> words(String text) => {
        for (final w in _said(text))
          if (w.length > 1 && !filler.contains(w)) w,
      };

  static final _ask = RegExp(
      r'^(?:(?:please|can you|could you|haley|i want|i need|id like|lets|now|also) )*(?:(?:make|create|generate|draw|paint|give|show|compose|write|play|render|design|sketch) )?(?:me |us )?(?:(?:a|an|the|another|one more|some|\d+) )?(?:(?:new|nice|beautiful|short|quick|realistic) )*(?:(?:picture|image|photo|photograph|drawing|painting|illustration|song|sound|sound effect|clip|chart|graph)s? (?:of|about|for|showing|with) )?',
      caseSensitive: false);

  /// "make me a picture of a deer in snow" -> "Deer In Snow".
  static String title(String prompt) {
    final said = prompt
        .replaceAll(RegExp("['’]"), '')
        .replaceAll(RegExp(r'[^\p{L}\p{N} -]', unicode: true), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final rest = said.replaceFirst(_ask, '').trim();
    final all = [
      for (final w in (rest.isEmpty ? said : rest).split(' '))
        if (w.isNotEmpty && !_small.contains(w.toLowerCase())) w,
    ].take(8).toList();
    while (all.length > 1 && filler.contains(all.last.toLowerCase())) {
      all.removeLast();
    }
    final name = all.map((w) => '${w[0].toUpperCase()}${w.substring(1)}').join(' ');
    return name.length > 80 ? name.substring(0, 80).trim() : name;
  }

  static const _pictures = {
    'Sentry': 'sentry',
    'Animals':
        'animal deer fox cat kitten dog puppy horse cow bull pig sheep goat lamb bird eagle owl hawk duck goose swan chicken rooster parrot penguin wolf wolves bear lion tiger leopard cheetah elephant giraffe zebra monkey gorilla ape rabbit bunny squirrel raccoon mouse mice rat hamster fish shark whale dolphin octopus turtle tortoise frog toad snake lizard dragon dinosaur insect butterfly bee spider ant moose elk buffalo bison donkey camel kangaroo koala panda otter beaver seal crab lobster unicorn kitty pony hedgehog bat crow raven wildlife pet creature',
    'People':
        'man men woman women boy girl person people child children kid baby portrait face selfie family friend couple bride groom king queen prince princess warrior knight soldier astronaut wizard witch pirate cowboy farmer doctor nurse chef dancer singer lady guy elf vampire superhero grandma grandpa mother father santa',
    'Food and drink':
        'food cake pizza burger bread cheese fruit apple banana orange strawberry vegetable soup salad sandwich pasta noodle sushi steak breakfast lunch dinner dessert cookie pie chocolate coffee tea wine beer cocktail drink donut pancake taco rice egg bacon',
    'Vehicles':
        'car truck motorcycle motorbike bike bicycle bus train plane airplane aircraft jet helicopter boat ship yacht sailboat tractor van suv tank rocket spaceship spacecraft submarine scooter vehicle locomotive',
    'Landscapes':
        'landscape mountain hill valley forest wood tree lake river ocean sea beach coast island desert canyon waterfall sunset sunrise sky cloud field meadow garden flower rose snow winter autumn fall spring jungle volcano glacier prairie scenery nature night moon star aurora galaxy planet space nebula rainbow storm lightning',
    'Buildings and places':
        'house home building city town village street castle tower bridge church temple barn cabin cottage skyscraper skyline room kitchen bedroom office shop store farm stadium palace lighthouse ruin park road',
    'Art and design':
        'logo icon abstract pattern wallpaper poster sticker cartoon anime sketch symbol background texture design tattoo banner mascot emblem',
    'Objects':
        'robot computer phone clock watch book guitar piano chair table lamp toy sword gun tool machine camera shoe hat dress ring crown ball bottle cup box gift',
  };
  static const _songs = {
    'Country': 'country bluegrass cowboy honky',
    'Rock': 'rock metal punk grunge',
    'Pop': 'pop',
    'Hip hop': 'rap hip hop trap',
    'Electronic': 'electronic techno house edm dance synthwave dubstep trance synth',
    'Jazz and blues': 'jazz blues swing saxophone',
    'Classical': 'classical orchestra orchestral symphony violin cello',
    'Calm': 'calm relaxing ambient lofi sleep meditation peaceful lullaby soothing',
    'Holiday': 'christmas holiday birthday halloween',
    'Folk': 'folk acoustic celtic irish',
    'Gospel': 'gospel worship hymn',
  };
  static const _sounds = {
    'Animals': 'animal dog cat bird bark meow rooster cow horse lion wolf howl owl frog cricket bee chirp growl roar duck',
    'Nature and weather': 'rain thunder thunderstorm wind storm ocean wave river stream waterfall forest fire campfire water lightning',
    'Vehicles and machines': 'car engine truck train plane helicopter motor horn siren motorcycle boat machine drill saw robot',
    'Alerts': 'alarm bell ring ringtone notification beep chime buzzer ding alert',
    'People': 'laugh laughing laughter applause crowd clap footstep scream voice cheer cough sneeze',
    'Effects': 'explosion laser whoosh gun shot gunshot door glass magic game punch',
  };
  static const _documents = {
    'Money': 'budget invoice receipt tax bill expense income loan payment bank salary price cost sale',
    'Work': 'work meeting project report resume job business client proposal letter contract',
    'Home': 'recipe grocery groceries shopping house garden repair cleaning chore',
    'Health': 'health medical doctor medicine diet workout exercise sleep step heart weight',
    'Travel': 'travel trip flight hotel itinerary vacation',
    'School': 'school homework essay class study lesson',
    'Phone and sensors': 'battery sensor light pressure movement bluetooth temperature',
  };

  static final _sets = {
    for (final lists in [_pictures, _songs, _sounds, _documents])
      for (final v in lists.values) v: {for (final w in v.split(' ')) ...{w, stem(w)}},
  };

  /// The subject folder for [prompt], or null when it has none of its own.
  static String? of(LibraryKind kind, String prompt) {
    final lists = switch (kind) {
      LibraryKind.pictures || LibraryKind.videos => _pictures,
      LibraryKind.songs => _songs,
      LibraryKind.sounds => _sounds,
      LibraryKind.documents || LibraryKind.charts || LibraryKind.recordings => _documents,
      _ => null,
    };
    if (lists == null) return null;
    // The first thing named is what it is of: "a deer in the snow" is a deer, "a truck by a lake" a truck.
    for (final w in _said(prompt)) {
      for (final e in lists.entries) {
        if (_sets[e.value]!.contains(w)) return e.key;
      }
    }
    return identical(lists, _documents) ? null : 'Other';
  }
}
