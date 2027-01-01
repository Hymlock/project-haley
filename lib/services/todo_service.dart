import 'dart:convert';
import 'haley_sealed_prefs.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum TodoPriority { low, medium, high }

class TodoItem {
  final String id;
  final String title;
  final TodoPriority priority;
  final DateTime? dueDate;
  bool isDone;
  final DateTime createdAt;

  /// 'shopping' for what was put on the shopping list; null is the to-do list.
  final String? list;

  TodoItem({
    required this.id,
    required this.title,
    this.priority = TodoPriority.medium,
    this.dueDate,
    this.isDone = false,
    required this.createdAt,
    this.list,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'priority': priority.name,
        'dueDate': dueDate?.toIso8601String(),
        'isDone': isDone,
        'createdAt': createdAt.toIso8601String(),
        'list': ?list,
      };

  factory TodoItem.fromJson(Map<String, dynamic> json) => TodoItem(
        id: json['id'] as String? ?? UniqueKey().toString(),
        title: json['title'] as String? ?? '',
        priority: TodoPriority.values.firstWhere(
          (p) => p.name == json['priority'],
          orElse: () => TodoPriority.medium,
        ),
        dueDate: json['dueDate'] != null
            ? DateTime.tryParse(json['dueDate'].toString())
            : null,
        isDone: json['isDone'] as bool? ?? false,
        createdAt: json['createdAt'] != null
            ? DateTime.tryParse(json['createdAt'].toString()) ?? DateTime.now()
            : DateTime.now(),
        list: json['list'] as String?,
      );
}

/// To-do list & task tracking engine.
class TodoService extends ChangeNotifier {
  TodoService._();
  static final TodoService instance = TodoService._();

  static const _storageKey = 'jarvis_todos_v1';
  final List<TodoItem> _items = [];
  bool _initialized = false;

  List<TodoItem> get items => List.unmodifiable(_items);
  List<TodoItem> get pendingItems =>
      List.unmodifiable(_items.where((i) => !i.isDone));
  /// What is still open on one of the lists: 'shopping', or null for the to-do list.
  List<TodoItem> open(String? list) => [for (final i in pendingItems) if (i.list == list) i];

