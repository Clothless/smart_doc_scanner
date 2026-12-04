/// Pure-Dart automatic document, ID card, and passport scanner for Flutter.
///
/// Provides real-time camera edge detection, steady-state auto-shutter,
/// interactive 4-point perspective cropping with a corner magnifier loupe,
/// 8-DOF homography warping, and integral-image enhancement filters.
library smart_doc_scanner;

import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'src/cv/scanner_isolate.dart';
import 'src/models/document_type.dart';
import 'src/models/normalized_quad.dart';
import 'src/models/scan_filter_type.dart';
import 'src/models/scanned_document.dart';
import 'src/models/scanner_config.dart';
import 'src/ui/scan_editor_screen.dart';
import 'src/ui/smart_doc_scanner_screen.dart';

export 'package:camera/camera.dart' show ResolutionPreset;
export 'src/controllers/smart_doc_scanner_controller.dart'
    show RawPhotoCapture, SmartDocScannerController;
export 'src/cv/edge_detector.dart'
    show EdgeDetectionOutput, EdgeDetector, RgbaPaperMasks;
export 'src/cv/frame_converter.dart'
    show FrameConverter, GrayscaleFrame, RawCameraFrame;
export 'src/cv/image_filters.dart' show ImageFilters;
export 'src/cv/perspective_transformer.dart'
    show PerspectiveTransformer, RgbaBuffer;
export 'src/cv/quad_detector.dart' show QuadDetector;
export 'src/cv/scanner_isolate.dart'
    show
        DocumentImageProcessor,
        LiveScannerIsolate,
        PreparedCaptureImage,
        WarpedScanResult;
export 'src/cv/stability_tracker.dart' show StabilitySnapshot, StabilityTracker;
export 'src/models/document_type.dart' show DocumentType;
export 'src/models/frame_detection_result.dart'
    show FrameDetectionResult, ScanGuidanceHint;
export 'src/models/normalized_quad.dart' show NormalizedQuad;
export 'src/models/scan_filter_type.dart' show ScanFilterType;
export 'src/models/scanned_document.dart' show ScannedDocument;
export 'src/models/scanner_config.dart' show ScannerConfig;
export 'src/models/scanner_labels.dart' show ScannerLabels;
export 'src/ui/perspective_cropper.dart' show PerspectiveCropper;
export 'src/ui/quad_overlay_painter.dart' show QuadOverlayPainter;
export 'src/ui/scan_editor_screen.dart' show ScanEditorScreen;
export 'src/ui/smart_doc_scanner_screen.dart' show SmartDocScannerScreen;

/// High-level entry points for launching the camera scanner, opening existing
/// images in the interactive perspective cropper, or running headless scans.
class SmartDocScanner {
  const SmartDocScanner._();

  /// Pushes the full-screen camera [SmartDocScannerScreen] and resolves with
  /// the resulting [ScannedDocument], or `null` if cancelled by the user.
  static Future<ScannedDocument?> scan(
    BuildContext context, {
    ScannerConfig config = const ScannerConfig(),
  }) {
    return Navigator.of(context).push<ScannedDocument>(
      MaterialPageRoute<ScannedDocument>(
        builder: (_) => SmartDocScannerScreen(config: config),
      ),
    );
  }

  /// Opens [imageBytes] (e.g., picked from the photo gallery or file system)
  /// directly in the interactive 4-point [ScanEditorScreen] with automatic
  /// initial edge detection and enhancement filters.
  static Future<ScannedDocument?> editImageBytes(
    BuildContext context, {
    required Uint8List imageBytes,
    ScannerConfig config = const ScannerConfig.interactive(),
    DocumentType? documentType,
    NormalizedQuad? hintQuad,
    double? hintAspectRatio,
    String? sourceFilePath,
  }) {
    return Navigator.of(context).push<ScannedDocument>(
      MaterialPageRoute<ScannedDocument>(
        builder: (_) => ScanEditorScreen(
          rawImageBytes: imageBytes,
          config: config,
          documentType: documentType ?? config.documentType,
          hintQuad: hintQuad,
          hintAspectRatio: hintAspectRatio,
          sourceFilePath: sourceFilePath,
        ),
      ),
    );
  }

  /// Headless pure-Dart pipeline that auto-detects document corners in
  /// [imageBytes] (when [autoCrop] is `true`), applies perspective homography
  /// warp, runs [filter], and returns a [ScannedDocument] without showing any UI.
  static Future<ScannedDocument> scanBytes(
    Uint8List imageBytes, {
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
  }) {
    return DocumentImageProcessor.scanBytes(
      imageBytes,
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
    );
  }
}
