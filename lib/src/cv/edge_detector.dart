import 'dart:math' as math;
import 'dart:typed_data';

import 'frame_converter.dart';

/// Output of the pure-Dart edge & contrast extraction stage.
class EdgeDetectionOutput {
  /// Creates an [EdgeDetectionOutput].
  const EdgeDetectionOutput({
    required this.cannyClosed,
    required this.otsuLightMask,
    required this.otsuDarkMask,
    required this.gradMag,
    required this.gradX,
    required this.gradY,
    required this.width,
    required this.height,
    required this.sharpnessScore,
    required this.meanBrightness,
  });

  /// Morphologically closed Canny edge map (`255` = edge, `0` = non-edge).
  final Uint8List cannyClosed;

  /// Morphologically cleaned Otsu bright-foreground mask (`255` or `0`).
  final Uint8List otsuLightMask;

  /// Morphologically cleaned Otsu dark-foreground mask (`255` or `0`).
  final Uint8List otsuDarkMask;

  /// Clamped Sobel gradient magnitude (`0..255`) at each pixel.
  final Uint8List gradMag;

  /// Horizontal Sobel gradient (`-1020..1020`) at each pixel.
  final Int16List gradX;

  /// Vertical Sobel gradient (`-1020..1020`) at each pixel.
  final Int16List gradY;

  /// Buffer width in pixels.
  final int width;

  /// Buffer height in pixels.
  final int height;

  /// Scaled Laplacian variance sharpness metric.
  final double sharpnessScore;

  /// Mean luminance (`0..255`).
  final double meanBrightness;
}

/// Multi-channel color gradients and paper/background separation masks extracted
/// from a downsampled RGB buffer.
class RgbaPaperMasks {
  /// Creates an [RgbaPaperMasks].
  const RgbaPaperMasks({
    required this.paperWhitenessMask,
    required this.borderContrastMask,
    required this.colorGradMag,
    required this.colorGx,
    required this.colorGy,
  });

  /// Binary mask (`255`/`0`) highlighting bright low-chroma paper pixels.
  final Uint8List paperWhitenessMask;

  /// Binary mask (`255`/`0`) separating foreground paper from outer border color.
  final Uint8List borderContrastMask;

  /// Per-pixel max RGB Sobel gradient magnitude (`0..255`).
  final Uint8List colorGradMag;

  /// Horizontal Sobel gradient of the strongest color channel.
  final Int16List colorGx;

  /// Vertical Sobel gradient of the strongest color channel.
  final Int16List colorGy;
}

class _SobelCannyResult {
  const _SobelCannyResult({
    required this.edges,
    required this.gradMag,
    required this.gradX,
    required this.gradY,
  });

  final Uint8List edges;
  final Uint8List gradMag;
  final Int16List gradX;
  final Int16List gradY;
}

/// Pure-Dart Gaussian smoothing, Laplacian sharpness, Sobel Canny hysteresis,
/// Otsu binarization, and $3 \times 3$ morphological operators.
class EdgeDetector {
  const EdgeDetector._();

