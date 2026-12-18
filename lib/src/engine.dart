/// Motor de la app: gestiona brain persistente + proxy tee + cliente Rust
/// por tarea + canal de control (preview en vivo). Pure Dart.
///
/// Ciclo de una tarea:
///  1. ensureBrain(): lanza `freefall brain` con un owner token generado.
///  2. runTask(): lanza `freefall client` apuntando al proxy; el proxy
///     reenvía al brain y tee-a los eventos (say, commands, task.updated,
///     confirm.request...) a [events].
///  3. Mientras vive la sesión, poll de observe() → frames JPEG en vivo.
///  4. confirm.request interceptado → la GUI responde con answerConfirm().

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'control.dart';
import 'events.dart';
import 'executor.dart';
import 'proxy.dart';
import 'stt.dart';
import 'ws_events.dart';

enum EnginePhase { stopped, bootingBrain, idle, startingSession, running, stopping }

class EngineEvent {
  final String kind; // phase|log|note|say|commands|results|confirm|task|error|frame|label|session|clientExit
  final dynamic data;
  EngineEvent(this.kind, this.data);
}

class BrainEngine {
  static const brainUrl = 'ws://127.0.0.1:8765/v1/session';
  static const proxyUrl = 'ws://127.0.0.1:8766/v1/session';

  /// Binario del AppImage/cliente de Freefall: FF_FREEFALL_BIN, el PATH
  /// o ~/.local/bin/freefall (ubicación del instalador oficial).
  static String get freefallBin =>
      Platform.environment['FF_FREEFALL_BIN'] ??
      (Platform.environment['HOME'] ?? '') + '/.local/bin/freefall';

  final _events = StreamController<EngineEvent>.broadcast();
  Stream<EngineEvent> get events => _events.stream;

  final _control = BrainControl();
  final Map<String, WsConfirmRequest> _pendingConfirms = {};

  Process? _brain;
  Process? _client;
  TeeProxy? _proxy;
  InputExecutor? _executor;
  Timer? _previewTimer;

  // Conversación continua: pares (rol, texto).
  final List<(String, String)> _chat = [];
  final List<String> _turnSays = [];
  String? _turnUser;
  SttServer? _stt;
  final MicRecorder _mic = MicRecorder();

  /// true: el brain nunca pide confirmación (confirmations=false en
  /// session.create, como el ajuste de la app Mac). false: pregunta.
  bool autoConfirm = false;

  /// displays que reportó el cliente: [(origenX, origenY)] en orden.
  /// Para elegir --display según el monitor que compartió el portal.
  final List<(double, double)> _displayOrigins = [];
  int? _matchedDisplay;

  MicRecorder get mic => _mic;
  List<(String, String)> get chat => List.unmodifiable(_chat);

  /// Prepara el servidor de STT (carga del modelo, una vez).
  Future<bool> prepareVoice() async {
    _stt ??= SttServer();
    return _stt!.ensure();
  }

  /// Detiene la grabación y transcribe la frase dicha.
  Future<String?> transcribeUtterance() async {
    final wav = await _mic.stop();
    if (wav == null) return null;
    if (!await prepareVoice()) return null;
    return _stt!.transcribe(wav);
  }
  EnginePhase _phase = EnginePhase.stopped;
  EnginePhase get phase => _phase;
  String _label = '';
  String get label => _label;

  bool get isBusy =>
      _phase == EnginePhase.running ||
      _phase == EnginePhase.startingSession ||
      _phase == EnginePhase.bootingBrain ||
      _phase == EnginePhase.stopping;

  /// Entorno con las claves (~/.zshenv) para los procesos hijos.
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

