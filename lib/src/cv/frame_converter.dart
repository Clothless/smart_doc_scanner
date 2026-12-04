import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import '../models/normalized_quad.dart';

/// Lightweight, isolate-sendable snapshot of a raw camera stream frame.
class RawCameraFrame {
  /// Creates a [RawCameraFrame] from raw plane bytes and stride metadata.
  const RawCameraFrame({
    required this.bytes,
    required this.width,
    required this.height,
    required this.bytesPerRow,
    required this.rotationDegrees,
    this.bytesPerPixel = 1,
    this.isBgra = false,
  });

  /// Raw luminance (`Y`) plane bytes on Android, or `BGRA8888` bytes on iOS.
  final Uint8List bytes;

  /// Raw sensor frame width in pixels before rotation.
  final int width;

  /// Raw sensor frame height in pixels before rotation.
  final int height;

  /// Row stride in bytes.
  final int bytesPerRow;

  /// Clockwise rotation (`0`, `90`, `180`, `270`) required to orient the frame
  /// upright in portrait view.
  final int rotationDegrees;

  /// Pixel stride in bytes (`1` for planar Y, `4` for `BGRA8888`).
  final int bytesPerPixel;

  /// Whether [bytes] is packed `BGRA8888` rather than single-channel luminance.
  final bool isBgra;
}

/// Upright single-channel 8-bit grayscale image buffer used by the CV pipeline.
class GrayscaleFrame {
  /// Creates a [GrayscaleFrame].
  const GrayscaleFrame({
    required this.luma,
    required this.width,
    required this.height,
  });

  /// Row-major luminance pixels (`width * height` bytes, `0..255`).
  final Uint8List luma;

  /// Upright frame width in pixels.
  final int width;

  /// Upright frame height in pixels.
  final int height;
}

/// Fast, zero-allocation downsampling and orientation normalizer for camera and
/// still-image buffers.
class FrameConverter {
  const FrameConverter._();

  /// Converts a [RawCameraFrame] into an upright, downsampled [GrayscaleFrame]
  /// whose longest side is at most [maxDimension].
  static GrayscaleFrame fromCameraFrame(
    RawCameraFrame frame, {
    int maxDimension = 256,
  }) {
    return downsampleCameraPlane(
      bytes: frame.bytes,
      width: frame.width,
      height: frame.height,
      bytesPerRow: frame.bytesPerRow,
      rotationDegrees: frame.rotationDegrees,
      bytesPerPixel: frame.bytesPerPixel,
      isBgra: frame.isBgra,
      maxDimension: maxDimension,
    );
  }

  /// Directly downsamples and rotates a raw camera plane (`Y` or `BGRA8888`)
  /// into an upright [GrayscaleFrame] without copying the full-resolution buffer.
  static GrayscaleFrame downsampleCameraPlane({
    required Uint8List bytes,
    required int width,
    required int height,
    required int bytesPerRow,
    required int rotationDegrees,
    int bytesPerPixel = 1,
    bool isBgra = false,
    int maxDimension = 220,
  }) {
    final rot = ((rotationDegrees % 360) + 360) % 360;
    final swapAxes = rot == 90 || rot == 270;

    final uprightW = swapAxes ? height : width;
    final uprightH = swapAxes ? width : height;

    final maxSide = math.max(uprightW, uprightH);
    final scale = maxSide > maxDimension ? maxDimension / maxSide : 1.0;

    final dstW = math.max(16, (uprightW * scale).round());
    final dstH = math.max(16, (uprightH * scale).round());

    final out = Uint8List(dstW * dstH);

    for (var dy = 0; dy < dstH; dy++) {
      // Map destination upright normalized coordinate back to sensor coordinates.
      final uy = (dy + 0.5) / dstH;
      final dstRowOffset = dy * dstW;

      for (var dx = 0; dx < dstW; dx++) {
        final ux = (dx + 0.5) / dstW;

        double sxNorm;
        double syNorm;
        switch (rot) {
          case 90:
            sxNorm = uy;
            syNorm = 1.0 - ux;
          case 180:
            sxNorm = 1.0 - ux;
            syNorm = 1.0 - uy;
          case 270:
            sxNorm = 1.0 - uy;
            syNorm = ux;
          default:
            sxNorm = ux;
            syNorm = uy;
        }

        final sx = (sxNorm * width).floor().clamp(0, width - 1);
        final sy = (syNorm * height).floor().clamp(0, height - 1);
        final idx = sy * bytesPerRow + sx * bytesPerPixel;

        if (isBgra) {
          if (idx + 2 < bytes.length) {
            final b = bytes[idx];
            final g = bytes[idx + 1];
            final r = bytes[idx + 2];
            out[dstRowOffset + dx] = (r * 77 + g * 150 + b * 29) >> 8;
          }
        } else {
          if (idx < bytes.length) {
            out[dstRowOffset + dx] = bytes[idx];
          }
        }
      }
    }

    return GrayscaleFrame(luma: out, width: dstW, height: dstH);
  }

