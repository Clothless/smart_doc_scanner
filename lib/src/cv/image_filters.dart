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

  /// Real-paper document enhancement:
  /// 1. Global neutral paper white-balance (eliminates warm/cool lighting casts
  ///    with zero local color halos around stamps, logos, or portraits).
  /// 2. Converged, smoothed luminance-only background surface estimation (lifts
  ///    uneven shadows cleanly without solarizing dark photos or banners).
  /// 3. Smooth continuous tone curves for glare recovery, clean neutral paper
  ///    polish, and crisp dark ink, plus gentle noise-gated text sharpening.
  static RgbaBuffer _applyNaturalEnhance(RgbaBuffer source) {
    final w = source.width;
    final h = source.height;
    final n = w * h;
    final src = source.bytes;
    final luma = Uint8List(n);

    for (var i = 0; i < n; i++) {
      final p = i * 4;
      luma[i] = (src[p] * 77 + src[p + 1] * 150 + src[p + 2] * 29) >> 8;
    }

    final wb = _computeGlobalPaperWb(src, luma, n);
    final surface = _estimateLumaBackgroundSurface(src, luma, w, h);
    final cols = surface.cols;
    final rows = surface.rows;
    final tileLuma = surface.tileLuma;
    final medianPaperLuma = surface.medianPaperLuma;

    final corrRgb = Uint8List(n * 3);
    final corrLuma = Uint8List(n);
    final invW = w > 1 ? (cols - 1) / (w - 1) : 0.0;
    final invH = h > 1 ? (rows - 1) / (h - 1) : 0.0;
    final (tileX0, tileX1, tileFx) = _precomputeTileX(w, cols, invW);
    final glareLo = medianPaperLuma * 1.08;
    final glareHi = medianPaperLuma * 1.24;
    final wbR = wb.$1;
    final wbG = wb.$2;
    final wbB = wb.$3;

    for (var y = 0; y < h; y++) {
      final gy = y * invH;
      var y0 = gy.toInt();
      if (y0 < 0) {
        y0 = 0;
      } else if (y0 >= rows) {
        y0 = rows - 1;
      }
      final y1 = y0 + 1 < rows ? y0 + 1 : y0;
      final fy = gy - y0;
      final oneMinusFy = 1.0 - fy;
      final rowOff0 = y0 * cols;
      final rowOff1 = y1 * cols;
      final rowStart = y * w;

      for (var x = 0; x < w; x++) {
        final x0 = tileX0[x];
        final x1 = tileX1[x];
        final fx = tileFx[x];
        final oneMinusFx = 1.0 - fx;

        final w00 = oneMinusFx * oneMinusFy;
        final w10 = fx * oneMinusFy;
        final w01 = oneMinusFx * fy;
        final w11 = fx * fy;

        final localBg = tileLuma[rowOff0 + x0] * w00 +
            tileLuma[rowOff0 + x1] * w10 +
            tileLuma[rowOff1 + x0] * w01 +
            tileLuma[rowOff1 + x1] * w11;

        final i = rowStart + x;
        final p = i * 4;
        final r = src[p];
        final g = src[p + 1];
        final b = src[p + 2];
        final pxLuma = luma[i].toDouble();

        final maxC = r > g ? (r > b ? r : b) : (g > b ? g : b);
        final minC = r < g ? (r < b ? r : b) : (g < b ? g : b);
        final pxChroma = (maxC - minC).toDouble();

        final wr = r * wbR;
        final wg = g * wbG;
        final wbBlue = b * wbB;
        final wy = 0.299 * wr + 0.587 * wg + 0.114 * wbBlue;

        // Smooth continuous glare weight (0 = normal, 1 = specular hotspot).
        final double glareW;
        if (localBg > glareLo && pxLuma > 195.0 && pxChroma < 52.0) {
          glareW = _smoothstep(glareLo, glareHi, localBg) *
              _smoothstep(195.0, 222.0, pxLuma) *
              (1.0 - _smoothstep(28.0, 52.0, pxChroma));
        } else {
          glareW = 0.0;
        }
        final targetWhite = 244.0 - 10.0 * glareW;

        final rawGain = targetWhite / (localBg > 75.0 ? localBg : 75.0);
        final inkProtect = _smoothstep(22.0, 88.0, wy);
        final double gain;
        if (rawGain >= 1.0) {
          final capped = rawGain < 1.85 ? rawGain : 1.85;
          gain = 1.0 + (capped - 1.0) * (0.20 + 0.80 * inkProtect);
        } else {
          final capped = rawGain > 0.72 ? rawGain : 0.72;
          gain = 1.0 - (1.0 - capped) * 0.85;
        }

        var outR = wr * gain;
        var outG = wg * gain;
        var outB = wbBlue * gain;

        // Smooth glare micro-contrast recovery for faint text in hotspots.
        if (glareW > 0.005) {
          final outYBefore = 0.299 * outR + 0.587 * outG + 0.114 * outB;
          if (outYBefore > 1.0) {
            final glareDelta = (wy - localBg) * 0.45 * glareW;
            var scale = (outYBefore + glareDelta) / outYBefore;
            if (scale < 0.4) {
              scale = 0.4;
            } else if (scale > 1.15) {
              scale = 1.15;
            }
            outR *= scale;
            outG *= scale;
            outB *= scale;
          }
        }

        final outY = 0.299 * outR + 0.587 * outG + 0.114 * outB;
        final maxOut = outR > outG
            ? (outR > outB ? outR : outB)
            : (outG > outB ? outG : outB);
        final minOut = outR < outG
            ? (outR < outB ? outR : outB)
            : (outG < outB ? outG : outB);
        final outChroma = maxOut - minOut;

        // Continuous gentle paper polish (neutralizes residual flat grain).
        final double paperW;
        if (outY > 218.0 && outChroma < 30.0) {
          paperW = _smoothstep(218.0, 246.0, outY) *
              (1.0 - _smoothstep(14.0, 30.0, outChroma));
        } else {
          paperW = 0.0;
        }
        if (paperW > 0.005 && outY > 1.0) {
          final blendY = outY + (targetWhite - outY) * (0.45 * paperW);
          final yScale = blendY / outY;
          final desat = 1.0 - 0.65 * paperW;
          outR = (outY + (outR - outY) * desat) * yScale;
          outG = (outY + (outG - outY) * desat) * yScale;
          outB = (outY + (outB - outY) * desat) * yScale;
        } else if (outY < 165.0 && outChroma < 36.0) {
          // Gentle neutral ink deepening (preserves colored stamps & portraits).
          final inkW = (1.0 - _smoothstep(70.0, 165.0, outY)) *
              (1.0 - _smoothstep(18.0, 36.0, outChroma));
          if (inkW > 0.005) {
            final inkScale = 1.0 - 0.16 * inkW;
            outR *= inkScale;
            outG *= inkScale;
            outB *= inkScale;
          }
        }

        final cr = outR < 0.0 ? 0 : (outR > 255.0 ? 255 : outR.round());
        final cg = outG < 0.0 ? 0 : (outG > 255.0 ? 255 : outG.round());
        final cb = outB < 0.0 ? 0 : (outB > 255.0 ? 255 : outB.round());
        final cIdx = i * 3;
        corrRgb[cIdx] = cr;
        corrRgb[cIdx + 1] = cg;
        corrRgb[cIdx + 2] = cb;
        corrLuma[i] = (cr * 77 + cg * 150 + cb * 29) >> 8;
      }
    }

    // Gentle noise-gated luminance unsharp mask to crisp up text without grain.
    final blurred = EdgeDetector.gaussianBlur5x5(corrLuma, w, h);

    final out = Uint8List(n * 4);
    for (var i = 0; i < n; i++) {
      final cIdx = i * 3;
      final p = i * 4;
      final diff = corrLuma[i] - blurred[i];
      if (diff <= 5 && diff >= -5) {
        out[p] = corrRgb[cIdx];
        out[p + 1] = corrRgb[cIdx + 1];
        out[p + 2] = corrRgb[cIdx + 2];
        out[p + 3] = 255;
      } else {
        final effective = diff > 0 ? diff - 5.5 : diff + 5.5;
        var delta = (effective * 0.48).round();
        if (delta > 18) {
          delta = 18;
        } else if (delta < -18) {
          delta = -18;
        }
        final sr = corrRgb[cIdx] + delta;
        final sg = corrRgb[cIdx + 1] + delta;
        final sb = corrRgb[cIdx + 2] + delta;
        out[p] = sr < 0 ? 0 : (sr > 255 ? 255 : sr);
        out[p + 1] = sg < 0 ? 0 : (sg > 255 ? 255 : sg);
        out[p + 2] = sb < 0 ? 0 : (sb > 255 ? 255 : sb);
        out[p + 3] = 255;
      }
    }

    return RgbaBuffer(bytes: out, width: w, height: h);
  }

  /// Illumination-leveled & contrast-stretched grayscale scan that removes
  /// uneven shadows so pages render like clean printed paper.
  static RgbaBuffer _applyGrayscale(RgbaBuffer source) {
    final w = source.width;
    final h = source.height;
    final n = w * h;
    final src = source.bytes;
    final luma = Uint8List(n);

    for (var i = 0; i < n; i++) {
      final p = i * 4;
      luma[i] = (src[p] * 77 + src[p + 1] * 150 + src[p + 2] * 29) >> 8;
    }

    final surface = _estimateLumaBackgroundSurface(src, luma, w, h);
    final cols = surface.cols;
    final rows = surface.rows;
    final tileLuma = surface.tileLuma;
    final invW = w > 1 ? (cols - 1) / (w - 1) : 0.0;
    final invH = h > 1 ? (rows - 1) / (h - 1) : 0.0;
    final (tileX0, tileX1, tileFx) = _precomputeTileX(w, cols, invW);

    final leveled = Uint8List(n);
    final hist = Int32List(256);

    for (var y = 0; y < h; y++) {
      final gy = y * invH;
      var y0 = gy.toInt();
      if (y0 < 0) {
        y0 = 0;
      } else if (y0 >= rows) {
        y0 = rows - 1;
      }
      final y1 = y0 + 1 < rows ? y0 + 1 : y0;
      final fy = gy - y0;
      final oneMinusFy = 1.0 - fy;
      final rowOff0 = y0 * cols;
      final rowOff1 = y1 * cols;
      final rowStart = y * w;

      for (var x = 0; x < w; x++) {
        final x0 = tileX0[x];
        final x1 = tileX1[x];
        final fx = tileFx[x];
        final oneMinusFx = 1.0 - fx;

        final w00 = oneMinusFx * oneMinusFy;
        final w10 = fx * oneMinusFy;
        final w01 = oneMinusFx * fy;
        final w11 = fx * fy;

        final bgLuma = tileLuma[rowOff0 + x0] * w00 +
            tileLuma[rowOff0 + x1] * w10 +
            tileLuma[rowOff1 + x0] * w01 +
            tileLuma[rowOff1 + x1] * w11;

        final idx = rowStart + x;
        final v = ((luma[idx] / bgLuma) * 246.0).round();
        final clamped = v < 0 ? 0 : (v > 255 ? 255 : v);
        leveled[idx] = clamped;
        hist[clamped]++;
      }
    }

    final lowTarget = (n * 0.01).round();
    final highTarget = (n * 0.96).round();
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
      final mapped = ((v - lowVal) * 255) ~/ span;
      lut[v] = mapped < 0 ? 0 : (mapped > 255 ? 255 : mapped);
    }

    final stretched = Uint8List(n);
    for (var i = 0; i < n; i++) {
      stretched[i] = lut[leveled[i]];
    }

    final blurred = EdgeDetector.gaussianBlur5x5(stretched, w, h);

    final out = Uint8List(n * 4);
    for (var i = 0; i < n; i++) {
      final sVal = stretched[i];
      final diff = sVal - blurred[i];
      final int g;
      if (diff <= 5 && diff >= -5) {
        g = sVal;
      } else {
        final effective = diff > 0 ? diff - 5.0 : diff + 5.0;
        var delta = (effective * 0.45).round();
        if (delta > 18) {
          delta = 18;
        } else if (delta < -18) {
          delta = -18;
        }
        final gv = sVal + delta;
        g = gv < 0 ? 0 : (gv > 255 ? 255 : gv);
      }
      final p = i * 4;
      out[p] = g;
      out[p + 1] = g;
      out[p + 2] = g;
      out[p + 3] = 255;
    }
    return RgbaBuffer(bytes: out, width: w, height: h);
  }

  /// Halo-free, high-contrast color scanner filter using the converged
  /// luminance-only paper illumination surface + global paper white-balance.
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

    final wb = _computeGlobalPaperWb(src, luma, n);
    final surface = _estimateLumaBackgroundSurface(src, luma, w, h);
    final cols = surface.cols;
    final rows = surface.rows;
    final tileLuma = surface.tileLuma;
    final invW = w > 1 ? (cols - 1) / (w - 1) : 0.0;
    final invH = h > 1 ? (rows - 1) / (h - 1) : 0.0;
    final (tileX0, tileX1, tileFx) = _precomputeTileX(w, cols, invW);
    final wbR = wb.$1;
    final wbG = wb.$2;
    final wbB = wb.$3;

    final corrRgb = Uint8List(n * 3);
    final corrLuma = Uint8List(n);

    for (var y = 0; y < h; y++) {
      final gy = y * invH;
      var y0 = gy.toInt();
      if (y0 < 0) {
        y0 = 0;
      } else if (y0 >= rows) {
        y0 = rows - 1;
      }
      final y1 = y0 + 1 < rows ? y0 + 1 : y0;
      final fy = gy - y0;
      final oneMinusFy = 1.0 - fy;
      final rowOff0 = y0 * cols;
      final rowOff1 = y1 * cols;
      final rowStart = y * w;

      for (var x = 0; x < w; x++) {
        final x0 = tileX0[x];
        final x1 = tileX1[x];
        final fx = tileFx[x];
        final oneMinusFx = 1.0 - fx;

        final w00 = oneMinusFx * oneMinusFy;
        final w10 = fx * oneMinusFy;
        final w01 = oneMinusFx * fy;
        final w11 = fx * fy;

        final bgLuma = tileLuma[rowOff0 + x0] * w00 +
            tileLuma[rowOff0 + x1] * w10 +
            tileLuma[rowOff1 + x0] * w01 +
            tileLuma[rowOff1 + x1] * w11;

        final i = rowStart + x;
        final p = i * 4;
        final wr = src[p] * wbR;
        final wg = src[p + 1] * wbG;
        final wbBlue = src[p + 2] * wbB;

        final rawGain = 253.0 / (bgLuma > 72.0 ? bgLuma : 72.0);
        final gain = rawGain < 2.25 ? rawGain : 2.25;

        final nr = _contrastCurve(wr * gain);
        final ng = _contrastCurve(wg * gain);
        final nb = _contrastCurve(wbBlue * gain);

        final gray = 0.299 * nr + 0.587 * ng + 0.114 * nb;
        final maxC = nr > ng ? (nr > nb ? nr : nb) : (ng > nb ? ng : nb);
        final minC = nr < ng ? (nr < nb ? nr : nb) : (ng < nb ? ng : nb);
        final chroma = maxC - minC;

        final double paperW;
        if (gray > 216.0 && chroma < 34.0) {
          paperW = _smoothstep(216.0, 248.0, gray) *
              (1.0 - _smoothstep(18.0, 34.0, chroma));
        } else {
          paperW = 0.0;
        }
        int cr;
        int cg;
        int cb;
        if (paperW > 0.01) {
          final target = gray + (255.0 - gray) * paperW;
          final desat = 1.0 - 0.72 * paperW;
          final dr = target + (nr - gray) * desat;
          final dg = target + (ng - gray) * desat;
          final db = target + (nb - gray) * desat;
          cr = dr < 0.0 ? 0 : (dr > 255.0 ? 255 : dr.round());
          cg = dg < 0.0 ? 0 : (dg > 255.0 ? 255 : dg.round());
          cb = db < 0.0 ? 0 : (db > 255.0 ? 255 : db.round());
        } else {
          final dr = gray + (nr - gray) * 1.12;
          final dg = gray + (ng - gray) * 1.12;
          final db = gray + (nb - gray) * 1.12;
          cr = dr < 0.0 ? 0 : (dr > 255.0 ? 255 : dr.round());
          cg = dg < 0.0 ? 0 : (dg > 255.0 ? 255 : dg.round());
          cb = db < 0.0 ? 0 : (db > 255.0 ? 255 : db.round());
        }

        final cIdx = i * 3;
        corrRgb[cIdx] = cr;
        corrRgb[cIdx + 1] = cg;
        corrRgb[cIdx + 2] = cb;
        corrLuma[i] = (cr * 77 + cg * 150 + cb * 29) >> 8;
      }
    }

    final blurred = EdgeDetector.gaussianBlur5x5(corrLuma, w, h);

    final out = Uint8List(n * 4);
    for (var i = 0; i < n; i++) {
      final cIdx = i * 3;
      final p = i * 4;
      final diff = corrLuma[i] - blurred[i];
      if (diff <= 5 && diff >= -5) {
        out[p] = corrRgb[cIdx];
        out[p + 1] = corrRgb[cIdx + 1];
        out[p + 2] = corrRgb[cIdx + 2];
        out[p + 3] = 255;
      } else {
        final effective = diff > 0 ? diff - 5.5 : diff + 5.5;
        var delta = (effective * 0.45).round();
        if (delta > 18) {
          delta = 18;
        } else if (delta < -18) {
          delta = -18;
        }
        final sr = corrRgb[cIdx] + delta;
        final sg = corrRgb[cIdx + 1] + delta;
        final sb = corrRgb[cIdx + 2] + delta;
        out[p] = sr < 0 ? 0 : (sr > 255 ? 255 : sr);
        out[p + 1] = sg < 0 ? 0 : (sg > 255 ? 255 : sg);
        out[p + 2] = sb < 0 ? 0 : (sb > 255 ? 255 : sb);
        out[p + 3] = 255;
      }
    }

    return RgbaBuffer(bytes: out, width: w, height: h);
  }

  static (Int32List, Int32List, Float32List) _precomputeTileX(
    int w,
    int cols,
    double invW,
  ) {
    final x0Arr = Int32List(w);
    final x1Arr = Int32List(w);
    final fxArr = Float32List(w);
    for (var x = 0; x < w; x++) {
      final gx = x * invW;
      var x0 = gx.toInt();
      if (x0 < 0) {
        x0 = 0;
      } else if (x0 >= cols) {
        x0 = cols - 1;
      }
      x0Arr[x] = x0;
      x1Arr[x] = x0 + 1 < cols ? x0 + 1 : x0;
      fxArr[x] = gx - x0;
    }
    return (x0Arr, x1Arr, fxArr);
  }

  static double _smoothstep(double edge0, double edge1, double x) {
    if (x <= edge0) return 0.0;
    if (x >= edge1) return 1.0;
    final span = edge1 - edge0;
    if (span <= 1e-6) return 1.0;
    final t = (x - edge0) / span;
    return t * t * (3.0 - 2.0 * t);
  }

  static (double, double, double) _computeGlobalPaperWb(
    Uint8List src,
    Uint8List luma,
    int n,
  ) {
    final hist = Int32List(256);
    for (var i = 0; i < n; i++) {
      hist[luma[i]]++;
    }
    final p70Target = (n * 0.70).round();
    var p70 = 160;
    var acc = 0;
    for (var v = 0; v < 256; v++) {
      acc += hist[v];
      if (acc >= p70Target) {
        p70 = v;
        break;
      }
    }

    final cutoff = math.max(120, p70);
    var sumR = 0.0;
    var sumG = 0.0;
    var sumB = 0.0;
    var count = 0;

    for (var i = 0; i < n; i++) {
      final y = luma[i];
      if (y < cutoff || y > 248) continue;
      final p = i * 4;
      final r = src[p];
      final g = src[p + 1];
      final b = src[p + 2];
      final maxC = r > g ? (r > b ? r : b) : (g > b ? g : b);
      final minC = r < g ? (r < b ? r : b) : (g < b ? g : b);
      if (maxC - minC < 58) {
        sumR += r;
        sumG += g;
        sumB += b;
        count++;
      }
    }

    final minSamples = math.max(32, n ~/ 200);
    if (count < minSamples) return (1.0, 1.0, 1.0);

    final avgR = sumR / count;
    final avgG = sumG / count;
    final avgB = sumB / count;
    final avgGray = (avgR + avgG + avgB) / 3.0;
    if (avgR <= 1.0 || avgG <= 1.0 || avgB <= 1.0) {
      return (1.0, 1.0, 1.0);
    }

    final wbR = (1.0 + ((avgGray / avgR) - 1.0) * 0.85).clamp(0.82, 1.24);
    final wbG = (1.0 + ((avgGray / avgG) - 1.0) * 0.85).clamp(0.82, 1.24);
    final wbB = (1.0 + ((avgGray / avgB) - 1.0) * 0.85).clamp(0.82, 1.24);
    return (wbR, wbG, wbB);
  }

  static _LumaSurface _estimateLumaBackgroundSurface(
    Uint8List src,
    Uint8List luma,
    int w,
    int h,
  ) {
    final tileSize = math.max(12, math.min(w, h) ~/ 14);
    final cols = math.max(1, (w + tileSize - 1) ~/ tileSize);
    final rows = math.max(1, (h + tileSize - 1) ~/ tileSize);
    final numTiles = cols * rows;

    final tileLuma = Float32List(numTiles);
    final tileChroma = Float32List(numTiles);
    final hist = Int32List(64);
    final step = math.max(1, tileSize ~/ 10);

    final allLumas = <double>[];
    for (var gy = 0; gy < rows; gy++) {
      final y0 = gy * tileSize;
      final y1 = math.min(h, y0 + tileSize);
      for (var gx = 0; gx < cols; gx++) {
        final x0 = gx * tileSize;
        final x1 = math.min(w, x0 + tileSize);

        hist.fillRange(0, 64, 0);
        var count = 0;
        for (var y = y0; y < y1; y += step) {
          final row = y * w;
          for (var x = x0; x < x1; x += step) {
            hist[luma[row + x] >> 2]++;
            count++;
          }
        }

        final target = (count * 0.80).round();
        var acc = 0;
        var thresh = 0;
        for (var b = 0; b < 64; b++) {
          acc += hist[b];
          if (acc >= target) {
            thresh = b << 2;
            break;
          }
        }

        var sumL = 0.0;
        var sumC = 0.0;
        var kept = 0;
        for (var y = y0; y < y1; y += step) {
          final row = y * w;
          for (var x = x0; x < x1; x += step) {
            final idx = row + x;
            final lv = luma[idx];
            if (lv >= thresh) {
              final p = idx * 4;
              final r = src[p];
              final g = src[p + 1];
              final b = src[p + 2];
              final maxC = r > g ? (r > b ? r : b) : (g > b ? g : b);
              final minC = r < g ? (r < b ? r : b) : (g < b ? g : b);
              sumL += lv;
              sumC += (maxC - minC);
              kept++;
            }
          }
        }

        final tIdx = gy * cols + gx;
        if (kept > 0) {
          final tl = sumL / kept;
          tileLuma[tIdx] = tl;
          tileChroma[tIdx] = sumC / kept;
          allLumas.add(tl);
        } else {
          tileLuma[tIdx] = 128.0;
          tileChroma[tIdx] = 0.0;
        }
      }
    }

    allLumas.sort();
    final globalPaperLuma = allLumas.isEmpty
        ? 200.0
        : allLumas[
            (allLumas.length * 0.75).round().clamp(0, allLumas.length - 1)];
    final darkCutoff = math.max(65.0, globalPaperLuma * 0.42);

    final valid = Uint8List(numTiles);
    var validCount = 0;
    final validLumas = <double>[];
    for (var i = 0; i < numTiles; i++) {
      if (tileChroma[i] <= 45.0 && tileLuma[i] >= darkCutoff) {
        valid[i] = 1;
        validCount++;
        validLumas.add(tileLuma[i]);
      }
    }

    // Bridge dark photos, portraits, or colored headers until full convergence.
    if (validCount > 0 && validCount < numTiles) {
      final nextValid = Uint8List.fromList(valid);
      final nextLuma = Float32List.fromList(tileLuma);
      final maxPasses = cols + rows;

      for (var pass = 0; pass < maxPasses; pass++) {
        var changed = false;
        for (var gy = 0; gy < rows; gy++) {
          for (var gx = 0; gx < cols; gx++) {
            final tIdx = gy * cols + gx;
            if (valid[tIdx] != 0) continue;

            var sL = 0.0;
            var nCount = 0;
            for (var dy = -1; dy <= 1; dy++) {
              final ny = gy + dy;
              if (ny < 0 || ny >= rows) continue;
              for (var dx = -1; dx <= 1; dx++) {
                if (dx == 0 && dy == 0) continue;
                final nx = gx + dx;
                if (nx < 0 || nx >= cols) continue;
                final nIdx = ny * cols + nx;
                if (valid[nIdx] != 0) {
                  sL += tileLuma[nIdx];
                  nCount++;
                }
              }
            }
            if (nCount > 0) {
              nextLuma[tIdx] = sL / nCount;
              nextValid[tIdx] = 1;
              changed = true;
            }
          }
        }
        valid.setAll(0, nextValid);
        tileLuma.setAll(0, nextLuma);
        if (!changed) break;
      }
    }

    // Three passes of separable 3-tap [1, 2, 1]/4 smoothing on luminance grid.
    final tmpL = Float32List(numTiles);
    for (var pass = 0; pass < 3; pass++) {
      for (var gy = 0; gy < rows; gy++) {
        final row = gy * cols;
        for (var gx = 0; gx < cols; gx++) {
          final xm = gx > 0 ? gx - 1 : 0;
          final xp = gx + 1 < cols ? gx + 1 : gx;
          tmpL[row + gx] = (tileLuma[row + xm] +
                  2.0 * tileLuma[row + gx] +
                  tileLuma[row + xp]) *
              0.25;
        }
      }
      for (var gy = 0; gy < rows; gy++) {
        final ym = (gy > 0 ? gy - 1 : 0) * cols;
        final y0 = gy * cols;
        final yp = (gy + 1 < rows ? gy + 1 : gy) * cols;
        for (var gx = 0; gx < cols; gx++) {
          tileLuma[y0 + gx] =
              (tmpL[ym + gx] + 2.0 * tmpL[y0 + gx] + tmpL[yp + gx]) * 0.25;
        }
      }
    }

    final minFloor = math.max(65.0, globalPaperLuma * 0.40);
    for (var i = 0; i < numTiles; i++) {
      if (tileLuma[i] < minFloor) tileLuma[i] = minFloor;
    }

    validLumas.sort();
    final medianPaperLuma = validLumas.isNotEmpty
        ? validLumas[validLumas.length >> 1]
        : (allLumas.isNotEmpty ? allLumas[allLumas.length >> 1] : 190.0);

    return _LumaSurface(
      cols: cols,
      rows: rows,
      tileLuma: tileLuma,
      medianPaperLuma: medianPaperLuma,
    );
  }

  static double _contrastCurve(double v) {
    // Linear stretch mapping [12..244] -> [0..255].
    final scaled = (v - 12.0) * (255.0 / 232.0);
    return scaled < 0.0 ? 0.0 : (scaled > 255.0 ? 255.0 : scaled);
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

class _LumaSurface {
  const _LumaSurface({
    required this.cols,
    required this.rows,
    required this.tileLuma,
    required this.medianPaperLuma,
  });

  final int cols;
  final int rows;
  final Float32List tileLuma;
  final double medianPaperLuma;
}