  List<TodoItem> get completedItems =>
      List.unmodifiable(_items.where((i) => i.isDone));

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    final prefs = await SharedPreferences.getInstance();
    final raw = await HaleySealedPrefs.read(prefs, _storageKey);
    _items.clear(); // storage is the truth, also when it is empty
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _items.clear();
          for (final e in decoded) {
            if (e is Map) {
              _items.add(
                TodoItem.fromJson(e.map((k, v) => MapEntry('$k', v))),
              );
            }
          }
        }
      } catch (_) {}
    }
    notifyListeners();
  }

  /// Reads the list again from storage (another engine may have changed it).
  Future<void> refresh() {
    _initialized = false;
    return init();
  }

  /// Every change starts from what is stored now and is made one at a time: the screen and the
  /// wake card each keep a copy, and a change made from a copy loaded earlier wrote over what the
  /// other had added (review Dec 30, #1: milk added by wake word was gone after a tick on the screen).
  Future<void> _changing = Future.value();
  Future<T> _change<T>(Future<T> Function() body) {
    final run = _changing.then((_) async {
      try {
        await (await SharedPreferences.getInstance()).reload();
      } on Object {
        // storage not reachable here (a host test): the copy in memory stands
      }
      await refresh();
      return body();
    });
    _changing = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  Future<bool> _persist({bool publish = true}) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = await HaleySealedPrefs.write(
      prefs,
      _storageKey,
      jsonEncode(_items.map((i) => i.toJson()).toList()),
    );
    if (publish) notifyListeners();
    return saved;
  }

  /// Adds a new task to the user's to-do list.
  Future<TodoItem> addTodo(String title, {String priority = 'medium'}) {
    final p = priority.toLowerCase() == 'high'
        ? TodoPriority.high
        : (priority.toLowerCase() == 'low'
            ? TodoPriority.low
            : TodoPriority.medium);
    return addTask(title, priority: p);
  }

  Future<TodoItem> addTask(
    String title, {
    TodoPriority priority = TodoPriority.medium,
    DateTime? dueDate,
    String? list,
    bool requireVerified = false,
  }) => _change(() async {
    // Two added in one moment are still two.
    var id = DateTime.now().millisecondsSinceEpoch;
    while (_items.any((i) => i.id == '$id')) {
      id++;
    }
    final item = TodoItem(
      id: '$id',
      title: title.trim(),
      priority: priority,
      dueDate: dueDate,
      createdAt: DateTime.now(),
      list: list,
    );
    _items.insert(0, item);
    if (!requireVerified) {
      await _persist();
      return item;
    }
    try {
      if (!await _persist(publish: false) || !await verifyTask(item)) {
        throw StateError('Could not verify the saved task.');
      }
    } catch (_) {
      _items.remove(item);
      rethrow;
    }
    notifyListeners();
    return item;
  });

  Future<bool> verifyTask(TodoItem item) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final list = jsonDecode(await HaleySealedPrefs.read(prefs, _storageKey) ?? '[]');
      return list is List && list.where((entry) => entry is Map && entry['id'] == item.id &&
          entry['title'] == item.title && entry['isDone'] == item.isDone).length == 1;
    } on Object {
      return false;
    }
  }

  /// Complete the unique exact title, without accidentally reopening a finished task.
  Future<String> completeNamed(String name) => _change(() => _completeNamed(name));
  Future<String> _completeNamed(String name) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      await refresh();
      final key = name.trim().toLowerCase();
      final exact = _items.where((item) => item.title.trim().toLowerCase() == key).toList();
      if (exact.isEmpty) return 'I found no task with that exact title. Nothing changed.';
      // The same title twice is the same task to the owner: the first one still open is done.
      final item = exact.firstWhere((i) => !i.isDone, orElse: () => exact.first);
      if (item.isDone) return '"${item.title}" was already marked done.';
      item.isDone = true;
      await _persist();
      if (!await verifyTask(item)) {
        await refresh();
        return 'I could not confirm the task was marked done.';
      }
      return 'Marked "${item.title}" done.';
    } on Object {
      return 'I could not confirm the task was marked done.';
    }
  }

  /// Takes the one task called this off the list; its exact title first, then the only one with those words.
  Future<String> removeNamed(String name) => _change(() => _removeNamed(name));
  Future<String> _removeNamed(String name) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      await refresh();
      final key = name.trim().toLowerCase().replaceFirst(RegExp(r'^the '), '');
      var fit = _items.where((i) => i.title.trim().toLowerCase() == key).toList();
      // The same title twice is the same task to the owner: the one still open goes first.
      if (fit.length > 1) fit = [fit.firstWhere((i) => !i.isDone, orElse: () => fit.first)];
      if (fit.isEmpty) {
        final words = RegExp('(?:^|[^a-z0-9])${RegExp.escape(key)}(?:\$|[^a-z0-9])');
        fit = _items.where((i) => !i.isDone && words.hasMatch(i.title.toLowerCase())).toList();
      }
      if (fit.isEmpty) return 'I do not see "$name" on your list. Nothing changed.';
      if (fit.length > 1) return 'You have ${fit.length} like that: ${fit.map((i) => i.title).join(', ')}. Tell me the whole one to remove.';
      final item = fit.single;
      _items.remove(item);
      await _persist();
      await prefs.reload();
      await refresh();
      if (_items.any((i) => i.id == item.id)) return 'I could not confirm that it was removed.';
      return 'Removed "${item.title}" from your list.';
    } on Object {
      return 'I could not confirm that it was removed.';
    }
  }

  /// "Clear my shopping list": what is open on that one list goes, and it is named. Undo brings it back.
  Future<String> clearList(String? list, String name) => _change(() => _clearList(list, name));
  Future<String> _clearList(String? list, String name) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      await refresh();
      final gone = open(list);
      if (gone.isEmpty) return 'Your $name is already empty.';
      final ids = {for (final i in gone) i.id};
      _items.removeWhere((i) => ids.contains(i.id));
      await _persist();
      await prefs.reload();
      await refresh();
      if (_items.any((i) => ids.contains(i.id))) return 'I could not confirm that your $name was cleared.';
      return 'Cleared your $name. It had ${gone.map((i) => i.title).join(', ')}. Say undo to bring it back.';
    } on Object {
      return 'I could not confirm that your $name was cleared.';
    }
  }

  /// Toggles task completion state.
  Future<void> toggleDone(String id) => _change(() async {
    final index = _items.indexWhere((i) => i.id == id);
    if (index >= 0) {
      _items[index].isDone = !_items[index].isDone;
      await _persist();
    }
  });

  /// Deletes a task.
  Future<void> deleteTask(String id) => _change(() async {
    _items.removeWhere((i) => i.id == id);
    await _persist();
  });

  /// Clears completed tasks.
  Future<void> clearCompleted() => _change(() async {
    _items.removeWhere((i) => i.isDone);
    await _persist();
  });

  /// Formats pending tasks for articulate voice synthesis.
  String getPendingTasksSpoken() {
    final pending = open(null);
    if (pending.isEmpty) {
      return 'You have no pending tasks on your to-do list. All caught up.';
    }
    final count = pending.length;
    final buffer = StringBuffer(
      'You have $count pending ${count == 1 ? 'task' : 'tasks'} on your agenda: ',
    );
    for (var i = 0; i < pending.length; i++) {
      buffer.write(pending[i].title);
      if (i < pending.length - 1) buffer.write(', ');
    }
    buffer.write('.');
    return buffer.toString();
  }
}