  /// Remaps a normalized [quad] captured at [fromAspectRatio] (e.g. a live
  /// 9:16 preview stream) into [toAspectRatio] (e.g. a 3:4 still photo) using
  /// centered aspect-ratio crop geometry.
  static NormalizedQuad remapQuadForAspectRatio(
    NormalizedQuad quad, {
    required double fromAspectRatio,
    required double toAspectRatio,
  }) {
    if (!fromAspectRatio.isFinite ||
        !toAspectRatio.isFinite ||
        fromAspectRatio <= 0.0 ||
        toAspectRatio <= 0.0) {
      return quad;
    }
    if ((fromAspectRatio - toAspectRatio).abs() / toAspectRatio < 0.02) {
      return quad;
    }

    Offset mapPoint(Offset p) {
      if (fromAspectRatio < toAspectRatio) {
        final scaleX = fromAspectRatio / toAspectRatio;
        return Offset(0.5 + (p.dx - 0.5) * scaleX, p.dy);
      } else {
        final scaleY = toAspectRatio / fromAspectRatio;
        return Offset(p.dx, 0.5 + (p.dy - 0.5) * scaleY);
      }
    }

    return NormalizedQuad(
      topLeft: mapPoint(quad.topLeft),
      topRight: mapPoint(quad.topRight),
      bottomRight: mapPoint(quad.bottomRight),
      bottomLeft: mapPoint(quad.bottomLeft),
    ).clamp();
  }

  /// Converts packed 4-channel `RGBA8888` image bytes into a downsampled
  /// [GrayscaleFrame] whose longest side is at most [maxDimension].
  static GrayscaleFrame fromRgbaBytes(
    Uint8List rgba, {
    required int width,
    required int height,
    int maxDimension = 320,
  }) {
    final maxSide = math.max(width, height);
    final scale = maxSide > maxDimension ? maxDimension / maxSide : 1.0;
    final dstW = math.max(16, (width * scale).round());
    final dstH = math.max(16, (height * scale).round());
    final out = Uint8List(dstW * dstH);

    for (var dy = 0; dy < dstH; dy++) {
      final sy = ((dy + 0.5) * height / dstH).floor().clamp(0, height - 1);
      final dstRow = dy * dstW;
      final srcRow = sy * width * 4;
      for (var dx = 0; dx < dstW; dx++) {
        final sx = ((dx + 0.5) * width / dstW).floor().clamp(0, width - 1);
        final idx = srcRow + sx * 4;
        final r = rgba[idx];
        final g = rgba[idx + 1];
        final b = rgba[idx + 2];
        out[dstRow + dx] = (r * 77 + g * 150 + b * 29) >> 8;
      }
    }

    return GrayscaleFrame(luma: out, width: dstW, height: dstH);
  }
}
