import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import '../models/document_type.dart';
import '../models/frame_detection_result.dart';
import '../models/normalized_quad.dart';
import 'edge_detector.dart';
import 'frame_converter.dart';
import 'perspective_transformer.dart';

/// Pure-Dart quadrilateral document detector supporting sharp-cornered paper as
/// well as rounded-corner ID cards and passports.
class QuadDetector {
  const QuadDetector._();

  /// Detects the highest-confidence document quadrilateral in [frame].
  static FrameDetectionResult detect(
    GrayscaleFrame frame, {
    DocumentType documentType = DocumentType.auto,
    double minSharpnessScore = 18.0,
  }) {
    final stopwatch = Stopwatch()..start();
    final edgeData = EdgeDetector.process(frame);
    final w = frame.width;
    final h = frame.height;
    final frameSize = Size(w.toDouble(), h.toDouble());

    final candidates = <NormalizedQuad>[];

    // Extract candidate quads from Canny closed edges, Otsu bright mask, and
    // Otsu dark mask.
    _extractCandidatesFromMask(
      edgeData.cannyClosed,
      w,
      h,
      candidates,
      allowBorderTouching: false,
    );
    _extractCandidatesFromMask(
      edgeData.otsuLightMask,
      w,
      h,
      candidates,
      allowBorderTouching: false,
    );
    _extractCandidatesFromMask(
      edgeData.otsuDarkMask,
      w,
      h,
      candidates,
      allowBorderTouching: false,
    );

    final selection = _selectBestQuad(
      candidates,
      frameSize: frameSize,
      documentType: documentType,
      gradMag: edgeData.gradMag,
      gradX: edgeData.gradX,
      gradY: edgeData.gradY,
      luma: frame.luma,
    );

    stopwatch.stop();

    final bestQuad = selection.bestQuad;
    final bestScore = selection.bestScore;
    final largestSmallQuad = selection.largestSmallQuad;

    // Determine actionable guidance hint.
    ScanGuidanceHint hint;
    if (edgeData.meanBrightness < 36.0 && bestQuad == null) {
      hint = ScanGuidanceHint.tooDark;
    } else if (bestQuad != null && bestScore >= 0.38) {
      if (edgeData.sharpnessScore < minSharpnessScore) {
        hint = ScanGuidanceHint.holdStillBlur;
      } else {
        hint = ScanGuidanceHint.holdSteady;
      }
    } else if (largestSmallQuad != null) {
      hint = ScanGuidanceHint.moveCloser;
    } else {
      hint = ScanGuidanceHint.searching;
    }

    return FrameDetectionResult(
      quad: bestScore >= 0.38 ? bestQuad : null,
      confidence: bestScore >= 0.38 ? bestScore : 0.0,
      sharpnessScore: edgeData.sharpnessScore,
      meanBrightness: edgeData.meanBrightness,
      hint: hint,
      processingTimeMs: stopwatch.elapsedMilliseconds,
    );
  }

