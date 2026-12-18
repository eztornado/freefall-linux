# Freefall para Linux (Flutter)

GUI nativa de Freefall para GNOME/Linux — réplica funcional de la app de macOS,
orquestando el AppImage oficial.

## Arquitectura

```
┌────────────────────── Flutter (freefall_app) ──────────────────────┐
│                                                                    │
│  BrainEngine (lib/src/engine.dart)                                 │
│   ├─ brain   : freefall brain --only-named-hosted  (persistente)   │
│   ├─ proxy   : TeeProxy WS :8766  ← tee de eventos + intercepta    │
│   │            confirm.request y lo responde con diálogo real      │
│   ├─ cliente : freefall client --brain ws://…:8766 (por tarea)     │
│   │            (captura portal/PipeWire + ejecución de comandos)   │
│   └─ control : socket unix ~/.freefall/control-8765.sock           │
│                observe → JPEG en vivo · tasks · stop · set_mode    │
└────────────────────────────────────────────────────────────────────┘
```

Por qué así: en Wayland solo el cliente Rust captura bien pantalla (portal
ScreenCast + PipeWire); el backend mss del brain da negro. El proxy tee da a
la GUI la misma vista en vivo de eventos que la app Mac (say, commands,
task.updated, confirm.request…), y el canal de control añade el preview de
pantalla (observe) y stop/set_mode.

## Desarrollo

```sh
export PATH="$HOME/flutter/bin:$PATH"
dart run tool/smoke.dart       # parser CLI + runner (tarea real mínima)
dart run tool/smoke_engine.dart  # motor completo en vivo: brain+proxy+control
flutter build linux --release
cp -r build/linux/x64/release/bundle/* ~/.local/share/Freefall/
```

Instalado: `~/.local/share/Freefall/` · entrada de menú: "Freefall".

## Limitaciones conocidas

- **Voz (push-to-talk)**: sin implementar. El protocolo lo soporta
  (input.audio.end + stt parakeet local); falta captura de micro en Dart
  (ayudante parec/pw-cat + envío por el proxy). Siguiente paso natural.
- **Drive mode**: el cliente Linux headless no lo permite (necesita el flujo
  de consentimiento del portal RemoteDesktop que solo tiene la app Mac).
  Modos disponibles: dry-run, background (elementos atspi) y guide.
- **Confirmaciones**: interceptadas por el proxy y respondidas desde el
  diálogo de la GUI (el cliente headless las negaría).

## Config

- `~/.config/freefall/config.toml` — provider `openai-compatible:glm-5.3-flash`,
  base URL `https://api.z.ai/api/coding/paas/v4`, `max_tokens 3000`.
- `~/.zshenv` — `OPENAI_COMPATIBLE_API_KEY` (plan coding de Z.ai).
