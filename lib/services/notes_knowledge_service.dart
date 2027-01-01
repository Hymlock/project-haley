import 'dart:convert';
import 'haley_sealed_prefs.dart';
import 'haley_undo.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class NoteEntry {
  final String id;
  String title;
  String content;
  List<String> tags;
  bool isPinned;
  DateTime updatedAt;
  final DateTime createdAt;

  NoteEntry({
    required this.id,
    required this.title,
    required this.content,
    this.tags = const [],
    this.isPinned = false,
    required this.updatedAt,
    required this.createdAt,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'content': content,
        'tags': tags,
        'isPinned': isPinned,
        'updatedAt': updatedAt.toIso8601String(),
        'createdAt': createdAt.toIso8601String(),
      };

  factory NoteEntry.fromJson(Map<String, dynamic> json) => NoteEntry(
        id: json['id'] as String? ?? UniqueKey().toString(),
        title: json['title'] as String? ?? 'Untitled Note',
        content: json['content'] as String? ?? '',
        tags: (json['tags'] as List?)?.map((t) => t.toString()).toList() ?? [],
        isPinned: json['isPinned'] as bool? ?? false,
        updatedAt: json['updatedAt'] != null
            ? DateTime.tryParse(json['updatedAt'].toString()) ?? DateTime.now()
            : DateTime.now(),
        createdAt: json['createdAt'] != null
            ? DateTime.tryParse(json['createdAt'].toString()) ?? DateTime.now()
            : DateTime.now(),
      );
}

/// Note-taking & searchable personal knowledge base.
class NotesKnowledgeService extends ChangeNotifier {
  NotesKnowledgeService._();
  static final NotesKnowledgeService instance = NotesKnowledgeService._();

  static const _storageKey = 'jarvis_notes_knowledge_v1';
  final List<NoteEntry> _notes = [];
  Future<void>? _initializing;

  static final _voiceNotesQuery = RegExp(
    r'^(?:please )?search (?:my |the )?notes for (.{1,160}?)\s*[.?!]?$',
    caseSensitive: false,
  );

  /// The explicit owner voice command, never interpreted as a document search.
  static String? voiceSearchSubject(String transcript) {
    final query = _voiceNotesQuery.firstMatch(transcript.trim())?.group(1)?.trim();
    return query == null || query.isEmpty ? null : query;
  }

  /// One reply from both surfaces. No account, planner or model sees the note.
  Future<String?> answerSearch(String said, {required bool Function() unlocked}) async {
    final subject = voiceSearchSubject(said);
    if (subject == null) return null;
    const locked = 'Unlock the phone to search your notes.';
    if (!unlocked()) return locked;
    try {
      final message = await countMatchesSpoken(subject);
      return unlocked() ? message : locked;
    } on Object {
      return unlocked() ? 'I could not open your notes just now.' : locked;
    }
  }

  /// Reuses the regular notes store without reading private note text aloud.
  Future<String> countMatchesSpoken(String query) async {
    query = query.trim();
    if (query.isEmpty) return 'Tell me what to search for in your notes.';
    await init();
    var count = searchNotes(query).length;
    if (count == 0) {
      final loose = query.replaceFirst(RegExp(r'^(?:the|a|an)\s+', caseSensitive: false), '');
      if (loose.isNotEmpty && loose != query) count = searchNotes(loose).length;
    }
    if (count == 0) return 'I found no matching notes.';
    if (count == 1) return 'I found one matching note. Open Notes to view it.';
    return 'I found $count matching notes. Open Notes to view them.';
  }

  List<NoteEntry> get notes => List.unmodifiable(_notes);

  Future<void> init() => _initializing ??= _loadNotes().onError(
    (Object error, StackTrace stack) {
      _initializing = null;
      Error.throwWithStackTrace(error, stack);
    },
  );

  /// Reads the notes again from storage (another engine may have changed them).
  Future<void> refresh() {
    _initializing = null;
    return init();
  }

  /// Every change starts from what is stored now: the screen and the wake card each keep a copy,
  /// and a change made from a copy loaded earlier wrote over a note the other had added (review
  /// Dec 30, #1).
  Future<void> _fromStorage() async {
    try {
      await (await SharedPreferences.getInstance()).reload();
    } on Object {
      // storage not reachable here (a host test): the copy in memory stands
    }
    await refresh();
  }

