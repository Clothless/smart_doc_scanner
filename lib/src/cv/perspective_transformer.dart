import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import '../models/document_type.dart';
import '../models/normalized_quad.dart';

/// Uncompressed 8-bit `RGBA8888` image buffer (`width * height * 4` bytes).
class RgbaBuffer {
  /// Creates an [RgbaBuffer].
  const RgbaBuffer({
    required this.bytes,
    required this.width,
    required this.height,
  });

  /// Packed `R, G, B, A` pixel bytes (`width * height * 4`).
  final Uint8List bytes;

  /// Image width in pixels.
  final int width;

  /// Image height in pixels.
  final int height;
}

/// Exact 8-DOF projective homography warp with bilinear pixel interpolation.
class PerspectiveTransformer {
  const PerspectiveTransformer._();

  /// Warps the quadrilateral [quad] from [source] into a rectified rectangular
  /// [RgbaBuffer], optionally snapping to [documentType] ISO aspect ratios and
  /// applying [rotationQuarterTurns] clockwise $90^\circ$ turns.
  static RgbaBuffer warp(
    RgbaBuffer source, {
    required NormalizedQuad quad,
    DocumentType documentType = DocumentType.auto,
    int maxOutputDimension = 2400,
    int rotationQuarterTurns = 0,
  }) {
    final srcW = source.width;
    final srcH = source.height;
    final pts =
        quad.clamp().scaleToSize(Size(srcW.toDouble(), srcH.toDouble()));

    final p0 = pts[0]; // topLeft
    final p1 = pts[1]; // topRight
    final p2 = pts[2]; // bottomRight
    final p3 = pts[3]; // bottomLeft

    // Estimate physical width & height from opposite edge lengths.
    final topW = (p1 - p0).distance;
    final bottomW = (p2 - p3).distance;
    final leftH = (p3 - p0).distance;
    final rightH = (p2 - p1).distance;

    final naturalW = math.max(topW, bottomW);
    var naturalH = math.max(leftH, rightH);

    // Optional ISO aspect-ratio snapping (e.g., ID-1 card or Passport ID-3).
    if (documentType.snapOutputAspectRatio &&
        documentType.targetAspectRatio != null &&
        naturalH > 1.0) {
      final target = documentType.targetAspectRatio!;
      final currentRatio = naturalW / naturalH;
      // Respect whether the card/passport was scanned landscape or portrait.
      final effectiveTarget =
          (currentRatio >= 1.0) == (target >= 1.0) ? target : (1.0 / target);
      final relativeDiff =
          (currentRatio - effectiveTarget).abs() / effectiveTarget;
      // Snap when reasonably close (within 35%) so manual crops aren't distorted.
      if (relativeDiff <= 0.35) {
        naturalH = naturalW / effectiveTarget;
      }
    }

    final maxSide = math.max(naturalW, naturalH);
    final downscale =
        maxSide > maxOutputDimension ? maxOutputDimension / maxSide : 1.0;

    final dstW = math.max(16, (naturalW * downscale).round());
    final dstH = math.max(16, (naturalH * downscale).round());

    // Heckbert closed-form projective mapping from unit square [0,1]^2 -> quad.
    final x0 = p0.dx, y0 = p0.dy;
    final x1 = p1.dx, y1 = p1.dy;
    final x2 = p2.dx, y2 = p2.dy;
    final x3 = p3.dx, y3 = p3.dy;

    final dx1 = x1 - x2;
    final dy1 = y1 - y2;
    final dx2 = x3 - x2;
    final dy2 = y3 - y2;
    final sx = x0 - x1 + x2 - x3;
    final sy = y0 - y1 + y2 - y3;

    final det = dx1 * dy2 - dx2 * dy1;
    double g = 0.0;
    double h = 0.0;
    if (det.abs() > 1e-9) {
      g = (sx * dy2 - dx2 * sy) / det;
      h = (dx1 * sy - sx * dy1) / det;
    }

    final a = x1 - x0 + g * x1;
    final b = x3 - x0 + h * x3;
    final c = x0;
    final d = y1 - y0 + g * y1;
    final e = y3 - y0 + h * y3;
    final f = y0;

    final out = Uint8List(dstW * dstH * 4);
    final srcBytes = source.bytes;
    final invW = dstW > 1 ? 1.0 / (dstW - 1) : 0.0;
    final invH = dstH > 1 ? 1.0 / (dstH - 1) : 0.0;
    final maxSrcX = srcW - 1.001;
    final maxSrcY = srcH - 1.001;

    var outIdx = 0;
    for (var dy = 0; dy < dstH; dy++) {
      final v = dy * invH;
      final bvPlusC = b * v + c;
      final evPlusF = e * v + f;
      final hvPlus1 = h * v + 1.0;

      for (var dx = 0; dx < dstW; dx++) {
        final u = dx * invW;
        final denom = g * u + hvPlus1;
        final invDenom = denom.abs() > 1e-9 ? 1.0 / denom : 1.0;

        final srcX = ((a * u + bvPlusC) * invDenom).clamp(0.0, maxSrcX);
        final srcY = ((d * u + evPlusF) * invDenom).clamp(0.0, maxSrcY);

        // Bilinear interpolation across the 2x2 source pixel neighborhood.
        final ix = srcX.floor();
        final iy = srcY.floor();
        final fx = srcX - ix;
        final fy = srcY - iy;
        final oneMinusFx = 1.0 - fx;
        final oneMinusFy = 1.0 - fy;

        final w00 = oneMinusFx * oneMinusFy;
        final w10 = fx * oneMinusFy;
        final w01 = oneMinusFx * fy;
        final w11 = fx * fy;

        final row0 = iy * srcW * 4;
        final row1 = (iy + 1) * srcW * 4;
        final i00 = row0 + ix * 4;
        final i10 = i00 + 4;
        final i01 = row1 + ix * 4;
        final i11 = i01 + 4;

        out[outIdx] = (srcBytes[i00] * w00 +
                srcBytes[i10] * w10 +
                srcBytes[i01] * w01 +
                srcBytes[i11] * w11)
            .round()
            .clamp(0, 255);
        out[outIdx + 1] = (srcBytes[i00 + 1] * w00 +
                srcBytes[i10 + 1] * w10 +
                srcBytes[i01 + 1] * w01 +
                srcBytes[i11 + 1] * w11)
            .round()
            .clamp(0, 255);
        out[outIdx + 2] = (srcBytes[i00 + 2] * w00 +
                srcBytes[i10 + 2] * w10 +
                srcBytes[i01 + 2] * w01 +
                srcBytes[i11 + 2] * w11)
            .round()
            .clamp(0, 255);
        out[outIdx + 3] = 255;
        outIdx += 4;
      }
    }

    final warped = RgbaBuffer(bytes: out, width: dstW, height: dstH);
    final turns = ((rotationQuarterTurns % 4) + 4) % 4;
    return turns == 0 ? warped : rotateQuarterTurns(warped, turns);
  }

