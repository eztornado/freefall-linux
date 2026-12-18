/// Eventos del protocolo WS v1 de Freefall (brain ↔ cliente), parseados
/// del envelope JSON. Pure Dart.
///
/// Envelope: {type, id?, session?, ts, data}

import 'dart:convert';
import 'dart:typed_data';

sealed class WsEvent {
  final String type;
  final double ts;
  WsEvent(this.type, this.ts);
}

class WsSessionCreated extends WsEvent {
  final String session;
  final String brain;
  final String? provider;
  final String? decider;
  final String? stt;
  final bool? voiceLocal;
  WsSessionCreated(super.type, super.ts, this.session, this.brain,
      this.provider, this.decider, this.stt, this.voiceLocal);
}

class WsLabel extends WsEvent {
  final String label;
  final String? detail;
  WsLabel(super.type, super.ts, this.label, this.detail);
}

class WsSay extends WsEvent {
  final String text;
  WsSay(super.type, super.ts, this.text);
}

class WsCommand {
  final String cmdId;
  final String line;
  final String? mode;
  WsCommand(this.cmdId, this.line, this.mode);
}

class WsCommands extends WsEvent {
  final List<WsCommand> cmds;
  WsCommands(super.type, super.ts, this.cmds);
}

class WsConfirmRequest extends WsEvent {
  final String confirmId;
  final String? cmdId;
  final String summary;
  final double countdownS;
  WsConfirmRequest(super.type, super.ts, this.confirmId, this.cmdId,
      this.summary, this.countdownS);
}

class WsTaskUpdated extends WsEvent {
  final dynamic taskId;
  final String state;
  final String title;
  WsTaskUpdated(super.type, super.ts, this.taskId, this.state, this.title);
}

class WsError extends WsEvent {
  final String code;
  final String message;
  WsError(super.type, super.ts, this.code, this.message);
}

class WsSafety extends WsEvent {
  WsSafety(super.type, super.ts);
}

/// Resultados que el cliente envía al brain (tee client→brain).
class WsCommandResults extends WsEvent {
  final List<(String, bool, String?)> results;
  WsCommandResults(super.type, super.ts, this.results);
}

class WsOther extends WsEvent {
  final Map<String, dynamic> data;
  WsOther(super.type, super.ts, this.data);
}

class WsProtocol {
  static WsEvent? parse(String text) {
    Map<String, dynamic> env;
    try {
      env = jsonDecode(text);
    } catch (_) {
      return null;
    }
    final type = (env['type'] as String?) ?? '';
    final data = env['data'];
    final ts = (env['ts'] as num?)?.toDouble() ?? 0;
    final d = data is Map<String, dynamic> ? data : <String, dynamic>{};

    switch (type) {
      case 'session.created':
        return WsSessionCreated(
            type,
            ts,
            d['session'] ?? '',
            d['brain'] ?? '',
            d['provider'],
            d['decider'],
            d['stt'],
            d['voice_local']);
      case 'computer.label.updated':
        return WsLabel(type, ts, d['label'] ?? '', d['detail']);
      case 'say':
        return WsSay(type, ts, d['text'] ?? '');
      case 'computer.commands':
        final cmds = (d['cmds'] as List? ?? [])
            .map((c) => WsCommand(
                c['cmd_id'] ?? '', c['line'] ?? '', c['mode']))
            .toList();
        return WsCommands(type, ts, cmds);
      case 'confirm.request':
        return WsConfirmRequest(
            type,
            ts,
            d['confirm_id'] ?? '',
            d['cmd_id'],
            d['summary'] ?? '',
            ((d['countdown_s'] as num?)?.toDouble()) ?? 0);
      case 'task.updated':
        return WsTaskUpdated(type, ts, d['task_id'], d['state'] ?? '',
            d['title'] ?? '');
      case 'error':
        return WsError(type, ts, d['code'] ?? '', d['message'] ?? '');
      case 'computer.safety.started':
      case 'computer.safety.finished':
        return WsSafety(type, ts);
      case 'computer.command.results':
        final rs = (d['results'] as List? ?? [])
            .map((r) => (
                  (r['cmd_id'] ?? '') as String,
                  r['ok'] == true,
                  r['error'] as String?,
                ))
            .toList();
        return WsCommandResults(type, ts, rs);
      default:
        return WsOther(type, ts, d);
    }
  }

  /// Envelope de respuesta del cliente (confirm.reply).
  static String encodeClient(String kind, String? session, Map data,
      [int id = 0]) {
    return jsonEncode({
      'type': kind,
      if (id > 0) 'id': 'evt_${id.toRadixString(16).padLeft(16, '0')}',
      if (session != null) 'session': session,
      'ts': DateTime.now().millisecondsSinceEpoch / 1000.0,
      'data': data,
    });
  }
}

/// Un frame JPEG del canal de control (observe).
class ObservedFrame {
  final Uint8List jpeg;
  final String label;
  final String mode;
  final int seq;
  ObservedFrame(this.jpeg, this.label, this.mode, this.seq);
}