  /// One change at a time, each from what is stored now: two changes that overlap would each
  /// load before the other saved, and the second would write over the first.
  Future<void> _changing = Future.value();
  Future<T> _change<T>(Future<T> Function() body) {
    final run = _changing.then((_) async {
      await _fromStorage();
      return body();
    });
    _changing = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  Future<void> _loadNotes() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = await HaleySealedPrefs.read(prefs, _storageKey);
    _notes.clear(); // storage is the truth, also when it is empty
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _notes.clear();
          for (final e in decoded) {
            if (e is Map) {
              _notes.add(
                NoteEntry.fromJson(e.map((k, v) => MapEntry('$k', v))),
              );
            }
          }
        }
      } catch (_) {}
    }
    _sortNotes();
    notifyListeners();
  }

  void _sortNotes() {
    _notes.sort((a, b) {
      if (a.isPinned && !b.isPinned) return -1;
      if (!a.isPinned && b.isPinned) return 1;
      return b.updatedAt.compareTo(a.updatedAt);
    });
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await HaleySealedPrefs.write(
      prefs,
      _storageKey,
      jsonEncode(_notes.map((n) => n.toJson()).toList()),
    );
    notifyListeners();
  }

  /// Adds a new note to the knowledge base.
  Future<NoteEntry> addNote({
    required String title,
    required String content,
    List<String> tags = const [],
    bool isPinned = false,
  }) => _change(() async {
    final note = NoteEntry(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      title: title.trim().isEmpty ? 'Note ${DateTime.now().month}/${DateTime.now().day}' : title.trim(),
      content: content.trim(),
      tags: tags,
      isPinned: isPinned,
      updatedAt: DateTime.now(),
      createdAt: DateTime.now(),
    );
    _notes.insert(0, note);
    _sortNotes();
    await _persist();
    return note;
  });

  /// Updates an existing note.
  Future<void> updateNote(
    String id, {
    String? title,
    String? content,
    List<String>? tags,
    bool? isPinned,
  }) => _change(() async {
    final index = _notes.indexWhere((n) => n.id == id);
    if (index >= 0) {
      final old = _notes[index];
      _notes[index] = NoteEntry(
        id: old.id,
        title: title?.trim() ?? old.title,
        content: content?.trim() ?? old.content,
        tags: tags ?? old.tags,
        isPinned: isPinned ?? old.isPinned,
        updatedAt: DateTime.now(),
        createdAt: old.createdAt,
      );
      final left = _notes[index];
      _sortNotes();
      await _persist();
      HaleyUndo.instance.did(() async => await _putBack(old, left)
          ? Undone.done('I put "${old.title}" back as it was.',
              redo: () async => await _putBack(left, old) ? const Undone.done('Done again.') : const Undone.gone('That note has changed since, so I left it.'))
          : const Undone.gone('That note has changed since, so I left it.'));
    }
  });

  /// [was] in place of [now], only while the note still is exactly [now].
  Future<bool> _putBack(NoteEntry was, NoteEntry now) => _change(() async {
    final i = _notes.indexWhere((n) => n.id == now.id);
    if (i < 0 || encodeUndoSnapshot(_notes[i]) != encodeUndoSnapshot(now)) return false;
    _notes[i] = was;
    _sortNotes();
    await _persist();
    return true;
  });

  static String encodeUndoSnapshot(NoteEntry note) => jsonEncode(note.toJson());

  /// Uses the current persisted version, never the newest note or a cached list.
  Future<bool> undoExactVoiceNote(String id, String snapshot) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final raw = await HaleySealedPrefs.read(prefs, _storageKey);
      if (raw == null) return false;
      final data = jsonDecode(raw);
      if (data is! List) return false;
      final indexes = <int>[
        for (var i = 0; i < data.length; i++)
          if (data[i] is Map && (data[i] as Map)['id'] == id) i,
      ];
      if (indexes.length != 1 || jsonEncode(data[indexes.single]) != snapshot) return false;
      data.removeAt(indexes.single);
      final saved = jsonEncode(data);
      if (!await HaleySealedPrefs.write(prefs, _storageKey, saved)) return false;
      await prefs.reload();
      final confirmed = await HaleySealedPrefs.read(prefs, _storageKey) == saved;
      await refresh();
      return confirmed;
    } on Object {
      return false;
    }
  }

  /// Deletes a note.
  Future<void> deleteNote(String id) => _change(() async {
    final gone = _notes.where((n) => n.id == id).firstOrNull;
    if (gone == null) return;
    _notes.remove(gone);
    await _persist();
    HaleyUndo.instance.did(() async {
      await refresh();
      if (_notes.any((n) => n.id == id)) return const Undone.gone('That note is already there.');
      _notes.add(gone);
      _sortNotes();
      await _persist();
      return Undone.done('I brought back "${gone.title}".');
    });
  });

  /// Searches notes and knowledge entries by query keywords.
  List<NoteEntry> searchNotes(String query) {
    final q = query.toLowerCase().trim();
    if (q.isEmpty) return notes;
    return _notes.where((n) {
      final inTitle = n.title.toLowerCase().contains(q);
      final inContent = n.content.toLowerCase().contains(q);
      final inTags = n.tags.any((t) => t.toLowerCase().contains(q));
      return inTitle || inContent || inTags;
    }).toList();
  }

  /// Formats note search result for voice synthesis.
  String searchNotesSpoken(String query) {
    final hits = searchNotes(query);
    if (hits.isEmpty) {
      return 'I searched your personal knowledge base, but found no notes regarding "$query".';
    }
    final top = hits.first;
    return 'From your notes on ${top.title}: ${top.content}';
  }
}