  /// Runs full edge, gradient, sharpness, and Otsu mask extraction on [frame].
  static EdgeDetectionOutput process(GrayscaleFrame frame) {
    final w = frame.width;
    final h = frame.height;
    final luma = frame.luma;
    final n = w * h;

    // 1. Mean brightness & 3x3 Laplacian variance sharpness check.
    var sumLuma = 0;
    for (var i = 0; i < n; i++) {
      sumLuma += luma[i];
    }
    final meanBrightness = n > 0 ? sumLuma / n : 0.0;

    var lapSum = 0.0;
    var lapSqSum = 0.0;
    var lapCount = 0;
    for (var y = 1; y < h - 1; y++) {
      final row = y * w;
      for (var x = 1; x < w - 1; x++) {
        final idx = row + x;
        final lap = luma[idx - w] +
            luma[idx + w] +
            luma[idx - 1] +
            luma[idx + 1] -
            4 * luma[idx];
        lapSum += lap;
        lapSqSum += lap * lap;
        lapCount++;
      }
    }
    final lapMean = lapCount > 0 ? lapSum / lapCount : 0.0;
    final lapVar = lapCount > 0
        ? math.max(0.0, lapSqSum / lapCount - lapMean * lapMean)
        : 0.0;
    // Normalize sharpness into a convenient ~0..100+ range.
    final sharpnessScore = math.sqrt(lapVar);

    // 2. Separable 5x5 Gaussian blur ([1, 4, 6, 4, 1] / 16) + text-erasing close.
    final blurred = gaussianBlur5x5(luma, w, h);
    final textErased = gaussianBlur5x5(grayscaleClose5x5(luma, w, h), w, h);

    // 3. Sobel gradients & Canny hysteresis on both raw blurred and text-erased
    // luminance so dense printed text cannot suppress the paper's outer border.
    final baseCanny = _computeSobelAndCanny(
      blurred,
      w,
      h,
      highPercentile: 0.90,
    );
    final closedCanny = _computeSobelAndCanny(
      textErased,
      w,
      h,
      highPercentile: 0.85,
    );

    final combinedEdges = Uint8List(n);
    for (var i = 0; i < n; i++) {
      if (baseCanny.edges[i] != 0 || closedCanny.edges[i] != 0) {
        combinedEdges[i] = 255;
      }
    }

    // 4. 3x3 Morphological closing (dilate -> erode) to connect broken borders.
    final cannyClosed = erode3x3(dilate3x3(combinedEdges, w, h), w, h);

    // 5. Otsu global contrast masks (text-erased for bright paper, blurred for
    // dark documents) with morphological close + open to sever thin desk bridges.
    final otsuLightThresh = computeOtsuThreshold(textErased);
    final otsuDarkThresh = computeOtsuThreshold(blurred);
    final lightRaw = Uint8List(n);
    final darkRaw = Uint8List(n);
    for (var i = 0; i < n; i++) {
      if (textErased[i] >= otsuLightThresh) {
        lightRaw[i] = 255;
      }
      if (blurred[i] < otsuDarkThresh) {
        darkRaw[i] = 255;
      }
    }
    final otsuLightMask =
        open3x3(erode3x3(dilate3x3(lightRaw, w, h), w, h), w, h);
    final otsuDarkMask =
        open3x3(erode3x3(dilate3x3(darkRaw, w, h), w, h), w, h);

    return EdgeDetectionOutput(
      cannyClosed: cannyClosed,
      otsuLightMask: otsuLightMask,
      otsuDarkMask: otsuDarkMask,
      gradMag: baseCanny.gradMag,
      gradX: baseCanny.gradX,
      gradY: baseCanny.gradY,
      width: w,
      height: h,
      sharpnessScore: sharpnessScore,
      meanBrightness: meanBrightness,
    );
  }

