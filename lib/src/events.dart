/// Eventos parseados de la salida del cliente/brain de Freefall.
/// Pure Dart: sin imports de Flutter, para poder testear headless.

sealed class FFEvent {
  final DateTime at = DateTime.now();
}

/// "note: ..." — avisos del brain (sin key, decider local, stt...).
class FFNote extends FFEvent {
  final String text;
  FFNote(this.text);
}

/// "brain listening on ws://... (provider=X decider=Y)"
class FFBrainInfo extends FFEvent {
  final String line;
  FFBrainInfo(this.line);
}

/// "session s_xxx with freefall/0.2"
class FFSession extends FFEvent {
  final String id;
  FFSession(this.id);
}

/// "hosted services the brain sends screen, text or audio to: ..."
class FFRecipients extends FFEvent {
  final String recipients;
  FFRecipients(this.recipients);
}

/// "consent: accepted ..."
class FFConsent extends FFEvent {
  final String detail;
  FFConsent(this.detail);
}

/// "Freefall is sharing your full screen (display 1) ..."
class FFSharing extends FFEvent {
  final String detail;
  FFSharing(this.detail);
}

/// "c_000000000001 ok=true [error]"
class FFCommand extends FFEvent {
  final String cmdId;
  final bool ok;
  final String error;
  FFCommand(this.cmdId, this.ok, this.error);
}

/// "say: ..." — lo que el modelo dice.
class FFSay extends FFEvent {
  final String text;
  FFSay(this.text);
}

class FFStopped extends FFEvent {}

/// "released: ctrl, shift"
class FFReleased extends FFEvent {
  final String what;
  FFReleased(this.what);
}

class FFError extends FFEvent {
  final String text;
  FFError(this.text);
}

/// "stopped"/"done"/exit del proceso.
class FFExit extends FFEvent {
  final int code;
  FFExit(this.code);
}

class FFRaw extends FFEvent {
  final String line;
  FFRaw(this.line);
}

class FFParser {
  static final _cmd = RegExp(r'^(c_\d+) ok=(true|false)\s*(.*)$');
  static final _note = RegExp(r'^note:\s*(.*)$');
  static final _say = RegExp(r'^say:\s*(.*)$');
  static final _err = RegExp(r'^error:\s*(.*)$');
  static final _brain = RegExp(r'^brain (?:listening on|python:|verified).*');
  static final _session = RegExp(r'^session (\S+) with ');
  static final _recipients = RegExp(
      r'^hosted services the brain sends screen, text or audio to:\s*(.*)$');
  static final _consent = RegExp(r'^consent:\s*(.*)$');
  static final _sharing = RegExp(r'^Freefall is sharing.*');
  static final _released = RegExp(r'^released:\s*(.*)$');
  static final _noise = RegExp(
      r'^(connected, no screen sent|brain closed the session|usage:|'
      r'first capture sent no frame|the brain did not start)');

  static FFEvent? parse(String rawLine) {
    final line = rawLine.replaceAll(RegExp(r'\r$'), '').trimRight();
    if (line.isEmpty) return null;

    if (_note.hasMatch(line)) return FFNote(_note.firstMatch(line)!.group(1)!);
    if (_say.hasMatch(line)) return FFSay(_say.firstMatch(line)!.group(1)!);
    if (_err.hasMatch(line)) {
      final t = _err.firstMatch(line)!.group(1)!;
      // "no screen sent" ya viene como error: lo mantenimos como error.
      return FFError(t);
    }
    final m = _cmd.firstMatch(line);
    if (m != null) {
      return FFCommand(m.group(1)!, m.group(2) == 'true', m.group(3) ?? '');
    }
    if (line.startsWith('stopped:')) return FFStopped();
    if (_brain.hasMatch(line)) return FFBrainInfo(line);
    if (_session.hasMatch(line)) {
      return FFSession(_session.firstMatch(line)!.group(1)!);
    }
    if (_recipients.hasMatch(line)) {
      return FFRecipients(_recipients.firstMatch(line)!.group(1)!);
    }
    if (_consent.hasMatch(line)) {
      return FFConsent(_consent.firstMatch(line)!.group(1)!);
    }
    if (_sharing.hasMatch(line)) return FFSharing(line);
    if (_released.hasMatch(line)) {
      return FFReleased(_released.firstMatch(line)!.group(1)!);
    }
    if (_noise.hasMatch(line)) return FFRaw(line);
    // Las notas del brain sobre "another Freefall is running" son errores.
    if (line.startsWith('another Freefall is running')) {
      return FFError(line);
    }
    return FFRaw(line);
  }
}
