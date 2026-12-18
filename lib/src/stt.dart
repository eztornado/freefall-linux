/// Voz: grabación de micro (parec) + servidor de STT (whisper GPU).
/// Pure Dart.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

class SttServer {
  Process? _proc;
  bool _ready = false;
  String? _error;
  Completer<bool>? _booting;
  Completer<String?>? _pendingReply;

  static List<String> get helperPaths {
    final home = Platform.environment['HOME'] ?? '';
    return [
      '$home/.local/share/Freefall/helper/stt_server.py',
      'helper/stt_server.py',
    ];
  }

  bool get isReady => _ready;
  String? get error => _error;

  /// Arranca el servidor (carga del modelo ~3 s) si no está vivo.
  Future<bool> ensure() async {
    if (_ready) return true;
    if (_booting != null) return _booting!.future;
    _booting = Completer<bool>();
    String? path;
    for (final p in helperPaths) {
      if (File(p).existsSync()) {
        path = p;
        break;
      }
    }
    if (path == null) {
      _error = 'stt_server.py no encontrado';
      _booting!.complete(false);
      return _booting!.future;
    }
    try {
      final proc = await Process.start('python3', [path], environment: {
        ...Platform.environment,
        'WHISPER_MODEL': 'small',
        'WHISPER_LANG': 'es',
      });
      _proc = proc;
      proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(_onLine);
      unawaited(proc.exitCode.then((_) {
        _ready = false;
        _proc = null;
        if (!(_booting?.isCompleted ?? true)) _booting!.complete(false);
      }));
      return await _booting!.future
          .timeout(const Duration(seconds: 25), onTimeout: () => false);
    } catch (e) {
      _error = '$e';
      _booting!.complete(false);
      return _booting!.future;
    }
  }

  void _onLine(String l) {
    if (l.startsWith('ready')) {
      _ready = true;
      if (!(_booting?.isCompleted ?? true)) _booting!.complete(true);
      return;
    }
    if (l.startsWith('loading') || l.startsWith('__pong__')) return;
    final r = _pendingReply;
    if (r != null && !r.isCompleted) {
      final text = l.startsWith('[stt-error') ? null : l;
      r.complete(text);
      _pendingReply = null;
    }
  }

  Future<String?> transcribe(String wavPath) async {
    final p = _proc;
    if (p == null || !_ready) return null;
    _pendingReply = Completer<String?>();
    p.stdin.writeln(wavPath);
    return _pendingReply!.future.timeout(const Duration(seconds: 30),
        onTimeout: () {
      _pendingReply = null;
      return null;
    });
  }

  Future<void> stop() async {
    final p = _proc;
    _ready = false;
    _proc = null;
    if (p != null) {
      p.stdin?.close();
      p.kill(ProcessSignal.sigterm);
    }
  }
}

/// Grabadora push-to-talk: parec → PCM16 24 kHz mono.
class MicRecorder {
  Process? _proc;
  final List<int> _bytes = [];
  bool _recording = false;
  DateTime _started = DateTime.now();

  bool get isRecording => _recording;
  Duration get elapsed => DateTime.now().difference(_started);

  Future<void> start() async {
    if (_recording) return;
    _recording = true;
    _started = DateTime.now();
    _bytes.clear();
    try {
      _proc = await Process.start('parec', const [
        '--format=s16le',
        '--rate=24000',
        '--channels=1',
      ]);
      _proc!.stdout.listen((chunk) => _bytes.addAll(chunk));
    } catch (_) {
      _recording = false;
    }
  }

  /// Detiene y devuelve la ruta de un WAV válido (o null si es vacío).
  Future<String?> stop() async {
    if (!_recording) return null;
    _recording = false;
    _proc?.kill(ProcessSignal.sigterm);
    await _proc?.exitCode;
    _proc = null;
    if (_bytes.length < 4800) return null; // <100 ms: ruido de dedo
    final pcm = _bytes;
    final dataLen = pcm.length;
    final b = BytesBuilder();
    b.add(ascii.encode('RIFF'));
    b.add(_le32(36 + dataLen));
    b.add(ascii.encode('WAVEfmt '));
    b.add(_le32(16));
    b.add(_le16(1)); // PCM
    b.add(_le16(1)); // mono
    b.add(_le32(24000));
    b.add(_le32(48000));
    b.add(_le16(2));
    b.add(_le16(16));
    b.add(ascii.encode('data'));
    b.add(_le32(dataLen));
    b.add(pcm);
    final wav = File('/tmp/freefall_utt.wav');
    await wav.writeAsBytes(b.toBytes());
    return wav.path;
  }

  static List<int> _le32(int v) =>
      [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];
  static List<int> _le16(int v) => [v & 0xFF, (v >> 8) & 0xFF];
}
