import 'package:flutter/material.dart';

import '../theme.dart';

/// Pickup seen from above, with a pressure beside each tire. Front is at the top.
class TruckDiagram extends StatelessWidget {
  const TruckDiagram({super.key, required this.psi, this.lowTire, this.motorAlert = false});
  final List<double> psi;

  /// Index of the leaking tire: front left, front right, rear left, rear right.
  final int? lowTire;
  final bool motorAlert;

  static const _names = ['Front left', 'Front right', 'Rear left', 'Rear right'];

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget label(int i) => Text.rich(
      TextSpan(
        text: psi[i].toStringAsFixed(0),
        style: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w600,
          fontFeatures: tabular,
          color: i == lowTire ? p.warning : p.ink,
        ),
        children: [TextSpan(text: ' psi', style: TextStyle(fontSize: 13, color: p.inkSoft))],
      ),
    );
    Widget side(int front, int rear) => Column(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Padding(padding: const EdgeInsets.only(top: 26), child: label(front)),
        Padding(padding: const EdgeInsets.only(bottom: 26), child: label(rear)),
      ],
    );
    return Semantics(
      label: [for (var i = 0; i < 4; i++) '${_names[i]} tire ${psi[i].round()} psi'].join(', '),
      child: ExcludeSemantics(
        child: SizedBox(
          height: 220,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              side(0, 2),
              const SizedBox(width: 12),
              CustomPaint(
                size: const Size(104, 214),
                painter: _TruckPainter(p, lowTire, motorAlert),
              ),
              const SizedBox(width: 12),
              side(1, 3),
            ],
          ),
        ),
      ),
    );
  }
}

class _TruckPainter extends CustomPainter {
  _TruckPainter(this.p, this.lowTire, this.motorAlert);
  final Palette p;
  final int? lowTire;
  final bool motorAlert;

  @override
  void paint(Canvas canvas, Size s) {
    RRect box(double l, double t, double r, double b, double radius) =>
        RRect.fromLTRBR(l, t, r, b, Radius.circular(radius));
    final outline =
        Paint()
          ..color = p.inkSoft
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5;
    final w = s.width, h = s.height;
    for (var i = 0; i < 4; i++) {
      final left = i.isEven, front = i < 2;
      final x = left ? 1.0 : w - 13, y = front ? 26.0 : h - 58;
      canvas.drawRRect(
        box(x, y, x + 12, y + 34, 4),
        Paint()..color = i == lowTire ? p.warning : p.inkSoft,
      );
    }
    final body = box(9, 2, w - 9, h - 2, 18);
    canvas
      ..drawRRect(body, Paint()..color = p.page)
      ..drawRRect(body, outline);
    // Windshield, cab roof and rear window
    final glass = Paint()..color = p.line;
    canvas.drawPath(
      Path()
        ..moveTo(19, 72)
        ..quadraticBezierTo(w / 2, 58, w - 19, 72)
        ..lineTo(w - 25, 88)
        ..lineTo(25, 88)
        ..close(),
      glass,
    );
    canvas
      ..drawRRect(box(27, 124, w - 27, 131, 2), glass)
      // Cargo bed
      ..drawRRect(box(19, 140, w - 19, h - 11, 5), outline);
    if (motorAlert) {
      canvas.drawRRect(box(30, 16, w - 30, 48, 8), Paint()..color = p.critical);
    }
  }

  @override
  bool shouldRepaint(_TruckPainter old) =>
      old.lowTire != lowTire || old.motorAlert != motorAlert || old.p != p;
}
