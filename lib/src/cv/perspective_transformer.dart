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
    final srcRowStride = srcW * 4;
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

        var srcX = (a * u + bvPlusC) * invDenom;
        if (srcX < 0.0) {
          srcX = 0.0;
        } else if (srcX > maxSrcX) {
          srcX = maxSrcX;
        }
        var srcY = (d * u + evPlusF) * invDenom;
        if (srcY < 0.0) {
          srcY = 0.0;
        } else if (srcY > maxSrcY) {
          srcY = maxSrcY;
        }

        // Fast 8-bit fixed-point bilinear interpolation across 2x2 neighborhood.
        final ix = srcX.toInt();
        final iy = srcY.toInt();
        final fx = ((srcX - ix) * 256.0).toInt();
        final fy = ((srcY - iy) * 256.0).toInt();
        final invFx = 256 - fx;
        final invFy = 256 - fy;

        final w00 = invFx * invFy;
        final w10 = fx * invFy;
        final w01 = invFx * fy;
        final w11 = fx * fy;

        final row0 = iy * srcRowStride;
        final row1 = row0 + srcRowStride;
        final i00 = row0 + ix * 4;
        final i10 = i00 + 4;
        final i01 = row1 + ix * 4;
        final i11 = i01 + 4;

        out[outIdx] = (srcBytes[i00] * w00 +
                srcBytes[i10] * w10 +
                srcBytes[i01] * w01 +
                srcBytes[i11] * w11 +
                32768) >>
            16;
        out[outIdx + 1] = (srcBytes[i00 + 1] * w00 +
                srcBytes[i10 + 1] * w10 +
                srcBytes[i01 + 1] * w01 +
                srcBytes[i11 + 1] * w11 +
                32768) >>
            16;
        out[outIdx + 2] = (srcBytes[i00 + 2] * w00 +
                srcBytes[i10 + 2] * w10 +
                srcBytes[i01 + 2] * w01 +
                srcBytes[i11 + 2] * w11 +
                32768) >>
            16;
        out[outIdx + 3] = 255;
        outIdx += 4;
      }
    }

    final warped = RgbaBuffer(bytes: out, width: dstW, height: dstH);
    final turns = ((rotationQuarterTurns % 4) + 4) % 4;
    return turns == 0 ? warped : rotateQuarterTurns(warped, turns);
  }

  /// Conservatively trims thin residual desk/background slivers along the
  /// borders of an auto-warped document [warped] while preserving colored
  /// headers/banners and interior content.
  static RgbaBuffer trimBackgroundBorders(
    RgbaBuffer warped, {
    DocumentType documentType = DocumentType.auto,
  }) {
    final w = warped.width;
    final h = warped.height;
    if (w < 64 || h < 64) return warped;

    final bytes = warped.bytes;
    final stepX = math.max(1, w ~/ 40);
    final stepY = math.max(1, h ~/ 40);
    final xStart = (w * 0.20).round();
    final xEnd = (w * 0.80).round();
    final yStart = (h * 0.20).round();
    final yEnd = (h * 0.80).round();

    final lumaSamples = <int>[];
    final sampleR = <int>[];
    final sampleG = <int>[];
    final sampleB = <int>[];
    final sampleC = <int>[];

    for (var y = yStart; y < yEnd; y += stepY) {
      final row = y * w * 4;
      for (var x = xStart; x < xEnd; x += stepX) {
        final p = row + x * 4;
        final r = bytes[p];
        final g = bytes[p + 1];
        final b = bytes[p + 2];
        final luma = (r * 77 + g * 150 + b * 29) >> 8;
        lumaSamples.add(luma);
      }
    }
    if (lumaSamples.isEmpty) return warped;

    lumaSamples.sort();
    final paperLuma = lumaSamples[
        (lumaSamples.length * 0.75).round().clamp(0, lumaSamples.length - 1)];

    for (var y = yStart; y < yEnd; y += stepY) {
      final row = y * w * 4;
      for (var x = xStart; x < xEnd; x += stepX) {
        final p = row + x * 4;
        final r = bytes[p];
        final g = bytes[p + 1];
        final b = bytes[p + 2];
        final luma = (r * 77 + g * 150 + b * 29) >> 8;
        if (luma >= paperLuma - 15) {
          sampleR.add(r);
          sampleG.add(g);
          sampleB.add(b);
          final maxC = math.max(r, math.max(g, b));
          final minC = math.min(r, math.min(g, b));
          sampleC.add(maxC - minC);
        }
      }
    }
    if (sampleR.isEmpty) return warped;

    sampleR.sort();
    sampleG.sort();
    sampleB.sort();
    sampleC.sort();
    final mid = sampleR.length >> 1;
    final pR = sampleR[mid];
    final pG = sampleG[mid];
    final pB = sampleB[mid];
    final paperChroma = sampleC[mid];

    // Guard: dark documents (e.g., dark passport cover) or saturated scenes
    // should not be trimmed using bright-paper assumptions.
    if (paperLuma < 115 || paperChroma > 50) {
      return warped;
    }

    final maxFrac = (documentType == DocumentType.idCard ||
            documentType == DocumentType.passport)
        ? 0.015
        : 0.055;

    bool isNonPaperPixel(int p) {
      final r = bytes[p];
      final g = bytes[p + 1];
      final b = bytes[p + 2];
      final luma = (r * 77 + g * 150 + b * 29) >> 8;
      if (luma < paperLuma - 50) return true;
      final rgbDist = (r - pR).abs() + (g - pG).abs() + (b - pB).abs();
      if (rgbDist > 125) return true;
      final maxC = math.max(r, math.max(g, b));
      final minC = math.min(r, math.min(g, b));
      final chroma = maxC - minC;
      return chroma > paperChroma + 42 && luma < paperLuma - 18;
    }

    int computeEdgeTrim({required bool horizontal, required bool fromEnd}) {
      final dim = horizontal ? h : w;
      final perpDim = horizontal ? w : h;
      final maxTrim = (dim * maxFrac).round().clamp(0, dim ~/ 4);
      if (maxTrim == 0) return 0;

      final sampleCount = math.min(perpDim, 64);
      final minRun = math.max(6, sampleCount ~/ 8);
      var trim = 0;

      for (var k = 0; k < maxTrim; k++) {
        final pos = fromEnd ? (dim - 1 - k) : k;
        var nonPaper = 0;
        var run = 0;
        var maxRun = 0;

        for (var s = 0; s < sampleCount; s++) {
          final t = 0.03 + 0.94 * (s / math.max(1, sampleCount - 1));
          final perp = (t * (perpDim - 1)).round().clamp(0, perpDim - 1);
          final p = horizontal ? (pos * w + perp) * 4 : (perp * w + pos) * 4;
          if (isNonPaperPixel(p)) {
            nonPaper++;
            run++;
            if (run > maxRun) maxRun = run;
          } else {
            run = 0;
          }
        }

        final isBgLine = maxRun >= minRun || nonPaper * 100 >= sampleCount * 25;
        if (!isBgLine) {
          break;
        }
        trim++;
      }

      // Safety: if a colored/dark band extends past maxTrim, do not clip it.
      if (trim == 0 || trim >= maxTrim) return 0;
      return math.min(maxTrim, trim + 2);
    }

    final topTrim = computeEdgeTrim(horizontal: true, fromEnd: false);
    final bottomTrim = computeEdgeTrim(horizontal: true, fromEnd: true);
    final leftTrim = computeEdgeTrim(horizontal: false, fromEnd: false);
    final rightTrim = computeEdgeTrim(horizontal: false, fromEnd: true);

    if (topTrim == 0 && bottomTrim == 0 && leftTrim == 0 && rightTrim == 0) {
      return warped;
    }

    final newW = w - leftTrim - rightTrim;
    final newH = h - topTrim - bottomTrim;
    if (newW < 32 || newH < 32) return warped;

    final out = Uint8List(newW * newH * 4);
    final srcRowBytes = w * 4;
    final dstRowBytes = newW * 4;
    final srcXOffset = leftTrim * 4;

    for (var y = 0; y < newH; y++) {
      final srcStart = (y + topTrim) * srcRowBytes + srcXOffset;
      final dstStart = y * dstRowBytes;
      out.setRange(dstStart, dstStart + dstRowBytes, bytes, srcStart);
    }

    return RgbaBuffer(bytes: out, width: newW, height: newH);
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
