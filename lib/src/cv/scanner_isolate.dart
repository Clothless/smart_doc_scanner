import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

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
  bool _disposed = false;

  /// Whether a frame is currently being processed by the background isolate.
  bool get isBusy => _pendingCompleter != null;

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

  /// Terminates the worker isolate and releases ports.
  Future<void> dispose() async {
    _disposed = true;
    final pending = _pendingCompleter;
    _pendingCompleter = null;
    if (pending != null && !pending.isCompleted) {
      pending.complete(const FrameDetectionResult.empty());
    }
    await _subscription?.cancel();
    _receivePort?.close();
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _workerSendPort = null;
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
    int maxSourceDimension = 2600,
    bool runAutoDetection = true,
  }) {
    return Isolate.run(() {
      final decoded = img.decodeImage(encodedBytes);
      if (decoded == null) {
        throw const FormatException('Unable to decode captured image bytes.');
      }

      var upright = img.bakeOrientation(decoded);
      if (upright.width > maxSourceDimension ||
          upright.height > maxSourceDimension) {
        upright = upright.width >= upright.height
            ? img.copyResize(upright, width: maxSourceDimension)
            : img.copyResize(upright, height: maxSourceDimension);
      }

      final rgbaBytes = upright.getBytes(order: img.ChannelOrder.rgba);
      final rgbaBuffer = RgbaBuffer(
        bytes: rgbaBytes,
        width: upright.width,
        height: upright.height,
      );

      late final NormalizedQuad resolvedQuad;
      late final double confidence;
      if (runAutoDetection) {
        final gray = FrameConverter.fromRgbaBytes(
          rgbaBytes,
          width: upright.width,
          height: upright.height,
          maxDimension: 340,
        );

        final detection = QuadDetector.detect(
          gray,
          documentType: documentType,
          minSharpnessScore: 0.0,
        );

        resolvedQuad = detection.quad ??
            hintQuad ??
            NormalizedQuad.defaultInset(0.07);
        confidence = detection.confidence;
      } else {
        resolvedQuad = hintQuad ?? NormalizedQuad.fullFrame;
        confidence = 0.0;
      }

      final displayJpeg = Uint8List.fromList(
        img.encodeJpg(upright, quality: 88),
      );

      return PreparedCaptureImage(
        rgbaBuffer: rgbaBuffer,
        uprightJpegBytes: displayJpeg,
        initialQuad: resolvedQuad,
        detectionConfidence: confidence,
      );
    });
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

  /// Applies [filter] to an already-warped [warpedBuffer] and encodes it as
  /// JPEG bytes in a background isolate.
  static Future<Uint8List> applyFilterAndEncodeJpeg(
    RgbaBuffer warpedBuffer, {
    required ScanFilterType filter,
    int jpegQuality = 92,
  }) {
    return Isolate.run(() {
      final filtered = ImageFilters.apply(warpedBuffer, filter);
      final outImg = img.Image.fromBytes(
        width: filtered.width,
        height: filtered.height,
        bytes: filtered.bytes.buffer,
        bytesOffset: filtered.bytes.offsetInBytes,
        numChannels: 4,
        order: img.ChannelOrder.rgba,
      );
      return Uint8List.fromList(img.encodeJpg(outImg, quality: jpegQuality));
    });
  }

  /// Complete end-to-end headless scan pipeline on [encodedBytes].
  ///
  /// When [autoCrop] is `false` and [overrideQuad] is `null`, returns the
  /// upright full-frame image (with optional [rotationQuarterTurns] and
  /// [filter]) without perspective cropping.
  static Future<ScannedDocument> scanBytes(
    Uint8List encodedBytes, {
    DocumentType documentType = DocumentType.auto,
    ScanFilterType filter = ScanFilterType.magicColor,
    bool autoCrop = true,
    NormalizedQuad? overrideQuad,
    NormalizedQuad? hintQuad,
    int rotationQuarterTurns = 0,
    int maxOutputDimension = 2400,
    int jpegQuality = 92,
    String? sourceFilePath,
  }) async {
    if (!autoCrop && overrideQuad == null) {
      final result = await Isolate.run(() {
        final decoded = img.decodeImage(encodedBytes);
        if (decoded == null) {
          throw const FormatException('Unable to decode captured image bytes.');
        }

        var upright = img.bakeOrientation(decoded);
        if (upright.width > maxOutputDimension ||
            upright.height > maxOutputDimension) {
          upright = upright.width >= upright.height
              ? img.copyResize(upright, width: maxOutputDimension)
              : img.copyResize(upright, height: maxOutputDimension);
        }

        var buffer = RgbaBuffer(
          bytes: upright.getBytes(order: img.ChannelOrder.rgba),
          width: upright.width,
          height: upright.height,
        );
        final turns = ((rotationQuarterTurns % 4) + 4) % 4;
        if (turns != 0) {
          buffer = PerspectiveTransformer.rotateQuarterTurns(buffer, turns);
        }

        final filtered = ImageFilters.apply(buffer, filter);
        final outImg = img.Image.fromBytes(
          width: filtered.width,
          height: filtered.height,
          bytes: filtered.bytes.buffer,
          bytesOffset: filtered.bytes.offsetInBytes,
          numChannels: 4,
          order: img.ChannelOrder.rgba,
        );
        final jpeg = Uint8List.fromList(
          img.encodeJpg(outImg, quality: jpegQuality),
        );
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
      });
      return result;
    }

    final prepared = await prepareCapture(
      encodedBytes,
      documentType: documentType,
      hintQuad: overrideQuad ?? hintQuad,
      runAutoDetection: overrideQuad == null,
    );
    final quad = overrideQuad ?? prepared.initialQuad;
    final warped = await warpBuffer(
      prepared.rgbaBuffer,
      quad: quad,
      documentType: documentType,
      maxOutputDimension: maxOutputDimension,
      rotationQuarterTurns: rotationQuarterTurns,
    );
    final jpeg = await applyFilterAndEncodeJpeg(
      warped,
      filter: filter,
      jpegQuality: jpegQuality,
    );
    return ScannedDocument(
      bytes: jpeg,
      width: warped.width,
      height: warped.height,
      appliedQuad: quad,
      appliedFilter: filter,
      documentType: documentType,
      rotationQuarterTurns: rotationQuarterTurns,
      sourceFilePath: sourceFilePath,
    );
  }
}