  /// High-accuracy multi-channel RGB + grayscale quad detection and sub-pixel
  /// 1D normal-profile edge refinement on an upright [RgbaBuffer].
  static FrameDetectionResult detectFromRgba(
    RgbaBuffer rgba, {
    DocumentType documentType = DocumentType.auto,
    NormalizedQuad? hintQuad,
    double minSharpnessScore = 0.0,
  }) {
    final stopwatch = Stopwatch()..start();

    if (hintQuad != null && hintQuad.isStructurallyValid()) {
      final fast = _refineQuadInternal(
        rgba,
        hintQuad,
        documentType: documentType,
        searchFraction: 0.045,
      );
      if (fast.succeeded &&
          fast.matchedSides == 4 &&
          fast.quad.area >= documentType.minAreaFraction) {
        stopwatch.stop();
        return FrameDetectionResult(
          quad: fast.quad,
          confidence: 0.90,
          sharpnessScore: minSharpnessScore,
          meanBrightness: 128.0,
          hint: ScanGuidanceHint.holdSteady,
          processingTimeMs: stopwatch.elapsedMilliseconds,
        );
      }
    }

    // Downsample upright RGBA to maxDimension=360 for both luma & packed RGB.
    const maxDim = 360;
    final srcW = rgba.width;
    final srcH = rgba.height;
    final maxSide = math.max(srcW, srcH);
    final scale = maxSide > maxDim ? maxDim / maxSide : 1.0;
    final dw = math.max(16, (srcW * scale).round());
    final dh = math.max(16, (srcH * scale).round());
    final dn = dw * dh;

    final luma = Uint8List(dn);
    final rgb = Uint8List(dn * 3);
    final srcBytes = rgba.bytes;

    for (var dy = 0; dy < dh; dy++) {
      final sy = ((dy + 0.5) * srcH / dh).floor().clamp(0, srcH - 1);
      final srcRow = sy * srcW * 4;
      final dstRow = dy * dw;
      for (var dx = 0; dx < dw; dx++) {
        final sx = ((dx + 0.5) * srcW / dw).floor().clamp(0, srcW - 1);
        final sIdx = srcRow + sx * 4;
        final r = srcBytes[sIdx];
        final g = srcBytes[sIdx + 1];
        final b = srcBytes[sIdx + 2];
        final outIdx = dstRow + dx;
        luma[outIdx] = (r * 77 + g * 150 + b * 29) >> 8;
        final rgbIdx = outIdx * 3;
        rgb[rgbIdx] = r;
        rgb[rgbIdx + 1] = g;
        rgb[rgbIdx + 2] = b;
      }
    }

    final gray = GrayscaleFrame(luma: luma, width: dw, height: dh);
    final edgeData = EdgeDetector.process(gray);
    final colorMasks = EdgeDetector.buildPaperMasksFromRgb(rgb, dw, dh);

    // Combine luminance and RGB Sobel gradients so chromatic paper-on-desk
    // borders score strongly even when grayscale brightness is close.
    final combinedMag = Uint8List(dn);
    final combinedGx = Int16List(dn);
    final combinedGy = Int16List(dn);
    for (var i = 0; i < dn; i++) {
      if (colorMasks.colorGradMag[i] > edgeData.gradMag[i]) {
        combinedMag[i] = colorMasks.colorGradMag[i];
        combinedGx[i] = colorMasks.colorGx[i];
        combinedGy[i] = colorMasks.colorGy[i];
      } else {
        combinedMag[i] = edgeData.gradMag[i];
        combinedGx[i] = edgeData.gradX[i];
        combinedGy[i] = edgeData.gradY[i];
      }
    }

    final candidates = <NormalizedQuad>[];
    _extractCandidatesFromMask(
      edgeData.cannyClosed,
      dw,
      dh,
      candidates,
      allowBorderTouching: false,
    );
    _extractCandidatesFromMask(
      edgeData.otsuLightMask,
      dw,
      dh,
      candidates,
      allowBorderTouching: false,
    );
    _extractCandidatesFromMask(
      edgeData.otsuDarkMask,
      dw,
      dh,
      candidates,
      allowBorderTouching: false,
    );
    _extractCandidatesFromMask(
      colorMasks.paperWhitenessMask,
      dw,
      dh,
      candidates,
      allowBorderTouching: false,
    );
    _extractCandidatesFromMask(
      colorMasks.borderContrastMask,
      dw,
      dh,
      candidates,
      allowBorderTouching: false,
    );

    if (hintQuad != null && hintQuad.isStructurallyValid()) {
      candidates.add(hintQuad.clamp());
    }

    final selection = _selectBestQuad(
      candidates,
      frameSize: Size(dw.toDouble(), dh.toDouble()),
      documentType: documentType,
      gradMag: combinedMag,
      gradX: combinedGx,
      gradY: combinedGy,
      luma: luma,
    );

    NormalizedQuad? chosen =
        selection.bestScore >= 0.38 ? selection.bestQuad : hintQuad;
    if (chosen != null) {
      chosen = refineQuad(
        rgba,
        chosen,
        documentType: documentType,
      );
    }

    stopwatch.stop();

    final hasLock = chosen != null && selection.bestScore >= 0.38;
    ScanGuidanceHint hint;
    if (edgeData.meanBrightness < 36.0 && !hasLock) {
      hint = ScanGuidanceHint.tooDark;
    } else if (hasLock) {
      hint = edgeData.sharpnessScore < minSharpnessScore
          ? ScanGuidanceHint.holdStillBlur
          : ScanGuidanceHint.holdSteady;
    } else if (selection.largestSmallQuad != null) {
      hint = ScanGuidanceHint.moveCloser;
    } else {
      hint = ScanGuidanceHint.searching;
    }

    return FrameDetectionResult(
      quad: chosen,
      confidence: hasLock ? selection.bestScore : 0.0,
      sharpnessScore: edgeData.sharpnessScore,
      meanBrightness: edgeData.meanBrightness,
      hint: hint,
      processingTimeMs: stopwatch.elapsedMilliseconds,
    );
  }

  /// Refines [initialQuad] onto the exact physical document border using 1D
  /// normal-profile directional color gradients and outlier-resistant IRLS line
  /// fitting on a virtual higher-resolution (`maxDimension: 640`) coordinate
  /// space sampled directly from [rgba].
  static NormalizedQuad refineQuad(
    RgbaBuffer rgba,
    NormalizedQuad initialQuad, {
    DocumentType documentType = DocumentType.auto,
  }) {
    return _refineQuadInternal(
      rgba,
      initialQuad,
      documentType: documentType,
      searchFraction: 0.022,
    ).quad;
  }

