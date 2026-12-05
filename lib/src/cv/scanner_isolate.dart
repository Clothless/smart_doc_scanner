import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:image/image.dart' as img;

import '../models/document_type.dart';
import '../models/frame_detection_result.dart';
import '../models/normalized_quad.dart';
import '../models/scan_filter_type.dart';
import '../models/scanned_document.dart';
import 'frame_converter.dart';
import 'image_filters.dart';
import 'perspective_transformer.dart';
import 'quad_detector.dart';

/// Decoded upright source image along with its initial auto-detected quad.
class PreparedCaptureImage {
  /// Creates a [PreparedCaptureImage].
  const PreparedCaptureImage({
    required this.rgbaBuffer,
    required this.uprightJpegBytes,
    required this.initialQuad,
    required this.detectionConfidence,
  });

  /// Upright decoded `RGBA8888` pixels used for fast interactive perspective warp.
  final RgbaBuffer rgbaBuffer;

  /// Upright JPEG bytes for displaying inside the 4-point cropper widget.
  final Uint8List uprightJpegBytes;

  /// Initial 4-corner quad (either detected or fallback inset).
  final NormalizedQuad initialQuad;

  /// Detection confidence (`0.0..1.0`) on the high-resolution image.
  final double detectionConfidence;
}

/// Output of a combined warp + filter + JPEG encode pass.
class WarpedScanResult {
  /// Creates a [WarpedScanResult].
  const WarpedScanResult({
    required this.warpedBuffer,
    required this.jpegBytes,
  });

  /// Unfiltered rectified RGBA pixels cached for instant filter switching.
  final RgbaBuffer warpedBuffer;

  /// Encoded JPEG bytes with the initial filter applied.
  final Uint8List jpegBytes;
}

/// Long-lived background isolate for zero-jank live camera stream analysis.
///
/// Automatically drops incoming frames while a previous frame is still being
/// analyzed so the camera preview never builds up latency.
class LiveScannerIsolate {
  Isolate? _isolate;
  SendPort? _workerSendPort;
  ReceivePort? _receivePort;
  StreamSubscription<Object?>? _subscription;
  Completer<FrameDetectionResult>? _pendingCompleter;
  final Set<Completer<ScannedDocument>> _pendingScanCompleters =
      <Completer<ScannedDocument>>{};
  bool _disposed = false;

  /// Whether a frame is currently being processed by the background isolate.
  bool get isBusy => _pendingCompleter != null;

  /// Whether the background isolate is initialized and active.
  bool get isRunning => !_disposed && _workerSendPort != null;

  /// Spawns and initializes the background worker isolate.
  Future<void> start() async {
    if (_isolate != null || _disposed) return;

    final receivePort = ReceivePort();
    _receivePort = receivePort;
    final handshake = Completer<SendPort>();

    _subscription = receivePort.listen((Object? message) {
      if (message is SendPort) {
        if (!handshake.isCompleted) {
          handshake.complete(message);
        }
      } else if (message is FrameDetectionResult) {
        final completer = _pendingCompleter;
        _pendingCompleter = null;
        if (completer != null && !completer.isCompleted) {
          completer.complete(message);
        }
      }
    });

    _isolate = await Isolate.spawn(_workerEntryPoint, receivePort.sendPort);
    _workerSendPort = await handshake.future;
  }

  /// Submits [frame] for analysis, or returns `null` immediately if busy or
  /// not started.
  Future<FrameDetectionResult?> analyzeFrame(
    RawCameraFrame frame, {
    required DocumentType documentType,
    required double minSharpnessScore,
  }) async {
    if (_disposed || _workerSendPort == null || isBusy) {
      return null;
    }

    final completer = Completer<FrameDetectionResult>();
    _pendingCompleter = completer;

    _workerSendPort!.send(
      _AnalyzeRequest(
        frame: frame,
        documentType: documentType,
        minSharpnessScore: minSharpnessScore,
      ),
    );

    return completer.future;
  }

