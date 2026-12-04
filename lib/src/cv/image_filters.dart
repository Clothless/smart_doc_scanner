import 'dart:math' as math;
import 'dart:typed_data';

import '../models/scan_filter_type.dart';
import 'perspective_transformer.dart';

/// High-speed document image enhancement filters powered by $O(1)$ integral
/// images.
class ImageFilters {
  const ImageFilters._();

  /// Applies [filter] to [source] and returns a new [RgbaBuffer].
  static RgbaBuffer apply(RgbaBuffer source, ScanFilterType filter) {
    switch (filter) {
      case ScanFilterType.original:
        return RgbaBuffer(
          bytes: Uint8List.fromList(source.bytes),
          width: source.width,
          height: source.height,
        );
      case ScanFilterType.grayscale:
        return _applyGrayscale(source);
      case ScanFilterType.magicColor:
        return _applyMagicColor(source);
      case ScanFilterType.blackAndWhite:
        return _applyAdaptiveBlackAndWhite(source);
    }
  }

  /// Contrast-stretched grayscale filter (1st to 99th percentile auto-levels).
  static RgbaBuffer _applyGrayscale(RgbaBuffer source) {
    final w = source.width;
    final h = source.height;
    final n = w * h;
    final src = source.bytes;
    final luma = Uint8List(n);
    final hist = Int32List(256);

    for (var i = 0; i < n; i++) {
      final p = i * 4;
      final y = (src[p] * 77 + src[p + 1] * 150 + src[p + 2] * 29) >> 8;
      luma[i] = y;
      hist[y]++;
    }

    final lowTarget = (n * 0.01).round();
    final highTarget = (n * 0.99).round();
    var lowVal = 0;
    var highVal = 255;

    var acc = 0;
    for (var v = 0; v < 256; v++) {
      acc += hist[v];
      if (acc >= lowTarget) {
        lowVal = v;
        break;
      }
    }

    acc = 0;
    for (var v = 0; v < 256; v++) {
      acc += hist[v];
      if (acc >= highTarget) {
        highVal = v;
        break;
      }
    }

    final span = math.max(1, highVal - lowVal);
    final lut = Uint8List(256);
    for (var v = 0; v < 256; v++) {
      lut[v] = (((v - lowVal) * 255) ~/ span).clamp(0, 255);
    }

    final out = Uint8List(n * 4);
    for (var i = 0; i < n; i++) {
      final g = lut[luma[i]];
      final p = i * 4;
      out[p] = g;
      out[p + 1] = g;
      out[p + 2] = g;
      out[p + 3] = 255;
    }
    return RgbaBuffer(bytes: out, width: w, height: h);
  }

  /// Illumination-dividing color enhancer using an Integral Image to remove
  /// uneven lighting and shadows while keeping stamps, signatures, and ID
  /// portraits vibrant.
  static RgbaBuffer _applyMagicColor(RgbaBuffer source) {
    final w = source.width;
    final h = source.height;
    final n = w * h;
    final src = source.bytes;
    final luma = Uint8List(n);

    for (var i = 0; i < n; i++) {
      final p = i * 4;
      luma[i] = (src[p] * 77 + src[p + 1] * 150 + src[p + 2] * 29) >> 8;
    }

    // Integral image with (w + 1) x (h + 1) dimensions for 0-branch box sums.
    final stride = w + 1;
    final integral = Int64List(stride * (h + 1));
    for (var y = 0; y < h; y++) {
      var rowSum = 0;
      final srcRow = y * w;
      final prevIntRow = y * stride;
      final curIntRow = (y + 1) * stride;
      for (var x = 0; x < w; x++) {
        rowSum += luma[srcRow + x];
        integral[curIntRow + x + 1] = integral[prevIntRow + x + 1] + rowSum;
      }
    }

    final radius = math.max(14, math.min(w, h) ~/ 14);
    final out = Uint8List(n * 4);

    for (var y = 0; y < h; y++) {
      final y0 = math.max(0, y - radius);
      final y1 = math.min(h, y + radius + 1);
      final r0 = y0 * stride;
      final r1 = y1 * stride;
      final boxH = y1 - y0;

      for (var x = 0; x < w; x++) {
        final x0 = math.max(0, x - radius);
        final x1 = math.min(w, x + radius + 1);
        final area = (x1 - x0) * boxH;

        final sum =
            integral[r1 + x1] - integral[r0 + x1] - integral[r1 + x0] + integral[r0 + x0];
        final localMean = sum / area;

        // Estimate local background illumination (clamped so dark photos/headers
        // are not blown out into noise).
        final bg = math.max(72.0, localMean * 1.04);
        final scale = 255.0 / bg;

        final p = (y * w + x) * 4;
        var nr = (src[p] * scale).clamp(0.0, 255.0);
        var ng = (src[p + 1] * scale).clamp(0.0, 255.0);
        var nb = (src[p + 2] * scale).clamp(0.0, 255.0);

        // Crisp contrast stretch (pushes near-white paper >=238 to pure 255 and
        // deepens dark ink).
        nr = _contrastCurve(nr);
        ng = _contrastCurve(ng);
        nb = _contrastCurve(nb);

        // Mild 18% saturation boost to preserve colored stamps & ID cards.
        final gray = 0.299 * nr + 0.587 * ng + 0.114 * nb;
        out[p] = (gray + (nr - gray) * 1.18).round().clamp(0, 255);
        out[p + 1] = (gray + (ng - gray) * 1.18).round().clamp(0, 255);
        out[p + 2] = (gray + (nb - gray) * 1.18).round().clamp(0, 255);
        out[p + 3] = 255;
      }
    }

    return RgbaBuffer(bytes: out, width: w, height: h);
  }