  static String _newToken() {
    final r = Random.secure();
    final bytes = List<int>.generate(32, (_) => r.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  String? _ownerToken;

  void _setPhase(EnginePhase p) {
    _phase = p;
    _events.add(EngineEvent('phase', p));
  }

  void _emit(String kind, dynamic data) =>
      _events.add(EngineEvent(kind, data));

  // ------------------------------------------------------------- brain

  Future<bool> ensureBrain() async {
    if (_brain != null) {
      // ¿Sigue vivo?
      if (await _portListening()) return true;
      await _killBrain();
    }
    if (_brain == null && await _portListening()) {
      // Un brain que no arrancó esta app: su token no es el nuestro y el
      // cliente no podrá probar propiedad.
      _emit('error',
          'otro brain de Freefall ya escucha en 8765 (¿freefall en un terminal?). Ciérralo y reintenta.');
      return false;
    }
    _setPhase(EnginePhase.bootingBrain);
    _ownerToken ??= _newToken();

    final env = shellEnv()
      ..['FREEFALL_OWNER_TOKEN'] = _ownerToken!;

    _emit('log', 'iniciando brain…');
    _brain = await Process.start(freefallBin, ['brain', '--only-named-hosted'],
        environment: env, workingDirectory: Directory.systemTemp.path);
    _brain!.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((l) => _emit('log', l));
    _brain!.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((l) => _emit('log', l));
    unawaited(_brain!.exitCode.then((c) {
      _emit('log', 'brain terminó (code $c)');
      _brain = null;
      _setPhase(EnginePhase.stopped);
    }));

    // Espera al puerto + socket de control (hasta 25 s: AppImage + arranque).
    for (var i = 0; i < 50; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (await _portListening() && _control.socketExists) {
        _setPhase(EnginePhase.idle);
        _emit('log', 'brain listo');
        return true;
      }
      if (_brain == null) break; // murió
    }
    if (_phase != EnginePhase.idle) {
      _emit('error', 'el brain no arrancó');
      _setPhase(EnginePhase.stopped);
      return false;
    }
    return true;
  }

  Future<bool> _portListening() async {
    try {
      final s = await Socket.connect('127.0.0.1', 8765,
          timeout: const Duration(milliseconds: 300));
      s.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _killBrain() async {
    final b = _brain;
    _brain = null;
    if (b != null) {
      b.kill(ProcessSignal.sigterm);
      await b.exitCode.timeout(const Duration(seconds: 3),
          onTimeout: () {
        b.kill(ProcessSignal.sigkill);
        return -1;
      });
    }
    // El socket de control puede quedarse; se recrea al arrancar.
  }

  // -------------------------------------------------------------- proxy

  Future<void> _ensureProxy(
      {InputExecutor? executor, String? rewriteModeTo, bool autoConfirm = false}) async {
    await _proxy?.stop();
    _proxy = TeeProxy(
      upstreamUrl: brainUrl,
      onBrainEvent: _onBrainEvent,
      onClientEvent: (ev) {
        if (ev is WsCommandResults) _emit('results', ev);
        if (ev is WsOther && ev.type == 'displays.found') {
          final data = ev.data;
          if (data is Map && data['origins'] is List) {
            _displayOrigins.clear();
            for (final o in data['origins'] as List) {
              if (o is List && o.isNotEmpty) {
                _displayOrigins.add((((o[0] as num?) ?? 0).toDouble(),
                    o.length > 1 ? ((o[1] as num?) ?? 0).toDouble() : 0.0));
              }
            }
            // ¿qué display coincide con el monitor compartido por el portal?
            _matchedDisplay = null;
            final so = _executor?.sharedOrigin;
            if (so != null) {
              for (var i = 0; i < _displayOrigins.length; i++) {
                final (ox, oy) = _displayOrigins[i];
                if ((ox - so.$1).abs() < 2 && (oy - so.$2).abs() < 2) {
                  _matchedDisplay = i + 1; // --display es 1-based
                  break;
                }
              }
            }
          }
        }
      },
      onInterceptConfirm: (req) {
        _pendingConfirms[req.confirmId] = req;
        return true; // siempre: el cliente headless negaría
      },
      executor: executor,
      rewriteModeTo: rewriteModeTo,
      autoConfirm: autoConfirm,
    );
    await _proxy!.start();
    _emit('log', 'proxy :8766 listo${executor != null ? " (drive)" : ""}');
  }

  void _onBrainEvent(WsEvent ev) {
    switch (ev) {
      case WsSessionCreated(:final provider, :final decider, :final session):
        _emit('session', {'id': session, 'provider': provider, 'decider': decider});
      case WsLabel(:final label):
        _label = label;
        _emit('label', label);
      case WsSay(:final text):
        _turnSays.add(text);
        _emit('say', text);
      case WsCommands(:final cmds):
        _emit('commands', cmds);
      case WsConfirmRequest():
        if (autoConfirm) {
          // confianza activa: aprueba sin molestar (la puerta de seguridad
          // del brain sigue corriendo, solo que no detiene).
          unawaited(answerConfirm(ev.confirmId, true));
          _emit('log', '⚡ auto-aprobado: ${ev.summary}');
        } else {
          _pendingConfirms[ev.confirmId] = ev;
          _emit('confirm', ev);
        }
      case WsTaskUpdated(:final state, :final title):
        _emit('task', {'state': state, 'title': title});
      case WsError(:final code, :final message):
        _emit('error', '[$code] $message');
      case WsCommandResults():
        _emit('results', ev);
      case WsSafety():
        _emit('safety', ev.type);
      case WsOther(:final type, :final data):
        if (type == 'executor.log') {
          _emit('exec', data);
        }
    }
  }

  // ------------------------------------------------------- apps vivas

  /// Apps con ventana/árbol de accesibilidad (utilizables con --private).
  /// Usa el python del sistema con gi.Atspi: el mismo registro que mira
  /// el cliente Rust al resolver el nombre de la app.
  static Future<List<String>> listRunningApps() async {
    const code = '''import gi
try:
    gi.require_version("Atspi", "2.0")
    from gi.repository import Atspi
    d = Atspi.get_desktop(0)
    for i in range(d.get_child_count()):
        a = d.get_child_at_index(i)
        if a.get_child_count() > 0:
            print(a.get_name())
except Exception:
    pass''';
    try {
      final p = await Process.run('python3', ['-c', code]);
      final out = (p.stdout as String)
          .split('\n')
          .map((s) => s.trim())
          .where((s) =>
              s.isNotEmpty &&
              !s.startsWith('gnome-shell') &&
              !s.startsWith('com.example.freefall') &&
              !s.contains('portal') &&
              !s.startsWith('mutter'))
          .toSet()
          .toList();
      out.sort();
      return out;
    } catch (_) {
      return [];
    }
  }

  // -------------------------------------------------------------- tarea

  /// Envía un turno de chat: la conversación previa viaja como contexto
  /// y el brain recibe la petición nueva (cada turno re-captura pantalla).
  Future<bool> sendTurn(String text,
      {String mode = 'dry-run',
      String? privateApp,
      int seconds = 120,
      int? maxWidth}) {
    var full = text;
    if (mode == 'drive' || mode == 'background') {
      full = 'Para abrir aplicaciones o carpetas usa el comando open "nombre" '
          '(más fiable que buscarlas en el menú).\n$text';
    }
    if (_chat.isNotEmpty) {
      final buf = StringBuffer(
          'Estás en una conversación continua con el usuario. '
          'Historial reciente:\n');
      for (final (role, t)
          in _chat.sublist(_chat.length > 12 ? _chat.length - 12 : 0)) {
        buf.writeln('$role: $t');
      }
      buf.write('\nNueva petición del usuario: $text');
      full = buf.toString();
    }
    _turnUser = text;
    _turnSays.clear();
    return runTask(
        text: full,
        mode: mode,
        privateApp: privateApp,
        seconds: seconds,
        maxWidth: maxWidth);
  }

  Future<bool> runTask({
    required String text,
    String mode = 'dry-run',
    String? privateApp,
    int seconds = 120,
    int? maxWidth,
  }) async {
    if (isBusy) return false;
    if (!await ensureBrain()) return false;

    final drive = mode == 'drive';
    if (drive) {
      _executor ??= InputExecutor();
      if (!await _executor!.start()) {
        _emit('error',
            'no pude arrancar el control de input (portal): ${_executor!.error}');
        return false;
      }
    }
    await _ensureProxy(
        executor: drive ? _executor : null,
        rewriteModeTo: drive ? 'drive' : null,
        autoConfirm: autoConfirm);
    _setPhase(EnginePhase.startingSession);

    final env = shellEnv()
      ..['FREEFALL_OWNER_TOKEN'] = _ownerToken!
      ..['FREEFALL_OWNER_BRAIN'] = proxyUrl
      // El portal GlobalShortcuts exige un app id con .desktop instalado
      // para el atajo de parada de background (public #906).
      ..['FREEFALL_APP_ID'] = 'freefall';

    final args = [
      'client',
      '--brain', proxyUrl,
      '--text', text,
      '--mode', drive ? 'dry-run' : mode,
      '--seconds', '$seconds',
      '--yes',
      if (maxWidth != null) ...['--max-width', '$maxWidth'],
      if (mode == 'background' &&
          privateApp != null &&
          privateApp.isNotEmpty)
        ...['--private', privateApp],
    ];

    _emit('log', 'lanzando cliente…');
    try {
      _client = await Process.start(freefallBin, args,
          environment: env, workingDirectory: Directory.systemTemp.path);
    } catch (e) {
      _emit('error', 'no pude lanzar el cliente: $e');
      _setPhase(EnginePhase.idle);
      return false;
    }
    // El cliente imprime su resumen al final; lo vivo llega por el proxy.
    // Evitamos duplicar say/comandos ya emitidos en vivo.
    _client!.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((l) {
      final ev = FFParser.parse(l);
      if (ev is FFSay || ev is FFCommand) return;
      if (ev is FFError) {
        _emit('error', ev.text);
      } else if (l.trim().isNotEmpty) {
        _emit('log', l);
      }
    });
    _client!.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((l) {
      final ev = FFParser.parse(l);
      if (ev is FFNote) {
        _emit('note', ev.text);
      } else if (l.trim().isNotEmpty) {
        _emit('log', 'client: $l');
      }
    });

    _setPhase(EnginePhase.running);
    unawaited(_client!.exitCode.then((c) {
      _emit('clientExit', c);
      // Cierre del turno de chat: memoriza el intercambio.
      if (_turnUser != null) {
        _chat..add(('usuario', _turnUser!))..add((
            'asistente',
            _turnSays.isEmpty
                ? '(sin respuesta)'
                : _turnSays.join(' ')));
        if (_chat.length > 16) {
          _chat.removeRange(0, _chat.length - 16);
        }
        _emit('turn', (_turnUser!, _turnSays.join(' ')));
        _turnUser = null;
      }
      _turnSays.clear();
      _previewTimer?.cancel();
      _pendingConfirms.clear();
      _label = '';
      _setPhase(EnginePhase.idle);
      _client = null;
    }));

    _startPreview();
    return true;
  }

  // ----------------------------------------------------------- preview

  void _startPreview() {
    _previewTimer?.cancel();
    _previewTimer = Timer.periodic(const Duration(milliseconds: 700), (_) {
      if (_phase != EnginePhase.running) return;
      unawaited(_refreshFrame());
    });
  }

  Future<void> _refreshFrame() async {
    final reply = await _control.observe();
    if (reply.containsKey('error')) {
      _emit('log', 'observe: ${reply['error']}');
      return;
    }
    if (reply.containsKey('offline')) {
      return; // sin sesión: normal entre tareas
    }
    final value = reply['value'];
    if (value is Map && value['jpeg'] is String) {
      try {
        final jpeg = base64Decode(value['jpeg'] as String);
        _emit('frame', ObservedFrame(
            Uint8List.fromList(jpeg),
            (value['label'] ?? '') as String,
            (value['mode'] ?? '') as String,
            (value['seq'] ?? 0) as int));
      } catch (_) {}
    }
    // label extra del observe (por si el proxy calló)
    if (value is Map && _label.isEmpty && value['label'] is String) {
      _label = value['label'] as String;
      _emit('label', _label);
    }
  }

  // ------------------------------------------------------- confirmar

  Future<void> answerConfirm(String confirmId, bool approved) async {
    _pendingConfirms.remove(confirmId);
    _proxy?.sendConfirmReply(confirmId, approved);
    _emit('log', approved
        ? 'confirmación aprobada por el usuario'
        : 'confirmación rechazada por el usuario');
  }

  Future<void> stopTask() async {
    if (!isBusy) return;
    _setPhase(EnginePhase.stopping);
    _emit('log', 'deteniendo…');
    await _control.stop();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    _client?.kill(ProcessSignal.sigterm);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    _client?.kill(ProcessSignal.sigkill);
  }

  Future<void> shutdown() async {
    _previewTimer?.cancel();
    await stopTask();
    await _executor?.stop();
    _executor = null;
    await _stt?.stop();
    _stt = null;
    await _proxy?.stop();
    _proxy = null;
    await _killBrain();
    _setPhase(EnginePhase.stopped);
    await _events.close();
  }
}
