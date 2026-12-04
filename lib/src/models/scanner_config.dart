import 'package:camera/camera.dart' show ResolutionPreset;
import 'package:flutter/material.dart';

import 'document_type.dart';
import 'scan_filter_type.dart';
import 'scanner_labels.dart';

/// Configuration options for `SmartDocScanner` and `SmartDocScannerScreen`.
class ScannerConfig {
  /// Creates a [ScannerConfig] with sensible defaults for direct auto-cropped
  /// document capture.
  ///
  /// By default, [autoCrop] is `true` while [showPerspectiveCrop] and
  /// [showPreview] are `false`, returning the cropped & enhanced scan
  /// immediately upon capture.
  const ScannerConfig({
    this.documentType = DocumentType.auto,
    this.enableAutoCapture = true,
    this.autoCaptureSteadyDuration = const Duration(milliseconds: 1500),
    this.autoCrop = true,
    this.showPerspectiveCrop = false,
    this.showPreview = false,
    this.allowFilterSelection = true,
    this.defaultFilter = ScanFilterType.enhanced,
    this.enableTorchToggle = true,
    this.jpegQuality = 92,
    this.maxOutputDimension = 2400,
    this.minSharpnessScore = 18.0,
    this.resolutionPreset = ResolutionPreset.veryHigh,
    this.trimBackgroundBorders = true,
    this.accentColor = const Color(0xFF10B981),
    this.frameColor,
    this.showFrameCornerDots = true,
    this.labels = const ScannerLabels(),
    this.loadingWidget,
  });

  /// Preset tuned for eKYC identity flows (e.g., ID cards & passports): locks
  /// the scanner to [documentType], automatically crops the detected document,
  /// and returns it directly without extra review screens unless enabled.
  const ScannerConfig.ekyc({
    this.documentType = DocumentType.idCard,
    this.enableAutoCapture = true,
    this.autoCaptureSteadyDuration = const Duration(milliseconds: 1500),
    this.showPerspectiveCrop = false,
    this.showPreview = false,
    this.defaultFilter = ScanFilterType.enhanced,
    this.enableTorchToggle = true,
    this.jpegQuality = 92,
    this.maxOutputDimension = 2400,
    this.minSharpnessScore = 18.0,
    this.resolutionPreset = ResolutionPreset.veryHigh,
    this.trimBackgroundBorders = true,
    this.accentColor = const Color(0xFF10B981),
    this.frameColor,
    this.showFrameCornerDots = true,
    this.labels = const ScannerLabels(),
    this.loadingWidget,
  })  : autoCrop = true,
        allowFilterSelection = false;

  /// Preset for direct capture pipelines (such as multi-page PDF builders)
  /// that return the scanned image right after shutter without crop or preview
  /// UI.
  const ScannerConfig.directDocument({
    this.documentType = DocumentType.auto,
    this.enableAutoCapture = true,
    this.autoCaptureSteadyDuration = const Duration(milliseconds: 1500),
    this.autoCrop = true,
    this.defaultFilter = ScanFilterType.enhanced,
    this.enableTorchToggle = true,
    this.jpegQuality = 92,
    this.maxOutputDimension = 2400,
    this.minSharpnessScore = 18.0,
    this.resolutionPreset = ResolutionPreset.veryHigh,
    this.trimBackgroundBorders = true,
    this.accentColor = const Color(0xFF10B981),
    this.frameColor,
    this.showFrameCornerDots = true,
    this.labels = const ScannerLabels(),
    this.loadingWidget,
  })  : showPerspectiveCrop = false,
        showPreview = false,
        allowFilterSelection = false;

  /// Preset enabling the full interactive studio workflow: 4-point manual
  /// perspective crop adjustment followed by preview and filter selection.
  const ScannerConfig.interactive({
    this.documentType = DocumentType.auto,
    this.enableAutoCapture = true,
    this.autoCaptureSteadyDuration = const Duration(milliseconds: 1500),
    this.autoCrop = true,
    this.showPerspectiveCrop = true,
    this.showPreview = true,
    this.allowFilterSelection = true,
    this.defaultFilter = ScanFilterType.enhanced,
    this.enableTorchToggle = true,
    this.jpegQuality = 92,
    this.maxOutputDimension = 2400,
    this.minSharpnessScore = 18.0,
    this.resolutionPreset = ResolutionPreset.veryHigh,
    this.trimBackgroundBorders = true,
    this.accentColor = const Color(0xFF10B981),
    this.frameColor,
    this.showFrameCornerDots = true,
    this.labels = const ScannerLabels(),
    this.loadingWidget,
  });

  /// Document preset active during scanning and perspective warping.
  final DocumentType documentType;

  /// Whether the shutter triggers automatically once a detected document stays
  /// steady for [autoCaptureSteadyDuration].
  final bool enableAutoCapture;

  /// Duration the document corners must remain steady before auto-capture fires.
  final Duration autoCaptureSteadyDuration;

  /// Automatically detects document corners and applies perspective warp.
  ///
  /// When `false` (and [showPerspectiveCrop] is `false`), returns the upright
  /// full-frame capture without cropping.
  final bool autoCrop;

  /// Whether to show the interactive 4-point perspective crop screen after
  /// capture.
  final bool showPerspectiveCrop;

  /// Whether to show the post-capture preview/review screen (Retake, Rotate,
  /// optional Filters, Save) before returning [ScannedDocument].
  final bool showPreview;

  /// Whether to show the enhancement filter selector inside the preview screen.
  ///
  /// Applies only when [showPreview] is `true`.
  final bool allowFilterSelection;

  /// Enhancement filter applied initially after perspective warp (or directly on
  /// full-frame capture when [autoCrop] is `false`).
  final ScanFilterType defaultFilter;

  /// Whether to display the flash/torch toggle button in the scanner header.
  final bool enableTorchToggle;

  /// Output JPEG encoding quality (`1` to `100`).
  final int jpegQuality;

  /// Maximum width or height (in pixels) of the final perspective-corrected scan.
  final int maxOutputDimension;

  /// Minimum Laplacian variance sharpness score required for auto-capture.
  final double minSharpnessScore;

  /// Camera capture resolution preset (defaults to [ResolutionPreset.veryHigh]
  /// for crisp document legibility).
  final ResolutionPreset resolutionPreset;

  /// Whether auto-cropped scans run a conservative post-warp border trim to
  /// eliminate residual desk/background slivers around the paper edges.
  final bool trimBackgroundBorders;

  /// Primary accent color used for handles and active controls.
  final Color accentColor;

  /// Color of the detected document outline frame, defaulting to [accentColor]
  /// when `null`.
  final Color? frameColor;

  /// Whether to draw circular target dots at the four corners of the detected
  /// document frame.
  final bool showFrameCornerDots;

  /// Customizable user-facing guidance strings displayed during scanning.
  final ScannerLabels labels;

  /// Custom loading indicator widget shown while initializing or processing
  /// the captured scan. Defaults to `CircularProgressIndicator(color: accentColor)`.
  final Widget? loadingWidget;

  /// Resolved color used for the detected document frame.
  Color get effectiveFrameColor => frameColor ?? accentColor;

  /// Whether either the perspective cropper or the preview screen should be
  /// shown after capture.
  bool get requiresEditorScreen => showPerspectiveCrop || showPreview;
}
