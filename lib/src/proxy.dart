/// Proxy WebSocket tee entre el cliente Rust y el brain, con EJECUTOR.
///
/// - Reenvía todo y tee-a los eventos a la GUI.
/// - Reescribe session.create: el cliente arranca en dry-run (captura toda
///   la pantalla) pero el brain ve "drive" (semántica completa + safety).
/// - Intercepta computer.commands: las líneas ejecutables (click, type,
///   press, open…) las ejecuta el InputExecutor real; el resto (elementos)
///   se reenvían al cliente. Los resultados se envían al brain como si
///   vinieran del cliente: el brain no distingue quién ejecutó.
/// - Intercepta confirm.request → la GUI responde.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'executor.dart';
import 'ws_events.dart';

class TeeProxy {
  final String upstreamUrl;
  final void Function(WsEvent) onBrainEvent;
  final void Function(WsEvent) onClientEvent;
  final bool Function(WsConfirmRequest) onInterceptConfirm;

  /// Ejecutor real de input (drive). null = solo tee (dry-run).
  final InputExecutor? executor;
  /// Modo que el brain debe ver (el cliente siempre arranca en dry-run).
  final String? rewriteModeTo;
  /// true: confirmations=false en session.create — el brain no pregunta.
  final bool autoConfirm;

  HttpServer? _server;
  WebSocket? _client;
  WebSocket? _brain;
  String? _sessionId;
  int _evtSeq = 0;
  FrameGeometry _geometry = const FrameGeometry();
  bool _executing = false;

  // displays declarados por el cliente y cuál está capturando
  final Map<int, (double, double, double, double)> _displaysById = {};
  int? _frameDisplayId;

    TeeProxy({
    required this.upstreamUrl,
    required this.onBrainEvent,
    required this.onClientEvent,
    required this.onInterceptConfirm,
    this.executor,
    this.rewriteModeTo,
    this.autoConfirm = false,
  });

  Future<void> start({String host = '127.0.0.1', int port = 8766}) async {
    _server = await HttpServer.bind(host, port);
    _server!.listen((req) async {
      if (req.uri.path != '/v1/session') {
        req.response.statusCode = 404;
        await req.response.close();
        return;
      }
      final ws = await WebSocketTransformer.upgrade(req);
      if (_client != null) {
        await _client!.close();
      }
      _client = ws;
      _brain = await WebSocket.connect(upstreamUrl);
      _pumpBrainToClient();
      _pumpClientToBrain();
    });
  }

  bool get hasClient => _client != null;

  Future<void> stop() async {
    try {
      await _client?.close();
    } catch (_) {}
    try {
      await _brain?.close();
    } catch (_) {}
    try {
      await _server?.close();
    } catch (_) {}
    _client = null;
    _brain = null;
  }

  void _pumpBrainToClient() {
    _brain!.listen(
      (msg) async {
        if (_client == null) return;
        if (msg is String) {
          final ev = WsProtocol.parse(msg);
          if (ev != null) {
            if (ev is WsSessionCreated) _sessionId = ev.session;
            if (ev is WsCommands && executor != null && !_executing) {
              onBrainEvent(ev); // la GUI ve los pasos planeados
              await _executeCommands(ev);
              return; // no reenviar: respondemos nosotros
            }
            if (ev is WsConfirmRequest) {
              if (onInterceptConfirm(ev)) {
                onBrainEvent(ev);
                return;
              }
            }
            onBrainEvent(ev);
          }
        }
        _client!.add(msg);
      },
      onDone: () async {
        try {
          await _client?.close();
        } catch (_) {}
        _client = null;
        _brain = null;
      },
      onError: (_) {},
    );
  }

  /// Ejecuta un lote de comandos con el ejecutor real y responde al brain.
  Future<void> _executeCommands(WsCommands ev) async {
    final ex = executor;
    if (ex == null) return;
    _executing = true;
    final results = <Map<String, dynamic>>[];
    final forward = <WsCommand>[];
    try {
      for (final c in ev.cmds) {
        final line = c.line.trim();
        final noop = RegExp(
                r'^(say|done|note|task|inspect|point)\b')
            .hasMatch(line);
        if (noop) {
          results.add(
              {'cmd_id': c.cmdId, 'ok': true, 'at': ev.ts});
          continue;
        }
        if (!InputExecutor.canExecute(line)) {
          forward.add(c); // elementos: que los atienda el cliente
          continue;
        }
        final (ok, err) = await ex.execute(line, _geometry);
        if (!ok && err.startsWith('unsupported:')) {
          // línea rara para el ejecutor: la resuelve el cliente (dry-run
          // la planifica y responde ok) en vez de matar la tarea
          forward.add(c);
          continue;
        }
        onBrainEvent(WsOther('executor.log', ev.ts, {
          'line': line,
          'ok': ok,
          if (err.isNotEmpty) 'error': err,
        }));
        results.add({
          'cmd_id': c.cmdId,
          'ok': ok,
          'at': ev.ts,
          if (err.isNotEmpty) 'error': err,
        });
      }
    } finally {
      _executing = false;
    }
    if (results.isNotEmpty) {
      _sendResults(results);
    }
    if (forward.isNotEmpty) {
      // reenvía solo los comandos de elementos al cliente
      final env = jsonEncode({
        'type': 'computer.commands',
        'id': 'evt_fwd_${_evtSeq++}',
        'session': _sessionId,
        'ts': ev.ts,
        'data': {
          'cmds': [
            for (final c in forward)
              {'cmd_id': c.cmdId, 'line': c.line}
          ],
        },
      });
      _client?.add(env);
    }
  }

