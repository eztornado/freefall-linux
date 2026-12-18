import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../src/config_file.dart';
import '../src/engine.dart';
import '../src/settings_store.dart';
import '../src/ws_events.dart';
import 'settings_page.dart';
import 'theme.dart';
import 'widgets.dart';

/// Chat continuo estilo Mac: burbujas de usuario/asistente, pasos en vivo,
/// pantalla compartida, push-to-talk en la barra inferior.

class ChatMsg {
  final bool user;
  String text;
  ChatMsg(this.user, this.text);
}

class _Step {
  final String line;
  final String? cmdId;
  StepStatus status = StepStatus.active;
  String? error;
  _Step(this.line, [this.cmdId]);
}

class PopoverPage extends StatefulWidget {
  const PopoverPage({super.key});

  @override
  State<PopoverPage> createState() => _PopoverPageState();
}

class _PopoverPageState extends State<PopoverPage> {
  final engine = BrainEngine();
  FreefallConfig? _cfg;
  final _settings = SettingsStore();
  bool? _autoConfirm; // null = preguntar al primer uso de Drive

  final _askCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();

  EnginePhase _phase = EnginePhase.stopped;
  String _label = '';

  final List<ChatMsg> _msgs = [];
  final List<_Step> _steps = [];
  bool _turnOpen = false; // turno en curso: pasos bajo la última burbuja

  ObservedFrame? _frame;
  bool _showScreen = true;

  WsConfirmRequest? _confirm;
  Timer? _confirmTick;
  int _confirmLeft = 0;

  // voz
  bool _recording = false;
  bool _transcribing = false;
  Timer? _recTick;
  Duration _recElapsed = Duration.zero;

  Timer? _tick;
  DateTime _turnStart = DateTime.now();

  String _mode = 'dry-run';
  int _seconds = 180;

  @override
  void initState() {
    super.initState();
    FreefallConfig.load().then((c) {
      if (mounted) setState(() => _cfg = c);
    });
    _settings.load().then((_) {
      if (mounted) setState(() => _autoConfirm = _settings.autoConfirm);
    });
    engine.events.listen(_onEvent);
  }

  @override
  void dispose() {
    _tick?.cancel();
    _confirmTick?.cancel();
    _recTick?.cancel();
    _askCtrl.dispose();
    _scrollCtrl.dispose();
    unawaited(engine.shutdown());
    super.dispose();
  }

  void _onEvent(EngineEvent e) {
    if (!mounted) return;
    setState(() {
      switch (e.kind) {
        case 'phase':
          _phase = e.data as EnginePhase;
          if (_phase == EnginePhase.running) {
            _turnStart = DateTime.now();
            _turnOpen = true;
            _steps.clear();
            _tick ??= Timer.periodic(const Duration(seconds: 1), (_) {
              if (mounted && _phase == EnginePhase.running) setState(() {});
            });
          } else if (_phase == EnginePhase.idle) {
            _tick?.cancel();
            _tick = null;
          }
        case 'say':
          final t = e.data as String;
          if (_turnOpen && _msgs.isNotEmpty && !_msgs.last.user) {
            _msgs.last.text =
                _msgs.last.text.isEmpty ? t : '${_msgs.last.text} $t';
          } else {
            _msgs.add(ChatMsg(false, t));
          }
        case 'commands':
          for (final c in e.data as List<WsCommand>) {
            _steps.add(_Step(c.line, c.cmdId));
          }
        case 'results':
          final r = e.data as WsCommandResults;
          for (final (id, ok, err) in r.results) {
            for (final s in _steps) {
              if (s.cmdId == id) {
                s.status = ok ? StepStatus.done : StepStatus.failed;
                s.error = err;
              }
            }
            if (!ok) {
              final line = _steps
                  .where((s) => s.cmdId == id)
                  .map((s) => s.line)
                  .firstOrNull;
              _msgs.add(ChatMsg(
                  false,
                  '⚠ "${line ?? 'comando'}" falló${err == null || err.isEmpty ? '' : ': $err'}\n'
                  'La tarea se detuvo por seguridad. Prueba de nuevo o reformúlala.'));
            }
          }
        case 'exec':
          break; // ya reflejado por commands+results
        case 'error':
          _msgs.add(ChatMsg(false, '⚠ ${e.data}'));
        case 'label':
          _label = e.data as String;
        case 'frame':
          _frame = e.data as ObservedFrame;
        case 'confirm':
          _confirm = e.data as WsConfirmRequest;
          _confirmLeft = _confirm!.countdownS.ceil();
          _confirmTick?.cancel();
          _confirmTick = Timer.periodic(const Duration(seconds: 1), (_) {
            if (!mounted) return;
            setState(() => _confirmLeft--);
            if (_confirmLeft <= 0) {
              _confirmTick?.cancel();
              setState(() => _confirm = null);
            }
          });
          _showConfirmDialog();
        case 'clientExit':
          _turnOpen = false;
          _frame = null;
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(_scrollCtrl.position.maxScrollExtent,
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOut);
      }
    });
  }