  /// Submits an already-downsampled [grayFrame] for analysis, avoiding copying
  /// full multi-megabyte camera plane buffers across isolates.
  Future<FrameDetectionResult?> analyzeGrayscaleFrame(
    GrayscaleFrame grayFrame, {
    required DocumentType documentType,
    required double minSharpnessScore,
  }) async {
    if (_disposed || _workerSendPort == null || isBusy) {
      return null;
    }

    final completer = Completer<FrameDetectionResult>();
    _pendingCompleter = completer;

    _workerSendPort!.send(
      _AnalyzeGrayRequest(
        frame: grayFrame,
        documentType: documentType,
        minSharpnessScore: minSharpnessScore,
      ),
    );

    return completer.future;
  }

  /// Terminates the worker isolate and releases ports.
  Future<void> dispose() async {
    _disposed = true;
    final pending = _pendingCompleter;
    _pendingCompleter = null;
    if (pending != null && !pending.isCompleted) {
      pending.complete(const FrameDetectionResult.empty());
    }
    for (final scanCompleter in _pendingScanCompleters.toList()) {
      if (!scanCompleter.isCompleted) {
        scanCompleter.completeError(
          StateError('LiveScannerIsolate disposed'),
        );
      }
    }
    _pendingScanCompleters.clear();
    await _subscription?.cancel();
    _receivePort?.close();
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _workerSendPort = null;
  }

  Future<ScannedDocument> _runScanBytes(
    _ScanBytesWorkerParams params,
  ) async {
    if (!isRunning) {
      throw StateError('LiveScannerIsolate is not running.');
    }
    final replyPort = ReceivePort();
    final completer = Completer<ScannedDocument>();
    _pendingScanCompleters.add(completer);
    final sub = replyPort.listen((Object? message) {
      if (completer.isCompleted) return;
      if (message is _ScanBytesWorkerResponse) {
        if (message.error != null) {
          completer.completeError(
            StateError(message.error!),
            StackTrace.current,
          );
        } else if (message.result != null) {
          completer.complete(message.result!);
        }
      }
    });

    _workerSendPort!.send(
      _RunScanBytesRequest(
        params: params,
        replyPort: replyPort.sendPort,
      ),
    );

    try {
      return await completer.future;
    } finally {
      _pendingScanCompleters.remove(completer);
      await sub.cancel();
      replyPort.close();
    }
  }

  static void _workerEntryPoint(SendPort mainSendPort) {
    final workerPort = ReceivePort();
    mainSendPort.send(workerPort.sendPort);

    workerPort.listen((Object? message) {
      if (message is _AnalyzeRequest) {
        final gray = FrameConverter.fromCameraFrame(
          message.frame,
          maxDimension: 256,
        );
        final result = QuadDetector.detect(
          gray,
          documentType: message.documentType,
          minSharpnessScore: message.minSharpnessScore,
        );
        mainSendPort.send(result);
      } else if (message is _AnalyzeGrayRequest) {
        final result = QuadDetector.detect(
          message.frame,
          documentType: message.documentType,
          minSharpnessScore: message.minSharpnessScore,
        );
        mainSendPort.send(result);
      } else if (message is _RunScanBytesRequest) {
        try {
          final res = DocumentImageProcessor._executeScanBytesWorker(
            message.params,
          );
          message.replyPort.send(_ScanBytesWorkerResponse(result: res));
        } catch (e) {
          message.replyPort.send(_ScanBytesWorkerResponse(error: e.toString()));
        }
      }
    });
  }
}

class _AnalyzeRequest {
  const _AnalyzeRequest({
    required this.frame,
    required this.documentType,
    required this.minSharpnessScore,
  });

  final RawCameraFrame frame;
  final DocumentType documentType;
  final double minSharpnessScore;
}

class _AnalyzeGrayRequest {
  const _AnalyzeGrayRequest({
    required this.frame,
    required this.documentType,
    required this.minSharpnessScore,
  });

  final GrayscaleFrame frame;
  final DocumentType documentType;
  final double minSharpnessScore;
}