  static ({NormalizedQuad quad, int matchedSides, bool succeeded})
      _refineQuadInternal(
    RgbaBuffer rgba,
    NormalizedQuad initialQuad, {
    DocumentType documentType = DocumentType.auto,
    double searchFraction = 0.022,
  }) {
    if (!initialQuad.isConvex) {
      return (quad: initialQuad, matchedSides: 0, succeeded: false);
    }

    const maxDim = 640;
    final srcW = rgba.width;
    final srcH = rgba.height;
    if (srcW < 16 || srcH < 16) {
      return (quad: initialQuad, matchedSides: 0, succeeded: false);
    }
    final maxSide = math.max(srcW, srcH);
    final scale = maxSide > maxDim ? maxDim / maxSide : 1.0;
    final rw = math.max(32, (srcW * scale).round());
    final rh = math.max(32, (srcH * scale).round());
    final scaleX = srcW / rw;
    final scaleY = srcH / rh;
    final srcBytes = rgba.bytes;

    int sampleOffset(double vx, double vy) {
      var sx = ((vx + 0.5) * scaleX).toInt();
      if (sx < 0) {
        sx = 0;
      } else if (sx >= srcW) {
        sx = srcW - 1;
      }
      var sy = ((vy + 0.5) * scaleY).toInt();
      if (sy < 0) {
        sy = 0;
      } else if (sy >= srcH) {
        sy = srcH - 1;
      }
      return (sy * srcW + sx) * 4;
    }

    final clampedInit = initialQuad.clamp();
    final pts = clampedInit.scaleToSize(Size(rw.toDouble(), rh.toDouble()));

    // Estimate dominant interior color (e.g. paper surface) from central 50%.
    final sampleR = <int>[];
    final sampleG = <int>[];
    final sampleB = <int>[];
    for (var gy = 0; gy < 7; gy++) {
      final v = 0.25 + 0.50 * (gy / 6.0);
      for (var gx = 0; gx < 7; gx++) {
        final u = 0.25 + 0.50 * (gx / 6.0);
        final top = Offset.lerp(pts[0], pts[1], u)!;
        final bot = Offset.lerp(pts[3], pts[2], u)!;
        final p = Offset.lerp(top, bot, v)!;
        final idx = sampleOffset(p.dx, p.dy);
        sampleR.add(srcBytes[idx]);
        sampleG.add(srcBytes[idx + 1]);
        sampleB.add(srcBytes[idx + 2]);
      }
    }
    sampleR.sort();
    sampleG.sort();
    sampleB.sort();
    // Use 65th percentile to favor clean paper over dark text lines inside.
    final qIdx = (sampleR.length * 0.65).round().clamp(0, sampleR.length - 1);
    final intR = sampleR[qIdx];
    final intG = sampleG[qIdx];
    final intB = sampleB[qIdx];

    final cx = (pts[0].dx + pts[1].dx + pts[2].dx + pts[3].dx) * 0.25;
    final cy = (pts[0].dy + pts[1].dy + pts[2].dy + pts[3].dy) * 0.25;

    final minDim = math.min(rw, rh);
    final maxRange = searchFraction > 0.03 ? 28 : 14;
    final range = (minDim * searchFraction).round().clamp(4, maxRange);

    const numSamples = 36;
    final refinedStarts = <Offset>[];
    final refinedEnds = <Offset>[];
    var matchedSides = 0;

    for (var side = 0; side < 4; side++) {
      final a = pts[side];
      final b = pts[(side + 1) % 4];
      final edge = b - a;
      final len = edge.distance;
      if (len < 12.0) {
        return (
          quad: initialQuad,
          matchedSides: matchedSides,
          succeeded: false
        );
      }

      // Unit normal pointing inward toward quad centroid.
      var nx = -edge.dy / len;
      var ny = edge.dx / len;
      final midX = (a.dx + b.dx) * 0.5;
      final midY = (a.dy + b.dy) * 0.5;
      if ((cx - midX) * nx + (cy - midY) * ny < 0) {
        nx = -nx;
        ny = -ny;
      }

      final sampleTs = <double>[];
      final sampleDs = <double>[];

      for (var s = 0; s < numSamples; s++) {
        final t = 0.10 + 0.80 * (s / (numSamples - 1));
        final px = a.dx + edge.dx * t;
        final py = a.dy + edge.dy * t;

        var bestOffset = 0.0;
        var bestStrength = 0.0;
        var peakFound = false;

        // Walk strictly outside-to-inside and lock onto the outermost
        // paper-to-background transition so interior dark text never steals it.
        for (var d = -range; d <= range; d++) {
          final inX = px + (d + 2) * nx;
          final inY = py + (d + 2) * ny;
          final outX = px + (d - 2) * nx;
          final outY = py + (d - 2) * ny;

          if (inX < 0 ||
              inX >= rw ||
              inY < 0 ||
              inY >= rh ||
              outX < 0 ||
              outX >= rw ||
              outY < 0 ||
              outY >= rh) {
            continue;
          }

          final inIdx = sampleOffset(inX, inY);
          final outIdx = sampleOffset(outX, outY);

          final ir = srcBytes[inIdx];
          final ig = srcBytes[inIdx + 1];
          final ib = srcBytes[inIdx + 2];
          final or = srcBytes[outIdx];
          final og = srcBytes[outIdx + 1];
          final ob = srcBytes[outIdx + 2];

          final step =
              ((ir - or).abs() + (ig - og).abs() + (ib - ob).abs()) / 3.0;
          final distIn =
              (ir - intR).abs() + (ig - intG).abs() + (ib - intB).abs();
          final distOut =
              (or - intR).abs() + (og - intG).abs() + (ob - intB).abs();

          if (step >= 10.0 && distOut > 32 && distIn < distOut * 0.70) {
            final proxWeight = 1.0 - 0.25 * (d.abs() / range);
            final score = step * proxWeight;
            if (score > bestStrength) {
              bestStrength = score;
              bestOffset = d.toDouble();
              if (bestStrength >= 14.0) {
                peakFound = true;
              }
            } else if (peakFound && score < bestStrength * 0.60) {
              break;
            }
          } else if (peakFound && step < bestStrength * 0.60) {
            break;
          }
        }

        if (bestStrength >= 14.0) {
          sampleTs.add(t);
          sampleDs.add(bestOffset);
        }
      }

      if (sampleTs.length >= 12) {
        matchedSides++;
        final fit = _fitRobustLineOffset(sampleTs, sampleDs);
        final d0 = fit.$1;
        final d1 = fit.$2;
        refinedStarts.add(Offset(a.dx + d0 * nx, a.dy + d0 * ny));
        refinedEnds.add(Offset(b.dx + d1 * nx, b.dy + d1 * ny));
      } else {
        refinedStarts.add(a);
        refinedEnds.add(b);
      }
    }

    // Intersect the 4 refined lines to recover crisp corners.
    final cornersPx = <Offset>[];
    for (var i = 0; i < 4; i++) {
      final prev = (i + 3) % 4;
      final inter = _intersectLines(
        refinedStarts[prev],
        refinedEnds[prev],
        refinedStarts[i],
        refinedEnds[i],
      );
      if (inter == null ||
          !inter.dx.isFinite ||
          !inter.dy.isFinite ||
          inter.dx < -rw * 0.04 ||
          inter.dx > rw * 1.04 ||
          inter.dy < -rh * 0.04 ||
          inter.dy > rh * 1.04) {
        return (
          quad: initialQuad,
          matchedSides: matchedSides,
          succeeded: false
        );
      }
      cornersPx.add(inter);
    }

    final norm = <Offset>[
      for (final p in cornersPx)
        Offset((p.dx / rw).clamp(0.0, 1.0), (p.dy / rh).clamp(0.0, 1.0)),
    ];
    final refinedQuad = NormalizedQuad(
      topLeft: norm[0],
      topRight: norm[1],
      bottomRight: norm[2],
      bottomLeft: norm[3],
    );

    if (!refinedQuad.isStructurallyValid(
      minArea: 0.02,
      minAngleDeg: 40.0,
      maxAngleDeg: 145.0,
    )) {
      return (quad: initialQuad, matchedSides: matchedSides, succeeded: false);
    }

    final initArea = clampedInit.area;
    final refArea = refinedQuad.area;
    final minAreaRatio = searchFraction > 0.03 ? 0.80 : 0.84;
    final maxAreaRatio = searchFraction > 0.03 ? 1.18 : 1.12;
    if (initArea > 0.0 &&
        (refArea < initArea * minAreaRatio ||
            refArea > initArea * maxAreaRatio)) {
      return (quad: initialQuad, matchedSides: matchedSides, succeeded: false);
    }

    // Subtle inward anti-fringe inset (0.2% - 0.35%) so the 1-2px anti-aliased
    // dark edge transition between paper and desk never leaks into the crop.
    final insetFrac = (documentType == DocumentType.idCard ||
            documentType == DocumentType.passport)
        ? 0.002
        : 0.0035;
    final normCenter = Offset(
      (refinedQuad.topLeft.dx +
              refinedQuad.topRight.dx +
              refinedQuad.bottomRight.dx +
              refinedQuad.bottomLeft.dx) *
          0.25,
      (refinedQuad.topLeft.dy +
              refinedQuad.topRight.dy +
              refinedQuad.bottomRight.dy +
              refinedQuad.bottomLeft.dy) *
          0.25,
    );

    Offset insetCorner(Offset c) {
      final onEdge =
          c.dx <= 0.002 || c.dx >= 0.998 || c.dy <= 0.002 || c.dy >= 0.998;
      if (onEdge) return c;
      return Offset.lerp(c, normCenter, insetFrac)!;
    }

    return (
      quad: NormalizedQuad(
        topLeft: insetCorner(refinedQuad.topLeft),
        topRight: insetCorner(refinedQuad.topRight),
        bottomRight: insetCorner(refinedQuad.bottomRight),
        bottomLeft: insetCorner(refinedQuad.bottomLeft),
      ),
      matchedSides: matchedSides,
      succeeded: true,
    );
  }

