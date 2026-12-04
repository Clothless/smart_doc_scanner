import 'dart:math' as math;
import 'dart:typed_data';

import '../models/scan_filter_type.dart';
import 'edge_detector.dart';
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
      case ScanFilterType.enhanced:
        return _applyNaturalEnhance(source);
      case ScanFilterType.grayscale:
        return _applyGrayscale(source);
      case ScanFilterType.magicColor:
        return _applyMagicColor(source);
      case ScanFilterType.blackAndWhite:
        return _applyAdaptiveBlackAndWhite(source);
    }
  }

  /// Non-destructive document enhancement:
  /// 1. Mild white-balance correction using bright neutral pixels.
  /// 2. Bounded integral-image illumination leveling (lifts shadows gently
  ///    while protecting dark ink & photos, and recovers direct-light glare
  ///    hotspots via soft-knee highlight compression + local micro-contrast).
  /// 3. Noise-gated luminance unsharp mask to crisp up mild blur without
  ///    amplifying flat-paper grain.
  static RgbaBuffer _applyNaturalEnhance(RgbaBuffer source) {
    final w = source.width;
    final h = source.height;
    final n = w * h;
    final src = source.bytes;
    final luma = Uint8List(n);
    final hist = Int32List(256);

    var neutralSumR = 0.0;
    var neutralSumG = 0.0;
    var neutralSumB = 0.0;
    var neutralCount = 0;

    for (var i = 0; i < n; i++) {
      final p = i * 4;
      final r = src[p];
      final g = src[p + 1];
      final b = src[p + 2];
      final y = (r * 77 + g * 150 + b * 29) >> 8;
      luma[i] = y;
      hist[y]++;

      if (y >= 165 && y <= 245) {
        final maxC = math.max(r, math.max(g, b));
        final minC = math.min(r, math.min(g, b));
        if (maxC - minC < 38) {
          neutralSumR += r;
          neutralSumG += g;
          neutralSumB += b;
          neutralCount++;
        }
      }
    }

    var wbR = 1.0;
    var wbG = 1.0;
    var wbB = 1.0;
    final minNeutralSamples = math.max(32, n ~/ 200);
    if (neutralCount >= minNeutralSamples) {
      final avgR = neutralSumR / neutralCount;
      final avgG = neutralSumG / neutralCount;
      final avgB = neutralSumB / neutralCount;
      final avgGray = (avgR + avgG + avgB) / 3.0;
      if (avgR > 1.0 && avgG > 1.0 && avgB > 1.0) {
        wbR = (1.0 + ((avgGray / avgR) - 1.0) * 0.35).clamp(0.88, 1.12);
        wbG = (1.0 + ((avgGray / avgG) - 1.0) * 0.35).clamp(0.88, 1.12);
        wbB = (1.0 + ((avgGray / avgB) - 1.0) * 0.35).clamp(0.88, 1.12);
      }
    }

    // Estimate natural paper reference brightness from 85th percentile.
    final p85Target = (n * 0.85).round();
    var p85 = 200;
    var acc = 0;
    for (var v = 0; v < 256; v++) {
      acc += hist[v];
      if (acc >= p85Target) {
        p85 = v;
        break;
      }
    }
    final refLuma = p85.toDouble().clamp(135.0, 212.0);

    final stride = w + 1;
    final integral = _buildLumaIntegral(luma, w, h);
    final radius = (math.min(w, h) ~/ 14).clamp(12, 96);

    final corrRgb = Uint8List(n * 3);
    final corrLuma = Uint8List(n);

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
        final boxSum = integral[r1 + x1] -
            integral[r0 + x1] -
            integral[r1 + x0] +
            integral[r0 + x0];
        final localMean = boxSum / area;

        final i = y * w + x;
        final p = i * 4;
        final r = src[p].toDouble();
        final g = src[p + 1].toDouble();
        final b = src[p + 2].toDouble();
        final pxLuma = luma[i].toDouble();

        final ratio = refLuma / math.max(48.0, localMean);
        double gain;
        if (ratio >= 1.0) {
          // Gentle shadow lift that tapers off for dark ink and portraits.
          final inkProtect = ((pxLuma - 24.0) / 48.0).clamp(0.0, 1.0);
          gain = (1.0 + (ratio - 1.0) * 0.50 * inkProtect).clamp(1.0, 1.30);
        } else {
          // Pull down bright direct-light hotspot illumination.
          gain = (1.0 - (1.0 - ratio) * 0.68).clamp(0.76, 1.0);
        }

        var nr = r * gain * wbR;
        var ng = g * gain * wbG;
        var nb = b * gain * wbB;

        // Specular glare recovery in washed-out highlight regions.
        final maxC = math.max(r, math.max(g, b));
        final minC = math.min(r, math.min(g, b));
        final chroma = maxC - minC;
        if (pxLuma > 205.0 && chroma < 48.0 && localMean > refLuma * 1.04) {
          final yAfter = 0.299 * nr + 0.587 * ng + 0.114 * nb;
          final localDelta = pxLuma - localMean;
          double targetY = yAfter;
          if (yAfter > 210.0) {
            targetY = 210.0 + (yAfter - 210.0) * 0.55;
          }
          // Preserve/restore washed-out text contrast under glare.
          targetY = (targetY + localDelta * 0.22).clamp(0.0, 255.0);
          if (yAfter > 1.0) {
            final glareScale = targetY / yAfter;
            nr *= glareScale;
            ng *= glareScale;
            nb *= glareScale;
          }
        }

        final cr = nr.round().clamp(0, 255);
        final cg = ng.round().clamp(0, 255);
        final cb = nb.round().clamp(0, 255);
        final cIdx = i * 3;
        corrRgb[cIdx] = cr;
        corrRgb[cIdx + 1] = cg;
        corrRgb[cIdx + 2] = cb;
        corrLuma[i] = (cr * 77 + cg * 150 + cb * 29) >> 8;
      }
    }

    // Pass 3: Noise-gated luminance unsharp mask + subtle protective polish.
    final deltas = _computeNoiseGatedSharpenDeltas(
      corrLuma,
      w,
      h,
      noiseThresh: 4.0,
      amount: 0.72,
      maxDelta: 24.0,
    );

    final out = Uint8List(n * 4);
    for (var i = 0; i < n; i++) {
      final cIdx = i * 3;
      final p = i * 4;
      final delta = deltas[i];
      final sr = 128.0 + (corrRgb[cIdx] + delta - 128.0) * 1.05;
      final sg = 128.0 + (corrRgb[cIdx + 1] + delta - 128.0) * 1.05;
      final sb = 128.0 + (corrRgb[cIdx + 2] + delta - 128.0) * 1.05;
      out[p] = sr.round().clamp(0, 255);
      out[p + 1] = sg.round().clamp(0, 255);
      out[p + 2] = sb.round().clamp(0, 255);
      out[p + 3] = 255;
    }

    return RgbaBuffer(bytes: out, width: w, height: h);
  }

  /// Contrast-stretched grayscale filter (1st to 99th percentile auto-levels)
  /// with light noise-gated text sharpening.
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

    final stretched = Uint8List(n);
    for (var i = 0; i < n; i++) {
      stretched[i] = lut[luma[i]];
    }

    final deltas = _computeNoiseGatedSharpenDeltas(
      stretched,
      w,
      h,
      noiseThresh: 5.0,
      amount: 0.40,
      maxDelta: 16.0,
    );

    final out = Uint8List(n * 4);
    for (var i = 0; i < n; i++) {
      final g = (stretched[i] + deltas[i]).round().clamp(0, 255);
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
  /// portraits vivid.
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

    final stride = w + 1;
    final integral = _buildLumaIntegral(luma, w, h);
    final radius = math.max(14, math.min(w, h) ~/ 14);

    final corrRgb = Uint8List(n * 3);
    final corrLuma = Uint8List(n);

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

        final sum = integral[r1 + x1] -
            integral[r0 + x1] -
            integral[r1 + x0] +
            integral[r0 + x0];
        final localMean = sum / area;

        // Cap illumination division gain to <= 1.85 so dark headers/photos
        // are not blown out into noise while shadowed paper still whitens.
        final bg = math.max(72.0, localMean * 1.04);
        final scale = math.min(1.85, 255.0 / bg);

        final i = y * w + x;
        final p = i * 4;
        var nr = (src[p] * scale).clamp(0.0, 255.0);
        var ng = (src[p + 1] * scale).clamp(0.0, 255.0);
        var nb = (src[p + 2] * scale).clamp(0.0, 255.0);

        // Gentle contrast stretch ([12..244] -> [0..255]).
        nr = _contrastCurve(nr);
        ng = _contrastCurve(ng);
        nb = _contrastCurve(nb);

        // Mild 12% saturation boost to preserve colored stamps & ID cards.
        final gray = 0.299 * nr + 0.587 * ng + 0.114 * nb;
        final cr = (gray + (nr - gray) * 1.12).round().clamp(0, 255);
        final cg = (gray + (ng - gray) * 1.12).round().clamp(0, 255);
        final cb = (gray + (nb - gray) * 1.12).round().clamp(0, 255);

        final cIdx = i * 3;
        corrRgb[cIdx] = cr;
        corrRgb[cIdx + 1] = cg;
        corrRgb[cIdx + 2] = cb;
        corrLuma[i] = (cr * 77 + cg * 150 + cb * 29) >> 8;
      }
    }

    final deltas = _computeNoiseGatedSharpenDeltas(
      corrLuma,
      w,
      h,
      noiseThresh: 5.0,
      amount: 0.45,
      maxDelta: 18.0,
    );

    final out = Uint8List(n * 4);
    for (var i = 0; i < n; i++) {
      final cIdx = i * 3;
      final p = i * 4;
      final delta = deltas[i];
      out[p] = (corrRgb[cIdx] + delta).round().clamp(0, 255);
      out[p + 1] = (corrRgb[cIdx + 1] + delta).round().clamp(0, 255);
      out[p + 2] = (corrRgb[cIdx + 2] + delta).round().clamp(0, 255);
      out[p + 3] = 255;
    }

    return RgbaBuffer(bytes: out, width: w, height: h);
  }

  static double _contrastCurve(double v) {
    // Linear stretch mapping [12..244] -> [0..255].
    return ((v - 12.0) * (255.0 / 232.0)).clamp(0.0, 255.0);
  }

  static Int64List _buildLumaIntegral(Uint8List luma, int w, int h) {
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
    return integral;
  }

  static Float32List _computeNoiseGatedSharpenDeltas(
    Uint8List luma,
    int w,
    int h, {
    required double noiseThresh,
    required double amount,
    required double maxDelta,
  }) {
    final n = w * h;
    final blurred = EdgeDetector.gaussianBlur5x5(luma, w, h);
    final deltas = Float32List(n);
    for (var i = 0; i < n; i++) {
      final diff = luma[i] - blurred[i];
      if (diff.abs() <= noiseThresh) continue;
      final effective = diff > 0 ? diff - noiseThresh : diff + noiseThresh;
      deltas[i] = (effective * amount).clamp(-maxDelta, maxDelta);
    }
    return deltas;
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

        final sum = intSum[r1 + x1] -
            intSum[r0 + x1] -
            intSum[r1 + x0] +
            intSum[r0 + x0];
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
