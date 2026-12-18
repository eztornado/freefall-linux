import 'package:flutter/material.dart';

import '../src/config_file.dart';
import '../src/settings_store.dart';
import 'theme.dart';
import 'widgets.dart';

/// Ajustes: modelo, estado de la clave, ficheros (estilo popover Mac).
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  FreefallConfig? _cfg;
  bool _keyOk = false;
  bool? _autoConfirm;
  final _settings = SettingsStore();
  late TextEditingController _modelCtrl;

  @override
  void initState() {
    super.initState();
    _modelCtrl = TextEditingController();
    _settings.load().then((_) {
      if (mounted) setState(() => _autoConfirm = _settings.autoConfirm);
    });
    _load();
  }

  Future<void> _load() async {
    final cfg = await FreefallConfig.load();
    final keyOk = await FreefallConfig.keyPresent();
    if (!mounted) return;
    setState(() {
      _cfg = cfg;
      _keyOk = keyOk;
      _modelCtrl.text = cfg.model;
    });
  }

  @override
  void dispose() {
    _modelCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final model = _modelCtrl.text.trim();
    if (model.isEmpty || _cfg == null) return;
    await _cfg!.saveModel(model);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(backgroundColor: P.surface, content: Text('Modelo guardado: $model', style: T.body)));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: P.surface,
      appBar: AppBar(
        backgroundColor: P.surface,
        title: Text('Ajustes', style: T.headline),
        iconTheme: const IconThemeData(color: P.ink2),
      ),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        SectionHeader(text: 'MODELO'),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: P.surfaceSunken,
            borderRadius: BorderRadius.circular(FFRadius.card),
          ),
          child: Column(children: [
            Row(children: [
              Expanded(
                child: TextField(
                  controller: _modelCtrl,
                  style: T.body,
                  decoration: InputDecoration(
                    hintText: 'glm-5.3-flash',
                    hintStyle: T.body.copyWith(color: P.ink3),
                    filled: true,
                    fillColor: P.surface,
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(FFRadius.field),
                        borderSide: BorderSide(color: P.hairline, width: 0.5)),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              PrimaryButton(label: 'Guardar', onPressed: _save),
            ]),
            const SizedBox(height: 8),
            Text(
              'Proveedor: openai-compatible · ${_cfg?.baseUrl ?? '…'}\n'
              'Otros del plan: glm-4.7, glm-5, glm-5.4, glm-5.3-flashx…',
              style: T.callout,
            ),
          ]),
        ),
        const SizedBox(height: 16),
        SectionHeader(text: 'CLAVE'),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: P.surfaceSunken,
            borderRadius: BorderRadius.circular(FFRadius.card),
          ),
          child: Row(children: [
            Icon(_keyOk ? Icons.check_circle : Icons.warning,
                color: _keyOk ? P.landed : P.hold, size: 14),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _keyOk
                    ? 'OPENAI_COMPATIBLE_API_KEY presente en ~/.zshenv '
                        '(la misma de Claude Code).'
                    : 'Falta OPENAI_COMPATIBLE_API_KEY en ~/.zshenv.',
                style: T.callout,
              ),
            ),
          ]),
        ),
        const SizedBox(height: 16),
        const SizedBox(height: 16),
        SectionHeader(text: 'SEGURIDAD'),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: P.surfaceSunken,
            borderRadius: BorderRadius.circular(FFRadius.card),
          ),
          child: Row(children: [
            Icon(
                (_autoConfirm ?? false)
                    ? Icons.shield_outlined
                    : Icons.gavel_outlined,
                size: 14,
                color: (_autoConfirm ?? false) ? P.landed : P.hold),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Confiar sin confirmaciones', style: T.label),
                    const SizedBox(height: 2),
                    Text(
                        'El gate de riesgo sigue vigilando, pero no para a '
                        'preguntar. Si lo apagas, cada acción delicada pide '
                        'tu sí.',
                        style: T.caption),
                  ]),
            ),
            Switch(
              value: _autoConfirm ?? false,
              activeColor: P.canopy,
              onChanged: (v) async {
                await _settings.setAutoConfirm(v);
                setState(() => _autoConfirm = v);
              },
            ),
          ]),
        ),
        SectionHeader(text: 'AVANZADO'),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: P.surfaceSunken,
            borderRadius: BorderRadius.circular(FFRadius.card),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('config.toml', style: T.label),
            const SizedBox(height: 4),
            Text(
              'provider = "${_cfg?.provider ?? '…'}"\n'
              'max_tokens = ${_cfg?.maxTokens ?? '…'}\n'
              '~/.config/freefall/config.toml',
              style: T.mono,
            ),
          ]),
        ),
        const SizedBox(height: 20),
        Center(
          child: Text(
            'Freefall Linux · Flutter · orquesta el AppImage oficial',
            style: T.monoInk3,
          ),
        ),
      ]),
    );
  }
}