  /// Fits `d(t) = intercept + slope * (t - 0.5)` robustly using median + MAD
  /// trimmed IRLS and returns `(d(0), d(1))`.
  static (double, double) _fitRobustLineOffset(
    List<double> ts,
    List<double> ds,
  ) {
    final sortedDs = List<double>.from(ds)..sort();
    final med = sortedDs[sortedDs.length >> 1];

    final absDevs = <double>[
      for (final d in ds) (d - med).abs(),
    ]..sort();
    final mad = absDevs[absDevs.length >> 1];
    final thresh1 = math.max(3.5, 2.2 * mad);

    final inliers = <int>[];
    for (var i = 0; i < ts.length; i++) {
      if ((ds[i] - med).abs() <= thresh1) {
        inliers.add(i);
      }
    }
    if (inliers.length < 4) {
      return (med, med);
    }

    (double, double) ols(List<int> idx) {
      var sumX = 0.0;
      var sumY = 0.0;
      var sumXX = 0.0;
      var sumXY = 0.0;
      for (final i in idx) {
        final x = ts[i] - 0.5;
        final y = ds[i];
        sumX += x;
        sumY += y;
        sumXX += x * x;
        sumXY += x * y;
      }
      final n = idx.length.toDouble();
      final denom = n * sumXX - sumX * sumX;
      if (denom.abs() < 1e-6) {
        final meanY = sumY / n;
        return (meanY, 0.0);
      }
      final slope = (n * sumXY - sumX * sumY) / denom;
      final intercept = (sumY - slope * sumX) / n;
      return (intercept, slope);
    }

    var (intercept, slope) = ols(inliers);

    // Second pass residual trim against fitted line.
    final resDevs = <double>[
      for (var i = 0; i < ts.length; i++)
        (ds[i] - (intercept + slope * (ts[i] - 0.5))).abs(),
    ]..sort();
    final resMad = resDevs[resDevs.length >> 1];
    final thresh2 = math.max(2.0, 1.8 * resMad);

    final refinedInliers = <int>[];
    for (var i = 0; i < ts.length; i++) {
      final err = (ds[i] - (intercept + slope * (ts[i] - 0.5))).abs();
      if (err <= thresh2) {
        refinedInliers.add(i);
      }
    }
    if (refinedInliers.length >= 4) {
      (intercept, slope) = ols(refinedInliers);
    }

    // Clamp slope to prevent wild extrapolation when points cluster on one half.
    slope = slope.clamp(-14.0, 14.0);
    final d0 = intercept - 0.5 * slope;
    final d1 = intercept + 0.5 * slope;
    return (d0, d1);
  }