  void _sendResults(List<Map<String, dynamic>> results) {
    final b = _brain;
    if (b == null) return;
    _evtSeq++;
    b.add(WsProtocol.encodeClient(
        'computer.command.results', _sessionId, {'results': results},
        _evtSeq));
    // La GUI también ve los resultados de la ejecución real.
    onBrainEvent(WsCommandResults('computer.command.results', 0, [
      for (final r in results)
        ((r['cmd_id'] ?? '') as String, r['ok'] == true,
            r['error'] as String?),
    ]));
  }

  /// Responde un confirm.request interceptado, como haría el cliente.
  void sendConfirmReply(String confirmId, bool approved) {
    final b = _brain;
    if (b == null) return;
    _evtSeq++;
    b.add(WsProtocol.encodeClient('confirm.reply', _sessionId,
        {'confirm_id': confirmId, 'approved': approved}, _evtSeq));
  }

  void _pumpClientToBrain() {
    _client!.listen(
      (msg) {
        if (_brain == null) return;
        if (msg is String) {
          try {
            final env = jsonDecode(msg);
            final ev = WsProtocol.parse(msg);
            if (ev != null) onClientEvent(ev);
            if (env is Map && env['type'] == 'session.create') {
              final data = env['data'];
              if (data is Map) {
                // Registrar TODOS los displays declarados (id → origen y
                // tamaño en píxeles): media.frame.meta dirá cuál se captura.
                _displaysById.clear();
                final displays = data['displays'];
                if (displays is List) {
                  for (final d in displays) {
                    if (d is Map && d['id'] is int) {
                      final o = d['origin'];
                      final scale = ((d['scale'] as num?) ?? 1).toDouble();
                      final w =
                          ((d['width_pt'] as num?) ?? 1920).toDouble() * scale;
                      final h =
                          ((d['height_pt'] as num?) ?? 1080).toDouble() * scale;
                      final ox = o is List && o.isNotEmpty
                          ? ((o[0] as num?) ?? 0).toDouble()
                          : 0.0;
                      final oy = o is List && o.length > 1
                          ? ((o[1] as num?) ?? 0).toDouble()
                          : 0.0;
                      _displaysById[d['id'] as int] = (ox, oy, w, h);
                    }
                  }
                }
              }
              if (data is Map &&
                  (rewriteModeTo != null || autoConfirm)) {
                // El brain ve el modo real; el cliente sigue en dry-run.
                // drive_consent: el usuario eligió Drive en la GUI y aceptó
                // el diálogo del portal (consentimiento explícito).
                if (rewriteModeTo != null) {
                  data['mode'] = rewriteModeTo;
                  if (rewriteModeTo == 'drive') {
                    data['drive_consent'] = true;
                  }
                  final modes = data['modes'];
                  if (modes is List &&
                      !modes.contains(rewriteModeTo)) {
                    modes.add(rewriteModeTo);
                  }
                }
                // confirmations=false (propietario): la app Mac lo expone
                // como ajuste; el gate de riesgo sigue, sin parar a preguntar.
                if (autoConfirm) {
                  data['confirmations'] = false;
                }
              }
              msg = jsonEncode(env);
            }
            if (env is Map && env['type'] == 'media.frame.meta') {
              _trackGeometry(env['data']);
            }
          } catch (_) {}
        }
        _brain!.add(msg);
      },
      onDone: () async {
        try {
          await _brain?.close();
        } catch (_) {}
        _client = null;
        _brain = null;
      },
      onError: (_) {},
    );
  }

  void _trackGeometry(dynamic data) {
    if (data is! Map) return;
    final scale = (data['scale'] as num?)?.toDouble() ?? 1.0;
    final w = (data['width'] as num?)?.toDouble() ?? 1920;
    final h = (data['height'] as num?)?.toDouble() ?? 1080;
    // ¿qué display está capturando el cliente? → su origen global real
    final did = data['display'];
    if (did is int && _displaysById.containsKey(did)) {
      final (ox, oy, dw, dh) = _displaysById[did]!;
      _frameDisplayId = did;
      _geometry = FrameGeometry(
          scale: scale, originX: ox, originY: oy, width: dw, height: dh);
    } else if (scale > 0) {
      _geometry = FrameGeometry(scale: scale, width: w, height: h);
    }
  }
}
