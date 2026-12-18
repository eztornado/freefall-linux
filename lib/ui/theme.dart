/// Theme de Freefall — réplica exacta de app/Sources/FreefallClient/UI/Theme.swift
/// (valores dark de la paleta dinámica de macOS).

import 'package:flutter/material.dart';

class P {
  // canopy = naranja marca
  static const canopy = Color(0xFFFF7246);
  static const canopyHi = Color(0xFFFF9C73);
  static const canopyDeep = Color(0xFFF0582B);
  static const canopySoft = Color(0x29FF7246); // alpha 0.16

  static const sky = Color(0xFF7EAFFF);
  static const hold = Color(0xFFFFBB2E); // ámbar: esperando
  static const cutaway = Color(0xFFFF5577); // rojo: fallo
  static const landed = Color(0xFF38C98B); // verde: listo

  static const ink = Color(0xFFF3F4F7);
  static const ink2 = Color(0xFFA4A9B5);
  static const ink3 = Color(0xFF6D7380);

  static final hairline = Colors.white.withValues(alpha: 0.09);
  static final hairlineStrong = Colors.white.withValues(alpha: 0.16);

  static const surface = Color(0xFF1D1F26);
  static const surfaceSunken = Color(0xFF15171C);
  static const stratos = Color(0xFF0E1222);
}

class T {
  static const title = TextStyle(fontSize: 15, fontWeight: FontWeight.w600);
  static const headline =
      TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: P.ink);
  static const body = TextStyle(fontSize: 13, color: P.ink);
  static const label =
      TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: P.ink);
  static const callout = TextStyle(fontSize: 12, color: P.ink2);
  static const caption =
      TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: P.ink2);
  static const mono = TextStyle(
      fontSize: 11,
      fontFamily: 'monospace',
      color: P.ink2,
      fontFeatures: [FontFeature.tabularFigures()]);
  static const monoInk3 = TextStyle(
      fontSize: 11,
      fontFamily: 'monospace',
      color: P.ink3,
      fontFeatures: [FontFeature.tabularFigures()]);
}

class FFRadius {
  static const card = 10.0, field = 8.0, button = 7.0, segment = 7.0;
}

/// Estado de un paso (igual que Step.Status en Swift).
enum StepStatus { todo, active, waiting, done, failed }
