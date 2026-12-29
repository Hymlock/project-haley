// Model selection by voice: a pick, a place in the order, a download that changes no pick, and what is left alone.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/haley_model_catalog.dart';
import 'package:private_agent/services/haley_model_finder.dart';
import 'package:private_agent/services/haley_model_pick_voice.dart';
import 'package:private_agent/services/haley_model_vault.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const vault = MethodChannel('test/pick_voice_vault');
  final did = <String>[];
  var busy = false;
  var more = <Map<String, Object>>[];
  Map<String, Object> row(String job, String id, String name, {bool here = true, bool use = false, String blocked = ''}) =>
      {'job': job, 'id': id, 'name': name, 'present': here, 'inUse': use, 'bytes': 5 << 30, 'blocked': blocked, 'online': id == 'online',
        'ownBytes': here && id != 'online' ? 5 << 30 : 0, 'downloads': id == 'online' ? <String>[] : [id]};

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    did.clear();
    busy = false;
    HaleyNameMatch.instance.clear();
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('haley/models'), (c) async {
      if (c.method == 'list') {
        return [
          {...row('chat', 'gemma', 'Gemma 4 E4B', use: true), 'slot': 'primary', 'slotAuto': true}, ...more, row('chat', 'nemotron', 'Nemotron 3.5 Bolt E4B', here: false),
          {...row('chat', 'online', 'Online model'), 'slot': 'secondary', 'slotAuto': true}, row('speech', 'nemotron', 'Nemotron Speech 0.6B', here: false),
          row('translate', 'm2m100', 'M2M100 418M', here: false, blocked: 'It needs more memory.'),
        ];
      }
      if (c.method == 'delete') {
        did.add('delete ${(c.arguments as Map)['id']}');
        return 5 << 30;
      }
      if (c.method == 'picks' || c.method == 'rerunPlan') return null;
      if (c.method == 'rerunPicker' || c.method == 'compare') did.add('${c.method} ${c.arguments}');
      if (c.method == 'pick') {
        final a = c.arguments as Map;
        did.add('${a['job']} ${a['slot']} ${a['id']}');
      }
      return true;
    });
    m.setMockMethodCallHandler(vault, (c) async {
      if (c.method == 'status') {
        return {'available': true, 'online': true, 'ramBytes': 8 << 30, 'freeBytes': 100 << 30, 'items': [{'id': 'nemotron', 'title': 'Nemotron Bolt', 'file': 'n', 'size': 5 << 30, 'phase': busy ? 'downloading' : 'missing'}, {'id': 'm2m100', 'title': 'M2M', 'file': 'm', 'size': 1 << 30}, if (did.contains('addOwn')) {'id': 'own-1', 'title': 'Nice', 'file': 'nice.gguf', 'size': 2 << 30}]};
      }
      if (c.method == 'scan') {
        return {'access': true, 'found': <Object>[], 'others': [
          {'name': 'Qwen3-4B-Q4_K_M.gguf', 'path': '/storage/emulated/0/Download/Qwen3-4B-Q4_K_M.gguf', 'size': 3 << 30, 'why': ''},
          {'name': 'eyes.gguf', 'path': '/storage/emulated/0/Documents/eyes.gguf', 'size': 1 << 30, 'why': 'It reads pictures.'},
        ]};
      }
      if (c.method == 'peek') return {'name': 'Nice', 'size': 2 << 30, 'why': ''};
      if (c.method == 'setAddress') did.add('setAddress ${(c.arguments as Map)['url']}');
      if (c.method == 'importFile') did.add('import ${(c.arguments as Map)['path']}');
      if (c.method == 'download') did.add('download');
      if (c.method == 'cancel' || c.method == 'addOwn') did.add(c.method);
      return c.method == 'addOwn' ? 'own-1' : null;
    });
  });
  final store = ModelVaultService(channel: vault, onlineAllowed: () => true);
  final asked = <String>[];
  final voice = HaleyModelPickVoice(vault: store, finder: HaleyModelFinder(vault: store, online: () => true, client: () => MockClient((r) async {
    asked.add('${r.url}');
    return http.Response('', 200, headers: {'content-length': '${5 << 30}'});
  })));
  Future<String?> yes() => HaleyNameMatch.instance.reply('yes');

  test('an address as it was said', () {
    expect(HaleyModelPickVoice.address('hugging face dot co slash maker slash Nice dash GGUF'), 'https://huggingface.co/maker/Nice-GGUF');
    expect(HaleyModelPickVoice.address('https://a.example/c.gguf'), 'https://a.example/c.gguf');
    for (final no in ['5 Main Street', 'the blue one', 'example.com', 'http://a.example']) {
      expect(HaleyModelPickVoice.address(no), isNull, reason: no);
    }
  });

  test('a spoken address is read back, and nothing is asked there before a yes', () async {
    asked.clear();
    expect(await voice.answer('the new address for Nemotron Bolt is files dot example slash bolt dot gguf'), contains('files.example/bolt.gguf'));
    expect([...asked, ...did], isEmpty);
    expect(await yes(), contains('now downloads from there'));
    expect(did, ['setAddress https://files.example/bolt.gguf']);
    did.clear();
    expect(await voice.answer('add the model from files dot example slash nice dot gguf'), contains('Is that the right address?'));
    expect(await yes(), allOf(contains('Nice from files.example'), contains('Shall I download it?')));
    expect(did, isEmpty);
    expect(await yes(), startsWith('Downloading Nice'));
    expect(did, ['addOwn', 'download']);
  });

  test('a file on the phone by its name, moved only after a yes', () async {
    expect(await voice.answer('use the model file in Downloads called Qwen three 4B'), contains('Qwen3-4B-Q4_K_M.gguf'));
    expect(did, isEmpty);
    expect(await yes(), startsWith('Checking'));
    expect(did, ['addOwn', 'import /storage/emulated/0/Download/Qwen3-4B-Q4_K_M.gguf']);
    expect(await voice.answer('use the model file called eyes'), contains('It reads pictures.'));
    expect(await voice.answer('use the model file in Downloads called eyes'), contains('no model file'));
  });

  test('another model from the same provider', () async {
    SharedPreferences.setMockInitialValues({'haley_online_allowed': true, 'ai_provider': 'ollama'});
    await SettingsService.instance.init();
    HaleyModelCatalog.clientForTest = () => MockClient((r) async => http.Response('{"data":[{"id":"grok-4"},{"id":"grok-4-fast"},{"id":"grok-3"},{"id":"grok-image"}]}', 200));
    addTearDown(() => HaleyModelCatalog.clientForTest = http.Client.new);
    expect(await voice.answer('use grok four fast as my online model'), contains('grok-4-fast'));
    expect(SettingsService.instance.model, 'grok-4-fast');
    expect(await voice.answer('use the grok 4 model from Ollama'), contains('now grok-4 '));
    expect(await voice.answer('set my online model to grok 9'), contains('no model called'));
    expect(await voice.answer('use a different online model'), allOf(contains('grok-4-fast, grok-3'), isNot(contains('image'))));
    expect(await HaleyNameMatch.instance.reply('grok-3'), contains('grok-3'));
    expect(SettingsService.instance.model, 'grok-3');
  });

  test('the online model is changed by voice while a stored choice holds Pictures: it is offered, not left unsaid', () async {
    SharedPreferences.setMockInitialValues({'haley_online_allowed': true, 'ai_provider': 'ollama'});
    await SettingsService.instance.init();
    HaleyModelCatalog.clientForTest = () => MockClient((r) async => http.Response('{"data":[{"id":"grok-4"},{"id":"grok-4.3"}]}', 200));
    more = [row('picture', 'online', 'Online: xAI'), {...row('picture', 'flux', 'FLUX', use: true), 'slot': 'primary'}];
    addTearDown(() {
      HaleyModelCatalog.clientForTest = http.Client.new;
      more = [];
    });
    expect(await voice.answer('use grok 4.3 as my online model'), allOf(contains('now grok-4.3'), contains('still first for'), contains('Pictures')));
    expect(did, isEmpty);
    await yes();
    expect(did, containsAllInOrder(['picture primary online', 'picture secondary flux']));
  });

  test('changes one job, keeping what did it next in line', () async {
    for (final said in ['Haley, please use the online model for conversation.', 'switch the conversation model to online']) {
      did.clear();
      expect(await voice.answer(said), 'Conversation now uses Online model.', reason: said);
      expect(did, ['chat primary online', 'chat secondary gemma'], reason: said);
    }
    did.clear();
    expect(await voice.answer('make the online model my fallback for conversation'), contains('Fallback'));
    expect(did, ['chat fallback online']);
  });

  test('every place by voice: asked, set, and back to automatic', () async {
    expect(await voice.answer('what are my models for conversation'), 'For Conversation. Primary: Gemma 4 E4B, automatic. Secondary: Online model, automatic. Fallback: nothing.');
    expect(await voice.answer('what is my secondary model for conversation?'), 'For Conversation. Secondary: Online model, automatic.');
    expect(await voice.answer('set my fallback model for conversation to the online model'), contains('now the Fallback'));
    expect(did, ['chat fallback online']);
    did.clear();
    expect(await voice.answer('set my secondary model for conversation to automatic'), contains('automatic again'));
    expect(await voice.answer('clear my fallback for conversation'), contains('automatic again'));
    expect(did, ['chat secondary ', 'chat fallback ']);
    expect(await voice.answer('set my secondary model for conversation to automatic', unlocked: false), contains('Unlock'));
  });

  test('one model for everything it can do, with the other jobs offered by name', () async {
    more = [row('agent', 'online', 'Online model'), row('picture', 'online', 'Online: xAI'), {...row('picture', 'flux', 'FLUX', use: true), 'slot': 'primary'}];
    addTearDown(() => more = []);
    expect(await voice.answer('use the online model for conversation'), allOf(contains('It can also do Tools and steps, Pictures'), contains('your own choice for Pictures')));
    expect(did, ['chat primary online', 'chat secondary gemma']);
    did.clear();
    expect(await yes(), contains('first for Conversation, Tools and steps, Pictures'));
    expect(did, ['agent primary online', 'picture primary online', 'picture secondary flux']);
    did.clear();
    expect(await voice.answer('use the online model for everything'), contains('Pictures'));
    expect(did, contains('picture primary online'));
    expect(await voice.answer('use a hammer for everything'), isNull);
  });

  test('says what a job uses, and goes back to automatic', () async {
    expect(await voice.answer('which model do you use for conversation?'), 'For Conversation I use Gemma 4 E4B.');
    expect(await voice.answer('which models can this phone run?'), startsWith('Ready on this phone: Gemma 4 E4B'));
    for (final ask in ['what models are you using?', 'which models do you use', 'which models are you running right now']) {
      expect(await voice.answer(ask), startsWith('For Conversation I use Gemma 4 E4B.'), reason: ask);
    }
    expect(await voice.answer('set the conversation model back to automatic'), contains('best order'));
    expect(did, ['chat primary ', 'chat secondary ', 'chat fallback ']);
  });

  test('a download keeps the pick; several names are asked about; what cannot run says why', () async {
    expect(await voice.answer('download nemotron'), allOf(contains('Nemotron Speech 0.6B'), contains('Nemotron 3.5 Bolt E4B')));
    expect(did, isEmpty);
    expect(await voice.answer('download Nemotron 3.5 Bolt'), startsWith('Downloading Nemotron 3.5 Bolt'));
    expect(did, ['download'], reason: 'no pick is stored; the phone keeps the job where it is');
    did.clear();
    expect(await voice.answer('download M2M100'), allOf(contains('does not run on this phone'), contains('Shall I?')));
    expect(did, isEmpty);
    expect(await yes(), startsWith('Downloading M2M100'));
    expect(did, contains('download'));
    expect(await voice.answer('use M2M100 for translation'), contains('needs more memory'));
    expect(await voice.answer('use nemotron for conversation'), contains('not on this phone yet'));
  });

  test('deleting and picking again wait for a yes; a no leaves everything', () async {
    expect(await voice.answer('delete the Gemma model'), contains('Shall I delete it?'));
    expect(did, isEmpty);
    expect(await HaleyNameMatch.instance.reply('no'), contains('left it'));
    expect(did, isEmpty);
    await voice.answer('delete the Gemma model');
    for (final no in ['do not delete Gemma', 'the first one', 'one', '4', '44', 'the last one', 'Gemma']) {
      await voice.answer('delete the Gemma model');
      await HaleyNameMatch.instance.reply(no);
      expect(did, isEmpty, reason: 'only a clear yes deletes: $no');
      expect(await HaleyNameMatch.instance.reply('yes'), isNull, reason: 'the question is over');
    }
    await voice.answer('delete the Gemma model');
    expect(await HaleyNameMatch.instance.reply('yes'), contains('Deleted Gemma'));
    expect(did, ['delete gemma']);
    expect(await voice.answer('run the model picker again'), contains('Shall I?'));
    expect(did, ['delete gemma']);
    await HaleyNameMatch.instance.reply('yes');
    expect(did.last, startsWith('rerunPicker'));
  });

  test('stops a download, and compares hearing models', () async {
    busy = true;
    expect(await voice.answer('stop downloading Nemotron Bolt'), contains('stopped'));
    expect(did, ['cancel']);
    expect(await voice.answer('start comparing hearing models'), contains('Comparing'));
    expect(did.last, 'compare true');
  });

  test('locked, nothing changes, but what a job uses can be asked', () async {
    for (final said in ['use the online model for conversation', 'download Nemotron 3.5 Bolt', 'delete the Gemma model', 'run the model picker again', 'add a model called Qwen3 4B', 'fix the model downloads']) {
      expect(await voice.answer(said, unlocked: false), contains('Unlock your phone'), reason: said);
    }
    expect(did, isEmpty);
    expect(await voice.answer('which model do you use for conversation', unlocked: false), contains('Gemma'));
  });

  test('everything else is left alone', () async {
    for (final said in ['use Spotify for music', 'download the song I like', 'set the speaking voice to Bella', 'set the automatic listening time to 3 seconds',
      'get me some milk', 'download Firefox', 'use the flashlight',
      'find a model airplane shop', 'delete the photo from my phone', 'stop the music download', 'fix the kitchen download', 'find model files on my phone', 'remove milk from the list',
      'the address for John is 5 Main Street', 'use the red model from Tesla', 'use the file called notes']) {
      expect(await voice.answer(said), isNull, reason: said);
    }
    expect(did, isEmpty);
  });
}
