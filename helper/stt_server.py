#!/usr/bin/env python3
"""Servidor de STT local: whisper (GPU si hay CUDA) con el modelo caliente.

Protocolo: una línea por petición con la ruta de un WAV (16-bit PCM mono);
responde una línea con el texto transcrito. Carga el modelo UNA vez.

Opcional: env WHISPER_MODEL para elegir modelo (default large-v3-turbo).
"""
import os
import sys

import whisper

MODEL = os.environ.get("WHISPER_MODEL", "large-v3-turbo")
LANG = os.environ.get("WHISPER_LANG", "es")

print(f"loading {MODEL}…", flush=True)
try:
    import torch
    device = "cuda" if torch.cuda.is_available() else "cpu"
except Exception:
    device = "cpu"
model = whisper.load_model(MODEL, device=device)
# fp16 produce NaN en esta GPU: siempre fp32 (CUDA incluida).
print(f"ready device={device}", flush=True)

for line in sys.stdin:
    path = line.strip()
    if not path:
        continue
    if path == "__ping__":
        print("__pong__", flush=True)
        continue
    try:
        result = model.transcribe(
            path, language=LANG, fp16=False,
            condition_on_previous_text=False)
        text = (result.get("text") or "").strip()
        print(text, flush=True)
    except Exception as e:
        print(f"[stt-error: {str(e)[:80]}]", flush=True)
