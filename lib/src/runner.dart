/// Orquestador del proceso `freefall` (AppImage): lo lanza con el entorno
/// de ~/.zshenv (donde vive OPENAI_COMPATIBLE_API_KEY), emite los eventos
/// parseados y permite pararlo. Pure Dart: testeable headless.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'events.dart';

class RunConfig {
  final String text;
  final String mode; // dry-run | background | guide
  final String? privateApp;
  final int seconds;
  final int? maxWidth;

  const RunConfig({
    required this.text,
    this.mode = 'dry-run',
    this.privateApp,
    this.seconds = 120,
    this.maxWidth,
  });

  List<String> toArgs({bool autoYes = true}) {
    final a = <String>[
      '--text', text,
      '--mode', mode,
      '--seconds', '$seconds',
      if (autoYes) '--yes',
      if (maxWidth != null) ...['--max-width', '$maxWidth'],
      if (mode == 'background' &&
          privateApp != null &&
          privateApp!.isNotEmpty)
        ...['--private', privateApp!],
    ];
    return a;
  }
}

class FreefallRunner {
  static String get defaultBinary =>
      Platform.environment['FF_FREEFALL_BIN'] ??
      (Platform.environment['HOME'] ?? '') + '/.local/bin/freefall';

  static List<String> get helperPaths {
    final home = Platform.environment['HOME'] ?? '';
    return ['$home/.local/share/Freefall/helper/input_portal.py'];
  }

  Process? _process;
  final _events = StreamController<FFEvent>.broadcast();
  int _exitCode = -1;

  Stream<FFEvent> get events => _events.stream;
  bool get isRunning => _process != null && _exitCode < 0;
  int get exitCode => _exitCode;

  /// El entorno de un app de escritorio no pasa por zsh: leemos ~/.zshenv
  /// (export K=V) y lo mezclamos con el entorno actual.
  static Map<String, String> shellEnv() {
    final env = {...Platform.environment};
    final home = env['HOME'] ?? '';
    final f = File('$home/.zshenv');
    if (f.existsSync()) {
      final re = RegExp(r'^\s*export\s+([A-Za-z_][A-Za-z0-9_]*)=(.*?)\s*$');
      for (final line in f.readAsLinesSync()) {
        final m = re.firstMatch(line);
        if (m == null) continue;
        var v = m.group(2)!.trim();
        if (v.length >= 2 &&
            ((v.startsWith('"') && v.endsWith('"')) ||
                (v.startsWith("'") && v.endsWith("'")))) {
          v = v.substring(1, v.length - 1);
        }
        env[m.group(1)!] = v;
      }
    }
    return env;
  }

  /// ¿Hay un brain de Freefall escuchando ya en 8765? (otra ejecución)
  static Future<bool> brainListening() async {
    try {
      final s = await Socket.connect('127.0.0.1', 8765,
          timeout: const Duration(milliseconds: 300));
      s.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> start(RunConfig cfg, {String? binary}) async {
    if (isRunning) {
      _events.add(FFError('ya hay una ejecución en curso'));
      return;
    }
    _exitCode = -1;
    final bin = binary ?? defaultBinary;
    _events.add(FFRaw('→ freefall ${cfg.toArgs().join(' ')}'));
    final p = await Process.start(bin, cfg.toArgs(),
        environment: shellEnv(), workingDirectory: Directory.systemTemp.path);
    _process = p;

    final subs = <StreamSubscription>[];

    void pump(Stream<List<int>> stream) {
      subs.add(stream
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen((line) {
            final ev = FFParser.parse(line);
            if (ev != null) _events.add(ev);
          }));
    }

    // El exit code real llega como futuro: emitimos FFExit cuando toque.
    final exitFuture = p.exitCode.then((c) {
      _events.add(FFExit(c));
      _exitCode = c;
      _process = null;
    });

    pump(p.stdout);
    pump(p.stderr);

    await exitFuture;
    await Future.wait(subs.map((s) => s.cancel()));
    await _events.close();
  }

  Future<void> stop() async {
    final p = _process;
    if (p == null) return;
    // TERM al AppRun: su trap para el brain y el cliente con elegancia.
    p.kill(ProcessSignal.sigterm);
  }
}
