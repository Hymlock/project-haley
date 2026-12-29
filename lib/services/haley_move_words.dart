import 'dart:math';

/// Plain words that are easy to read, say and type, for the six that lock a moved Haley.
/// Six of these are about 54 bits, and each guess costs 600,000 rounds (MoveArchive).
const haleyMoveWords = '''
acorn actor album alley almond amber anchor angel ankle apple apron arbor arch arrow artist aspen atlas attic autumn avocado
badge bagel baker balcony ball bamboo banana band banjo barn barrel basil basket beach beacon bead beaver bell bench berry
bicycle birch bird biscuit blanket blossom blue board boat bonnet book boot bottle boulder bowl box branch bread breeze brick
bridge bronze brook broom brush bubble bucket buffalo bugle butter button cabin cable cactus cake camel camera camp canal candle
candy canoe canvas canyon captain caravan cardinal carpet carrot cart castle cat cedar cello chair chalk cheese cherry chest
chimney chorus cider cinnamon circle circus city clay cliff clock cloud clover coast coat cobalt cocoa coconut coffee coin comet
compass cookie copper coral corn cottage cotton cousin cradle crane crayon cream cricket crown crystal cupboard curtain cushion
daisy dancer dawn deer denim desert desk diamond dinner dolphin donkey door dragon drawer dream dress drum duck dune dust eagle
earth easel echo elbow elephant elm ember emerald engine envelope evening falcon farmer feather fence fern ferry fiddle field
finch finger fire fish flag flame flannel flour flower flute fog forest fork fossil fountain fox frost fruit galaxy garden garlic
gate gecko ginger giraffe glacier glass glove goat gold goose granite grape grass gravel green guitar gull hammer hammock harbor
harp harvest hazel heron hill honey horizon horse hotel house iceberg igloo indigo island ivory ivy jacket jade jaguar jam jasmine
jelly jewel jungle juniper kayak kettle key kingdom kitchen kite kitten koala ladder lagoon lake lamp lantern laurel lava lavender
leaf leather lemon lentil letter library lilac lily linen lion lizard lobster locket lotus lumber lunch magnet mango maple marble
market meadow medal melon mermaid midnight milk mill mint mirror mitten monkey moon moose morning mosaic moss mountain mouse
muffin museum mushroom music napkin necklace needle nest noodle north notebook nutmeg oak oasis oats ocean olive onion opal orange
orbit orchard orchid otter oven owl oyster paddle painter palace palm pancake panda panther paper parade parrot pasta path peach
peacock peanut pearl pebble pelican pencil penguin pepper piano picnic pigeon pillow pilot pine pirate planet plaza plum pocket
poem pond pony popcorn poppy porch potato prairie pretzel prism pumpkin puppet puppy purple puzzle quartz quilt rabbit raccoon
radio radish rail rain raisin raven ribbon rice river robin robot rocket roof rope rose ruby saddle saffron sailor salad salmon
sand sandal sapphire scarf school scooter seal season shadow shell sheriff ship shore shovel silver singer sister sketch sled
slipper snow soap soccer sofa soup sparrow spice spider spinach spiral spoon spring spruce squash squirrel stable stadium star
statue steam stone store storm stove straw stream summer sunset swallow swan sweater swing table tailor tango teapot temple tennis
tent theater thunder ticket tiger timber toast tomato torch tower town tractor trail train treasure tree trumpet tulip tunnel
turkey turnip turtle umbrella uncle valley vanilla velvet village vine violet violin volcano wagon walnut walrus water wave
whale wheat wheel whisper willow window winter wizard wolf wood wool yellow yogurt zebra zipper
''';

final _all = haleyMoveWords.trim().split(RegExp(r'\s+'));

String haleySixWords([Random? random]) {
  final r = random ?? Random.secure();
  return [for (var i = 0; i < 6; i++) _all[r.nextInt(_all.length)]].join(' ');
}

/// The word that is not one of hers, to say so before the long check. Null when all six could be right.
String? haleyWordsWrong(String typed) {
  final words = typed.toLowerCase().split(RegExp('[^a-z]+')).where((w) => w.isNotEmpty).toList();
  for (final w in words) {
    if (!_all.contains(w)) return '"$w" is not one of the words I use. Check its spelling.';
  }
  return words.length == 6 ? null : 'That is ${words.length} word${words.length == 1 ? '' : 's'}. There are six.';
}
