import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:haley_core/link_store.dart';
import 'package:haley_core/link_merge.dart';
import 'package:haley_core/link_wire.dart';
import 'package:haley_core/link_peer.dart';
import 'package:haley_core/link_net.dart';

Future<String> _windows(String script) async {
  final win = Platform.environment['SystemRoot']!;
  final result = await Process.run(
    '$win/System32/WindowsPowerShell/v1.0/powershell.exe',
    [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      r"$ErrorActionPreference='Stop';[Console]::OutputEncoding=[Text.Encoding]::UTF8;" +
          script,
    ],
    stdoutEncoding: utf8,
  );
  if (result.exitCode != 0)
    throw StateError('Windows protection or network information unavailable.');
  return result.stdout.toString().trim();
}

Future<DeviceStore> windowsStore() async {
  final dir = Directory('${Platform.environment['LOCALAPPDATA']!}/Haley/link');
  await dir.create(recursive: true);
  final value = await _windows(r'''
 Add-Type -AssemblyName System.Security
 $p=Join-Path $env:LOCALAPPDATA 'Haley\link\device.dpapi'
 if(Test-Path -LiteralPath $p){
   $key=[Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($p),$null,'CurrentUser')
 }else{
   $key=New-Object byte[] 32
   [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($key)
   $protected=[Security.Cryptography.ProtectedData]::Protect($key,$null,'CurrentUser')
   $file=[IO.File]::Open($p,'CreateNew','Write','None')
   try{$file.Write($protected,0,$protected.Length)}finally{$file.Dispose()}
 }
 [Convert]::ToBase64String($key)
 ''');
  return DeviceStore(File('${dir.path}/store.enc'), base64Decode(value));
}

Future<Json> windowsNetwork() async =>
    jsonDecode(
          await _windows(r'''
 Add-Type -AssemblyName System.Windows.Forms
 $null=[Windows.Networking.Connectivity.NetworkInformation,Windows.Networking.Connectivity,ContentType=WindowsRuntime]
 $profile=[Windows.Networking.Connectivity.NetworkInformation]::GetInternetConnectionProfile()
 if(!$profile){'{"connected":false}';return}
 @{connected=$true;wifi=$profile.IsWlanConnectionProfile;mobile=$profile.IsWwanConnectionProfile;
 name=$profile.ProfileName;roaming=$profile.GetConnectionCost().Roaming;
 charging=([Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus -eq 'Online')}|ConvertTo-Json -Compress
 '''),
        )
        as Json;

Future<String> windowsSpeech() => _windows(r'''
 Add-Type -AssemblyName System.Speech
 $recognizer=New-Object System.Speech.Recognition.SpeechRecognitionEngine
 try{
 $recognizer.LoadGrammar((New-Object System.Speech.Recognition.DictationGrammar))
 $recognizer.SetInputToDefaultAudioDevice()
 $result=$recognizer.Recognize([TimeSpan]::FromSeconds(8))
 if($result.Confidence -ge 0.8){$result.Text}
 }finally{$recognizer.Dispose()}
 ''');