  static double _contrastCurve(double v) {
    // Linear stretch mapping [18..240] -> [0..255].
    return ((v - 18.0) * (255.0 / 222.0)).clamp(0.0, 255.0);
  }

  /// Sauvola local adaptive thresholding via dual Integral Images ($\sum I$ and
  /// $\sum I^2$) for clean black-and-white text under heavy shadows.
  static RgbaBuffer _applyAdaptiveBlackAndWhite(RgbaBuffer source) {
    final w = source.width;
    final h = source.height;
    final n = w * h;
    final src = source.bytes;
    final luma = Uint8List(n);

    for (var i = 0; i < n; i++) {
      final p = i * 4;
      luma[i] = (src[p] * 77 + src[p + 1] * 150 + src[p + 2] * 29) >> 8;
    }

    final stride = w + 1;
    final intSum = Int64List(stride * (h + 1));
    final intSqSum = Int64List(stride * (h + 1));

    for (var y = 0; y < h; y++) {
      var rowSum = 0;
      var rowSqSum = 0;
      final srcRow = y * w;
      final prevIntRow = y * stride;
      final curIntRow = (y + 1) * stride;
      for (var x = 0; x < w; x++) {
        final val = luma[srcRow + x];
        rowSum += val;
        rowSqSum += val * val;
        intSum[curIntRow + x + 1] = intSum[prevIntRow + x + 1] + rowSum;
        intSqSum[curIntRow + x + 1] = intSqSum[prevIntRow + x + 1] + rowSqSum;
      }
    }

    final radius = math.max(10, math.min(w, h) ~/ 22);
    const k = 0.16;
    const dynamicRangeR = 128.0;
    final out = Uint8List(n * 4);

    for (var y = 0; y < h; y++) {
      final y0 = math.max(0, y - radius);
      final y1 = math.min(h, y + radius + 1);
      final r0 = y0 * stride;
      final r1 = y1 * stride;
      final boxH = y1 - y0;

      for (var x = 0; x < w; x++) {
        final x0 = math.max(0, x - radius);
        final x1 = math.min(w, x + radius + 1);
        final area = (x1 - x0) * boxH;

        final sum =
            intSum[r1 + x1] - intSum[r0 + x1] - intSum[r1 + x0] + intSum[r0 + x0];
        final sqSum = intSqSum[r1 + x1] -
            intSqSum[r0 + x1] -
            intSqSum[r1 + x0] +
            intSqSum[r0 + x0];

        final mean = sum / area;
        final variance = math.max(0.0, sqSum / area - mean * mean);
        final stdDev = math.sqrt(variance);

        final threshold = mean * (1.0 + k * ((stdDev / dynamicRangeR) - 1.0));
        final px = luma[y * w + x].toDouble();

        // Soft 6-level transition band around threshold avoids jagged glyph edges.
        int bw;
        if (px >= threshold + 3.0) {
          bw = 255;
        } else if (px <= threshold - 3.0) {
          bw = 0;
        } else {
          bw = (((px - (threshold - 3.0)) / 6.0) * 255.0).round().clamp(0, 255);
        }

        final p = (y * w + x) * 4;
        out[p] = bw;
        out[p + 1] = bw;
        out[p + 2] = bw;
        out[p + 3] = 255;
      }
    }

    return RgbaBuffer(bytes: out, width: w, height: h);
  }
}
