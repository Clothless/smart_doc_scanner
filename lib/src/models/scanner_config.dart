import 'package:flutter/material.dart';

import 'document_type.dart';
import 'scan_filter_type.dart';

/// Configuration options for `SmartDocScanner` and `SmartDocScannerScreen`.
class ScannerConfig {
  /// Creates a [ScannerConfig] with sensible defaults for mobile scanning.
  const ScannerConfig({
    this.initialDocumentType = DocumentType.auto,
    this.availableDocumentTypes = const <DocumentType>[
      DocumentType.auto,
      DocumentType.document,
      DocumentType.idCard,
      DocumentType.passport,
      DocumentType.receipt,
    ],
    this.enableAutoCapture = true,
    this.autoCaptureSteadyDuration = const Duration(milliseconds: 750),
    this.defaultFilter = ScanFilterType.magicColor,
    this.showCropAndFilterEditor = true,
    this.enableTorchToggle = true,
    this.jpegQuality = 92,
    this.maxOutputDimension = 2400,
    this.minSharpnessScore = 18.0,
    this.accentColor = const Color(0xFF10B981),
  });

  /// Initial document preset selected when opening the scanner.
  final DocumentType initialDocumentType;

  /// Document presets offered in the bottom mode switcher.
  ///
  /// Pass a single-element list to hide the mode switcher and lock the scanner
  /// to one preset (e.g., `[DocumentType.idCard]`).
  final List<DocumentType> availableDocumentTypes;

  /// Whether the shutter triggers automatically once a detected document stays
  /// steady for [autoCaptureSteadyDuration].
  final bool enableAutoCapture;

  /// Duration the document corners must remain steady before auto-capture fires.
  final Duration autoCaptureSteadyDuration;

  /// Enhancement filter applied initially after perspective warp.
  final ScanFilterType defaultFilter;

  /// Whether to open the interactive 4-point crop & filter review screen after
  /// capturing a photo. When `false`, the warped & filtered scan is returned
  /// immediately.
  final bool showCropAndFilterEditor;

  /// Whether to display the flash/torch toggle button in the scanner header.
  final bool enableTorchToggle;

  /// Output JPEG encoding quality (`1` to `100`).
  final int jpegQuality;

  /// Maximum width or height (in pixels) of the final perspective-corrected scan.
  final int maxOutputDimension;

  /// Minimum Laplacian variance sharpness score required for auto-capture.
  final double minSharpnessScore;

  /// Primary accent color used for the detected polygon, handles, and active controls.
  final Color accentColor;
}