  static _SobelCannyResult _computeSobelAndCanny(
    Uint8List src,
    int w,
    int h, {
    required double highPercentile,
  }) {
    final n = w * h;
    final gx = Int16List(n);
    final gy = Int16List(n);
    final magRaw = Int32List(n);
    final gradMag = Uint8List(n);
    final magHist = Int32List(1024);

    for (var y = 1; y < h - 1; y++) {
      final r0 = (y - 1) * w;
      final r1 = y * w;
      final r2 = (y + 1) * w;
      for (var x = 1; x < w - 1; x++) {
        final sx = -src[r0 + x - 1] +
            src[r0 + x + 1] -
            2 * src[r1 + x - 1] +
            2 * src[r1 + x + 1] -
            src[r2 + x - 1] +
            src[r2 + x + 1];
        final sy = -src[r0 + x - 1] -
            2 * src[r0 + x] -
            src[r0 + x + 1] +
            src[r2 + x - 1] +
            2 * src[r2 + x] +
            src[r2 + x + 1];

        final idx = r1 + x;
        gx[idx] = sx;
        gy[idx] = sy;
        final m = (sx.abs() + sy.abs()).clamp(0, 1023);
        magRaw[idx] = m;
        gradMag[idx] = m > 255 ? 255 : m;
        if (m > 0) {
          magHist[m]++;
        }
      }
    }

    final nms = Uint16List(n);
    for (var y = 1; y < h - 1; y++) {
      final row = y * w;
      for (var x = 1; x < w - 1; x++) {
        final idx = row + x;
        final m = magRaw[idx];
        if (m == 0) continue;

        final ax = gx[idx].abs();
        final ay = gy[idx].abs();
        int m1;
        int m2;

        final ay256 = ay << 8;
        if (ay256 <= ax * 106) {
          m1 = magRaw[idx - 1];
          m2 = magRaw[idx + 1];
        } else if (ay256 >= ax * 618) {
          m1 = magRaw[idx - w];
          m2 = magRaw[idx + w];
        } else if ((gx[idx] ^ gy[idx]) >= 0) {
          m1 = magRaw[idx - w - 1];
          m2 = magRaw[idx + w + 1];
        } else {
          m1 = magRaw[idx - w + 1];
          m2 = magRaw[idx + w - 1];
        }

        if (m >= m1 && m >= m2) {
          nms[idx] = m;
        }
      }
    }

    var nonZeroGrad = 0;
    for (var i = 1; i < 1024; i++) {
      nonZeroGrad += magHist[i];
    }
    var highThresh = 60;
    if (nonZeroGrad > 0) {
      final target = (nonZeroGrad * highPercentile).round();
      var acc = 0;
      for (var i = 1; i < 1024; i++) {
        acc += magHist[i];
        if (acc >= target) {
          highThresh = math.max(32, i);
          break;
        }
      }
    }
    final lowThresh = math.max(14, (highThresh * 0.42).round());

    final edges = Uint8List(n);
    final stack = Int32List(n);
    var sp = 0;

    for (var y = 1; y < h - 1; y++) {
      final row = y * w;
      for (var x = 1; x < w - 1; x++) {
        final idx = row + x;
        if (nms[idx] >= highThresh && edges[idx] == 0) {
          edges[idx] = 255;
          stack[sp++] = idx;
          while (sp > 0) {
            final cur = stack[--sp];
            final cy = cur ~/ w;
            final cx = cur - cy * w;
            if (cx <= 1 || cx >= w - 2 || cy <= 1 || cy >= h - 2) continue;
            for (var dy = -1; dy <= 1; dy++) {
              final nr = (cy + dy) * w;
              for (var dx = -1; dx <= 1; dx++) {
                if (dx == 0 && dy == 0) continue;
                final nIdx = nr + cx + dx;
                if (edges[nIdx] == 0 && nms[nIdx] >= lowThresh) {
                  edges[nIdx] = 255;
                  stack[sp++] = nIdx;
                }
              }
            }
          }
        }
      }
    }

    return _SobelCannyResult(
      edges: edges,
      gradMag: gradMag,
      gradX: gx,
      gradY: gy,
    );
  }

