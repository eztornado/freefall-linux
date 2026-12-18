/// Ejecutor de comandos de Freefall en el escritorio real.
///
/// - `open "App"` → resolución de .desktop y gtk-launch
/// - pointer/keys  → helper input_portal.py (portal RemoteDesktop)
/// - mapeo píxeles de frame → coordenadas lógicas de pantalla
///
/// Pure Dart: sin imports de Flutter.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

class FrameGeometry {
  final double scale;
  final double originX;
  final double originY;
  final double width;
  final double height;
  const FrameGeometry(
      {this.scale = 1.0,
      this.originX = 0,
      this.originY = 0,
      this.width = 1920,
      this.height = 1080});
}

class InputExecutor {
  Process? _helper;
  final List<Completer<Map<String, dynamic>>> _pending = [];
  bool _ready = false;
  String? _helperError;

  /// Rect de los monitores que compartió el portal: [sid, ox, oy, w, h].
  List<List<double>> monitors = [];
  (double, double)? get sharedOrigin =>
      monitors.isEmpty ? null : (monitors.first[1], monitors.first[2]);

  static List<String> get helperPaths {
    final home = Platform.environment['HOME'] ?? '';
    return [
      '$home/.local/share/Freefall/helper/input_portal.py',
      'helper/input_portal.py',
    ];
  }

  bool get isReady => _ready;
  String? get error => _helperError;

