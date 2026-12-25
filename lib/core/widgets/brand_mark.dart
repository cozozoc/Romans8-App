import 'package:material_ui/material_ui.dart';
import '../theme/app_theme.dart';

/// Minimalist open-book + ribbon emblem rendered cleanly via vector painter.
class BrandMark extends StatelessWidget {
  final double size;

  const BrandMark({super.key, this.size = 38});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [p.heroStart, p.heroEnd],
        ),
        borderRadius: BorderRadius.circular(size * 0.30),
        boxShadow: [
          BoxShadow(
            color: p.heroStart.withValues(alpha: 0.25),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: CustomPaint(
        painter: _OpenBookPainter(
          strokeColor: p.heroInk,
          ribbonColor: p.gold,
        ),
      ),
    );
  }
}

class _OpenBookPainter extends CustomPainter {
  final Color strokeColor;
  final Color ribbonColor;

  _OpenBookPainter({required this.strokeColor, required this.ribbonColor});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final cx = w * 0.5;

    final pagePaint = Paint()
      ..color = strokeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.062
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final left = Path()
      ..moveTo(cx, h * 0.33)
      ..quadraticBezierTo(w * 0.34, h * 0.26, w * 0.24, h * 0.31)
      ..lineTo(w * 0.24, h * 0.67)
      ..quadraticBezierTo(w * 0.34, h * 0.63, cx, h * 0.70);

    final right = Path()
      ..moveTo(cx, h * 0.33)
      ..quadraticBezierTo(w * 0.66, h * 0.26, w * 0.76, h * 0.31)
      ..lineTo(w * 0.76, h * 0.67)
      ..quadraticBezierTo(w * 0.66, h * 0.63, cx, h * 0.70);

    canvas.drawPath(left, pagePaint);
    canvas.drawPath(right, pagePaint);
    canvas.drawLine(
      Offset(cx, h * 0.33),
      Offset(cx, h * 0.70),
      pagePaint..strokeWidth = w * 0.052,
    );

    final ribbon = Path()
      ..moveTo(cx + w * 0.11, h * 0.29)
      ..lineTo(cx + w * 0.11, h * 0.50)
      ..lineTo(cx + w * 0.15, h * 0.46)
      ..lineTo(cx + w * 0.19, h * 0.50)
      ..lineTo(cx + w * 0.19, h * 0.29)
      ..close();

    canvas.drawPath(
      ribbon,
      Paint()
        ..color = ribbonColor
        ..style = PaintingStyle.fill,
    );
  }

  @override
  bool shouldRepaint(covariant _OpenBookPainter oldDelegate) =>
      oldDelegate.strokeColor != strokeColor ||
      oldDelegate.ribbonColor != ribbonColor;
}