class _ScanBytesWorkerParams {
  const _ScanBytesWorkerParams({
    required this.rgbaBuffer,
    required this.documentType,
    required this.filter,
    required this.autoCrop,
    required this.overrideQuad,
    required this.hintQuad,
    required this.hintAspectRatio,
    required this.trimBackgroundBorders,
    required this.rotationQuarterTurns,
    required this.maxOutputDimension,
    required this.jpegQuality,
    required this.sourceFilePath,
  });

  final RgbaBuffer rgbaBuffer;
  final DocumentType documentType;
  final ScanFilterType filter;
  final bool autoCrop;
  final NormalizedQuad? overrideQuad;
  final NormalizedQuad? hintQuad;
  final double? hintAspectRatio;
  final bool trimBackgroundBorders;
  final int rotationQuarterTurns;
  final int maxOutputDimension;
  final int jpegQuality;
  final String? sourceFilePath;
}

class _RunScanBytesRequest {
  const _RunScanBytesRequest({
    required this.params,
    required this.replyPort,
  });

  final _ScanBytesWorkerParams params;
  final SendPort replyPort;
}

class _ScanBytesWorkerResponse {
  const _ScanBytesWorkerResponse({
    this.result,
    this.error,
  });

  final ScannedDocument? result;
  final String? error;
}

/// Isolate-backed high-resolution still image decoding, quad detection,
/// perspective warping, and filter encoding.
class DocumentImageProcessor {
  const DocumentImageProcessor._();

  /// Decodes [encodedBytes], normalizes EXIF orientation, limits maximum
  /// source dimension for memory safety, and optionally detects the document
  /// quad when [runAutoDetection] is `true`.
  static Future<PreparedCaptureImage> prepareCapture(
    Uint8List encodedBytes, {
    DocumentType documentType = DocumentType.auto,
    NormalizedQuad? hintQuad,
    double? hintAspectRatio,
    int maxSourceDimension = 2400,
    bool runAutoDetection = true,
  }) async {
    final rgbaBuffer = await _decodeToRgbaBuffer(
      encodedBytes,
      maxDimension: maxSourceDimension,
    );

    final remappedHint =
        (hintQuad != null && hintAspectRatio != null && rgbaBuffer.height > 0)
            ? FrameConverter.remapQuadForAspectRatio(
                hintQuad,
                fromAspectRatio: hintAspectRatio,
                toAspectRatio: rgbaBuffer.width / rgbaBuffer.height,
              )
            : hintQuad;

    late final NormalizedQuad resolvedQuad;
    late final double confidence;
    if (runAutoDetection) {
      final detection = await Isolate.run(() {
        return QuadDetector.detectFromRgba(
          rgbaBuffer,
          documentType: documentType,
          hintQuad: remappedHint,
          minSharpnessScore: 0.0,
        );
      });
      resolvedQuad =
          detection.quad ?? remappedHint ?? NormalizedQuad.defaultInset(0.07);
      confidence = detection.confidence;
    } else {
      resolvedQuad = remappedHint ?? NormalizedQuad.fullFrame;
      confidence = 0.0;
    }

    return PreparedCaptureImage(
      rgbaBuffer: rgbaBuffer,
      uprightJpegBytes: encodedBytes,
      initialQuad: resolvedQuad,
      detectionConfidence: confidence,
    );
  }

  /// Runs perspective warp in a background isolate and returns the un-encoded
  /// [RgbaBuffer] so subsequent filter toggles can execute near-instantaneously.
  static Future<RgbaBuffer> warpBuffer(
    RgbaBuffer source, {
    required NormalizedQuad quad,
    DocumentType documentType = DocumentType.auto,
    int maxOutputDimension = 2400,
    int rotationQuarterTurns = 0,
  }) {
    return Isolate.run(() {
      return PerspectiveTransformer.warp(
        source,
        quad: quad,
        documentType: documentType,
        maxOutputDimension: maxOutputDimension,
        rotationQuarterTurns: rotationQuarterTurns,
      );
    });
  }

