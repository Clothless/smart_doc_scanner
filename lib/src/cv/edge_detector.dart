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

    // 2. Separable 5x5 Gaussian blur ([1, 4, 6, 4, 1] / 16).
    final blurred = gaussianBlur5x5(luma, w, h);

    // 3. Sobel gradients & quantized 4-direction Non-Maximum Suppression.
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
        final sx = -blurred[r0 + x - 1] +
            blurred[r0 + x + 1] -
            2 * blurred[r1 + x - 1] +
            2 * blurred[r1 + x + 1] -
            blurred[r2 + x - 1] +
            blurred[r2 + x + 1];
        final sy = -blurred[r0 + x - 1] -
            2 * blurred[r0 + x] -
            blurred[r0 + x + 1] +
            blurred[r2 + x - 1] +
            2 * blurred[r2 + x] +
            blurred[r2 + x + 1];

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

        // Quantize gradient direction to 0, 45, 90, or 135 degrees using
        // integer approximations of tan(22.5°) ≈ 0.4142 (106/256) and
        // tan(67.5°) ≈ 2.4142 (618/256).
        final ay256 = ay << 8;
        if (ay256 <= ax * 106) {
          // ~0° horizontal gradient -> vertical edge
          m1 = magRaw[idx - 1];
          m2 = magRaw[idx + 1];
        } else if (ay256 >= ax * 618) {
          // ~90° vertical gradient -> horizontal edge
          m1 = magRaw[idx - w];
          m2 = magRaw[idx + w];
        } else if ((gx[idx] ^ gy[idx]) >= 0) {
          // ~45° diagonal
          m1 = magRaw[idx - w - 1];
          m2 = magRaw[idx + w + 1];
        } else {
          // ~135° diagonal
          m1 = magRaw[idx - w + 1];
          m2 = magRaw[idx + w - 1];
        }

        if (m >= m1 && m >= m2) {
          nms[idx] = m;
        }
      }
    }

    // 4. Adaptive percentile threshold (88th percentile of non-zero gradients).
    var nonZeroGrad = 0;
    for (var i = 1; i < 1024; i++) {
      nonZeroGrad += magHist[i];
    }
    var highThresh = 60;
    if (nonZeroGrad > 0) {
      final target = (nonZeroGrad * 0.88).round();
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

    // 5. Hysteresis edge tracking.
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

    // 6. 3x3 Morphological closing (dilate -> erode) to connect broken borders.
    final cannyClosed = erode3x3(dilate3x3(edges, w, h), w, h);

    // 7. Otsu global contrast masks (handles bright paper on dark desk & vice-versa).
    final otsuThresh = computeOtsuThreshold(blurred);
    final lightRaw = Uint8List(n);
    final darkRaw = Uint8List(n);
    for (var i = 0; i < n; i++) {
      if (blurred[i] >= otsuThresh) {
        lightRaw[i] = 255;
      } else {
        darkRaw[i] = 255;
      }
    }
    // Morphological close then open removes text holes inside the document!
    final otsuLightMask = erode3x3(dilate3x3(lightRaw, w, h), w, h);
    final otsuDarkMask = erode3x3(dilate3x3(darkRaw, w, h), w, h);

    return EdgeDetectionOutput(
      cannyClosed: cannyClosed,
      otsuLightMask: otsuLightMask,
      otsuDarkMask: otsuDarkMask,
      gradMag: gradMag,
      gradX: gx,
      gradY: gy,
      width: w,
      height: h,
      sharpnessScore: sharpnessScore,
      meanBrightness: meanBrightness,
    );
  }

  /// Separable $5 \times 5$ Gaussian blur (`[1, 4, 6, 4, 1] / 16`).
  static Uint8List gaussianBlur5x5(Uint8List src, int w, int h) {
    final tmp = Uint8List(w * h);
    final dst = Uint8List(w * h);

    for (var y = 0; y < h; y++) {
      final row = y * w;
      for (var x = 0; x < w; x++) {
        final xm2 = math.max(0, x - 2);
        final xm1 = math.max(0, x - 1);
        final xp1 = math.min(w - 1, x + 1);
        final xp2 = math.min(w - 1, x + 2);
        final sum = src[row + xm2] +
            4 * src[row + xm1] +
            6 * src[row + x] +
            4 * src[row + xp1] +
            src[row + xp2];
        tmp[row + x] = (sum + 8) >> 4;
      }
    }

    for (var y = 0; y < h; y++) {
      final ym2 = math.max(0, y - 2) * w;
      final ym1 = math.max(0, y - 1) * w;
      final y0 = y * w;
      final yp1 = math.min(h - 1, y + 1) * w;
      final yp2 = math.min(h - 1, y + 2) * w;
      for (var x = 0; x < w; x++) {
        final sum = tmp[ym2 + x] +
            4 * tmp[ym1 + x] +
            6 * tmp[y0 + x] +
            4 * tmp[yp1 + x] +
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
}
