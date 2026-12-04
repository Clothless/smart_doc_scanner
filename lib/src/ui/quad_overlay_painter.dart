import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/document_type.dart';
import '../models/normalized_quad.dart';

/// Paints the live camera alignment guide frame and the smoothed detected
/// document quadrilateral.
class QuadOverlayPainter extends CustomPainter {
  /// Creates a [QuadOverlayPainter].
  const QuadOverlayPainter({
    required this.quad,
    required this.documentType,
    required this.steadyProgress,
    required this.accentColor,
  });

  /// Smoothed detected quadrilateral in `[0.0, 1.0]` preview space, or `null`.
  final NormalizedQuad? quad;

  /// Active document preset used to size the alignment guide cutout.
  final DocumentType documentType;

  /// Steady countdown progress (`0.0` to `1.0`).
  final double steadyProgress;

  /// Primary highlight color for the detected polygon.
  final Color accentColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final activeQuad = quad;
    if (activeQuad != null) {
      _paintDetectedQuad(canvas, size, activeQuad);
    } else {
      _paintPresetGuide(canvas, size);
    }
  }

  void _paintDetectedQuad(Canvas canvas, Size size, NormalizedQuad activeQuad) {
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
      Paint()..color = Colors.black.withOpacity(0.36),
    );

    // Translucent interior tint intensifying as auto-capture approaches 100%.
    final fillOpacity = 0.14 + 0.16 * steadyProgress;
    canvas.drawPath(
      quadPath,
      Paint()
        ..color = accentColor.withOpacity(fillOpacity)
        ..style = PaintingStyle.fill,
    );

    // Outer soft glow.
    canvas.drawPath(
      quadPath,
      Paint()
        ..color = accentColor.withOpacity(0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7.0
        ..strokeJoin = StrokeJoin.round
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4.0),
    );

    // Crisp polygon stroke.
    canvas.drawPath(
      quadPath,
      Paint()
        ..color = accentColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.0 + steadyProgress * 1.2
        ..strokeJoin = StrokeJoin.round,
    );

    // Corner target dots.
    final dotFill = Paint()..color = Colors.white;
    final dotBorder = Paint()
      ..color = accentColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;
    for (final p in pts) {
      canvas.drawCircle(p, 6.0, dotFill);
      canvas.drawCircle(p, 6.0, dotBorder);
    }
  }

  void _paintPresetGuide(Canvas canvas, Size size) {
    final ratio = documentType.targetAspectRatio ?? (210.0 / 297.0);
    var guideW = size.width * documentType.guideWidthFactor;
    var guideH = guideW / ratio;

    final maxH = size.height * 0.68;
    if (guideH > maxH) {
      guideH = maxH;
      guideW = guideH * ratio;
    }

    final guideRect = Rect.fromCenter(
      center: Offset(size.width * 0.5, size.height * 0.46),
      width: guideW,
      height: guideH,
    );

    final cornerRadius =
        (documentType == DocumentType.idCard || documentType == DocumentType.passport)
            ? 16.0
            : 10.0;
    final rrect = RRect.fromRectAndRadius(
      guideRect,
      Radius.circular(cornerRadius),
    );

    // Dim area outside the guide frame.
    final scrimPath = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRRect(rrect);
    canvas.drawPath(
      scrimPath,
      Paint()..color = Colors.black.withOpacity(0.42),
    );

    // Subtle hairline guide border.
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = Colors.white.withOpacity(0.28)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );

    // Corner L-brackets.
    final bracketLen = math.min(guideW, guideH) * 0.14;
    final bracketPaint = Paint()
      ..color = Colors.white.withOpacity(0.9)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.2
      ..strokeCap = StrokeCap.round;

    _drawCornerBracket(
      canvas,
      guideRect.topLeft,
      dx: bracketLen,
      dy: bracketLen,
      radius: cornerRadius,
      paint: bracketPaint,
    );
    _drawCornerBracket(
      canvas,
      guideRect.topRight,
      dx: -bracketLen,
      dy: bracketLen,
      radius: cornerRadius,
      paint: bracketPaint,
    );
    _drawCornerBracket(
      canvas,
      guideRect.bottomRight,
      dx: -bracketLen,
      dy: -bracketLen,
      radius: cornerRadius,
      paint: bracketPaint,
    );
    _drawCornerBracket(
      canvas,
      guideRect.bottomLeft,
      dx: bracketLen,
      dy: -bracketLen,
      radius: cornerRadius,
      paint: bracketPaint,
    );

    // Optional passport MRZ zone hint line at bottom 25% of passport guide.
    if (documentType == DocumentType.passport) {
      final mrzY = guideRect.bottom - guideRect.height * 0.24;
      final dashPaint = Paint()
        ..color = Colors.white.withOpacity(0.38)
        ..strokeWidth = 1.2;
      const dashW = 7.0;
      const gapW = 5.0;
      var x = guideRect.left + 12.0;
      while (x < guideRect.right - 12.0) {
        canvas.drawLine(
          Offset(x, mrzY),
          Offset(math.min(x + dashW, guideRect.right - 12.0), mrzY),
          dashPaint,
        );
        x += dashW + gapW;
      }
    }
  }

  void _drawCornerBracket(
    Canvas canvas,
    Offset corner, {
    required double dx,
    required double dy,
    required double radius,
    required Paint paint,
  }) {
    final sx = dx.sign;
    final sy = dy.sign;
    final r = math.min(radius, math.min(dx.abs(), dy.abs()) * 0.5);
    final path = Path()
      ..moveTo(corner.dx + dx, corner.dy)
      ..lineTo(corner.dx + sx * r, corner.dy)
      ..quadraticBezierTo(
        corner.dx,
        corner.dy,
        corner.dx,
        corner.dy + sy * r,
      )
      ..lineTo(corner.dx, corner.dy + dy);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant QuadOverlayPainter oldDelegate) {
    return oldDelegate.quad != quad ||
        oldDelegate.documentType != documentType ||
        oldDelegate.steadyProgress != steadyProgress ||
        oldDelegate.accentColor != accentColor;
  }
}
