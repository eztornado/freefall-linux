/// Preferencias locales de la app (~/.freefall-app/settings.json). Pure Dart.

import 'dart:convert';
import 'dart:io';

class SettingsStore {
  late final File _file;
  bool? _autoConfirm;
  bool _loaded = false;

  SettingsStore() {
    final home = Platform.environment['HOME'] ?? '';
    _file = File('$home/.freefall-app/settings.json');
  }

  /// null = nunca elegido; true = confía (sin confirmaciones);
  /// false = confirmar cada acción delicada.
  bool? get autoConfirm => _autoConfirm;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      if (await _file.exists()) {
        final d = jsonDecode(await _file.readAsString());
        if (d is Map) _autoConfirm = d['autoConfirm'] as bool?;
      }
    } catch (_) {}
  }

  Future<void> setAutoConfirm(bool v) async {
    _autoConfirm = v;
    try {
      await _file.parent.create(recursive: true);
      await _file.writeAsString(jsonEncode({'autoConfirm': v}));
    } catch (_) {}
  }
}
