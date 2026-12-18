/// Smoke test headless: lanza Freefall real con una tarea mínima y
/// verifica que el runner+parser producen los eventos esperados.
/// Uso: dart run tool/smoke.dart

import 'dart:io';

import 'package:freefall_app/src/events.dart';
import 'package:freefall_app/src/runner.dart';

Future<void> main() async {
  final runner = FreefallRunner();
  final saw = <String>{};
  const expect = ['session', 'say', 'exit'];

  final sub = runner.events.listen((ev) {
    final tag = switch (ev) {
      FFSession() => 'session',
      FFSay() => 'say',
      FFCommand() => 'command',
      FFError() => 'error',
      FFExit() => 'exit',
      FFRecipients() => 'recipients',
      FFConsent() => 'consent',
      FFSharing() => 'sharing',
      FFNote() => 'note',
      _ => 'other',
    };
    saw.add(tag);
    final detail = switch (ev) {
      FFSay s => s.text,
      FFCommand c => '${c.cmdId} ok=${c.ok} ${c.error}',
      FFError e => e.text,
      FFExit e => 'code=${e.code}',
      FFSession s => s.id,
      FFNote n => n.text,
      FFRaw r => r.line,
      FFBrainInfo b => b.line,
      _ => '',
    };
    print('[$tag] $detail');
  });

  print('== smoke: tarea mínima con glm-5.3-flash ==');
  await runner.start(const RunConfig(
    text: 'mira la pantalla y di "hola" en una palabra, luego termina',
    seconds: 60,
  ));
  await sub.cancel();

  final missing = expect.where((e) => !saw.contains(e)).toList();
  if (missing.isNotEmpty) {
    print('FALTA: $missing  (visto: ${saw.toList()..sort()})');
    exitCode = 1;
  } else {
    print('OK: ${saw.toList()..sort()}');
  }
}
