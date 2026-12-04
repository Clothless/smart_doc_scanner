import 'dart:math' as math;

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
    this.smoothingFactor = 0.30,
    this.maxSteadyDisplacement = 0.020,
    this.steadyDuration = const Duration(milliseconds: 1500),
    this.maxMissedFramesGrace = 4,
    this.minSteadyFrames = 8,
    this.warmupDuration = const Duration(milliseconds: 700),
    this.minConfidenceForAutoCapture = 0.48,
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

  /// Minimum consecutive steady frames required before auto-capture fires.
  final int minSteadyFrames;

  /// Grace period after [reset] or initial stream start before auto-capture
  /// countdown begins accumulating, giving camera autofocus time to settle.
  final Duration warmupDuration;

  /// Minimum quadrilateral confidence score (`0.0..1.0`) required to count
  /// toward auto-capture stability.
  final double minConfidenceForAutoCapture;

  NormalizedQuad? _smoothedQuad;
  NormalizedQuad? _anchorQuad;
  DateTime? _sessionStartTime;
  DateTime? _steadyStartTime;
  int _steadyFrameCount = 0;
  int _missedFrames = 0;
  bool _hasTriggeredCurrentLock = false;

  /// Resets all tracking state (e.g., after a capture or mode switch).
  void reset() {
    _smoothedQuad = null;
    _anchorQuad = null;
    _sessionStartTime = null;
    _steadyStartTime = null;
    _steadyFrameCount = 0;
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
    _sessionStartTime ??= timestamp;
    final detected = detection.quad;

    if (detected == null) {
      _missedFrames++;
      _steadyStartTime = null;
      _anchorQuad = null;
      _steadyFrameCount = 0;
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

    final isBlurry = detection.sharpnessScore < minSharpnessScore;
    final lowConfidence = detection.confidence < minConfidenceForAutoCapture;
    final inWarmup =
        timestamp.difference(_sessionStartTime!) < warmupDuration;

    if (!autoCaptureEnabled ||
        _hasTriggeredCurrentLock ||
        isBlurry ||
        lowConfidence ||
        inWarmup) {
      _steadyStartTime = null;
      _anchorQuad = null;
      _steadyFrameCount = 0;
      return StabilitySnapshot(
        smoothedQuad: _smoothedQuad,
        steadyProgress: 0.0,
        shouldTriggerAutoCapture: false,
        effectiveHint: isBlurry
            ? ScanGuidanceHint.holdStillBlur
            : (inWarmup || lowConfidence
                ? ScanGuidanceHint.holdSteady
                : detection.hint),
      );
    }

    if (_anchorQuad == null ||
        _smoothedQuad!.maxCornerDisplacement(_anchorQuad!) >
            maxSteadyDisplacement) {
      _anchorQuad = _smoothedQuad;
      _steadyStartTime = timestamp;
      _steadyFrameCount = 1;
      return StabilitySnapshot(
        smoothedQuad: _smoothedQuad,
        steadyProgress: 0.04,
        shouldTriggerAutoCapture: false,
        effectiveHint: ScanGuidanceHint.holdSteady,
      );
    }

    _steadyFrameCount++;
    final elapsedMs = timestamp.difference(_steadyStartTime!).inMilliseconds;
    final targetMs = steadyDuration.inMilliseconds <= 0
        ? 1
        : steadyDuration.inMilliseconds;
    final timeProgress = (elapsedMs / targetMs).clamp(0.0, 1.0);
    final frameProgress = minSteadyFrames <= 1
        ? 1.0
        : (_steadyFrameCount / minSteadyFrames).clamp(0.0, 1.0);
    final progress = math.min(timeProgress, frameProgress);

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
