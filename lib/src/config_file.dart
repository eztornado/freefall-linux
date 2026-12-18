/// Lectura/escritura del config de Freefall (~/.config/freefall/config.toml)
/// y de metadatos del entorno (key en ~/.zshenv). Pure Dart.

import 'dart:io';

class FreefallConfig {
  final String path;
  String provider = 'openai-compatible:glm-5.3-flash';
  int maxTokens = 3000;
  String baseUrl = '';

  FreefallConfig(this.path);

  static Future<FreefallConfig> load() async {
    final home = Platform.environment['HOME'] ?? '';
    final path = '$home/.config/freefall/config.toml';
    final cfg = FreefallConfig(path);
    final f = File(path);
    if (!await f.exists()) return cfg;
    final text = await f.readAsString();
    final prov = RegExp(r'^provider\s*=\s*"([^"]+)"', multiLine: true)
        .firstMatch(text);
    if (prov != null) cfg.provider = prov.group(1)!;
    final mt = RegExp(r'^max_tokens\s*=\s*(\d+)', multiLine: true)
        .firstMatch(text);
    if (mt != null) cfg.maxTokens = int.parse(mt.group(1)!);
    final bu = RegExp(
            r'^openai-compatible\s*=\s*"([^"]+)"',
            multiLine: true)
        .firstMatch(text);
    if (bu != null) cfg.baseUrl = bu.group(1)!;
    return cfg;
  }

  String get model => provider.contains(':')
      ? provider.split(':').skip(1).join(':')
      : provider;
  String get vendor => provider.contains(':') ? provider.split(':').first : '';
  String get providerLabel => '$model (${vendor})';

  Future<void> saveModel(String newModel) async {
    var text = '';
    final f = File(path);
    if (await f.exists()) text = await f.readAsString();
    if (RegExp(r'^provider\s*=', multiLine: true).hasMatch(text)) {
      text = text.replaceFirst(RegExp(r'^provider\s*=\s*"[^"]*"', multiLine: true),
          'provider = "${vendor.isEmpty ? 'openai-compatible' : vendor}:$newModel"');
    } else {
      text = 'provider = "${vendor.isEmpty ? 'openai-compatible' : vendor}:$newModel"\n' + text;
    }
    await f.create(recursive: true);
    await f.writeAsString(text);
    provider = '${vendor.isEmpty ? 'openai-compatible' : vendor}:$newModel';
  }

  /// La key existe en ~/.zshenv (sin revelar el valor).
  static Future<bool> keyPresent() async {
    final home = Platform.environment['HOME'] ?? '';
    final f = File('$home/.zshenv');
    if (!await f.exists()) return false;
    return (await f.readAsString()).contains('OPENAI_COMPATIBLE_API_KEY=');
  }
}