  /// Runs perspective warp, optional background border trim, filter application,
  /// and JPEG encoding in a single background isolate.
  static Future<WarpedScanResult> warpFilterAndEncode(
    RgbaBuffer source, {
    required NormalizedQuad quad,
    DocumentType documentType = DocumentType.auto,
    required ScanFilterType filter,
    int maxOutputDimension = 2400,
    int rotationQuarterTurns = 0,
    int jpegQuality = 92,
    bool trimBackgroundBorders = false,
  }) {
    return Isolate.run(() {
      var warped = PerspectiveTransformer.warp(
        source,
        quad: quad,
        documentType: documentType,
        maxOutputDimension: maxOutputDimension,
        rotationQuarterTurns: rotationQuarterTurns,
      );
      if (trimBackgroundBorders) {
        warped = PerspectiveTransformer.trimBackgroundBorders(
          warped,
          documentType: documentType,
        );
      }
      final filtered = ImageFilters.apply(warped, filter);
      final jpeg = _encodeRgbaToJpeg(filtered, jpegQuality);
      return WarpedScanResult(warpedBuffer: warped, jpegBytes: jpeg);
    });
  }

  /// Applies [filter] to an already-warped [warpedBuffer] and encodes it as
  /// JPEG bytes in a background isolate.
  static Future<Uint8List> applyFilterAndEncodeJpeg(
    RgbaBuffer warpedBuffer, {
    required ScanFilterType filter,
    int jpegQuality = 92,
  }) {
    return Isolate.run(() {
      final filtered = ImageFilters.apply(warpedBuffer, filter);
      return _encodeRgbaToJpeg(filtered, jpegQuality);
    });
  }

  /// Complete end-to-end headless scan pipeline on [encodedBytes].
  ///
  /// Uses hardware-accelerated native decoding followed by a single background
  /// isolate (reusing [workerIsolate] when provided and running to avoid
  /// isolate spawn overhead) for detection, perspective warp, optional border
  /// trimming, filter enhancement, and `yuv420` JPEG encoding.
  static Future<ScannedDocument> scanBytes(
    Uint8List encodedBytes, {
    DocumentType documentType = DocumentType.auto,
    ScanFilterType filter = ScanFilterType.enhanced,
    bool autoCrop = true,
    NormalizedQuad? overrideQuad,
    NormalizedQuad? hintQuad,
    double? hintAspectRatio,
    bool trimBackgroundBorders = true,
    int rotationQuarterTurns = 0,
    int maxOutputDimension = 2400,
    int jpegQuality = 92,
    String? sourceFilePath,
    LiveScannerIsolate? workerIsolate,
  }) async {
    final decodeMax = (autoCrop || overrideQuad != null)
        ? math.max(maxOutputDimension + 200, 2200)
        : maxOutputDimension;
    final rgbaBuffer = await _decodeToRgbaBuffer(
      encodedBytes,
      maxDimension: decodeMax,
    );

    final params = _ScanBytesWorkerParams(
      rgbaBuffer: rgbaBuffer,
      documentType: documentType,
      filter: filter,
      autoCrop: autoCrop,
      overrideQuad: overrideQuad,
      hintQuad: hintQuad,
      hintAspectRatio: hintAspectRatio,
      trimBackgroundBorders: trimBackgroundBorders,
      rotationQuarterTurns: rotationQuarterTurns,
      maxOutputDimension: maxOutputDimension,
      jpegQuality: jpegQuality,
      sourceFilePath: sourceFilePath,
    );

    if (workerIsolate != null && workerIsolate.isRunning) {
      return workerIsolate._runScanBytes(params);
    }
    return Isolate.run(() => _executeScanBytesWorker(params));
  }