  // ------------------------------------------------------------ turnos

  Future<void> _send(String text) async {
    final t = text.trim();
    if (t.isEmpty || engine.isBusy) return;
    // Un solo aviso por elección de confianza (recordado entre sesiones).
    if (_mode == 'drive' && _autoConfirm == null) {
      final trust = await _askTrustOnce();
      if (trust == null) return; // canceló: no envía
      setState(() => _autoConfirm = trust);
      engine.autoConfirm = trust;
      await _settings.setAutoConfirm(trust);
    }
    engine.autoConfirm = _autoConfirm ?? false;
    _askCtrl.clear();
    setState(() {
      _msgs.add(ChatMsg(true, t));
      _steps.clear();
      _turnOpen = true;
    });
    await engine.sendTurn(t,
        mode: _mode, seconds: _seconds);
  }

  /// null = canceló · true = confiar (sin confirmaciones) · false = preguntar siempre.
  Future<bool?> _askTrustOnce() {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: P.surface,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(FFRadius.card)),
        title: Text('Confianza de Drive', style: T.headline),
        content: Text(
          'Drive mueve tu ratón y teclado de verdad. El gate de seguridad '
          'sigue vigilando, pero puede parar a preguntarte antes de cada '
          'acción delicada, o confiar y fluir sin parar.\n\n'
          'Recuerdaré tu elección (cámbiala en Ajustes).',
          style: T.body,
        ),
        actions: [
          SecondaryButton(
              label: 'Confirmar cada una',
              onPressed: () => Navigator.pop(ctx, false)),
          PrimaryButton(
              label: 'Confiar esta sesión',
              onPressed: () => Navigator.pop(ctx, true)),
        ],
      ),
    );
  }

  Future<void> _stop() => engine.stopTask();

  Future<void> _answerConfirm(bool approved) async {
    final c = _confirm;
    _confirmTick?.cancel();
    setState(() => _confirm = null);
    if (c != null) await engine.answerConfirm(c.confirmId, approved);
  }

  void _showConfirmDialog() {
    final c = _confirm!;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: P.surface,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(FFRadius.card)),
        title: Text('Confirmar acción', style: T.headline),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(c.summary, style: T.body),
          const SizedBox(height: 10),
          Text('El brain espera tu respuesta ($_confirmLeft s)', style: T.caption),
        ]),
        actions: [
          SecondaryButton(label: 'Rechazar', onPressed: () {
            Navigator.pop(ctx);
            _answerConfirm(false);
          }),
          PrimaryButton(label: 'Aprobar', onPressed: () {
            Navigator.pop(ctx);
            _answerConfirm(true);
          }),
        ],
      ),
    );
  }

  // ------------------------------------------------------------- voz

  Future<void> _micDown() async {
    if (engine.isBusy || _recording || _transcribing) return;
    // precalienta el servidor de STT mientras se graba
    unawaited(engine.prepareVoice());
    await engine.mic.start();
    setState(() {
      _recording = true;
      _recElapsed = Duration.zero;
    });
    _recTick = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (mounted && _recording) {
        setState(() => _recElapsed = engine.mic.elapsed);
      }
    });
  }

  Future<void> _micUp() async {
    if (!_recording) return;
    _recTick?.cancel();
    setState(() {
      _recording = false;
      _transcribing = true;
    });
    final text = await engine.transcribeUtterance();
    if (!mounted) return;
    setState(() => _transcribing = false);
    if (text != null && text.trim().isNotEmpty) {
      await _send(text.trim());
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          backgroundColor: P.surface,
          content: Text('No te entendí (o no oí nada)', style: T.body)));
    }
  }

  // ------------------------------------------------------------ status

  (String, Color) get _statusText {
    if (_transcribing) return ('Transcribiendo', P.sky);
    if (_recording) return ('Escuchando…', P.cutaway);
    switch (_phase) {
      case EnginePhase.stopped:
        return ('Sin conectar', P.ink3);
      case EnginePhase.bootingBrain:
      case EnginePhase.startingSession:
      case EnginePhase.stopping:
        return ('Conectando', P.hold);
      case EnginePhase.idle:
        return (_label.isEmpty ? 'Listo' : _label, P.landed);
      case EnginePhase.running:
        return switch (_label) {
          'Thinking' => ('Pensando', P.canopy),
          'Working' => ('Trabajando', P.canopyHi),
          'Paused' => ('En pausa', P.hold),
          'Listening' => ('Escuchando', P.landed),
          _ => ('Trabajando', P.canopyHi),
        };
    }
  }

  // -------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: P.surface,
      body: SizedBox(
        width: 360,
        child: Column(children: [
          _header().padding(const EdgeInsets.fromLTRB(14, 12, 14, 10)),
          if (_phase == EnginePhase.running && _cfg != null)
            _sendingLine().padding(const EdgeInsets.fromLTRB(14, 0, 14, 8)),
          _modeSection().padding(const EdgeInsets.fromLTRB(14, 0, 14, 10)),
          if (_showScreen && (_frame != null || _phase == EnginePhase.running))
            _screenSection(),
          Expanded(child: _chat()),
          _inputBar().padding(const EdgeInsets.fromLTRB(14, 8, 14, 8)),
          const FFDivider(),
          _footer().padding(const EdgeInsets.symmetric(horizontal: 14, vertical: 9)),
        ]),
      ),
    );
  }

  Widget _header() => Row(children: [
        Container(
          width: 6,
          height: 6,
          decoration:
              BoxDecoration(color: _statusText.$2, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Text(_statusText.$1, style: T.caption),
        const Spacer(),
        if (_autoConfirm != null)
          Tooltip(
            message: _autoConfirm!
                ? 'Confianza: sin confirmaciones (Ajustes para cambiar)'
                : 'Confirma cada acción delicada',
            child: Icon(
                _autoConfirm! ? Icons.shield_outlined : Icons.gavel_outlined,
                size: 12,
                color: _autoConfirm! ? P.landed : P.hold),
          ),
        const SizedBox(width: 5),
        Container(
          width: 6,
          height: 6,
          decoration:
              BoxDecoration(color: _statusText.$2, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Text(_statusText.$1, style: T.caption),
        const SizedBox(width: 5),
        _IconBtn(
            icon: Icons.settings_outlined,
            onTap: () async {
              await Navigator.push(context,
                  MaterialPageRoute(builder: (_) => const SettingsPage()));
              setState(() => _cfg = null);
              FreefallConfig.load().then((c) {
                if (mounted) setState(() => _cfg = c);
              });
            }),
      ]);

  Widget _sendingLine() => Row(children: [
        Container(
            width: 6,
            height: 6,
            decoration: const BoxDecoration(
                color: P.canopy, shape: BoxShape.circle)),
        const SizedBox(width: 6),
        Expanded(
            child: Text(
                'Pantalla → ${_cfg?.model ?? 'tu modelo'} · acciones con confirmación',
                style: T.caption)),
        if (_phase == EnginePhase.running) _stopCapsule(),
      ]);

  Widget _stopCapsule() => GestureDetector(
        onTap: _stop,
        child: Container(
          height: 22,
          padding: const EdgeInsets.symmetric(horizontal: 7),
          decoration: BoxDecoration(
            color: P.surface,
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: P.hairlineStrong, width: 0.5),
          ),
          child: Row(children: [
            Container(width: 7, height: 7, color: P.cutaway),
            const SizedBox(width: 4),
            Text('Stop', style: T.label),
          ]),
        ),
      );

  Widget _modeSection() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ModeSegments(
              mode: _mode,
              onChanged: engine.isBusy
                  ? (_) {}
                  : (m) => setState(() => _mode = m)),
        ],
      );

  Widget _screenSection() => Container(
        margin: const EdgeInsets.fromLTRB(14, 0, 14, 8),
        decoration: BoxDecoration(
          color: P.surfaceSunken,
          borderRadius: BorderRadius.circular(FFRadius.card),
        ),
        clipBehavior: Clip.antiAlias,
        child: _frame == null
            ? const SizedBox.shrink()
            : SizedBox(
                height: 150,
                width: double.infinity,
                child: Image.memory(_frame!.jpeg,
                    fit: BoxFit.contain,
                    gaplessPlayback: true,
                    errorBuilder: (_, __, ___) => const SizedBox()),
              ),
      );

  // --------------------------------------------------------------- chat

  Widget _chat() {
    if (_msgs.isEmpty && _steps.isEmpty) {
      return Center(
        child: Text('Habla (mantén 🎤) o escribe abajo',
            style: T.caption.copyWith(color: P.ink3)),
      );
    }
    return ListView.builder(
      controller: _scrollCtrl,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      itemCount: _msgs.length + (_turnOpen ? 1 : 0),
      itemBuilder: (_, i) {
        if (i < _msgs.length) {
          final m = _msgs[i];
          return m.user ? _userBubble(m.text) : _modelBubble(m.text);
        }
        return _stepsCard();
      },
    );
  }

  Widget _stepsCard() => Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: P.surfaceSunken,
          borderRadius: BorderRadius.circular(FFRadius.card),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Text('AHORA', style: T.caption.copyWith(color: P.ink3)),
              const Spacer(),
              Text(
                  '${DateTime.now().difference(_turnStart).inSeconds} s',
                  style: T.monoInk3),
            ]),
            const SizedBox(height: 6),
            for (final s in _steps)
              Container(
                height: 22,
                child: Row(children: [
                  StepGlyph(status: s.status),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Tooltip(
                      message: s.error ?? s.line,
                      child: Text(s.line,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: T.callout),
                    ),
                  ),
                ]),
              ),
          ],
        ),
      );

  Widget _userBubble(String text) => Align(
        alignment: Alignment.centerRight,
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          constraints:
              BoxConstraints(maxWidth: 290),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [P.canopyHi, P.canopy]),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Text(text,
              style: const TextStyle(
                  fontSize: 13, color: Colors.white)),
        ),
      );

  Widget _modelBubble(String text) => Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          const DropMark(size: 22),
          const SizedBox(width: 6),
          Expanded(
            child: Container(
              margin: const EdgeInsets.symmetric(vertical: 4),
              padding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: P.surfaceSunken,
                borderRadius: BorderRadius.circular(14),
              ),
              child: SelectableText(text, style: T.body),
            ),
          ),
        ],
      );

  // ---------------------------------------------------------- input bar

  Widget _inputBar() => Container(
        height: 44,
        padding: const EdgeInsets.only(left: 6, right: 4),
        decoration: BoxDecoration(
          color: P.surfaceSunken,
          borderRadius: BorderRadius.circular(FFRadius.field),
          border: Border.all(color: P.hairline, width: 0.5),
        ),
        child: Row(children: [
          _MicButton(
            recording: _recording,
            transcribing: _transcribing,
            elapsed: _recElapsed,
            onPressedDown: _micDown,
            onPressedUp: _micUp,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _askCtrl,
              enabled: !engine.isBusy,
              style: T.body,
              onSubmitted: (_) => _send(_askCtrl.text),
              decoration: InputDecoration(
                hintText: engine.isBusy ? 'trabajando…' : 'Pide algo o mantén 🎤',
                hintStyle: T.body.copyWith(color: P.ink3),
                border: InputBorder.none,
                isCollapsed: true,
              ),
            ),
          ),
          if (!engine.isBusy)
            _SendButton(onPressed: () => _send(_askCtrl.text)),
        ]),
      );

  Widget _footer() => Row(children: [
        LinkButton(label: 'Historial', onPressed: () => _showHistory()),
        LinkButton(
            label: 'Ajustes',
            onPressed: () async {
              await Navigator.push(context,
                  MaterialPageRoute(builder: (_) => const SettingsPage()));
              setState(() => _cfg = null);
              FreefallConfig.load().then((c) {
                if (mounted) setState(() => _cfg = c);
              });
            }),
        const Spacer(),
        Text(
            _chatCount == 0 ? '' : '${_chatCount} intercambios',
            style: T.monoInk3),
        const SizedBox(width: 10),
        LinkButton(
            label: 'Salir',
            onPressed: () async {
              await engine.shutdown();
              Future<void>.delayed(const Duration(milliseconds: 150))
                  .then((_) => SystemNavigator.pop());
            }),
      ]);

  int get _chatCount => _msgs.where((m) => m.user).length;

  void _showHistory() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: P.surface,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(FFRadius.card)),
        title: Text('Historial', style: T.headline),
        content: SizedBox(
          width: 320,
          height: 360,
          child: ListView(
            children: [
              if (engine.chat.isEmpty)
                Text('Nada todavía.', style: T.callout)
              else
                for (final (role, t) in engine.chat)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text('$role: $t', style: T.callout),
                  ),
            ],
          ),
        ),
        actions: [
          SecondaryButton(label: 'Cerrar', onPressed: () => Navigator.pop(ctx)),
        ],
      ),
    );
  }
}

