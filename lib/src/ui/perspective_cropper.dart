import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../models/normalized_quad.dart';

/// Interactive 4-point perspective crop widget with non-convexity protection
/// and a real-time corner magnifier loupe.
class PerspectiveCropper extends StatefulWidget {
  /// Creates a [PerspectiveCropper].
  const PerspectiveCropper({
    super.key,
    required this.imageBytes,
    required this.imageSize,
    required this.quad,
    required this.onQuadChanged,
    this.accentColor = const Color(0xFF10B981),
  });

  /// Encoded upright JPEG/PNG bytes displayed beneath the crop handles.
  final Uint8List imageBytes;

  /// Pixel dimensions of [imageBytes].
  final Size imageSize;

  /// Current normalized 4-corner crop quad.
  final NormalizedQuad quad;

  /// Callback invoked whenever the user drags a corner or edge handle.
  final ValueChanged<NormalizedQuad> onQuadChanged;

  /// Highlight color for crop lines, handles, and magnifier crosshairs.
  final Color accentColor;

  @override
  State<PerspectiveCropper> createState() => _PerspectiveCropperState();
}

class _PerspectiveCropperState extends State<PerspectiveCropper> {
  ui.Image? _decodedUiImage;
  int? _activeCornerIndex;
  Offset? _loupeNormalizedFocus;

  @override
  void initState() {
    super.initState();
    _decodeImageForLoupe();
  }