  static _QuadSelection _selectBestQuad(
    List<NormalizedQuad> candidates, {
    required Size frameSize,
    required DocumentType documentType,
    required Uint8List gradMag,
    required Int16List gradX,
    required Int16List gradY,
    required Uint8List luma,
  }) {
    final w = frameSize.width.round();
    final h = frameSize.height.round();

    NormalizedQuad? bestQuad;
    var bestScore = 0.0;
    NormalizedQuad? largestSmallQuad;

    for (final quad in candidates) {
      if (!quad.isConvex) continue;
      final minAngle = quad.minInteriorAngleDegrees;
      final maxAngle = quad.maxInteriorAngleDegrees;
      if (minAngle < 42.0 || maxAngle > 142.0) continue;

      final area = quad.area;
      if (area > 0.96) continue; // Reject full-frame image border artifacts.

      if (area < documentType.minAreaFraction) {
        if (area >= 0.025 &&
            (largestSmallQuad == null || area > largestSmallQuad.area)) {
          largestSmallQuad = quad;
        }
        continue;
      }

      final edgeScore = _scoreEdgeSupport(
        quad,
        gradMag: gradMag,
        gradX: gradX,
        gradY: gradY,
        w: w,
        h: h,
        luma: luma,
      );
      if (edgeScore < 0.28) continue;

      // Rectangularity / perspective regularity bonus (ideal ~90 deg).
      final anglePenalty =
          ((90.0 - minAngle).abs() + (maxAngle - 90.0).abs()) / 120.0;
      final geometryScore = (1.0 - anglePenalty * 0.45).clamp(0.4, 1.0);

      // Gentle preference for larger, well-framed documents.
      final areaScore = math.min(1.0, math.sqrt(area / 0.35));

      // Soft aspect-ratio match when a specific DocumentType preset is chosen.
      var aspectScore = 1.0;
      final targetRatio = documentType.targetAspectRatio;
      if (targetRatio != null) {
        final estRatio = quad.estimatedAspectRatio(frameSize);
        // Compare against both portrait & landscape orientations of the card/page.
        final diffDirect = (estRatio - targetRatio).abs() / targetRatio;
        final invTarget = 1.0 / targetRatio;
        final diffRotated = (estRatio - invTarget).abs() / invTarget;
        final relDiff = math.min(diffDirect, diffRotated);
        aspectScore = (1.0 - relDiff * 0.65).clamp(0.45, 1.0);
      }

      final totalScore = (edgeScore * 0.62 +
              geometryScore * 0.17 +
              areaScore * 0.11 +
              aspectScore * 0.10)
          .clamp(0.0, 1.0);

      if (totalScore > bestScore) {
        bestScore = totalScore;
        bestQuad = quad;
      }
    }

    return _QuadSelection(
      bestQuad: bestQuad,
      bestScore: bestScore,
      largestSmallQuad: largestSmallQuad,
    );
  }

