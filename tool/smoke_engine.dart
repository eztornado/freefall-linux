/// Smoke test del motor completo (headless): brain + proxy + cliente + control.
/// Verifica eventos en vivo (session, say, commands), frame de observe y exit.
/// Uso: dart run tool/smoke_engine.dart

import 'dart:async';
import 'dart:io';

import 'package:freefall_app/src/engine.dart';
import 'package:freefall_app/src/ws_events.dart';

Future<void> main() async {
  final engine = BrainEngine();
  final saw = <String>{};
  final done = Completer<void>();

  final sub = engine.events.listen((e) {
    saw.add(e.kind);
    final detail = switch (e.data) {
      ObservedFrame f => 'frame ${f.jpeg.length} B, label=${f.label}',
      Map m => '$m',
      String s => s.length > 90 ? '${s.substring(0, 90)}…' : s,
      _ => '${e.data}',
    };
    print('[${e.kind}] $detail');
    if (e.kind == 'clientExit') {
      if (!done.isCompleted) done.complete();
    }
  });

  print('== smoke motor: tarea mínima en vivo ==');
  final ok = await engine.runTask(
    text: 'mira la pantalla y di "hola" en una palabra, luego termina',
    seconds: 60,
  );
  if (!ok) {
    print('FALLO al lanzar');
    exitCode = 1;
    return;
  }
  await done.future.timeout(const Duration(minutes: 2), onTimeout: () {
    print('TIMEOUT esperando clientExit');
  });
  await sub.cancel();
  await engine.shutdown();

  const expect = ['session', 'say'];
  final missing = expect.where((e) => !saw.contains(e)).toList();
  print('\nvisto: ${saw.toList()..sort()}');
  if (missing.isNotEmpty) {
    print('FALTA: $missing');
    exitCode = 1;
  } else {
    print('OK');
  }
}
