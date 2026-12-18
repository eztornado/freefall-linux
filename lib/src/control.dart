/// Cliente del canal de control del brain (~/.freefall/control-8765.sock).
/// Protocolo: una línea JSON {"op": "...", ...} → una línea JSON de
/// respuesta {"value": ...} | {"error": "..."} | {"offline": true}.
/// Pure Dart.

import 'dart:convert';
import 'dart:io';

class BrainControl {
  final String socketPath;
  BrainControl({String? socketPath})
      : socketPath = socketPath ??
            '${Platform.environment['HOME'] ?? ''}/.freefall/control-8765.sock';

  bool get socketExists => File(socketPath).existsSync();

  Future<Map<String, dynamic>> call(Map<String, dynamic> req,
      {Duration timeout = const Duration(seconds: 6)}) async {
    if (!socketExists) {
      return {'offline': true};
    }
    Socket? s;
    try {
      s = await Socket.connect(InternetAddress(socketPath,
              type: InternetAddressType.unix),
          0,
          timeout: timeout);
      s.write(jsonEncode(req));
      s.write('\n');
      await s.flush();
      final buf = <int>[];
      await for (final chunk in s) {
        buf.addAll(chunk);
        if (buf.contains(10)) break;
      }
      final line = utf8.decode(buf).trim();
      if (line.isEmpty) return {'error': 'sin respuesta del brain'};
      return jsonDecode(line);
    } on SocketException catch (e) {
      return {'error': 'control: ${e.message}'};
    } catch (e) {
      return {'error': 'control: $e'};
    } finally {
      try {
        s?.destroy();
      } catch (_) {}
    }
  }

  Future<Map<String, dynamic>> observe() => call(const {'op': 'observe'});
  Future<Map<String, dynamic>> tasks() => call(const {'op': 'tasks'});
  Future<Map<String, dynamic>> stop() => call(const {'op': 'stop'});
  Future<Map<String, dynamic>> setMode(String mode) =>
      call({'op': 'set_mode', 'mode': mode});
}