  /// Arranca el helper (el usuario acepta el diálogo del portal una vez).
  Future<bool> start() async {
    if (_ready) return true;
    String? path;
    for (final p in helperPaths) {
      if (File(p).existsSync()) {
        path = p;
        break;
      }
    }
    if (path == null) {
      _helperError = 'input_portal.py no encontrado';
      return false;
    }
    try {
      final env = {...Platform.environment};
      final proc = await Process.start('python3', [path], environment: env);
      _helper = proc;
      proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(_onHelperLine, onDone: _onHelperDone);
      proc.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((_) {});
      // Espera el READY (diálogo del portal incluido) con margen.
      for (var i = 0; i < 200 && !_ready && _helperError == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
      return _ready;
    } catch (e) {
      _helperError = 'no pude lanzar el helper: $e';
      return false;
    }
  }

  void _onHelperLine(String line) {
    final l = line.trim();
    if (l.isEmpty) return;
    Map? j;
    try {
      j = jsonDecode(l);
    } catch (_) {
      return;
    }
    if (j == null) return;
    if (j['ready'] == true) {
      _ready = true;
      final mons = j['monitors'];
      if (mons is List) {
        monitors = [
          for (final m in mons)
            if (m is List)
              [for (final v in m) ((v as num?) ?? 0).toDouble()]
        ];
      }
      return;
    }
    if (j['ready'] == false) {
      _helperError = (j['error'] ?? 'helper no pudo arrancar').toString();
      return;
    }
    // respuesta de una op: completa la más antigua pendiente
    if (_pending.isNotEmpty) {
      final c = _pending.removeAt(0);
      c.complete({
        'ok': j['ok'] == true,
        'error': (j['error'] ?? '').toString(),
      });
    }
  }

  void _onHelperDone() {
    _ready = false;
    // completa lo pendiente con fallo
    while (_pending.isNotEmpty) {
      _pending.removeAt(0).complete({'ok': false, 'error': 'helper cerrado'});
    }
  }

  Future<Map<String, dynamic>> _op(Map<String, dynamic> op) async {
    final h = _helper;
    if (h == null || !_ready) {
      return {'ok': false, 'error': _helperError ?? 'helper no disponible'};
    }
    final c = Completer<Map<String, dynamic>>();
    _pending.add(c);
    h.stdin.writeln(jsonEncode(op));
    return c.future.timeout(const Duration(seconds: 10), onTimeout: () {
      _pending.remove(c);
      return {'ok': false, 'error': 'timeout del helper'};
    });
  }

  Future<void> stop() async {
    final h = _helper;
    _ready = false;
    _helper = null;
    if (h != null) {
      h.stdin?.close();
      h.kill(ProcessSignal.sigterm);
    }
  }

  // ------------------------------------------------------------ open

  static List<String> get _desktopDirs {
    final home = Platform.environment['HOME'] ?? '';
    return [
      '$home/.local/share/applications',
      '/usr/local/share/applications',
      '/usr/share/applications',
    ];
  }

  /// Abre una app por nombre: busca su .desktop (Name= o basename) y la
  /// lanza con gtk-launch; si no hay .desktop, la ejecuta como comando.
  Future<bool> launch(String name) async {
    final n = name.trim().replaceAll('"', '');
    if (n.isEmpty) return false;
    final id = await _findDesktopId(n);
    if (id != null) {
      final r = await Process.run('gtk-launch', [id]);
      return r.exitCode == 0;
    }
    if (RegExp(r'^[a-zA-Z0-9._-]+$').hasMatch(n)) {
      final r = await Process.run('sh',
          ['-c', 'setsid "$n" >/dev/null 2>&1 &']);
      return r.exitCode == 0;
    }
    return false;
  }

  Future<String?> _findDesktopId(String name) async {
    final wanted =
        name.toLowerCase().replaceAll('_', ' ').replaceAll('-', ' ').trim();
    String? contains;
    for (final dir in _desktopDirs) {
      final d = Directory(dir);
      if (!d.existsSync()) continue;
      for (final f in d.listSync(followLinks: true)) {
        final base = f.path.split('/').last;
        if (!base.endsWith('.desktop')) continue;
        final id = base.substring(0, base.length - 8);
        final idNorm = id.toLowerCase().replaceAll('-', ' ').trim();
        // coincidencia exacta de id, sin guiones (helium-browser → helium)
        if (wanted == idNorm ||
            wanted == id.toLowerCase() ||
            id.toLowerCase() == wanted.replaceAll(' ', '-')) {
          return id;
        }
        if (contains == null) {
          try {
            final content = File(f.path).readAsStringSync();
            final nameRe = RegExp(r'^Name(?:\[.*\])?\s*=\s*(.+)$',
                multiLine: true);
            final execRe = RegExp(r'^Exec\s*=\s*(.+)$', multiLine: true);
            final nm = nameRe
                    .firstMatch(content)
                    ?.group(1)
                    ?.trim()
                    .toLowerCase()
                    .replaceAll('_', ' ') ??
                '';
            if (nm == wanted) return id;
            // Name o Exec contienen el nombre pedido
            final ex =
                (execRe.firstMatch(content)?.group(1) ?? '').toLowerCase();
            final wantedJoin = wanted.replaceAll(' ', '');
            if (nm.contains(wanted) ||
                nm.replaceAll(' ', '').contains(wantedJoin) ||
                ex.contains(wantedJoin)) {
              contains = id;
            }
          } catch (_) {}
        }
      }
    }
    return contains;
  }

  // ------------------------------------------------------- comandos

  /// Ejecuta una línea de comando del brain.
  /// Devuelve (ok, error). Las líneas de elementos (press #N…) y las no
  /// parseables devuelven unsupported=true para que el proxy las reenvíe
  /// al cliente en vez de fallar la tarea.
  static final _elementRe = RegExp(r'^(press|type|focus)\s+#');
  static bool canExecute(String line) {
    final l = line.trim();
    if (_elementRe.hasMatch(l)) return false;
    return RegExp(
            r'^(click|double|drag|move|scroll|type|press|hold|release|wait|open)\b')
        .hasMatch(l);
  }

  Future<(bool, String)> execute(String line, FrameGeometry g) async {
    // Sesión del portal caída (idle largo): un reintento transparente.
    if (!_ready) {
      final ok = await start();
      if (!ok) {
        return (false,
            'control de input no disponible (¿diálogo del portal sin aceptar?): ${_helperError ?? "?"}');
      }
    }
    final l = line.trim();
    final toScreen = (num x, num y) => (
          g.originX + x / g.scale,
          g.originY + y / g.scale
        );

    try {
      final openM = RegExp(r'^open\s+"?(.+?)"?$').firstMatch(l);
      if (openM != null) {
        final ok = await launch(openM.group(1)!);
        return (ok, ok ? '' : 'no pude abrir "${openM.group(1)}"');
      }

      final typeM = RegExp(r'^type\s+"(.*)"$').firstMatch(l);
      if (typeM != null) {
        final res = await _op({'op': 'type', 'text': typeM.group(1)!});
        final err = (res['error'] ?? '') as String;
        return (res['ok'] == true,
            res['ok'] == true ? ''
            : (err.isNotEmpty ? err : 'fallo al teclear'));
      }

      final clickM =
          RegExp(r'^click\s+(\d+)\s+(\d+)(?:\s+(left|right|middle))?(?:\s+x(\d+))?$')
              .firstMatch(l);
      if (clickM != null) {
        final (x, y) = toScreen(
            int.parse(clickM.group(1)!), int.parse(clickM.group(2)!));
        final code = switch (clickM.group(3)) {
          'right' => 273,
          'middle' => 274,
          _ => 272
        };
        final count = int.parse(clickM.group(4) ?? '1');
        final res = await _op({
          'op': 'click', 'x': x, 'y': y, 'code': code, 'count': count
        });
        final err = (res['error'] ?? '') as String;
        return (res['ok'] == true,
            res['ok'] == true ? ''
            : (err.isNotEmpty ? err : 'fallo el clic'));
      }

      final doubleM = RegExp(r'^double\s+(\d+)\s+(\d+)$').firstMatch(l);
      if (doubleM != null) {
        final (x, y) = toScreen(
            int.parse(doubleM.group(1)!), int.parse(doubleM.group(2)!));
        final res = await _op({'op': 'double', 'x': x, 'y': y});
        final err = (res['error'] ?? '') as String;
        return (res['ok'] == true,
            res['ok'] == true ? ''
            : (err.isNotEmpty ? err : 'fallo el doble clic'));
      }

      final dragM =
          RegExp(r'^drag\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)$').firstMatch(l);
      if (dragM != null) {
        final (x1, y1) = toScreen(
            int.parse(dragM.group(1)!), int.parse(dragM.group(2)!));
        final (x2, y2) = toScreen(
            int.parse(dragM.group(3)!), int.parse(dragM.group(4)!));
        final res = await _op({'op': 'drag', 'x1': x1, 'y1': y1, 'x2': x2, 'y2': y2});
        final err = (res['error'] ?? '') as String;
        return (res['ok'] == true,
            res['ok'] == true ? ''
            : (err.isNotEmpty ? err : 'fallo el arrastre'));
      }

      final moveM = RegExp(r'^move\s+(\d+)\s+(\d+)$').firstMatch(l);
      if (moveM != null) {
        final (x, y) = toScreen(
            int.parse(moveM.group(1)!), int.parse(moveM.group(2)!));
        final res = await _op({'op': 'move', 'x': x, 'y': y});
        final err = (res['error'] ?? '') as String;
        return (res['ok'] == true,
            res['ok'] == true ? ''
            : (err.isNotEmpty ? err : 'fallo el movimiento'));
      }

      final scrollM =
          RegExp(r'^scroll\s+(\d+)\s+(\d+)\s+(-?\d+)\s+(-?\d+)$').firstMatch(l);
      if (scrollM != null) {
        final (x, y) = toScreen(
            int.parse(scrollM.group(1)!), int.parse(scrollM.group(2)!));
        await _op({'op': 'move', 'x': x, 'y': y});
        final res = await _op({
          'op': 'axis',
          'dx': int.parse(scrollM.group(3)!),
          'dy': int.parse(scrollM.group(4)!),
        });
        final serr = (res['error'] ?? '') as String;
        return (res['ok'] == true, serr.isNotEmpty ? serr : 'fallo el scroll');
      }

      final holdM = RegExp(r'^hold\s+(\S+)$').firstMatch(l);
      if (holdM != null) {
        final ks = _keysym(holdM.group(1)!);
        if (ks == null) return (false, 'tecla desconocida: ${holdM.group(1)}');
        final res = await _op({'op': 'key', 'keysym': ks, 'down': true});
        final err = (res['error'] ?? '') as String;
        return (res['ok'] == true,
            res['ok'] == true ? ''
            : (err.isNotEmpty ? err : 'fallo hold'));
      }

      final relM = RegExp(r'^release(?:\s+(all|\S+))?$').firstMatch(l);
      if (relM != null) {
        if (relM.group(1) == null || relM.group(1) == 'all') {
          return (true, ''); // best-effort: sin estado de teclas aquí
        }
        final ks = _keysym(relM.group(1)!);
        if (ks == null) return (false, 'tecla desconocida');
        final res = await _op({'op': 'key', 'keysym': ks, 'down': false});
        final err = (res['error'] ?? '') as String;
        return (res['ok'] == true,
            res['ok'] == true ? ''
            : (err.isNotEmpty ? err : 'fallo release'));
      }

      final waitM = RegExp(r'^wait\s+(\d+)$').firstMatch(l);
      if (waitM != null) {
        await Future<void>.delayed(
            Duration(milliseconds: int.parse(waitM.group(1)!)));
        return (true, '');
      }

      // press KEY[+KEY...]
      final pressM = RegExp(r'^press\s+(\S+)$').firstMatch(l);
      if (pressM != null) {
        final parts = pressM.group(1)!.split('+');
        final keys = <int>[];
        for (final p in parts) {
          final ks = _keysym(p);
          if (ks == null) return (false, 'tecla desconocida: $p');
          keys.add(ks);
        }
        final res = await _op({'op': 'combo', 'keys': keys});
        final err = (res['error'] ?? '') as String;
        return (res['ok'] == true,
            res['ok'] == true ? ''
            : (err.isNotEmpty ? err : 'fallo la combinación'));
      }

      return (false, 'unsupported: $l');
    } catch (e) {
      return (false, 'excepción: $e');
    }
  }

  static int? _keysym(String name) {
    final n = name.trim().toLowerCase();
    const mods = {
      'ctrl': 0xFFE3, 'control': 0xFFE3, 'shift': 0xFFE1, 'alt': 0xFFE9,
      'super': 0xFFEB, 'meta': 0xFFEB, 'cmd': 0xFFEB, 'win': 0xFFEB,
    };
    const keys = {
      'enter': 0xFF0D, 'return': 0xFF0D, 'tab': 0xFF09, 'esc': 0xFF1B,
      'escape': 0xFF1B, 'backspace': 0xFF08, 'delete': 0xFFFF, 'del': 0xFFFF,
      'space': 0x20, 'up': 0xFF52, 'down': 0xFF54, 'left': 0xFF51,
      'right': 0xFF53, 'pageup': 0xFF55, 'pagedown': 0xFF56, 'home': 0xFF50,
      'end': 0xFF57,
    };
    if (mods.containsKey(n)) return mods[n];
    if (keys.containsKey(n)) return keys[n];
    if (n.length == 1) {
      final cp = n.codeUnitAt(0);
      return cp < 128 ? cp : (0x01000000 | cp);
    }
    if (n.startsWith('f') && n.length <= 3) {
      final v = int.tryParse(n.substring(1));
      if (v != null && v >= 1 && v <= 12) return 0xFFBD + v;
    }
    return null;
  }
}

extension DesktopProbe on InputExecutor {
  Future<String?> resolveDesktop(String name) => _findDesktopId(name);
}
