import 'package:flutter/material.dart';

import '../models/normalized_quad.dart';

/// Paints the smoothed detected document quadrilateral only when a document is
/// actively detected, keeping the camera view clear otherwise.
class QuadOverlayPainter extends CustomPainter {
  /// Creates a [QuadOverlayPainter].
  const QuadOverlayPainter({
    required this.quad,
    required this.steadyProgress,
    required this.frameColor,
    this.showCornerDots = true,
  });

  /// Smoothed detected quadrilateral in `[0.0, 1.0]` preview space, or `null`.
  final NormalizedQuad? quad;

  /// Steady countdown progress (`0.0` to `1.0`).
  final double steadyProgress;

  /// Highlight color for the detected document polygon.
  final Color frameColor;

  /// Whether to paint target dots at the four detected corners.
  final bool showCornerDots;

  @override
  void paint(Canvas canvas, Size size) {
    final activeQuad = quad;
    if (size.isEmpty || activeQuad == null) return;

    final pts = activeQuad.scaleToSize(size);
    final quadPath = Path()
      ..moveTo(pts[0].dx, pts[0].dy)
      ..lineTo(pts[1].dx, pts[1].dy)
      ..lineTo(pts[2].dx, pts[2].dy)
      ..lineTo(pts[3].dx, pts[3].dy)
      ..close();

    // Darken outside the detected document for clear visual lock.
    final outerScrim = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addPath(quadPath, Offset.zero);
    canvas.drawPath(
      outerScrim,
      Paint()..color = Colors.black.withAlpha(92),
    );

    // Translucent interior tint intensifying as auto-capture approaches 100%.
    final fillOpacity = 0.14 + 0.16 * steadyProgress;
    canvas.drawPath(
      quadPath,
      Paint()
        ..color = frameColor.withAlpha((fillOpacity * 255).round())
        ..style = PaintingStyle.fill,
    );

    // Outer soft glow.
    canvas.drawPath(
      quadPath,
      Paint()
        ..color = frameColor.withAlpha(115)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7.0
        ..strokeJoin = StrokeJoin.round
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4.0),
    );

    // Crisp polygon stroke.
    canvas.drawPath(
      quadPath,
      Paint()
        ..color = frameColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.0 + steadyProgress * 1.2
        ..strokeJoin = StrokeJoin.round,
    );

    if (showCornerDots) {
      final dotFill = Paint()..color = Colors.white;
      final dotBorder = Paint()
        ..color = frameColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5;
      for (final p in pts) {
        canvas.drawCircle(p, 6.0, dotFill);
        canvas.drawCircle(p, 6.0, dotBorder);
      }
    }
  }

  @override
  bool shouldRepaint(covariant QuadOverlayPainter oldDelegate) {
    return oldDelegate.quad != quad ||
        oldDelegate.steadyProgress != steadyProgress ||
        oldDelegate.frameColor != frameColor ||
        oldDelegate.showCornerDots != showCornerDots;
  }
}
