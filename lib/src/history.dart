/// Historial de tareas (para "Recent" en la popover). Pure Dart.

import 'dart:convert';
import 'dart:io';

class TaskRecord {
  final String id;
  final String title;
  final DateTime startedAt;
  final int durationMs;
  final bool landed; // terminó bien
  TaskRecord({
    required this.id,
    required this.title,
    required this.startedAt,
    required this.durationMs,
    required this.landed,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'startedAt': startedAt.toIso8601String(),
        'durationMs': durationMs,
        'landed': landed,
      };

  static TaskRecord fromJson(Map<String, dynamic> j) => TaskRecord(
        id: j['id'] as String,
        title: j['title'] as String,
        startedAt: DateTime.parse(j['startedAt'] as String),
        durationMs: (j['durationMs'] as num).toInt(),
        landed: j['landed'] as bool? ?? false,
      );
}

class History {
  final File _file;
  List<TaskRecord> _items = [];

  History()
      : _file = File(
            '${Platform.environment['HOME'] ?? ''}/.freefall-app/history.json');

  List<TaskRecord> get items => List.unmodifiable(_items);

  Future<void> load() async {
    try {
      if (await _file.exists()) {
        final data = jsonDecode(await _file.readAsString());
        if (data is List) {
          _items = data
              .map((e) => TaskRecord.fromJson(e as Map<String, dynamic>))
              .toList();
        }
      }
    } catch (_) {}
  }

  Future<void> add(TaskRecord r) async {
    _items.insert(0, r);
    if (_items.length > 50) _items.removeRange(50, _items.length);
    await _save();
  }

  Future<void> _save() async {
    try {
      await _file.parent.create(recursive: true);
      await _file.writeAsString(jsonEncode(_items.map((e) => e.toJson()).toList()));
    } catch (_) {}
  }
}

String formatDuration(int ms) {
  final s = ms / 1000.0;
  if (s < 10) return '${s.toStringAsFixed(1)} s';
  if (s < 60) return '${s.round()} s';
  if (s < 3600) return '${(s / 60).round()} min';
  return '${(s / 3600).round()} h';
}

String ago(DateTime d) {
  final s = DateTime.now().difference(d).inSeconds;
  if (s < 3600) return '${(s / 60).clamp(1, 59)} m';
  if (s < 86400) return '${(s / 3600).round()} h';
  return '${(s / 86400).round()} d';
}
