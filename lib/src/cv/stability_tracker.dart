import '../models/frame_detection_result.dart';
import '../models/normalized_quad.dart';

/// Immutable snapshot of smoothed quad state and auto-shutter readiness.
class StabilitySnapshot {
  /// Creates a [StabilitySnapshot].
  const StabilitySnapshot({
    required this.smoothedQuad,
    required this.steadyProgress,
    required this.shouldTriggerAutoCapture,
    required this.effectiveHint,
  });

  /// Exponentially smoothed document corners for jitter-free overlay rendering,
  /// or `null` if no document is currently tracked.
  final NormalizedQuad? smoothedQuad;

  /// Auto-shutter countdown progress from `0.0` to `1.0`.
  final double steadyProgress;

  /// `true` on the frame where steady duration completes and auto-shutter
  /// should fire.
  final bool shouldTriggerAutoCapture;

  /// Updated guidance hint incorporating steady/capturing state.
  final ScanGuidanceHint effectiveHint;
}

/// Smooths real-time detected quads via an Exponential Moving Average (EMA) and
/// tracks corner stability for hands-free auto-shutter.
class StabilityTracker {
  /// Creates a [StabilityTracker].
  StabilityTracker({
    this.smoothingFactor = 0.38,
    this.maxSteadyDisplacement = 0.028,
    this.steadyDuration = const Duration(milliseconds: 750),
    this.maxMissedFramesGrace = 4,
  });

  /// EMA weight (`0.0..1.0`) applied to incoming detections (`higher` = faster response).
  final double smoothingFactor;

  /// Maximum normalized corner movement (`0.0..1.0`) tolerated while accumulating
  /// steady time.
  final double maxSteadyDisplacement;

  /// Required continuous steady duration before firing auto-capture.
  final Duration steadyDuration;

  /// Number of consecutive missed detections tolerated before clearing the
  /// smoothed overlay quad.
  final int maxMissedFramesGrace;

  NormalizedQuad? _smoothedQuad;
  NormalizedQuad? _anchorQuad;
  DateTime? _steadyStartTime;
  int _missedFrames = 0;
  bool _hasTriggeredCurrentLock = false;

  /// Resets all tracking state (e.g., after a capture or mode switch).
  void reset() {
    _smoothedQuad = null;
    _anchorQuad = null;
    _steadyStartTime = null;
    _missedFrames = 0;
    _hasTriggeredCurrentLock = false;
  }

  /// Updates the tracker with the latest [detection] at timestamp [now].
  StabilitySnapshot update(
    FrameDetectionResult detection, {
    required bool autoCaptureEnabled,
    required double minSharpnessScore,
    DateTime? now,
  }) {
    final timestamp = now ?? DateTime.now();
    final detected = detection.quad;

    if (detected == null) {
      _missedFrames++;
      _steadyStartTime = null;
      _anchorQuad = null;
      if (_missedFrames > maxMissedFramesGrace) {
        _smoothedQuad = null;
        _hasTriggeredCurrentLock = false;
      }
      return StabilitySnapshot(
        smoothedQuad: _smoothedQuad,
        steadyProgress: 0.0,
        shouldTriggerAutoCapture: false,
        effectiveHint: detection.hint,
      );
    }

    _missedFrames = 0;

    // Smooth corners; snap immediately if jumping from null or a large relocation.
    if (_smoothedQuad == null ||
        _smoothedQuad!.maxCornerDisplacement(detected) > 0.18) {
      _smoothedQuad = detected;
    } else {
      _smoothedQuad = _smoothedQuad!.lerp(detected, smoothingFactor);
    }

    if (!autoCaptureEnabled ||
        detection.sharpnessScore < minSharpnessScore ||
        _hasTriggeredCurrentLock) {
      if (detection.sharpnessScore < minSharpnessScore) {
        _steadyStartTime = null;
        _anchorQuad = null;
      }
      return StabilitySnapshot(
        smoothedQuad: _smoothedQuad,
        steadyProgress: 0.0,
        shouldTriggerAutoCapture: false,
        effectiveHint: detection.sharpnessScore < minSharpnessScore
            ? ScanGuidanceHint.holdStillBlur
            : detection.hint,
      );
    }

    if (_anchorQuad == null ||
        _smoothedQuad!.maxCornerDisplacement(_anchorQuad!) >
            maxSteadyDisplacement) {
      _anchorQuad = _smoothedQuad;
      _steadyStartTime = timestamp;
      return StabilitySnapshot(
        smoothedQuad: _smoothedQuad,
        steadyProgress: 0.05,
        shouldTriggerAutoCapture: false,
        effectiveHint: ScanGuidanceHint.holdSteady,
      );
    }

    final elapsedMs = timestamp.difference(_steadyStartTime!).inMilliseconds;
    final targetMs = steadyDuration.inMilliseconds <= 0
        ? 1
        : steadyDuration.inMilliseconds;
    final progress = (elapsedMs / targetMs).clamp(0.0, 1.0);

    if (progress >= 1.0) {
      _hasTriggeredCurrentLock = true;
      return StabilitySnapshot(
        smoothedQuad: _smoothedQuad,
        steadyProgress: 1.0,
        shouldTriggerAutoCapture: true,
        effectiveHint: ScanGuidanceHint.capturing,
      );
    }

    return StabilitySnapshot(
      smoothedQuad: _smoothedQuad,
      steadyProgress: progress,
      shouldTriggerAutoCapture: false,
      effectiveHint: ScanGuidanceHint.holdSteady,
    );
  }
}
