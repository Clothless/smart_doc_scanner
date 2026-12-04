import 'dart:math' as math;
import 'dart:typed_data';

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
    final rot = ((frame.rotationDegrees % 360) + 360) % 360;
    final swapAxes = rot == 90 || rot == 270;

    final uprightW = swapAxes ? frame.height : frame.width;
    final uprightH = swapAxes ? frame.width : frame.height;

    final maxSide = math.max(uprightW, uprightH);
    final scale = maxSide > maxDimension ? maxDimension / maxSide : 1.0;

    final dstW = math.max(16, (uprightW * scale).round());
    final dstH = math.max(16, (uprightH * scale).round());

    final out = Uint8List(dstW * dstH);
    final src = frame.bytes;
    final srcW = frame.width;
    final srcH = frame.height;
    final rowStride = frame.bytesPerRow;
    final pixStride = frame.bytesPerPixel;
    final isBgra = frame.isBgra;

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

        final sx = (sxNorm * srcW).floor().clamp(0, srcW - 1);
        final sy = (syNorm * srcH).floor().clamp(0, srcH - 1);
        final idx = sy * rowStride + sx * pixStride;

        if (isBgra) {
          if (idx + 2 < src.length) {
            final b = src[idx];
            final g = src[idx + 1];
            final r = src[idx + 2];
            out[dstRowOffset + dx] = (r * 77 + g * 150 + b * 29) >> 8;
          }
        } else {
          if (idx < src.length) {
            out[dstRowOffset + dx] = src[idx];
          }
        }
      }
    }

    return GrayscaleFrame(luma: out, width: dstW, height: dstH);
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