  /// Extracts RGB color gradients, paper-whiteness mask, and border-contrast
  /// foreground mask from packed 3-channel [rgb] (`w * h * 3` bytes).
  static RgbaPaperMasks buildPaperMasksFromRgb(Uint8List rgb, int w, int h) {
    final n = w * h;
    // 1. Sample outer 4% border strip to estimate median background color.
    final marginX = math.max(2, (w * 0.04).round());
    final marginY = math.max(2, (h * 0.04).round());
    final histR = Int32List(256);
    final histG = Int32List(256);
    final histB = Int32List(256);
    var borderCount = 0;

    for (var y = 0; y < h; y++) {
      final inYBorder = y < marginY || y >= h - marginY;
      final row = y * w;
      for (var x = 0; x < w; x++) {
        if (!inYBorder && x >= marginX && x < w - marginX) continue;
        final p = (row + x) * 3;
        histR[rgb[p]]++;
        histG[rgb[p + 1]]++;
        histB[rgb[p + 2]]++;
        borderCount++;
      }
    }

    int medianFromHist(Int32List hist, int count) {
      final half = count >> 1;
      var acc = 0;
      for (var i = 0; i < 256; i++) {
        acc += hist[i];
        if (acc >= half) return i;
      }
      return 128;
    }

    final bR = borderCount > 0 ? medianFromHist(histR, borderCount) : 128;
    final bG = borderCount > 0 ? medianFromHist(histG, borderCount) : 128;
    final bB = borderCount > 0 ? medianFromHist(histB, borderCount) : 128;

    final distMap = Uint8List(n);
    final whiteScore = Uint8List(n);
    final chromaMap = Uint8List(n);

    for (var i = 0; i < n; i++) {
      final p = i * 3;
      final r = rgb[p];
      final g = rgb[p + 1];
      final b = rgb[p + 2];

      final dist = ((r - bR).abs() + (g - bG).abs() + (b - bB).abs()) ~/ 3;
      distMap[i] = dist > 255 ? 255 : dist;

      final maxC = math.max(r, math.max(g, b));
      final minC = math.min(r, math.min(g, b));
      final chroma = maxC - minC;
      chromaMap[i] = chroma;

      final yVal = (r * 77 + g * 150 + b * 29) >> 8;
      whiteScore[i] = (yVal - chroma).clamp(0, 255);
    }

    // Text-erase whiteness map so dark printed text doesn't fracture paper.
    final closedWhite = grayscaleClose5x5(whiteScore, w, h);
    final whiteThresh = math.max(115, computeOtsuThreshold(closedWhite));
    final borderThresh = math.max(18, computeOtsuThreshold(distMap));

    final whiteRaw = Uint8List(n);
    final borderRaw = Uint8List(n);
    for (var i = 0; i < n; i++) {
      if (closedWhite[i] >= whiteThresh && chromaMap[i] < 62) {
        whiteRaw[i] = 255;
      }
      if (distMap[i] >= borderThresh) {
        borderRaw[i] = 255;
      }
    }

    final paperWhitenessMask =
        open3x3(erode3x3(dilate3x3(whiteRaw, w, h), w, h), w, h);
    final borderContrastMask =
        open3x3(erode3x3(dilate3x3(borderRaw, w, h), w, h), w, h);

    // 2. Per-channel RGB Sobel magnitude (captures chromatic paper-on-desk edges
    // even when grayscale luminance matches!).
    final colorGradMag = Uint8List(n);
    final colorGx = Int16List(n);
    final colorGy = Int16List(n);

    for (var y = 1; y < h - 1; y++) {
      final r0 = (y - 1) * w;
      final r1 = y * w;
      final r2 = (y + 1) * w;
      for (var x = 1; x < w - 1; x++) {
        var bestMag = 0;
        var bestGx = 0;
        var bestGy = 0;
        for (var ch = 0; ch < 3; ch++) {
          final sx = -rgb[(r0 + x - 1) * 3 + ch] +
              rgb[(r0 + x + 1) * 3 + ch] -
              2 * rgb[(r1 + x - 1) * 3 + ch] +
              2 * rgb[(r1 + x + 1) * 3 + ch] -
              rgb[(r2 + x - 1) * 3 + ch] +
              rgb[(r2 + x + 1) * 3 + ch];
          final sy = -rgb[(r0 + x - 1) * 3 + ch] -
              2 * rgb[(r0 + x) * 3 + ch] -
              rgb[(r0 + x + 1) * 3 + ch] +
              rgb[(r2 + x - 1) * 3 + ch] +
              2 * rgb[(r2 + x) * 3 + ch] +
              rgb[(r2 + x + 1) * 3 + ch];
          final m = sx.abs() + sy.abs();
          if (m > bestMag) {
            bestMag = m;
            bestGx = sx;
            bestGy = sy;
          }
        }
        final idx = r1 + x;
        colorGradMag[idx] = bestMag > 255 ? 255 : bestMag;
        colorGx[idx] = bestGx;
        colorGy[idx] = bestGy;
      }
    }

    return RgbaPaperMasks(
      paperWhitenessMask: paperWhitenessMask,
      borderContrastMask: borderContrastMask,
      colorGradMag: colorGradMag,
      colorGx: colorGx,
      colorGy: colorGy,
    );
  }

