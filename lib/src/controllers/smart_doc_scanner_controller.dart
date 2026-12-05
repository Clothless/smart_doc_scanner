import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';

import '../cv/frame_converter.dart';
import '../cv/scanner_isolate.dart';
import '../cv/stability_tracker.dart';
import '../models/document_type.dart';
import '../models/frame_detection_result.dart';
import '../models/normalized_quad.dart';
import '../models/scanner_config.dart';

/// Raw photo capture payload emitted before entering the crop/filter stage.
class RawPhotoCapture {
  /// Creates a [RawPhotoCapture].
  const RawPhotoCapture({
    required this.bytes,
    required this.filePath,
    required this.detectedQuad,
    required this.documentType,
    this.previewAspectRatio,
  });

  /// Encoded JPEG bytes from the camera sensor.
  final Uint8List bytes;

  /// Temporary file path created by the `camera` plugin.
  final String filePath;

  /// Smoothed live quad locked right before shutter fired, if any.
  final NormalizedQuad? detectedQuad;

  /// Active document preset when the capture occurred.
  final DocumentType documentType;

  /// Aspect ratio (`width / height`) of the upright live preview frame when
  /// [detectedQuad] was captured, used to remap into still-photo dimensions.
  final double? previewAspectRatio;
}

/// Manages camera lifecycle, live background frame analysis, torch control, and
/// steady-state auto-shutter triggering.
class SmartDocScannerController extends ChangeNotifier {
  /// Creates a [SmartDocScannerController] configured with [config].
  SmartDocScannerController({
    this.config = const ScannerConfig(),
    this.onAutoCapture,
  })  : _documentType = config.documentType,
        _autoCaptureEnabled = config.enableAutoCapture,
        _stabilityTracker = StabilityTracker(
          steadyDuration: config.autoCaptureSteadyDuration,
        );

  /// Active scanner configuration.
  final ScannerConfig config;

  /// Callback invoked automatically when steady auto-shutter captures a photo.
  final ValueChanged<RawPhotoCapture>? onAutoCapture;

  final LiveScannerIsolate _isolate = LiveScannerIsolate();
  final StabilityTracker _stabilityTracker;

  CameraController? _cameraController;
  CameraDescription? _cameraDescription;
  DocumentType _documentType;
  bool _autoCaptureEnabled;
  bool _torchEnabled = false;
  bool _isInitialized = false;
  bool _isCapturing = false;
  bool _isStreaming = false;
  bool _disposed = false;
  String? _errorMessage;

  NormalizedQuad? _smoothedQuad;
  double? _lastPreviewAspectRatio;
  double _steadyProgress = 0.0;
  double _confidence = 0.0;
  ScanGuidanceHint _guidanceHint = ScanGuidanceHint.searching;

  /// Underlying `camera` controller once initialized.
  CameraController? get cameraController => _cameraController;

  /// Long-lived background isolate shared with post-capture processing.
  LiveScannerIsolate get workerIsolate => _isolate;

  /// Whether the camera preview is ready to render.
  bool get isInitialized => _isInitialized;

  /// Whether a high-resolution photo capture is currently in flight.
  bool get isCapturing => _isCapturing;

  /// Error message if camera discovery or permission failed.
  String? get errorMessage => _errorMessage;

  /// Currently selected document preset.
  DocumentType get documentType => _documentType;

  /// Whether hands-free auto-shutter is currently enabled.
  bool get autoCaptureEnabled => _autoCaptureEnabled;

  /// Whether the camera flash/torch is currently illuminated.
  bool get torchEnabled => _torchEnabled;

  /// Latest exponentially smoothed document corners in `[0.0, 1.0]` space.
  NormalizedQuad? get smoothedQuad => _smoothedQuad;

  /// Auto-capture stability progress (`0.0` to `1.0`).
  double get steadyProgress => _steadyProgress;

