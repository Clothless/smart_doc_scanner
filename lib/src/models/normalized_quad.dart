import 'dart:math' as math;
import 'dart:ui';

/// A 4-corner quadrilateral with coordinates normalized to `[0.0, 1.0]`.
///
/// Corners are stored in clockwise order starting from [topLeft]:
/// `[topLeft, topRight, bottomRight, bottomLeft]`.
class NormalizedQuad {
  /// Creates a [NormalizedQuad] from four explicit normalized corner offsets.
  const NormalizedQuad({
    required this.topLeft,
    required this.topRight,
    required this.bottomRight,
    required this.bottomLeft,
  });

  /// Full uncropped normalized frame covering `[0.0, 1.0]` in both axes.
  static const NormalizedQuad fullFrame = NormalizedQuad(
    topLeft: Offset(0.0, 0.0),
    topRight: Offset(1.0, 0.0),
    bottomRight: Offset(1.0, 1.0),
    bottomLeft: Offset(0.0, 1.0),
  );

  /// Creates a default inset rectangle covering most of the frame.
  factory NormalizedQuad.defaultInset([double margin = 0.08]) {
    return NormalizedQuad(
      topLeft: Offset(margin, margin),
      topRight: Offset(1.0 - margin, margin),
      bottomRight: Offset(1.0 - margin, 1.0 - margin),
      bottomLeft: Offset(margin, 1.0 - margin),
    );
  }

  /// Creates a [NormalizedQuad] by ordering four arbitrary points clockwise
  /// starting at the top-left corner.
  factory NormalizedQuad.fromUnorderedPoints(List<Offset> points) {
    if (points.length != 4) {
      throw ArgumentError.value(
        points.length,
        'points.length',
        'NormalizedQuad requires exactly 4 points.',
      );
    }

    var cx = 0.0;
    var cy = 0.0;
    for (final p in points) {
      cx += p.dx;
      cy += p.dy;
    }
    cx /= 4.0;
    cy /= 4.0;

    final sorted = List<Offset>.from(points)
      ..sort((a, b) {
        final angleA = math.atan2(a.dy - cy, a.dx - cx);
        final angleB = math.atan2(b.dy - cy, b.dx - cx);
        return angleA.compareTo(angleB);
      });

    // In screen coordinates (+x right, +y down), atan2(-dy, -dx) near -pi..pi
    // visits points clockwise. Ensure clockwise orientation via signed area.
    final signedArea = _signedPolygonArea(sorted);
    if (signedArea < 0) {
      final tmp = sorted[1];
      sorted[1] = sorted[3];
      sorted[3] = tmp;
    }

    // Rotate cyclic list so the point minimizing (x + y) is topLeft.
    var minSumIdx = 0;
    var minSum = double.infinity;
    for (var i = 0; i < 4; i++) {
      final sum = sorted[i].dx + sorted[i].dy;
      if (sum < minSum) {
        minSum = sum;
        minSumIdx = i;
      }
    }

    return NormalizedQuad(
      topLeft: sorted[minSumIdx],
      topRight: sorted[(minSumIdx + 1) % 4],
      bottomRight: sorted[(minSumIdx + 2) % 4],
      bottomLeft: sorted[(minSumIdx + 3) % 4],
    );
  }

  /// Top-left corner in `[0.0, 1.0]` coordinates.
  final Offset topLeft;

  /// Top-right corner in `[0.0, 1.0]` coordinates.
  final Offset topRight;

  /// Bottom-right corner in `[0.0, 1.0]` coordinates.
  final Offset bottomRight;

  /// Bottom-left corner in `[0.0, 1.0]` coordinates.
  final Offset bottomLeft;

  /// Returns all four corners in clockwise order:
  /// `[topLeft, topRight, bottomRight, bottomLeft]`.
  List<Offset> get corners => <Offset>[
        topLeft,
        topRight,
        bottomRight,
        bottomLeft,
      ];

  /// Returns a copy with all coordinates clamped to `[0.0, 1.0]`.
  NormalizedQuad clamp() {
    Offset clampPoint(Offset p) => Offset(
          p.dx.clamp(0.0, 1.0),
          p.dy.clamp(0.0, 1.0),
        );
    return NormalizedQuad(
      topLeft: clampPoint(topLeft),
      topRight: clampPoint(topRight),
      bottomRight: clampPoint(bottomRight),
      bottomLeft: clampPoint(bottomLeft),
    );
  }

  /// Returns a copy with the corner at [index] (`0..3`) replaced by [point].
  NormalizedQuad copyWithCorner(int index, Offset point) {
    switch (index) {
      case 0:
        return NormalizedQuad(
          topLeft: point,
          topRight: topRight,
          bottomRight: bottomRight,
          bottomLeft: bottomLeft,
        );
      case 1:
        return NormalizedQuad(
          topLeft: topLeft,
          topRight: point,
          bottomRight: bottomRight,
          bottomLeft: bottomLeft,
        );
      case 2:
        return NormalizedQuad(
          topLeft: topLeft,
          topRight: topRight,
          bottomRight: point,
          bottomLeft: bottomLeft,
        );
      case 3:
        return NormalizedQuad(
          topLeft: topLeft,
          topRight: topRight,
          bottomRight: bottomRight,
          bottomLeft: point,
        );
      default:
        throw RangeError.range(index, 0, 3, 'index');
    }
  }

  /// Scales normalized coordinates to pixel coordinates for [size].
  List<Offset> scaleToSize(Size size) {
    return <Offset>[
      Offset(topLeft.dx * size.width, topLeft.dy * size.height),
      Offset(topRight.dx * size.width, topRight.dy * size.height),
      Offset(bottomRight.dx * size.width, bottomRight.dy * size.height),
      Offset(bottomLeft.dx * size.width, bottomLeft.dy * size.height),
    ];
  }