class PcLink {
  final Approval approve;
  final void Function() changed;
  PcLink(this.approve, this.changed);
  late DeviceStore vault;
  late Json state;
  late LinkPeer peer;
  late ConnectionPolicy policy;
  Json network = {};
  Process? _process;
  Timer? _timer;
  bool _checking = false;
  String status = 'Checking connection';
  Future<void> start() async {
    vault = await windowsStore();
    state = await vault.read();
    policy = state['policy'] == null
        ? ConnectionPolicy()
        : ConnectionPolicy.read(state['policy']);
    peer = LinkPeer(
      await endpointId(state['seed']),
      state,
      save,
      (_) async {},
      approve,
    );
    await peer.recover();
    await save();
    await check();
    current = this;
    _timer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => unawaited(check()),
    );
  }

  Future<void> save() async {
    state['policy'] = policy.state;
    await vault.write(state);
    changed();
  }

  void stop() {
    if (identical(current, this)) current = null;
    _timer?.cancel();
    _process?.kill();
    _process = null;
  }

  Future<void> check() async {
    if (_checking) return;
    _checking = true;
    try {
      network = await windowsNetwork();
      if (!policy.allows(network) ||
          peer.links.isEmpty &&
              !(peer.until?.isAfter(DateTime.now()) ?? false)) {
        _process?.kill();
        _process = null;
        status = peer.links.isEmpty
            ? 'Not paired'
            : 'Waiting for an allowed network';
        return;
      }
      if (_process != null) return;
      final list = await relays(state, save);
      final bin = File(Platform.resolvedExecutable).parent.path;
      final runtime = Directory('$bin/haley-iroh');
      final child = await Process.start('${runtime.path}/bin/java.exe', [
        '-cp',
        '${runtime.path}/lib/*',
        'HaleyIrohKt',
      ]);
      _process = child;
      child.stderr.drain<void>();
      child.stdin
        ..writeln(state['seed'])
        ..writeln(list.join(' '));
      unawaited(_listen(child));
    } catch (_) {
      _process?.kill();
      _process = null;
      status = 'Check Windows network access and the bundled Iroh runtime.';
    } finally {
      _checking = false;
      changed();
    }
  }

  Future<void> _listen(Process child) async {
    try {
      var first = true;
      await for (final line
          in child.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())) {
        if (_process != child) break;
        if (first) {
          require(line == peer.id);
          first = false;
          status = 'Waiting for phone';
          changed();
          continue;
        }
        try {
          require(
            line.length <= 12000000 && policy.allows(await windowsNetwork()),
          );
          final parts = line.split(' ');
          final reply = await peer.receive(
            parts.first,
            frame(base64Url.decode(parts.last)),
          );
          child.stdin.writeln(base64UrlEncode(encode(reply)));
          status = peer.links.isEmpty ? 'Check the pairing code' : 'Connected';
        } catch (_) {
          child.stdin.writeln('-');
          status = 'Request refused';
        }
        changed();
      }
    } finally {
      child.kill();
      if (_process == child) {
        _process = null;
        status = 'Disconnected';
        changed();
      }
    }
  }

  static PcLink? current;
  bool get paired => peer.links.isNotEmpty;
  Future<bool> record(String request, String reply) async {
    if (!paired) return false;
    final data = peer.replica;
    data.put(journalRow('episodes', {
      'at': DateTime.now().millisecondsSinceEpoch,
      'u': request, 'h': reply, 'source': 'ownerTyped',
    }));
    state['data'] = data.state;
    try {
      await save();
      return true;
    } on Object {
      return false;
    }
  }

  Future<String> command(String text) async {
    final words = text.trim();
    final action = policy.command(words, network['name']);
    if (action != null) {
      await save();
      await check();
      return action;
    }
    if (words == 'pair') {
      peer.offer();
      await check();
      return peer.id;
    }
    if (words == 'undo') {
      await peer.undo();
      await check();
      return 'Restored previous data.';
    }
    if (words.startsWith('revoke ')) {
      await peer.revoke(words.substring(7));
      await check();
      return 'Device revoked.';
    }
    final data = peer.replica;
    final teach = RegExp(r'^remember (.+?)\s*=\s*(.+)$').firstMatch(words);
    if (teach != null) {
      final subject = teach[1]!.trim().toLowerCase();
      final old = data.records.values
          .where((r) => r['type'] == 'memory' && r['subject'] == subject)
          .firstOrNull;
      final id = old?['id'] ?? nonce();
      data.put({
        'type': 'memory',
        'id': id,
        'subject': subject,
        'value': teach[2],
        'at': DateTime.now().millisecondsSinceEpoch,
        'kind': 'fact',
      });
      if (!data.records.containsKey(id)) return 'That fact was forgotten.';
    } else if (words.startsWith('forget ')) {
      final subject = words.substring(7).trim().toLowerCase();
      final records = data.records.values
          .where((r) => r['type'] == 'memory' && r['subject'] == subject)
          .toList();
      if (records.isEmpty) return 'No matching memory.';
      for (final r in records) {
        data.forget(r['id']);
      }
    } else {
      return 'Choose a sync setting or use remember subject = value or forget subject.';
    }
    state['data'] = data.state;
    await save();
    return 'Saved.';
  }
}