  static ScannedDocument _executeScanBytesWorker(
    _ScanBytesWorkerParams params,
  ) {
    final rgbaBuffer = params.rgbaBuffer;
    final documentType = params.documentType;
    final filter = params.filter;
    final autoCrop = params.autoCrop;
    final overrideQuad = params.overrideQuad;
    final hintQuad = params.hintQuad;
    final hintAspectRatio = params.hintAspectRatio;
    final trimBackgroundBorders = params.trimBackgroundBorders;
    final maxOutputDimension = params.maxOutputDimension;
    final jpegQuality = params.jpegQuality;
    final sourceFilePath = params.sourceFilePath;

    final turns = ((params.rotationQuarterTurns % 4) + 4) % 4;
    if (!autoCrop && overrideQuad == null) {
      var buffer = rgbaBuffer;
      if (turns != 0) {
        buffer = PerspectiveTransformer.rotateQuarterTurns(buffer, turns);
      }
      final filtered = ImageFilters.apply(buffer, filter);
      final jpeg = _encodeRgbaToJpeg(filtered, jpegQuality);
      return ScannedDocument(
        bytes: jpeg,
        width: filtered.width,
        height: filtered.height,
        appliedQuad: NormalizedQuad.fullFrame,
        appliedFilter: filter,
        documentType: documentType,
        rotationQuarterTurns: turns,
        sourceFilePath: sourceFilePath,
      );
    }

    final remappedHint =
        (hintQuad != null && hintAspectRatio != null && rgbaBuffer.height > 0)
            ? FrameConverter.remapQuadForAspectRatio(
                hintQuad,
                fromAspectRatio: hintAspectRatio,
                toAspectRatio: rgbaBuffer.width / rgbaBuffer.height,
              )
            : hintQuad;

    final NormalizedQuad quad;
    if (overrideQuad != null) {
      quad = overrideQuad;
    } else {
      final detection = QuadDetector.detectFromRgba(
        rgbaBuffer,
        documentType: documentType,
        hintQuad: remappedHint,
        minSharpnessScore: 0.0,
      );
      quad =
          detection.quad ?? remappedHint ?? NormalizedQuad.defaultInset(0.07);
    }

    var warped = PerspectiveTransformer.warp(
      rgbaBuffer,
      quad: quad,
      documentType: documentType,
      maxOutputDimension: maxOutputDimension,
      rotationQuarterTurns: turns,
    );
    if (overrideQuad == null && trimBackgroundBorders) {
      warped = PerspectiveTransformer.trimBackgroundBorders(
        warped,
        documentType: documentType,
      );
    }

    final filtered = ImageFilters.apply(warped, filter);
    final jpeg = _encodeRgbaToJpeg(filtered, jpegQuality);

    return ScannedDocument(
      bytes: jpeg,
      width: warped.width,
      height: warped.height,
      appliedQuad: quad,
      appliedFilter: filter,
      documentType: documentType,
      rotationQuarterTurns: turns,
      sourceFilePath: sourceFilePath,
    );
  }