  @override
  void didUpdateWidget(covariant PerspectiveCropper oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.imageBytes, widget.imageBytes)) {
      _decodeImageForLoupe();
    }
  }

  @override
  void dispose() {
    _decodedUiImage?.dispose();
    super.dispose();
  }

  Future<void> _decodeImageForLoupe() async {
    try {
      const maxDisplayDim = 1600;
      int? targetWidth;
      int? targetHeight;
      final w = widget.imageSize.width;
      final h = widget.imageSize.height;
      if (w > maxDisplayDim || h > maxDisplayDim) {
        if (w >= h) {
          targetWidth = maxDisplayDim;
        } else {
          targetHeight = maxDisplayDim;
        }
      }

      final codec = await ui.instantiateImageCodec(
        widget.imageBytes,
        targetWidth: targetWidth,
        targetHeight: targetHeight,
      );
      final frame = await codec.getNextFrame();
      codec.dispose();
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      setState(() {
        _decodedUiImage?.dispose();
        _decodedUiImage = frame.image;
      });
    } catch (_) {
      // Magnifier loupe degrades gracefully if UI codec fails.
    }
  }

  Rect _computeImageDisplayRect(Size layoutSize) {
    if (layoutSize.isEmpty || widget.imageSize.isEmpty) {
      return Offset.zero & layoutSize;
    }
    final fitted = applyBoxFit(BoxFit.contain, widget.imageSize, layoutSize);
    final renderSize = fitted.destination;
    final dx = (layoutSize.width - renderSize.width) * 0.5;
    final dy = (layoutSize.height - renderSize.height) * 0.5;
    return Rect.fromLTWH(dx, dy, renderSize.width, renderSize.height);
  }

  void _handlePanStart(DragStartDetails details, Rect displayRect) {
    final local = details.localPosition;
    final corners = widget.quad.corners;

    var closestIdx = -1;
    var minDistance = 44.0; // Generous 44px touch radius.
    for (var i = 0; i < 4; i++) {
      final screenPt = Offset(
        displayRect.left + corners[i].dx * displayRect.width,
        displayRect.top + corners[i].dy * displayRect.height,
      );
      final d = (screenPt - local).distance;
      if (d < minDistance) {
        minDistance = d;
        closestIdx = i;
      }
    }

    if (closestIdx != -1) {
      setState(() {
        _activeCornerIndex = closestIdx;
        _loupeNormalizedFocus = corners[closestIdx];
      });
    }
  }

  void _handlePanUpdate(DragUpdateDetails details, Rect displayRect) {
    final idx = _activeCornerIndex;
    if (idx == null || displayRect.width <= 1 || displayRect.height <= 1) {
      return;
    }

    final current = widget.quad.corners[idx];
    final nextNorm = Offset(
      (current.dx + details.delta.dx / displayRect.width).clamp(0.0, 1.0),
      (current.dy + details.delta.dy / displayRect.height).clamp(0.0, 1.0),
    );

    final candidate = widget.quad.copyWithCorner(idx, nextNorm);
    if (candidate.isStructurallyValid(
      minArea: 0.01,
      minAngleDeg: 20.0,
      maxAngleDeg: 168.0,
    )) {
      setState(() {
        _loupeNormalizedFocus = nextNorm;
      });
      widget.onQuadChanged(candidate);
    }
  }

  void _handlePanEnd() {
    if (_activeCornerIndex != null) {
      setState(() {
        _activeCornerIndex = null;
        _loupeNormalizedFocus = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final layoutSize = Size(constraints.maxWidth, constraints.maxHeight);
        final displayRect = _computeImageDisplayRect(layoutSize);
        final focus = _loupeNormalizedFocus;

        // Place loupe in top-right when finger is near top-left so it never occludes.
        final placeLoupeRight =
            focus != null && focus.dx < 0.42 && focus.dy < 0.38;

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (d) => _handlePanStart(d, displayRect),
          onPanUpdate: (d) => _handlePanUpdate(d, displayRect),
          onPanEnd: (_) => _handlePanEnd(),
          onPanCancel: _handlePanEnd,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              Positioned.fromRect(
                rect: displayRect,
                child: _decodedUiImage != null
                    ? RawImage(
                        image: _decodedUiImage,
                        fit: BoxFit.fill,
                      )
                    : Image.memory(
                        widget.imageBytes,
                        fit: BoxFit.fill,
                        gaplessPlayback: true,
                      ),
              ),
              CustomPaint(
                painter: _CropPolygonPainter(
                  displayRect: displayRect,
                  quad: widget.quad,
                  activeCornerIndex: _activeCornerIndex,
                  accentColor: widget.accentColor,
                ),
              ),
              if (focus != null && _decodedUiImage != null)
                Positioned(
                  top: 12,
                  left: placeLoupeRight ? null : 12,
                  right: placeLoupeRight ? 12 : null,
                  child: _MagnifierLoupe(
                    image: _decodedUiImage!,
                    normalizedFocus: focus,
                    accentColor: widget.accentColor,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _CropPolygonPainter extends CustomPainter {
  const _CropPolygonPainter({
    required this.displayRect,
    required this.quad,
    required this.activeCornerIndex,
    required this.accentColor,
  });

  final Rect displayRect;
  final NormalizedQuad quad;
  final int? activeCornerIndex;
  final Color accentColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (displayRect.isEmpty) return;

    final pts = quad.corners
        .map(
          (p) => Offset(
            displayRect.left + p.dx * displayRect.width,
            displayRect.top + p.dy * displayRect.height,
          ),
        )
        .toList(growable: false);

    final quadPath = Path()
      ..moveTo(pts[0].dx, pts[0].dy)
      ..lineTo(pts[1].dx, pts[1].dy)
      ..lineTo(pts[2].dx, pts[2].dy)
      ..lineTo(pts[3].dx, pts[3].dy)
      ..close();

    // Dim outside crop polygon.
    final outside = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(displayRect)
      ..addPath(quadPath, Offset.zero);
    canvas.drawPath(
      outside,
      Paint()..color = Colors.black.withAlpha(138),
    );

    // Subtle rule-of-thirds grid lines inside quad.
    final gridPaint = Paint()
      ..color = Colors.white.withAlpha(56)
      ..strokeWidth = 1.0;
    for (var step = 1; step <= 2; step++) {
      final t = step / 3.0;
      final topPt = Offset.lerp(pts[0], pts[1], t)!;
      final botPt = Offset.lerp(pts[3], pts[2], t)!;
      final leftPt = Offset.lerp(pts[0], pts[3], t)!;
      final rightPt = Offset.lerp(pts[1], pts[2], t)!;
      canvas.drawLine(topPt, botPt, gridPaint);
      canvas.drawLine(leftPt, rightPt, gridPaint);
    }

    // Polygon border.
    canvas.drawPath(
      quadPath,
      Paint()
        ..color = accentColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6
        ..strokeJoin = StrokeJoin.round,
    );

    // Corner handles.
    for (var i = 0; i < 4; i++) {
      final isSelected = activeCornerIndex == i;
      final radius = isSelected ? 13.0 : 10.5;
      canvas.drawCircle(
        pts[i],
        radius + 3.0,
        Paint()..color = accentColor.withAlpha(isSelected ? 89 : 46),
      );
      canvas.drawCircle(
        pts[i],
        radius,
        Paint()..color = Colors.white,
      );
      canvas.drawCircle(
        pts[i],
        radius,
        Paint()
          ..color = accentColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.0,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _CropPolygonPainter oldDelegate) {
    return oldDelegate.displayRect != displayRect ||
        oldDelegate.quad != quad ||
        oldDelegate.activeCornerIndex != activeCornerIndex ||
        oldDelegate.accentColor != accentColor;
  }
}

class _MagnifierLoupe extends StatelessWidget {
  const _MagnifierLoupe({
    required this.image,
    required this.normalizedFocus,
    required this.accentColor,
  });

  final ui.Image image;
  final Offset normalizedFocus;
  final Color accentColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 118,
      height: 118,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withAlpha(140),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: CustomPaint(
        painter: _LoupePainter(
          image: image,
          normalizedFocus: normalizedFocus,
          accentColor: accentColor,
        ),
      ),
    );
  }
}

class _LoupePainter extends CustomPainter {
  const _LoupePainter({
    required this.image,
    required this.normalizedFocus,
    required this.accentColor,
  });

  final ui.Image image;
  final Offset normalizedFocus;
  final Color accentColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width * 0.5, size.height * 0.5);
    final radius = size.width * 0.5;

    canvas.save();
    canvas.clipPath(
      Path()..addOval(Rect.fromCircle(center: center, radius: radius)),
    );

    canvas.drawColor(Colors.black, BlendMode.src);

    final imgW = image.width.toDouble();
    final imgH = image.height.toDouble();
    final fx = normalizedFocus.dx * imgW;
    final fy = normalizedFocus.dy * imgH;

    // Show a zoomed ~96x96 source patch inside the 118x118 circular loupe.
    final patchHalf = (imgW < imgH ? imgW : imgH) * 0.065;
    final srcRect = Rect.fromLTRB(
      fx - patchHalf,
      fy - patchHalf,
      fx + patchHalf,
      fy + patchHalf,
    );
    final dstRect = Offset.zero & size;

    canvas.drawImageRect(
      image,
      srcRect,
      dstRect,
      Paint()..filterQuality = FilterQuality.medium,
    );

    // Precision crosshair.
    final crossPaint = Paint()
      ..color = accentColor
      ..strokeWidth = 1.6;
    canvas.drawLine(
      Offset(center.dx - 16, center.dy),
      Offset(center.dx + 16, center.dy),
      crossPaint,
    );
    canvas.drawLine(
      Offset(center.dx, center.dy - 16),
      Offset(center.dx, center.dy + 16),
      crossPaint,
    );
    canvas.restore();

    // Outer metallic/accent ring.
    canvas.drawCircle(
      center,
      radius - 1.5,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.0,
    );
    canvas.drawCircle(
      center,
      radius - 3.5,
      Paint()
        ..color = accentColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(covariant _LoupePainter oldDelegate) {
    return oldDelegate.image != image ||
        oldDelegate.normalizedFocus != normalizedFocus ||
        oldDelegate.accentColor != accentColor;
  }
}