  static void _extractCandidatesFromMask(
    Uint8List mask,
    int w,
    int h,
    List<NormalizedQuad> outCandidates, {
    required bool allowBorderTouching,
  }) {
    final n = w * h;
    final visited = Uint8List(n);
    final queue = Int32List(n);
    final minBoxPixels = math.max(64, (n * 0.02).round());

    for (var start = 0; start < n; start++) {
      if (mask[start] == 0 || visited[start] != 0) continue;

      var head = 0;
      var tail = 0;
      queue[tail++] = start;
      visited[start] = 1;

      var minX = w;
      var maxX = 0;
      var minY = h;
      var maxY = 0;
      var touchesAllBorders = 0;
      var touchLeft = false;
      var touchRight = false;
      var touchTop = false;
      var touchBottom = false;

      final boundaryPts = <Offset>[];

      while (head < tail) {
        final cur = queue[head++];
        final cy = cur ~/ w;
        final cx = cur - cy * w;

        if (cx < minX) minX = cx;
        if (cx > maxX) maxX = cx;
        if (cy < minY) minY = cy;
        if (cy > maxY) maxY = cy;

        if (cx <= 1) touchLeft = true;
        if (cx >= w - 2) touchRight = true;
        if (cy <= 1) touchTop = true;
        if (cy >= h - 2) touchBottom = true;

        var isBoundary = cx == 0 || cx == w - 1 || cy == 0 || cy == h - 1;
        // 8-neighborhood flood fill + 4-neighborhood boundary test.
        for (var dy = -1; dy <= 1; dy++) {
          final ny = cy + dy;
          if (ny < 0 || ny >= h) continue;
          final nr = ny * w;
          for (var dx = -1; dx <= 1; dx++) {
            if (dx == 0 && dy == 0) continue;
            final nx = cx + dx;
            if (nx < 0 || nx >= w) continue;
            final nIdx = nr + nx;
            if (mask[nIdx] == 0) {
              if (dx == 0 || dy == 0) {
                isBoundary = true;
              }
            } else if (visited[nIdx] == 0) {
              visited[nIdx] = 1;
              queue[tail++] = nIdx;
            }
          }
        }

        if (isBoundary) {
          boundaryPts.add(Offset(cx.toDouble(), cy.toDouble()));
        }
      }

      if (touchLeft) touchesAllBorders++;
      if (touchRight) touchesAllBorders++;
      if (touchTop) touchesAllBorders++;
      if (touchBottom) touchesAllBorders++;
      if (!allowBorderTouching && touchesAllBorders >= 4) {
        continue; // Skip full-frame background component.
      }

      final boxArea = (maxX - minX + 1) * (maxY - minY + 1);
      if (boxArea < minBoxPixels || boundaryPts.length < 12) continue;

      final hull = _convexHull(boundaryPts);
      if (hull.length < 4) continue;

      final perimeter = _polygonPerimeter(hull);
      if (perimeter < 24.0) continue;

      // Candidate 1: Iterative Douglas-Peucker polygon approximation (ideal for
      // sharp-cornered sheets of paper).
      for (var factor = 0.015; factor <= 0.085; factor += 0.012) {
        final approx = _simplifyClosedPolygon(hull, perimeter * factor);
        if (approx.length == 4) {
          final norm = _normalizePoints(approx, w, h);
          if (norm != null) outCandidates.add(norm);
          break;
        }
      }

      // Candidate 2: 4-dominant-edge line intersection on finely simplified hull
      // (reconstructs exact geometric corners for rounded ID cards & passports).
      final fineHull = _simplifyClosedPolygon(hull, perimeter * 0.008);
      final lineQuad = _fitFourDominantLines(fineHull);
      if (lineQuad != null) {
        final norm = _normalizePoints(lineQuad, w, h);
        if (norm != null) outCandidates.add(norm);
      }

      // Candidate 3: Extreme diagonal 4-corner fallback on the convex hull.
      final extremeQuad = _extremeHullCorners(hull);
      if (extremeQuad != null) {
        final norm = _normalizePoints(extremeQuad, w, h);
        if (norm != null) outCandidates.add(norm);
      }
    }
  }

  static NormalizedQuad? _normalizePoints(List<Offset> pts, int w, int h) {
    if (pts.length != 4) return null;
    final scaled = <Offset>[];
    for (final p in pts) {
      if (!p.dx.isFinite || !p.dy.isFinite) return null;
      if (p.dx < -w * 0.08 ||
          p.dx > w * 1.08 ||
          p.dy < -h * 0.08 ||
          p.dy > h * 1.08) {
        return null;
      }
      scaled.add(
        Offset(
          (p.dx / w).clamp(0.0, 1.0),
          (p.dy / h).clamp(0.0, 1.0),
        ),
      );
    }
    return NormalizedQuad.fromUnorderedPoints(scaled);
  }

  /// Fits 4 dominant side lines around a convex polygon and intersects adjacent
  /// lines to recover crisp corners even when physical card corners are rounded.
  static List<Offset>? _fitFourDominantLines(List<Offset> poly) {
    final m = poly.length;
    if (m < 4) return null;
    if (m == 4) return poly;

    // Collect directed segments and merge nearly-collinear adjacent segments.
    final segs = <_HullSegment>[];
    for (var i = 0; i < m; i++) {
      final a = poly[i];
      final b = poly[(i + 1) % m];
      final len = (b - a).distance;
      if (len < 1.0) continue;
      final angle = math.atan2(b.dy - a.dy, b.dx - a.dx);
      segs.add(_HullSegment(a: a, b: b, length: len, angle: angle, order: i));
    }
    if (segs.length < 4) return null;

    // Sort by descending length and greedily pick 4 segments whose directions
    // are mutually separated by at least 32 degrees.
    final byLength = List<_HullSegment>.from(segs)
      ..sort((x, y) => y.length.compareTo(x.length));

    final chosen = <_HullSegment>[];
    const minAngleSep = 32.0 * math.pi / 180.0;

    for (final seg in byLength) {
      var distinct = true;
      for (final existing in chosen) {
        var diff = (seg.angle - existing.angle).abs();
        while (diff > math.pi) {
          diff = (2 * math.pi - diff).abs();
        }
        if (diff < minAngleSep) {
          distinct = false;
          break;
        }
      }
      if (distinct) {
        chosen.add(seg);
        if (chosen.length == 4) break;
      }
    }

    if (chosen.length != 4) return null;

    // Restore cyclic order around the hull before intersecting consecutive lines.
    chosen.sort((x, y) => x.order.compareTo(y.order));

    final corners = <Offset>[];
    for (var i = 0; i < 4; i++) {
      final s1 = chosen[i];
      final s2 = chosen[(i + 1) % 4];
      final inter = _intersectLines(s1.a, s1.b, s2.a, s2.b);
      if (inter == null) return null;
      corners.add(inter);
    }
    return corners;
  }

