import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import '../models/document_type.dart';
import '../models/frame_detection_result.dart';
import '../models/normalized_quad.dart';
import 'edge_detector.dart';
import 'frame_converter.dart';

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

    NormalizedQuad? bestQuad;
    var bestScore = 0.0;
    NormalizedQuad? largestSmallQuad;

    for (final quad in candidates) {
      if (!quad.isConvex) continue;
      final minAngle = quad.minInteriorAngleDegrees;
      final maxAngle = quad.maxInteriorAngleDegrees;
      if (minAngle < 42.0 || maxAngle > 142.0) continue;

      final area = quad.area;
      if (area > 0.94) continue; // Reject full-frame image border artifacts.

      if (area < documentType.minAreaFraction) {
        if (area >= 0.025 &&
            (largestSmallQuad == null || area > largestSmallQuad.area)) {
          largestSmallQuad = quad;
        }
        continue;
      }

      final edgeScore = _scoreEdgeSupport(quad, edgeData);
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

      final totalScore = (edgeScore * 0.58 +
              geometryScore * 0.17 +
              areaScore * 0.15 +
              aspectScore * 0.10)
          .clamp(0.0, 1.0);

      if (totalScore > bestScore) {
        bestScore = totalScore;
        bestQuad = quad;
      }
    }

    stopwatch.stop();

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

  /// Evaluates how strongly the 4 edges of [quad] align with real Sobel edges.
  static double _scoreEdgeSupport(
    NormalizedQuad quad,
    EdgeDetectionOutput edgeData,
  ) {
    final w = edgeData.width;
    final h = edgeData.height;
    final pts = quad.scaleToSize(Size(w.toDouble(), h.toDouble()));
    final gradMag = edgeData.gradMag;
    final gx = edgeData.gradX;
    final gy = edgeData.gradY;

    const samplesPerSide = 28;
    var totalSideScore = 0.0;

    for (var side = 0; side < 4; side++) {
      final a = pts[side];
      final b = pts[(side + 1) % 4];
      final edgeVec = b - a;
      final edgeLen = edgeVec.distance;
      if (edgeLen < 4.0) return 0.0;

      // Unit normal perpendicular to this quad edge.
      final nx = -edgeVec.dy / edgeLen;
      final ny = edgeVec.dx / edgeLen;

      var supportedSamples = 0.0;
      // Skip 8% near each corner so rounded ID card corners don't penalize the side!
      for (var s = 0; s < samplesPerSide; s++) {
        final t = 0.08 + 0.84 * (s / (samplesPerSide - 1));
        final px = (a.dx + edgeVec.dx * t).round();
        final py = (a.dy + edgeVec.dy * t).round();

        var bestAlignment = 0.0;
        for (var dy = -2; dy <= 2; dy++) {
          final sy = py + dy;
          if (sy < 1 || sy >= h - 1) continue;
          final row = sy * w;
          for (var dx = -2; dx <= 2; dx++) {
            final sx = px + dx;
            if (sx < 1 || sx >= w - 1) continue;
            final idx = row + sx;
            final mag = gradMag[idx];
            if (mag < 22) continue;

            final gxi = gx[idx].toDouble();
            final gyi = gy[idx].toDouble();
            final gNorm = math.sqrt(gxi * gxi + gyi * gyi);
            if (gNorm < 1e-3) continue;

            // Cosine alignment between gradient vector and edge normal.
            final cosAlign =
                ((gxi * nx + gyi * ny).abs() / gNorm).clamp(0.0, 1.0);
            if (cosAlign > 0.65) {
              final strength = math.min(1.0, mag / 64.0) * cosAlign;
              if (strength > bestAlignment) {
                bestAlignment = strength;
              }
            }
          }
        }
        supportedSamples += bestAlignment;
      }

      final sideScore = supportedSamples / samplesPerSide;
      if (sideScore < 0.15) {
        // At least weak edge support is required on every single side.
        return 0.0;
      }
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