  /// Linearly interpolates between `this` and [other] by factor [t].
  NormalizedQuad lerp(NormalizedQuad other, double t) {
    return NormalizedQuad(
      topLeft: Offset.lerp(topLeft, other.topLeft, t)!,
      topRight: Offset.lerp(topRight, other.topRight, t)!,
      bottomRight: Offset.lerp(bottomRight, other.bottomRight, t)!,
      bottomLeft: Offset.lerp(bottomLeft, other.bottomLeft, t)!,
    );
  }

  /// Rotates the normalized quad 90 degrees clockwise within `[0.0, 1.0]`.
  NormalizedQuad rotate90Clockwise() {
    Offset rot(Offset p) => Offset(1.0 - p.dy, p.dx);
    return NormalizedQuad(
      topLeft: rot(bottomLeft),
      topRight: rot(topLeft),
      bottomRight: rot(topRight),
      bottomLeft: rot(bottomRight),
    );
  }

  /// Normalized polygon area (`0.0` to `1.0`) computed via the shoelace formula.
  double get area => _signedPolygonArea(corners).abs();

  /// Maximum Euclidean distance between corresponding corners of `this` and [other].
  double maxCornerDisplacement(NormalizedQuad other) {
    final a = corners;
    final b = other.corners;
    var maxDist = 0.0;
    for (var i = 0; i < 4; i++) {
      final dist = (a[i] - b[i]).distance;
      if (dist > maxDist) {
        maxDist = dist;
      }
    }
    return maxDist;
  }

  /// Whether the quadrilateral is strictly convex and non-self-intersecting.
  bool get isConvex {
    final pts = corners;
    var positive = 0;
    var negative = 0;
    for (var i = 0; i < 4; i++) {
      final a = pts[i];
      final b = pts[(i + 1) % 4];
      final c = pts[(i + 2) % 4];
      final cross =
          (b.dx - a.dx) * (c.dy - b.dy) - (b.dy - a.dy) * (c.dx - b.dx);
      if (cross > 1e-6) {
        positive++;
      } else if (cross < -1e-6) {
        negative++;
      } else {
        return false;
      }
    }
    return positive == 4 || negative == 4;
  }

  /// Minimum interior angle in degrees across the four vertices.
  double get minInteriorAngleDegrees {
    final pts = corners;
    var minDeg = 180.0;
    for (var i = 0; i < 4; i++) {
      final prev = pts[(i + 3) % 4];
      final curr = pts[i];
      final next = pts[(i + 1) % 4];
      final deg = _angleBetweenDegrees(prev - curr, next - curr);
      if (deg < minDeg) {
        minDeg = deg;
      }
    }
    return minDeg;
  }

  /// Maximum interior angle in degrees across the four vertices.
  double get maxInteriorAngleDegrees {
    final pts = corners;
    var maxDeg = 0.0;
    for (var i = 0; i < 4; i++) {
      final prev = pts[(i + 3) % 4];
      final curr = pts[i];
      final next = pts[(i + 1) % 4];
      final deg = _angleBetweenDegrees(prev - curr, next - curr);
      if (deg > maxDeg) {
        maxDeg = deg;
      }
    }
    return maxDeg;
  }

  /// Estimated physical aspect ratio (`width / height`) when scaled to [frameSize].
  double estimatedAspectRatio(Size frameSize) {
    final pts = scaleToSize(frameSize);
    final topWidth = (pts[1] - pts[0]).distance;
    final bottomWidth = (pts[2] - pts[3]).distance;
    final leftHeight = (pts[3] - pts[0]).distance;
    final rightHeight = (pts[2] - pts[1]).distance;
    final avgWidth = (topWidth + bottomWidth) * 0.5;
    final avgHeight = math.max(1.0, (leftHeight + rightHeight) * 0.5);
    return avgWidth / avgHeight;
  }

  /// Whether this quad is convex, has reasonable interior angles, and non-trivial area.
  bool isStructurallyValid({
    double minArea = 0.02,
    double minAngleDeg = 35.0,
    double maxAngleDeg = 150.0,
  }) {
    if (!isConvex) return false;
    if (area < minArea) return false;
    final minAngle = minInteriorAngleDegrees;
    final maxAngle = maxInteriorAngleDegrees;
    return minAngle >= minAngleDeg && maxAngle <= maxAngleDeg;
  }

  static double _signedPolygonArea(List<Offset> pts) {
    var sum = 0.0;
    for (var i = 0; i < pts.length; i++) {
      final j = (i + 1) % pts.length;
      sum += pts[i].dx * pts[j].dy - pts[j].dx * pts[i].dy;
    }
    return sum * 0.5;
  }

  static double _angleBetweenDegrees(Offset u, Offset v) {
    final mag = u.distance * v.distance;
    if (mag < 1e-9) return 0.0;
    final cosTheta = ((u.dx * v.dx + u.dy * v.dy) / mag).clamp(-1.0, 1.0);
    return math.acos(cosTheta) * 180.0 / math.pi;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is NormalizedQuad &&
        other.topLeft == topLeft &&
        other.topRight == topRight &&
        other.bottomRight == bottomRight &&
        other.bottomLeft == bottomLeft;
  }

  @override
  int get hashCode => Object.hash(topLeft, topRight, bottomRight, bottomLeft);

  @override
  String toString() =>
      'NormalizedQuad(tl: $topLeft, tr: $topRight, br: $bottomRight, bl: $bottomLeft)';
}