  static Offset? _intersectLines(Offset p1, Offset p2, Offset p3, Offset p4) {
    final x1 = p1.dx, y1 = p1.dy;
    final x2 = p2.dx, y2 = p2.dy;
    final x3 = p3.dx, y3 = p3.dy;
    final x4 = p4.dx, y4 = p4.dy;

    final denom = (x1 - x2) * (y3 - y4) - (y1 - y2) * (x3 - x4);
    if (denom.abs() < 1e-6) return null;

    final det1 = x1 * y2 - y1 * x2;
    final det2 = x3 * y4 - y3 * x4;
    final ix = (det1 * (x3 - x4) - (x1 - x2) * det2) / denom;
    final iy = (det1 * (y3 - y4) - (y1 - y2) * det2) / denom;
    return Offset(ix, iy);
  }

  static List<Offset>? _extremeHullCorners(List<Offset> hull) {
    if (hull.length < 4) return null;
    var cx = 0.0;
    var cy = 0.0;
    for (final p in hull) {
      cx += p.dx;
      cy += p.dy;
    }
    cx /= hull.length;
    cy /= hull.length;
    final center = Offset(cx, cy);

    // v0: furthest from centroid
    var v0 = hull.first;
    var maxD0 = -1.0;
    for (final p in hull) {
      final d = (p - center).distanceSquared;
      if (d > maxD0) {
        maxD0 = d;
        v0 = p;
      }
    }

    // v2: furthest from v0
    var v2 = hull.first;
    var maxD2 = -1.0;
    for (final p in hull) {
      final d = (p - v0).distanceSquared;
      if (d > maxD2) {
        maxD2 = d;
        v2 = p;
      }
    }

    final diag = v2 - v0;
    if (diag.distance < 4.0) return null;

    // v1 & v3: furthest positive & negative signed distance from diagonal v0->v2.
    Offset? v1;
    Offset? v3;
    var maxPos = 0.0;
    var maxNeg = 0.0;
    for (final p in hull) {
      final cross = diag.dx * (p.dy - v0.dy) - diag.dy * (p.dx - v0.dx);
      if (cross > maxPos) {
        maxPos = cross;
        v1 = p;
      } else if (-cross > maxNeg) {
        maxNeg = -cross;
        v3 = p;
      }
    }
    if (v1 == null || v3 == null) return null;
    return <Offset>[v0, v1, v2, v3];
  }

  /// Evaluates how strongly the 4 edges of [quad] align with distance-weighted
  /// Sobel gradients and exhibit consistent inside-vs-outside luminance contrast.
  static double _scoreEdgeSupport(
    NormalizedQuad quad, {
    required Uint8List gradMag,
    required Int16List gradX,
    required Int16List gradY,
    required int w,
    required int h,
    Uint8List? luma,
  }) {
    final pts = quad.scaleToSize(Size(w.toDouble(), h.toDouble()));
    final cx = (pts[0].dx + pts[1].dx + pts[2].dx + pts[3].dx) * 0.25;
    final cy = (pts[0].dy + pts[1].dy + pts[2].dy + pts[3].dy) * 0.25;

    const samplesPerSide = 28;
    var totalSideScore = 0.0;

    for (var side = 0; side < 4; side++) {
      final a = pts[side];
      final b = pts[(side + 1) % 4];
      final edgeVec = b - a;
      final edgeLen = edgeVec.distance;
      if (edgeLen < 4.0) return 0.0;

      // Unit normal pointing inward toward quad centroid.
      var nx = -edgeVec.dy / edgeLen;
      var ny = edgeVec.dx / edgeLen;
      final midX = (a.dx + b.dx) * 0.5;
      final midY = (a.dy + b.dy) * 0.5;
      if ((cx - midX) * nx + (cy - midY) * ny < 0) {
        nx = -nx;
        ny = -ny;
      }

      var supportedSamples = 0.0;
      var contrastSamples = 0.0;
      // Skip 8% near each corner so rounded ID card corners don't penalize the side!
      for (var s = 0; s < samplesPerSide; s++) {
        final t = 0.08 + 0.84 * (s / (samplesPerSide - 1));
        final fx = a.dx + edgeVec.dx * t;
        final fy = a.dy + edgeVec.dy * t;
        final px = fx.round();
        final py = fy.round();

        var bestAlignment = 0.0;
        for (var dy = -2; dy <= 2; dy++) {
          final sy = py + dy;
          if (sy < 1 || sy >= h - 1) continue;
          final row = sy * w;
          final absDy = dy.abs();
          for (var dx = -2; dx <= 2; dx++) {
            final sx = px + dx;
            if (sx < 1 || sx >= w - 1) continue;
            final idx = row + sx;
            final mag = gradMag[idx];
            if (mag < 22) continue;

            final gxi = gradX[idx].toDouble();
            final gyi = gradY[idx].toDouble();
            final gNorm = math.sqrt(gxi * gxi + gyi * gyi);
            if (gNorm < 1e-3) continue;

            final distMax = math.max(dx.abs(), absDy);
            final distWeight =
                distMax == 0 ? 1.0 : (distMax == 1 ? 0.78 : 0.42);

            // Cosine alignment between gradient vector and edge normal.
            final cosAlign =
                ((gxi * nx + gyi * ny).abs() / gNorm).clamp(0.0, 1.0);
            if (cosAlign > 0.65) {
              final strength =
                  math.min(1.0, mag / 64.0) * cosAlign * distWeight;
              if (strength > bestAlignment) {
                bestAlignment = strength;
              }
            }
          }
        }
        supportedSamples += bestAlignment;

        if (luma != null) {
          final inX = (fx + nx * 3.0).round();
          final inY = (fy + ny * 3.0).round();
          final outX = (fx - nx * 3.0).round();
          final outY = (fy - ny * 3.0).round();
          if (inX >= 0 &&
              inX < w &&
              inY >= 0 &&
              inY < h &&
              outX >= 0 &&
              outX < w &&
              outY >= 0 &&
              outY < h) {
            final diff = (luma[inY * w + inX] - luma[outY * w + outX]).abs();
            if (diff >= 10) {
              contrastSamples += math.min(1.0, diff / 45.0);
            }
          }
        }
      }

      final alignScore = supportedSamples / samplesPerSide;
      if (alignScore < 0.15) {
        // At least weak edge support is required on every single side.
        return 0.0;
      }
      final sideScore = luma != null
          ? alignScore * 0.85 + (contrastSamples / samplesPerSide) * 0.15
          : alignScore;
      totalSideScore += sideScore;
    }

    return (totalSideScore / 4.0).clamp(0.0, 1.0);
  }