  /// Rotates an [RgbaBuffer] clockwise by `turns * 90` degrees (`turns` in `0..3`).
  static RgbaBuffer rotateQuarterTurns(RgbaBuffer src, int turns) {
    final t = ((turns % 4) + 4) % 4;
    if (t == 0) return src;

    final srcW = src.width;
    final srcH = src.height;
    final dstW = t.isOdd ? srcH : srcW;
    final dstH = t.isOdd ? srcW : srcH;
    final out = Uint8List(dstW * dstH * 4);
    final inBytes = src.bytes;

    for (var sy = 0; sy < srcH; sy++) {
      final srcRow = sy * srcW * 4;
      for (var sx = 0; sx < srcW; sx++) {
        int dx;
        int dy;
        if (t == 1) {
          dx = srcH - 1 - sy;
          dy = sx;
        } else if (t == 2) {
          dx = srcW - 1 - sx;
          dy = srcH - 1 - sy;
        } else {
          dx = sy;
          dy = srcW - 1 - sx;
        }
        final sIdx = srcRow + sx * 4;
        final dIdx = (dy * dstW + dx) * 4;
        out[dIdx] = inBytes[sIdx];
        out[dIdx + 1] = inBytes[sIdx + 1];
        out[dIdx + 2] = inBytes[sIdx + 2];
        out[dIdx + 3] = inBytes[sIdx + 3];
      }
    }

    return RgbaBuffer(bytes: out, width: dstW, height: dstH);
  }
}
