import 'normalized_quad.dart';

/// Guidance hint emitted by the real-time frame analyzer.
enum ScanGuidanceHint {
  /// Looking for a document in the camera view.
  searching('Position document inside the frame'),

  /// Detected document is too small; move the camera closer.
  moveCloser('Move closer to the document'),

  /// Camera feed is too dark; enable torch or improve lighting.
  tooDark('Lighting is low — try turning on flash'),

  /// Motion blur or out-of-focus frame detected.
  holdStillBlur('Hold camera steady to focus'),

  /// Document is locked on and stability countdown is progressing.
  holdSteady('Hold steady...'),

  /// Document is ready for immediate capture.
  capturing('Capturing!');

  const ScanGuidanceHint(this.message);

  /// User-facing guidance text displayed in the scanner overlay.
  final String message;
}

/// Result of analyzing a single camera preview frame in the CV pipeline.
class FrameDetectionResult {
  /// Creates a [FrameDetectionResult].
  const FrameDetectionResult({
    required this.quad,
    required this.confidence,
    required this.sharpnessScore,
    required this.meanBrightness,
    required this.hint,
    required this.processingTimeMs,
  });

  /// Creates an empty initial state before the first frame is analyzed.
  const FrameDetectionResult.empty()
      : quad = null,
        confidence = 0.0,
        sharpnessScore = 0.0,
        meanBrightness = 128.0,
        hint = ScanGuidanceHint.searching,
        processingTimeMs = 0;

  /// Detected document corners in normalized `[0.0, 1.0]` preview space, or
  /// `null` when no valid quadrilateral was found.
  final NormalizedQuad? quad;

  /// Detection quality score from `0.0` (none) to `1.0` (strong edge lock).
  final double confidence;

  /// Laplacian variance sharpness estimate; higher values indicate crisper focus.
  final double sharpnessScore;

  /// Average grayscale luminance (`0.0` to `255.0`) of the frame.
  final double meanBrightness;

  /// Actionable UI guidance hint derived from frame metrics.
  final ScanGuidanceHint hint;

  /// Time spent analyzing this frame in milliseconds.
  final int processingTimeMs;

  /// Whether a valid document quad was detected in this frame.
  bool get hasQuad => quad != null;
}