  /// Andrew's Monotone Chain 2D convex hull ($O(N \log N)$).
  static List<Offset> _convexHull(List<Offset> points) {
    if (points.length <= 3) return List<Offset>.from(points);
    final sorted = List<Offset>.from(points)
      ..sort((a, b) {
        final cmpX = a.dx.compareTo(b.dx);
        return cmpX != 0 ? cmpX : a.dy.compareTo(b.dy);
      });

    double cross(Offset o, Offset a, Offset b) =>
        (a.dx - o.dx) * (b.dy - o.dy) - (a.dy - o.dy) * (b.dx - o.dx);

    final lower = <Offset>[];
    for (final p in sorted) {
      while (lower.length >= 2 &&
          cross(lower[lower.length - 2], lower.last, p) <= 0) {
        lower.removeLast();
      }
      lower.add(p);
    }

    final upper = <Offset>[];
    for (var i = sorted.length - 1; i >= 0; i--) {
      final p = sorted[i];
      while (upper.length >= 2 &&
          cross(upper[upper.length - 2], upper.last, p) <= 0) {
        upper.removeLast();
      }
      upper.add(p);
    }

    lower.removeLast();
    upper.removeLast();
    return lower..addAll(upper);
  }

  static double _polygonPerimeter(List<Offset> poly) {
    var sum = 0.0;
    for (var i = 0; i < poly.length; i++) {
      sum += (poly[(i + 1) % poly.length] - poly[i]).distance;
    }
    return sum;
  }

  /// Simplifies a closed convex polygon using Ramer-Douglas-Peucker.
  static List<Offset> _simplifyClosedPolygon(
      List<Offset> poly, double epsilon) {
    if (poly.length <= 4) return List<Offset>.from(poly);

    // Split closed ring at two maximally distant vertices for optimal seam invariance.
    var idxA = 0;
    var idxB = 0;
    var maxDistSq = -1.0;
    for (var i = 0; i < poly.length; i++) {
      for (var j = i + 1; j < poly.length; j++) {
        final d = (poly[i] - poly[j]).distanceSquared;
        if (d > maxDistSq) {
          maxDistSq = d;
          idxA = i;
          idxB = j;
        }
      }
    }

    final chain1 = <Offset>[];
    for (var i = idxA;; i = (i + 1) % poly.length) {
      chain1.add(poly[i]);
      if (i == idxB) break;
    }

    final chain2 = <Offset>[];
    for (var i = idxB;; i = (i + 1) % poly.length) {
      chain2.add(poly[i]);
      if (i == idxA) break;
    }

    final simp1 = _rdpOpen(chain1, epsilon);
    final simp2 = _rdpOpen(chain2, epsilon);
    return <Offset>[
      ...simp1.sublist(0, simp1.length - 1),
      ...simp2.sublist(0, simp2.length - 1),
    ];
  }

  static List<Offset> _rdpOpen(List<Offset> pts, double epsilon) {
    if (pts.length <= 2) return List<Offset>.from(pts);
    final first = pts.first;
    final last = pts.last;

    var maxDist = -1.0;
    var index = 0;
    for (var i = 1; i < pts.length - 1; i++) {
      final d = _perpendicularDistance(pts[i], first, last);
      if (d > maxDist) {
        maxDist = d;
        index = i;
      }
    }

    if (maxDist > epsilon) {
      final left = _rdpOpen(pts.sublist(0, index + 1), epsilon);
      final right = _rdpOpen(pts.sublist(index), epsilon);
      return <Offset>[...left.sublist(0, left.length - 1), ...right];
    }
    return <Offset>[first, last];
  }

  static double _perpendicularDistance(Offset p, Offset a, Offset b) {
    final dx = b.dx - a.dx;
    final dy = b.dy - a.dy;
    final len = math.sqrt(dx * dx + dy * dy);
    if (len < 1e-9) return (p - a).distance;
    return ((dy * p.dx - dx * p.dy + b.dx * a.dy - b.dy * a.dx).abs()) / len;
  }
}

class _QuadSelection {
  const _QuadSelection({
    required this.bestQuad,
    required this.bestScore,
    required this.largestSmallQuad,
  });

  final NormalizedQuad? bestQuad;
  final double bestScore;
  final NormalizedQuad? largestSmallQuad;
}

class _HullSegment {
  const _HullSegment({
    required this.a,
    required this.b,
    required this.length,
    required this.angle,
    required this.order,
  });

  final Offset a;
  final Offset b;
  final double length;
  final double angle;
  final int order;
}
