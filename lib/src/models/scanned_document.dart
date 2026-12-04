import 'dart:typed_data';

import 'document_type.dart';
import 'normalized_quad.dart';
import 'scan_filter_type.dart';

/// Final output of a completed document scan, including processed image bytes
/// and geometric metadata.
class ScannedDocument {
  /// Creates a [ScannedDocument].
  const ScannedDocument({
    required this.bytes,
    required this.width,
    required this.height,
    required this.appliedQuad,
    required this.appliedFilter,
    required this.documentType,
    this.rotationQuarterTurns = 0,
    this.sourceFilePath,
  });

  /// JPEG-encoded bytes of the perspective-cropped and filtered document.
  final Uint8List bytes;

  /// Pixel width of the processed output image.
  final int width;

  /// Pixel height of the processed output image.
  final int height;

  /// Normalized 4-corner quad applied to the upright source image.
  final NormalizedQuad appliedQuad;

  /// Image enhancement filter applied to produce [bytes].
  final ScanFilterType appliedFilter;

  /// Document preset active during capture.
  final DocumentType documentType;

  /// Number of clockwise 90-degree rotations (`0..3`) applied after cropping.
  final int rotationQuarterTurns;

  /// Optional file path of the raw camera capture before cropping.
  final String? sourceFilePath;

  /// Aspect ratio (`width / height`) of the final processed scan.
  double get aspectRatio => height == 0 ? 1.0 : width / height;
}
