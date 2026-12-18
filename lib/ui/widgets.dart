/// Widgets réplica de Components.swift (Freefall Mac).

import 'package:flutter/material.dart';

import 'theme.dart';

/// La gota como marca (DropShape + gradiente canopy).
class DropMark extends StatelessWidget {
  final double size;
  const DropMark({super.key, this.size = 16});

  @override
  Widget build(BuildContext context) {
    return CustomPaint(size: Size.square(size), painter: _DropPainter());
  }
}

class _DropPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final path = Path()
      ..moveTo(s * 0.5, 0)
      ..quadraticBezierTo(s * 0.94, s * 0.52, s * 0.94, s * 0.62)
      ..arcToPoint(Offset(s * 0.06, s * 0.62),
          radius: Radius.circular(s * 0.44), clockwise: false)
      ..quadraticBezierTo(s * 0.06, s * 0.52, s * 0.5, 0)
      ..close();
    canvas.drawPath(
        path,
        Paint()
          ..shader = const LinearGradient(
                  begin: Alignment.topCenter, end: Alignment.bottomCenter,
                  colors: [P.canopyHi, P.canopy])
              .createShader(Offset.zero & size));
    canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = Colors.white.withValues(alpha: 0.9));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Glifo de estado 16px (StepGlyph).
class StepGlyph extends StatelessWidget {
  final StepStatus status;
  final bool pulse;
  const StepGlyph({super.key, required this.status, this.pulse = false});

  @override
  Widget build(BuildContext context) {
    switch (status) {
      case StepStatus.done:
        return Container(
          width: 16,
          height: 16,
          decoration:
              const BoxDecoration(color: P.canopySoft, shape: BoxShape.circle),
          child: const Icon(Icons.check, size: 9, color: P.canopy),
        );
      case StepStatus.active:
        return Container(
          width: 16,
          height: 16,
          decoration:
              const BoxDecoration(color: P.canopySoft, shape: BoxShape.circle),
          child: Center(
            child: Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: P.canopy,
                shape: BoxShape.circle,
                gradient: null,
              ),
            ),
          ),
        );
      case StepStatus.waiting:
        return Padding(
          padding: const EdgeInsets.all(2),
          child: Container(
            decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: P.hold, width: 2)),
          ),
        );
      case StepStatus.todo:
        return Padding(
          padding: const EdgeInsets.all(1.5),
          child: Container(
            decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: P.ink3, width: 1)),
          ),
        );
      case StepStatus.failed:
        return Container(
          width: 16,
          height: 16,
          decoration: BoxDecoration(
              color: P.cutaway.withValues(alpha: 0.14),
              shape: BoxShape.circle),
          child: const Icon(Icons.close, size: 8, color: P.cutaway),
        );
    }
  }
}

class SectionHeader extends StatelessWidget {
  final String text;
  final Widget? trailing;
  const SectionHeader({super.key, required this.text, this.trailing});

  @override
  Widget build(BuildContext context) => Row(children: [
        Text(text,
            style: const TextStyle(
                fontSize: 11, fontWeight: FontWeight.w500, color: P.ink3)),
        const Spacer(),
        if (trailing != null) trailing!,
      ]);
}

/// Dry-run | Background | Drive | Guide: segmento blanco sobre pista hundida.
class ModeSegments extends StatelessWidget {
  final String mode;
  final void Function(String) onChanged;
  const ModeSegments({super.key, required this.mode, required this.onChanged});

  static const modes = ['dry-run', 'background', 'drive', 'guide'];
  static const titles = ['Dry-run', 'Background', 'Drive', 'Guide'];

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
          color: P.surfaceSunken, borderRadius: BorderRadius.circular(9)),
      child: Row(
        children: [
          for (var i = 0; i < modes.length; i++)
            Expanded(
              child: GestureDetector(
                onTap: () => onChanged(modes[i]),
                child: Container(
                  height: 24,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: mode == modes[i] ? P.surface : null,
                    borderRadius: BorderRadius.circular(FFRadius.segment),
                    boxShadow: mode == modes[i]
                        ? [
                            BoxShadow(
                                color: Colors.black.withValues(alpha: 0.08),
                                blurRadius: 1.5,
                                offset: const Offset(0, 1))
                          ]
                        : null,
                  ),
                  child: Text(
                    titles[i],
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: mode == modes[i]
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: P.ink),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Botón primario (gradiente canopy).
class PrimaryButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  const PrimaryButton({super.key, required this.label, this.onPressed});

  @override
  Widget build(BuildContext context) {
    return _Btn(
      onPressed: onPressed,
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(FFRadius.button),
        gradient: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [P.canopyHi, P.canopy]),
        boxShadow: [
          BoxShadow(
              color: P.canopy.withValues(alpha: 0.35),
              blurRadius: 4,
              offset: const Offset(0, 2))
        ],
      ),
      child: Text(label,
          style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: Colors.white)),
    );
  }
}

/// Botón secundario (surface + hairline).
class SecondaryButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  const SecondaryButton({super.key, required this.label, this.onPressed});

  @override
  Widget build(BuildContext context) {
    return _Btn(
      onPressed: onPressed,
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: P.surface,
        borderRadius: BorderRadius.circular(FFRadius.button),
        border: Border.all(color: P.hairlineStrong, width: 0.5),
      ),
      child: Text(label,
          style: const TextStyle(
              fontSize: 12.5, fontWeight: FontWeight.w500, color: P.ink)),
    );
  }
}

class LinkButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final Color color;
  const LinkButton(
      {super.key, required this.label, this.onPressed, this.color = P.ink2});

  @override
  Widget build(BuildContext context) => TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          foregroundColor: color),
      child: Text(label, style: const TextStyle(fontSize: 12)));
}

class _Btn extends StatelessWidget {
  final Widget child;
  final VoidCallback? onPressed;
  final double height;
  final EdgeInsets padding;
  final BoxDecoration decoration;
  const _Btn(
      {required this.child,
      this.onPressed,
      required this.height,
      required this.padding,
      required this.decoration});

  @override
  Widget build(BuildContext context) => GestureDetector(
      onTap: onPressed,
      child: Container(
          height: height,
          padding: padding,
          alignment: Alignment.center,
          decoration: decoration,
          child: child));
}

class FFDivider extends StatelessWidget {
  const FFDivider({super.key});
  @override
  Widget build(BuildContext context) =>
      Container(height: 0.5, color: P.hairline);
}
