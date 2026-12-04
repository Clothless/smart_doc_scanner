import 'frame_detection_result.dart';

/// Customizable user-facing guidance messages displayed in the scanner overlay
/// for each [ScanGuidanceHint] state.
class ScannerLabels {
  /// Creates a [ScannerLabels] with clear English defaults.
  const ScannerLabels({
    this.searching = 'Position document inside the frame',
    this.moveCloser = 'Move closer to the document',
    this.tooDark = 'Lighting is low — try turning on flash',
    this.holdStillBlur = 'Hold camera steady to focus',
    this.holdSteady = 'Hold steady...',
    this.capturing = 'Capturing!',
  });

  /// Shown while searching for a document in the camera feed.
  final String searching;

  /// Shown when the detected document occupies too little of the frame.
  final String moveCloser;

  /// Shown when scene brightness is low and flash may help.
  final String tooDark;

  /// Shown when motion blur or lack of focus is detected.
  final String holdStillBlur;

  /// Shown while the document quad is locked and steady-capture is counting down.
  final String holdSteady;

  /// Shown when steady countdown completes and capture triggers.
  final String capturing;

  /// Returns the configured text corresponding to [hint].
  String textFor(ScanGuidanceHint hint) {
    switch (hint) {
      case ScanGuidanceHint.searching:
        return searching;
      case ScanGuidanceHint.moveCloser:
        return moveCloser;
      case ScanGuidanceHint.tooDark:
        return tooDark;
      case ScanGuidanceHint.holdStillBlur:
        return holdStillBlur;
      case ScanGuidanceHint.holdSteady:
        return holdSteady;
      case ScanGuidanceHint.capturing:
        return capturing;
    }
  }
}