  /// Confidence score (`0.0` to `1.0`) of the latest frame detection.
  double get confidence => _confidence;

  /// User-facing guidance message for the current frame state.
  ScanGuidanceHint get guidanceHint => _guidanceHint;

  /// Initializes the rear camera and starts live frame analysis.
  Future<void> initialize() async {
    if (_disposed || _isInitialized) return;
    _errorMessage = null;
    notifyListeners();

    try {
      await _isolate.start();
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        _errorMessage = 'No camera hardware detected on this device.';
        notifyListeners();
        return;
      }

      final backCamera = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      _cameraDescription = backCamera;

      final formatGroup = (!kIsWeb && Platform.isIOS)
          ? ImageFormatGroup.bgra8888
          : ImageFormatGroup.yuv420;

      final controller = CameraController(
        backCamera,
        config.resolutionPreset,
        enableAudio: false,
        imageFormatGroup: formatGroup,
      );
      _cameraController = controller;

      await controller.initialize();
      if (_disposed) {
        await controller.dispose();
        return;
      }

      await controller.setFlashMode(FlashMode.off);
      try {
        await controller.setFocusMode(FocusMode.auto);
      } catch (_) {}
      _isInitialized = true;
      notifyListeners();

      await startLiveAnalysis();
    } on CameraException catch (e) {
      _errorMessage = e.description ?? 'Camera error (${e.code}).';
      notifyListeners();
    } catch (e) {
      _errorMessage = 'Failed to initialize camera: $e';
      notifyListeners();
    }
  }

  /// Starts or resumes the real-time camera preview and frame edge detection.
  Future<void> startLiveAnalysis() async {
    final controller = _cameraController;
    if (_disposed ||
        controller == null ||
        !controller.value.isInitialized ||
        _isStreaming ||
        _isCapturing) {
      return;
    }

    _stabilityTracker.reset();
    _steadyProgress = 0.0;
    _smoothedQuad = null;
    _guidanceHint = ScanGuidanceHint.searching;
    notifyListeners();

    await resumePreview();

    try {
      await controller.startImageStream(_onCameraFrame);
      _isStreaming = true;
    } catch (_) {
      // Ignore stream restart errors on devices that do not support streaming.
    }
  }

  /// Pauses the live camera preview on the current video frame.
  Future<void> pausePreview() async {
    final controller = _cameraController;
    if (_disposed || controller == null || !_isInitialized) return;
    try {
      await controller.pausePreview();
    } catch (_) {}
  }

  /// Resumes the live camera preview after [pausePreview].
  Future<void> resumePreview() async {
    final controller = _cameraController;
    if (_disposed || controller == null || !_isInitialized) return;
    try {
      await controller.resumePreview();
    } catch (_) {}
  }

  /// Stops the real-time image stream (e.g., while editing a captured scan).
  Future<void> stopLiveAnalysis() async {
    final controller = _cameraController;
    if (controller == null || !_isStreaming) return;
    _isStreaming = false;
    if (controller.value.isStreamingImages) {
      try {
        await controller.stopImageStream();
      } catch (_) {}
    }
  }

  /// Changes the active [DocumentType] preset and resets stability tracking.
  void setDocumentType(DocumentType type) {
    if (_documentType == type) return;
    _documentType = type;
    _stabilityTracker.reset();
    _smoothedQuad = null;
    _steadyProgress = 0.0;
    _guidanceHint = ScanGuidanceHint.searching;
    notifyListeners();
  }

  /// Toggles hands-free auto-capture mode.
  void toggleAutoCapture() {
    _autoCaptureEnabled = !_autoCaptureEnabled;
    _stabilityTracker.reset();
    _steadyProgress = 0.0;
    notifyListeners();
  }

  /// Toggles the rear camera torch on or off.
  Future<void> toggleTorch() async {
    final controller = _cameraController;
    if (controller == null || !_isInitialized) return;
    final next = !_torchEnabled;
    try {
      await controller.setFlashMode(next ? FlashMode.torch : FlashMode.off);
      _torchEnabled = next;
      notifyListeners();
    } catch (_) {}
  }

  /// Captures a full-resolution photo and returns a [RawPhotoCapture].
  Future<RawPhotoCapture?> capturePhoto() async {
    final controller = _cameraController;
    if (_disposed || controller == null || !_isInitialized || _isCapturing) {
      return null;
    }

    _isCapturing = true;
    final lockedQuad = _smoothedQuad;
    notifyListeners();

    try {
      await stopLiveAnalysis();
      final xFile = await controller.takePicture();
      final bytesFuture = xFile.readAsBytes();
      if (config.requiresEditorScreen) {
        await pausePreview();
      }
      final bytes = await bytesFuture;

      return RawPhotoCapture(
        bytes: bytes,
        filePath: xFile.path,
        detectedQuad: lockedQuad,
        documentType: _documentType,
        previewAspectRatio: _lastPreviewAspectRatio,
      );
    } catch (e) {
      if (config.requiresEditorScreen) {
        await resumePreview();
      }
      _errorMessage = 'Capture failed: $e';
      return null;
    } finally {
      _isCapturing = false;
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  void _onCameraFrame(CameraImage image) {
    if (_disposed || _isCapturing || _isolate.isBusy || image.planes.isEmpty) {
      return;
    }

    final plane = image.planes.first;
    final isBgra = image.format.group == ImageFormatGroup.bgra8888;
    final sensorOrientation = _cameraDescription?.sensorOrientation ?? 90;
    final rotationDegrees = image.width < image.height ? 0 : sensorOrientation;

    // Downsample directly on the native buffer so we only transfer ~38 KB to
    // the background isolate instead of copying multi-megabyte planes.
    final gray = FrameConverter.downsampleCameraPlane(
      bytes: plane.bytes,
      width: image.width,
      height: image.height,
      bytesPerRow: plane.bytesPerRow,
      bytesPerPixel: plane.bytesPerPixel ?? (isBgra ? 4 : 1),
      isBgra: isBgra,
      rotationDegrees: rotationDegrees,
      maxDimension: 220,
    );
    if (gray.height > 0) {
      _lastPreviewAspectRatio = gray.width / gray.height;
    }

    unawaited(_processFrameAsync(gray));
  }

  Future<void> _processFrameAsync(GrayscaleFrame grayFrame) async {
    final detection = await _isolate.analyzeGrayscaleFrame(
      grayFrame,
      documentType: _documentType,
      minSharpnessScore: config.minSharpnessScore,
    );
    if (_disposed || _isCapturing || detection == null) return;

    final snapshot = _stabilityTracker.update(
      detection,
      autoCaptureEnabled: _autoCaptureEnabled,
      minSharpnessScore: config.minSharpnessScore,
    );

    _smoothedQuad = snapshot.smoothedQuad;
    _steadyProgress = snapshot.steadyProgress;
    _confidence = detection.confidence;
    _guidanceHint = snapshot.effectiveHint;
    notifyListeners();

    if (snapshot.shouldTriggerAutoCapture && onAutoCapture != null) {
      final capture = await capturePhoto();
      if (capture != null && !_disposed) {
        onAutoCapture!(capture);
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    final wasStreaming = _isStreaming;
    _isStreaming = false;
    unawaited(_isolate.dispose());
    final controller = _cameraController;
    _cameraController = null;
    if (controller != null) {
      unawaited(
          _disposeCameraController(controller, wasStreaming: wasStreaming));
    }
    super.dispose();
  }

  Future<void> _disposeCameraController(
    CameraController controller, {
    required bool wasStreaming,
  }) async {
    if (wasStreaming && controller.value.isStreamingImages) {
      try {
        await controller.stopImageStream();
      } catch (_) {}
    }
    await controller.dispose();
  }
}