/// Botón de micro push-to-talk (mantener pulsado).
class _MicButton extends StatelessWidget {
  final bool recording;
  final bool transcribing;
  final Duration elapsed;
  final VoidCallback onPressedDown;
  final VoidCallback onPressedUp;
  const _MicButton(
      {required this.recording,
      required this.transcribing,
      required this.elapsed,
      required this.onPressedDown,
      required this.onPressedUp});

  @override
  Widget build(BuildContext context) {
    final color = recording
        ? P.cutaway
        : (transcribing ? P.sky : P.canopy);
    return Listener(
      onPointerDown: transcribing ? null : (_) => onPressedDown(),
      onPointerUp: (_) => onPressedUp(),
      onPointerCancel: (_) => onPressedUp(),
      child: Container(
        width: 32,
        height: 32,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: recording
              ? null
              : const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [P.canopyHi, P.canopy]),
          color: recording ? P.cutaway : null,
        ),
        child: Center(
          child: recording
              ? Text('${elapsed.inSeconds}',
                  style: const TextStyle(
                      fontSize: 11,
                      color: Colors.white,
                      fontWeight: FontWeight.w600))
              : transcribing
                  ? const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.mic, size: 14, color: Colors.white),
        ),
      ),
    );
  }
}

class _SendButton extends StatelessWidget {
  final VoidCallback onPressed;
  const _SendButton({required this.onPressed});

  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onPressed,
        child: Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: P.canopy, width: 1.2),
          ),
          child:
              const Icon(Icons.arrow_upward, size: 13, color: P.canopy),
        ),
      );
}

class _IconBtn extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;
  const _IconBtn({required this.icon, this.onTap});

  @override
  Widget build(BuildContext context) => GestureDetector(
      onTap: onTap,
      child: SizedBox(
          width: 24, height: 24, child: Icon(icon, size: 13, color: P.ink2)));
}

extension _Pad on Widget {
  Widget padding(EdgeInsets e) => Padding(padding: e, child: this);
}