  static Uint8List _encodeRgbaToJpeg(RgbaBuffer buffer, int quality) {
    final outImg = img.Image.fromBytes(
      width: buffer.width,
      height: buffer.height,
      bytes: buffer.bytes.buffer,
      bytesOffset: buffer.bytes.offsetInBytes,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    return Uint8List.fromList(
      img.encodeJpg(
        outImg,
        quality: quality,
        chroma: img.JpegChroma.yuv420,
      ),
    );
  }

  static Future<RgbaBuffer> _decodeToRgbaBuffer(
    Uint8List encodedBytes, {
    required int maxDimension,
  }) async {
    try {
      final probed = _probeUprightDimensions(encodedBytes);
      int? targetWidth;
      int? targetHeight;
      if (probed != null) {
        final pw = probed.$1;
        final ph = probed.$2;
        if (pw > maxDimension || ph > maxDimension) {
          if (pw >= ph) {
            targetWidth = maxDimension;
          } else {
            targetHeight = maxDimension;
          }
        }
      }

      final codec = await ui.instantiateImageCodec(
        encodedBytes,
        targetWidth: targetWidth,
        targetHeight: targetHeight,
      );
      try {
        final frame = await codec.getNextFrame();
        final uiImg = frame.image;
        try {
          final byteData =
              await uiImg.toByteData(format: ui.ImageByteFormat.rawRgba);
          if (byteData != null) {
            var rgba = RgbaBuffer(
              bytes: byteData.buffer.asUint8List(
                byteData.offsetInBytes,
                byteData.lengthInBytes,
              ),
              width: uiImg.width,
              height: uiImg.height,
            );
            if (rgba.width > maxDimension || rgba.height > maxDimension) {
              rgba = _downscaleRgba(rgba, maxDimension);
            }
            return rgba;
          }
        } finally {
          uiImg.dispose();
        }
      } finally {
        codec.dispose();
      }
    } catch (_) {
      // Fallback to pure-Dart decoding in non-UI contexts or unsupported codecs.
    }

    return Isolate.run(() {
      final decoded = img.decodeImage(encodedBytes);
      if (decoded == null) {
        throw const FormatException('Unable to decode captured image bytes.');
      }
      var upright = img.bakeOrientation(decoded);
      if (upright.width > maxDimension || upright.height > maxDimension) {
        upright = upright.width >= upright.height
            ? img.copyResize(upright, width: maxDimension)
            : img.copyResize(upright, height: maxDimension);
      }
      return RgbaBuffer(
        bytes: upright.getBytes(order: img.ChannelOrder.rgba),
        width: upright.width,
        height: upright.height,
      );
    });
  }

  static RgbaBuffer _downscaleRgba(RgbaBuffer src, int maxDimension) {
    final srcW = src.width;
    final srcH = src.height;
    final maxSide = math.max(srcW, srcH);
    if (maxSide <= maxDimension) return src;
    final scale = maxDimension / maxSide;
    final dstW = math.max(16, (srcW * scale).round());
    final dstH = math.max(16, (srcH * scale).round());
    final out = Uint8List(dstW * dstH * 4);
    final inBytes = src.bytes;
    final srcRowStride = srcW * 4;
    final maxSrcX = srcW - 1.001;
    final maxSrcY = srcH - 1.001;

    var outIdx = 0;
    for (var dy = 0; dy < dstH; dy++) {
      var sy = ((dy + 0.5) * srcH / dstH) - 0.5;
      if (sy < 0.0) {
        sy = 0.0;
      } else if (sy > maxSrcY) {
        sy = maxSrcY;
      }
      final iy = sy.toInt();
      final fy = ((sy - iy) * 256.0).toInt();
      final invFy = 256 - fy;
      final row0 = iy * srcRowStride;
      final row1 = row0 + srcRowStride;

      for (var dx = 0; dx < dstW; dx++) {
        var sx = ((dx + 0.5) * srcW / dstW) - 0.5;
        if (sx < 0.0) {
          sx = 0.0;
        } else if (sx > maxSrcX) {
          sx = maxSrcX;
        }
        final ix = sx.toInt();
        final fx = ((sx - ix) * 256.0).toInt();
        final invFx = 256 - fx;

        final w00 = invFx * invFy;
        final w10 = fx * invFy;
        final w01 = invFx * fy;
        final w11 = fx * fy;

        final i00 = row0 + ix * 4;
        final i10 = i00 + 4;
        final i01 = row1 + ix * 4;
        final i11 = i01 + 4;

        out[outIdx] = (inBytes[i00] * w00 +
                inBytes[i10] * w10 +
                inBytes[i01] * w01 +
                inBytes[i11] * w11 +
                32768) >>
            16;
        out[outIdx + 1] = (inBytes[i00 + 1] * w00 +
                inBytes[i10 + 1] * w10 +
                inBytes[i01 + 1] * w01 +
                inBytes[i11 + 1] * w11 +
                32768) >>
            16;
        out[outIdx + 2] = (inBytes[i00 + 2] * w00 +
                inBytes[i10 + 2] * w10 +
                inBytes[i01 + 2] * w01 +
                inBytes[i11 + 2] * w11 +
                32768) >>
            16;
        out[outIdx + 3] = 255;
        outIdx += 4;
      }
    }
    return RgbaBuffer(bytes: out, width: dstW, height: dstH);
  }

  /// Reads upright `(width, height)` from PNG or JPEG headers (including EXIF
  /// orientation tag `0x0112`) without decoding pixel data.
  static (int, int)? _probeUprightDimensions(Uint8List bytes) {
    if (bytes.length < 24) return null;

    // PNG header check.
    if (bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      final w =
          (bytes[16] << 24) | (bytes[17] << 16) | (bytes[18] << 8) | bytes[19];
      final h =
          (bytes[20] << 24) | (bytes[21] << 16) | (bytes[22] << 8) | bytes[23];
      return (w > 0 && h > 0) ? (w, h) : null;
    }

    // JPEG header check.
    if (bytes[0] != 0xFF || bytes[1] != 0xD8) return null;

    var orientation = 1;
    var offset = 2;
    while (offset + 3 < bytes.length) {
      if (bytes[offset] != 0xFF) {
        offset++;
        continue;
      }
      while (offset < bytes.length && bytes[offset] == 0xFF) {
        offset++;
      }
      if (offset >= bytes.length) break;
      final marker = bytes[offset++];
      if (marker == 0x00 || (marker >= 0xD0 && marker <= 0xD7)) continue;
      if (marker == 0xD9 || marker == 0xDA) break;
      if (offset + 1 >= bytes.length) break;

      final segLen = (bytes[offset] << 8) | bytes[offset + 1];
      if (segLen < 2 || offset + segLen > bytes.length) break;

      if (marker == 0xE1 && segLen >= 16) {
        final exifStart = offset + 2;
        if (bytes[exifStart] == 0x45 && // E
            bytes[exifStart + 1] == 0x78 && // x
            bytes[exifStart + 2] == 0x69 && // i
            bytes[exifStart + 3] == 0x66 && // f
            bytes[exifStart + 4] == 0x00 &&
            bytes[exifStart + 5] == 0x00) {
          orientation = _parseExifOrientation(
            bytes,
            exifStart + 6,
            offset + segLen,
          );
        }
      } else if (marker == 0xC0 || marker == 0xC1 || marker == 0xC2) {
        if (offset + 6 < bytes.length) {
          final h = (bytes[offset + 3] << 8) | bytes[offset + 4];
          final w = (bytes[offset + 5] << 8) | bytes[offset + 6];
          if (w > 0 && h > 0) {
            final swap = orientation >= 5 && orientation <= 8;
            return swap ? (h, w) : (w, h);
          }
        }
      }

      offset += segLen;
    }
    return null;
  }

  static int _parseExifOrientation(Uint8List bytes, int tiffStart, int end) {
    if (tiffStart + 8 > end) return 1;
    final littleEndian =
        bytes[tiffStart] == 0x49 && bytes[tiffStart + 1] == 0x49;
    final bigEndian = bytes[tiffStart] == 0x4D && bytes[tiffStart + 1] == 0x4D;
    if (!littleEndian && !bigEndian) return 1;

    int readU16(int pos) => littleEndian
        ? (bytes[pos] | (bytes[pos + 1] << 8))
        : ((bytes[pos] << 8) | bytes[pos + 1]);

    int readU32(int pos) => littleEndian
        ? (bytes[pos] |
            (bytes[pos + 1] << 8) |
            (bytes[pos + 2] << 16) |
            (bytes[pos + 3] << 24))
        : ((bytes[pos] << 24) |
            (bytes[pos + 1] << 16) |
            (bytes[pos + 2] << 8) |
            bytes[pos + 3]);

    final ifdOffset = readU32(tiffStart + 4);
    final ifdStart = tiffStart + ifdOffset;
    if (ifdStart + 2 > end) return 1;

    final entryCount = readU16(ifdStart);
    for (var i = 0; i < entryCount; i++) {
      final entry = ifdStart + 2 + i * 12;
      if (entry + 12 > end) break;
      final tag = readU16(entry);
      if (tag == 0x0112) {
        return readU16(entry + 8);
      }
    }
    return 1;
  }
}