  /// Separable $5 \times 5$ Gaussian blur (`[1, 4, 6, 4, 1] / 16`).
  static Uint8List gaussianBlur5x5(Uint8List src, int w, int h) {
    final tmp = Uint8List(w * h);
    final dst = Uint8List(w * h);

    if (w < 5) {
      for (var y = 0; y < h; y++) {
        final row = y * w;
        for (var x = 0; x < w; x++) {
          final xm2 = math.max(0, x - 2);
          final xm1 = math.max(0, x - 1);
          final xp1 = math.min(w - 1, x + 1);
          final xp2 = math.min(w - 1, x + 2);
          final sum = src[row + xm2] +
              (src[row + xm1] << 2) +
              src[row + x] * 6 +
              (src[row + xp1] << 2) +
              src[row + xp2];
          tmp[row + x] = (sum + 8) >> 4;
        }
      }
    } else {
      final last = w - 1;
      for (var y = 0; y < h; y++) {
        final row = y * w;
        tmp[row] = (src[row] +
                (src[row] << 2) +
                src[row] * 6 +
                (src[row + 1] << 2) +
                src[row + 2] +
                8) >>
            4;
        tmp[row + 1] = (src[row] +
                (src[row] << 2) +
                src[row + 1] * 6 +
                (src[row + 2] << 2) +
                src[row + 3] +
                8) >>
            4;
        final end = row + w - 2;
        for (var idx = row + 2; idx < end; idx++) {
          tmp[idx] = (src[idx - 2] +
                  (src[idx - 1] << 2) +
                  src[idx] * 6 +
                  (src[idx + 1] << 2) +
                  src[idx + 2] +
                  8) >>
              4;
        }
        tmp[row + w - 2] = (src[row + w - 4] +
                (src[row + w - 3] << 2) +
                src[row + w - 2] * 6 +
                (src[row + last] << 2) +
                src[row + last] +
                8) >>
            4;
        tmp[row + last] = (src[row + w - 3] +
                (src[row + w - 2] << 2) +
                src[row + last] * 6 +
                (src[row + last] << 2) +
                src[row + last] +
                8) >>
            4;
      }
    }

    for (var y = 0; y < h; y++) {
      final ym2 = (y > 1 ? y - 2 : 0) * w;
      final ym1 = (y > 0 ? y - 1 : 0) * w;
      final y0 = y * w;
      final yp1 = (y + 1 < h ? y + 1 : h - 1) * w;
      final yp2 = (y + 2 < h ? y + 2 : h - 1) * w;
      for (var x = 0; x < w; x++) {
        final sum = tmp[ym2 + x] +
            (tmp[ym1 + x] << 2) +
            tmp[y0 + x] * 6 +
            (tmp[yp1 + x] << 2) +
            tmp[yp2 + x];
        dst[y0 + x] = (sum + 8) >> 4;
      }
    }
    return dst;
  }

  /// Computes Otsu's optimal global threshold (`0..255`) maximizing inter-class variance.
  static int computeOtsuThreshold(Uint8List gray) {
    final hist = Int32List(256);
    final total = gray.length;
    if (total == 0) return 128;

    for (var i = 0; i < total; i++) {
      hist[gray[i]]++;
    }

    var sumAll = 0.0;
    for (var t = 0; t < 256; t++) {
      sumAll += t * hist[t];
    }

    var sumB = 0.0;
    var wB = 0;
    var maxVar = -1.0;
    var threshold = 128;

    for (var t = 0; t < 256; t++) {
      wB += hist[t];
      if (wB == 0) continue;
      final wF = total - wB;
      if (wF == 0) break;

      sumB += t * hist[t];
      final mB = sumB / wB;
      final mF = (sumAll - sumB) / wF;
      final diff = mB - mF;
      final betweenVar = wB.toDouble() * wF.toDouble() * diff * diff;
      if (betweenVar > maxVar) {
        maxVar = betweenVar;
        threshold = t;
      }
    }
    return threshold;
  }

  /// $3 \times 3$ binary dilation (`255` foreground).
  static Uint8List dilate3x3(Uint8List src, int w, int h) {
    final out = Uint8List(w * h);
    for (var y = 1; y < h - 1; y++) {
      final r0 = (y - 1) * w;
      final r1 = y * w;
      final r2 = (y + 1) * w;
      for (var x = 1; x < w - 1; x++) {
        if (src[r1 + x] != 0 ||
            src[r0 + x - 1] != 0 ||
            src[r0 + x] != 0 ||
            src[r0 + x + 1] != 0 ||
            src[r1 + x - 1] != 0 ||
            src[r1 + x + 1] != 0 ||
            src[r2 + x - 1] != 0 ||
            src[r2 + x] != 0 ||
            src[r2 + x + 1] != 0) {
          out[r1 + x] = 255;
        }
      }
    }
    return out;
  }

