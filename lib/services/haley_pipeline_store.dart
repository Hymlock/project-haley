// The owner's saved Pipeline Studio graphs (Studio TextGraph v2 JSON), on this
// device only. Names are what "run workflow X" and learned workflows match.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_pipeline.dart';

final class HaleyPipelineStore extends ChangeNotifier {
  HaleyPipelineStore._();
  static final HaleyPipelineStore instance = HaleyPipelineStore._();

  static const _key = 'haley.pipelines.v2';
  static const maxGraphs = 40;
  Map<String, String> _graphs = {};

  Map<String, String> get graphs => Map.unmodifiable(_graphs);
  List<String> get names => _graphs.keys.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

  /// The old text shelf still runs by voice before it is imported.
  static List<String>? savedNamesForInventory(SharedPreferences prefs) {
    final raw = prefs.getString(_key);
    if (raw == null) return const [];
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    final names = <String>[];
    for (final entry in decoded.entries) {
      if (entry.key is! String || entry.value is! String) return null;
      try {
        HaleyPipeline.decode(entry.value as String);
        names.add(entry.key as String);
      } on PipelineError {
        return null;
      }
    }
    return names;
  }

  Future<void> load() async {
    final raw = (await SharedPreferences.getInstance()).getString(_key);
    final out = <String, String>{};
    if (raw != null) {
      try {
        final m = jsonDecode(raw);
        if (m is Map) {
          for (final e in m.entries) {
            if (e.key is String && e.value is String) {
              try {
                HaleyPipeline.decode(e.value as String);
                out[e.key as String] = e.value as String;
              } on PipelineError {
                // A broken entry is dropped rather than run.
              }
            }
          }
        }
      } on FormatException {
        // Corrupt store: start empty.
      }
    }
    _graphs = out;
    notifyListeners();
  }

  /// Validates first; throws [PipelineError] with a readable message.
  Future<void> save(String wire) async {
    final g = HaleyPipeline.decode(wire);
    if (!_graphs.containsKey(g.name) && _graphs.length >= maxGraphs) throw PipelineError('You have $maxGraphs workflows already.');
    await _persist({..._graphs, g.name: wire});
  }

  Future<void> remove(String name) async {
    await _persist({..._graphs}..remove(name));
  }

  Future<void> _persist(Map<String, String> next) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(_key, jsonEncode(next))) {
      throw PipelineError('Could not save workflows on this device.');
    }
    _graphs = next;
    notifyListeners();
  }
}