  /// $3 \times 3$ binary erosion (`255` foreground).
  static Uint8List erode3x3(Uint8List src, int w, int h) {
    final out = Uint8List(w * h);
    for (var y = 1; y < h - 1; y++) {
      final r0 = (y - 1) * w;
      final r1 = y * w;
      final r2 = (y + 1) * w;
      for (var x = 1; x < w - 1; x++) {
        if (src[r1 + x] != 0 &&
            src[r0 + x - 1] != 0 &&
            src[r0 + x] != 0 &&
            src[r0 + x + 1] != 0 &&
            src[r1 + x - 1] != 0 &&
            src[r1 + x + 1] != 0 &&
            src[r2 + x - 1] != 0 &&
            src[r2 + x] != 0 &&
            src[r2 + x + 1] != 0) {
          out[r1 + x] = 255;
        }
      }
    }
    return out;
  }

  /// $3 \times 3$ binary morphological opening (`dilate(erode(src))`) to sever
  /// thin shadow or clutter bridges connecting a document to desk objects.
  static Uint8List open3x3(Uint8List src, int w, int h) {
    return dilate3x3(erode3x3(src, w, h), w, h);
  }

  /// Separable $5 \times 5$ grayscale dilation (local maximum).
  static Uint8List grayscaleDilate5x5(Uint8List src, int w, int h) {
    final tmp = Uint8List(w * h);
    final dst = Uint8List(w * h);

    for (var y = 0; y < h; y++) {
      final row = y * w;
      for (var x = 0; x < w; x++) {
        final xStart = x > 1 ? x - 2 : 0;
        final xEnd = x + 2 < w ? x + 2 : w - 1;
        var m = 0;
        for (var k = xStart; k <= xEnd; k++) {
          final v = src[row + k];
          if (v > m) m = v;
        }
        tmp[row + x] = m;
      }
    }

    for (var y = 0; y < h; y++) {
      final yStart = y > 1 ? y - 2 : 0;
      final yEnd = y + 2 < h ? y + 2 : h - 1;
      final row = y * w;
      for (var x = 0; x < w; x++) {
        var m = 0;
        for (var ky = yStart; ky <= yEnd; ky++) {
          final v = tmp[ky * w + x];
          if (v > m) m = v;
        }
        dst[row + x] = m;
      }
    }
    return dst;
  }

  /// Separable $5 \times 5$ grayscale erosion (local minimum).
  static Uint8List grayscaleErode5x5(Uint8List src, int w, int h) {
    final tmp = Uint8List(w * h);
    final dst = Uint8List(w * h);

    for (var y = 0; y < h; y++) {
      final row = y * w;
      for (var x = 0; x < w; x++) {
        final xStart = x > 1 ? x - 2 : 0;
        final xEnd = x + 2 < w ? x + 2 : w - 1;
        var m = 255;
        for (var k = xStart; k <= xEnd; k++) {
          final v = src[row + k];
          if (v < m) m = v;
        }
        tmp[row + x] = m;
      }
    }

    for (var y = 0; y < h; y++) {
      final yStart = y > 1 ? y - 2 : 0;
      final yEnd = y + 2 < h ? y + 2 : h - 1;
      final row = y * w;
      for (var x = 0; x < w; x++) {
        var m = 255;
        for (var ky = yStart; ky <= yEnd; ky++) {
          final v = tmp[ky * w + x];
          if (v < m) m = v;
        }
        dst[row + x] = m;
      }
    }
    return dst;
  }

  /// Separable $5 \times 5$ grayscale closing (`erode(dilate(src))`) that
  /// erases thin dark printed text on bright paper while keeping paper borders
  /// crisp and intact.
  static Uint8List grayscaleClose5x5(Uint8List src, int w, int h) {
    return grayscaleErode5x5(grayscaleDilate5x5(src, w, h), w, h);
  }
}
