import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:smart_doc_scanner/smart_doc_scanner.dart';

/// Renders a synthetic grayscale frame containing a filled convex polygon
/// (optionally with rounded corners) against a contrasting background.
GrayscaleFrame _buildSyntheticQuadFrame({
  int width = 200,
  int height = 260,
  required List<Offset> cornersPx,
  int bgLuma = 35,
  int fgLuma = 235,
  double cornerRadius = 0.0,
}) {
  final luma = Uint8List.fromList(List<int>.filled(width * height, bgLuma));
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final pt = Offset(x + 0.5, y + 0.5);
      if (_pointInsideRoundedQuad(pt, cornersPx, cornerRadius)) {
        // Add subtle interior lines/texture so sharpnessScore > 0 and realism holds.
        final isTextLine = (y % 18 == 0) &&
            x > cornersPx[0].dx + 20 &&
            x < cornersPx[1].dx - 20 &&
            y > cornersPx[0].dy + 20 &&
            y < cornersPx[3].dy - 20;
        luma[y * width + x] = isTextLine ? 65 : fgLuma;
      }
    }
  }
  return GrayscaleFrame(luma: luma, width: width, height: height);
}

bool _pointInsideRoundedQuad(
  Offset pt,
  List<Offset> corners,
  double cornerRadius,
) {
  // Half-plane check for clockwise convex quad (screen coords: +x right, +y down).
  var minEdgeDist = double.infinity;
  for (var i = 0; i < 4; i++) {
    final a = corners[i];
    final b = corners[(i + 1) % 4];
    final edge = b - a;
    final len = edge.distance;
    // Signed inward distance for clockwise polygon in +y-down coordinates:
    // cross(edge, pt - a) >= 0 means inside.
    final cross = edge.dx * (pt.dy - a.dy) - edge.dy * (pt.dx - a.dx);
    if (cross < 0) return false;
    final dist = cross / len;
    if (dist < minEdgeDist) minEdgeDist = dist;
  }

  if (cornerRadius > 0) {
    for (final c in corners) {
      final d = (pt - c).distance;
      if (d < cornerRadius && minEdgeDist < cornerRadius * 0.28) {
        // Carve smooth rounded bevel near vertex.
        return false;
      }
    }
  }
  return true;
}

void main() {
  group('NormalizedQuad geometry', () {
    test('orders unordered points clockwise starting from topLeft', () {
      final quad = NormalizedQuad.fromUnorderedPoints(const <Offset>[
        Offset(0.82, 0.88), // bottomRight
        Offset(0.15, 0.85), // bottomLeft
        Offset(0.85, 0.14), // topRight
        Offset(0.12, 0.16), // topLeft
      ]);

      expect(quad.topLeft, const Offset(0.12, 0.16));
      expect(quad.topRight, const Offset(0.85, 0.14));
      expect(quad.bottomRight, const Offset(0.82, 0.88));
      expect(quad.bottomLeft, const Offset(0.15, 0.85));
      expect(quad.isConvex, isTrue);
      expect(quad.isStructurallyValid(), isTrue);
    });

    test('rejects self-intersecting bowtie quads', () {
      const bowtie = NormalizedQuad(
        topLeft: Offset(0.1, 0.1),
        topRight: Offset(0.9, 0.9),
        bottomRight: Offset(0.9, 0.1),
        bottomLeft: Offset(0.1, 0.9),
      );
      expect(bowtie.isConvex, isFalse);
      expect(bowtie.isStructurallyValid(), isFalse);
    });

    test('rotates 90 degrees clockwise four times back to identity', () {
      final original = NormalizedQuad.defaultInset(0.1);
      final rotated4 = original
          .rotate90Clockwise()
          .rotate90Clockwise()
          .rotate90Clockwise()
          .rotate90Clockwise();
      expect(rotated4.maxCornerDisplacement(original), lessThan(1e-9));
    });
  });

  group('FrameConverter', () {
    test('rotates 90-degree sensor Y-plane upright accurately', () {
      // 32x24 landscape sensor where top-left sensor pixel is bright (250).
      // Rotating 90° clockwise maps sensor (0,0) -> upright top-right!
      const srcW = 32;
      const srcH = 24;
      final bytes = Uint8List(srcW * srcH);
      for (var y = 0; y < 6; y++) {
        for (var x = 0; x < 6; x++) {
          bytes[y * srcW + x] = 250;
        }
      }

      final gray = FrameConverter.fromCameraFrame(
        RawCameraFrame(
          bytes: bytes,
          width: srcW,
          height: srcH,
          bytesPerRow: srcW,
          rotationDegrees: 90,
        ),
        maxDimension: 64,
      );

      expect(gray.width, srcH);
      expect(gray.height, srcW);
      // Top-right pixel in upright buffer should carry the 250 patch.
      expect(gray.luma[1 * gray.width + (gray.width - 2)], equals(250));
      expect(gray.luma[1 * gray.width + 1], equals(0));
    });
  });

  group('QuadDetector', () {
    test('detects skewed paper sheet quadrilateral accurately', () {
      const expected = <Offset>[
        Offset(32, 36),
        Offset(172, 28),
        Offset(180, 224),
        Offset(24, 232),
      ];
      final frame = _buildSyntheticQuadFrame(
        width: 200,
        height: 260,
        cornersPx: expected,
      );

      final result = QuadDetector.detect(
        frame,
        documentType: DocumentType.document,
      );

      expect(result.hasQuad, isTrue);
      expect(result.confidence, greaterThan(0.5));

      final detectedPx = result.quad!.scaleToSize(const Size(200, 260));
      for (var i = 0; i < 4; i++) {
        expect((detectedPx[i] - expected[i]).distance, lessThan(8.0));
      }
    });

    test('reconstructs 4 corners on rounded-corner ID card', () {
      const expected = <Offset>[
        Offset(24, 78),
        Offset(178, 74),
        Offset(182, 174),
        Offset(20, 178),
      ];
      final frame = _buildSyntheticQuadFrame(
        width: 200,
        height: 260,
        cornersPx: expected,
        cornerRadius: 12.0,
      );

      final result = QuadDetector.detect(
        frame,
        documentType: DocumentType.idCard,
      );

      expect(result.hasQuad, isTrue);
      final detectedPx = result.quad!.scaleToSize(const Size(200, 260));
      for (var i = 0; i < 4; i++) {
        expect((detectedPx[i] - expected[i]).distance, lessThan(10.0));
      }
    });
  });

  group('StabilityTracker', () {
    test(
        'respects warmup, sharpness, confidence, steady frames, and steady duration before auto-capturing once',
        () {
      final tracker = StabilityTracker(
        steadyDuration: const Duration(milliseconds: 500),
        warmupDuration: const Duration(milliseconds: 300),
        minSteadyFrames: 4,
      );
      final quad = NormalizedQuad.defaultInset(0.12);
      final baseTime = DateTime(2026, 12, 4, 12);

      FrameDetectionResult makeRes({
        double sharpness = 35.0,
        double confidence = 0.85,
      }) =>
          FrameDetectionResult(
            quad: quad,
            confidence: confidence,
            sharpnessScore: sharpness,
            meanBrightness: 140.0,
            hint: ScanGuidanceHint.holdSteady,
            processingTimeMs: 4,
          );

      // Frame within warmup window must not start countdown.
      final warmup = tracker.update(
        makeRes(),
        autoCaptureEnabled: true,
        minSharpnessScore: 18.0,
        now: baseTime,
      );
      expect(warmup.steadyProgress, equals(0.0));
      expect(warmup.shouldTriggerAutoCapture, isFalse);

      // Blurry frame after warmup should not advance steady progress.
      final blurry = tracker.update(
        makeRes(sharpness: 5.0),
        autoCaptureEnabled: true,
        minSharpnessScore: 18.0,
        now: baseTime.add(const Duration(milliseconds: 350)),
      );
      expect(blurry.steadyProgress, equals(0.0));
      expect(blurry.effectiveHint, equals(ScanGuidanceHint.holdStillBlur));

      // Low-confidence frame resets countdown.
      final lowConf = tracker.update(
        makeRes(confidence: 0.30),
        autoCaptureEnabled: true,
        minSharpnessScore: 18.0,
        now: baseTime.add(const Duration(milliseconds: 400)),
      );
      expect(lowConf.steadyProgress, equals(0.0));
      expect(lowConf.shouldTriggerAutoCapture, isFalse);

      // First sharp high-confidence frame after warmup anchors the steady lock.
      final s1 = tracker.update(
        makeRes(),
        autoCaptureEnabled: true,
        minSharpnessScore: 18.0,
        now: baseTime.add(const Duration(milliseconds: 450)),
      );
      expect(s1.shouldTriggerAutoCapture, isFalse);
      expect(s1.steadyProgress, greaterThan(0.0));

      // Second steady frame after full steadyDuration still waits for minSteadyFrames (4).
      final s2 = tracker.update(
        makeRes(),
        autoCaptureEnabled: true,
        minSharpnessScore: 18.0,
        now: baseTime.add(const Duration(milliseconds: 1000)),
      );
      expect(s2.shouldTriggerAutoCapture, isFalse);
      expect(s2.steadyProgress, closeTo(0.5, 0.05));

      // Third steady frame.
      final s3 = tracker.update(
        makeRes(),
        autoCaptureEnabled: true,
        minSharpnessScore: 18.0,
        now: baseTime.add(const Duration(milliseconds: 1050)),
      );
      expect(s3.shouldTriggerAutoCapture, isFalse);

      // Fourth steady frame (minSteadyFrames=4 and >=500ms elapsed) triggers capture.
      final s4 = tracker.update(
        makeRes(),
        autoCaptureEnabled: true,
        minSharpnessScore: 18.0,
        now: baseTime.add(const Duration(milliseconds: 1100)),
      );
      expect(s4.shouldTriggerAutoCapture, isTrue);
      expect(s4.steadyProgress, equals(1.0));

      // Subsequent frame on same lock must not re-fire shutter.
      final s5 = tracker.update(
        makeRes(),
        autoCaptureEnabled: true,
        minSharpnessScore: 18.0,
        now: baseTime.add(const Duration(milliseconds: 1200)),
      );
      expect(s5.shouldTriggerAutoCapture, isFalse);
    });
  });

  group('PerspectiveTransformer & ImageFilters', () {
    test('warps skewed quad corners exactly onto output image corners', () {
      const w = 120;
      const h = 120;
      final bytes = Uint8List(w * h * 4);
      // Fill white interior inside a skewed quad and color-code the 4 vertices!
      const quad = NormalizedQuad(
        topLeft: Offset(0.2, 0.25),
        topRight: Offset(0.85, 0.15),
        bottomRight: Offset(0.8, 0.85),
        bottomLeft: Offset(0.15, 0.8),
      );

      void paintPatch(Offset norm, int r, int g, int b) {
        final cx = (norm.dx * w).round();
        final cy = (norm.dy * h).round();
        for (var dy = -2; dy <= 2; dy++) {
          for (var dx = -2; dx <= 2; dx++) {
            final px = (cx + dx).clamp(0, w - 1);
            final py = (cy + dy).clamp(0, h - 1);
            final idx = (py * w + px) * 4;
            bytes[idx] = r;
            bytes[idx + 1] = g;
            bytes[idx + 2] = b;
            bytes[idx + 3] = 255;
          }
        }
      }

      paintPatch(quad.topLeft, 255, 0, 0); // Red TL
      paintPatch(quad.topRight, 0, 255, 0); // Green TR
      paintPatch(quad.bottomRight, 0, 0, 255); // Blue BR
      paintPatch(quad.bottomLeft, 255, 255, 0); // Yellow BL

      final warped = PerspectiveTransformer.warp(
        RgbaBuffer(bytes: bytes, width: w, height: h),
        quad: quad,
      );

      // Verify TL = Red, TR = Green, BR = Blue, BL = Yellow.
      expect(warped.bytes[0], greaterThan(200)); // TL R
      expect(
          warped.bytes[(warped.width - 1) * 4 + 1], greaterThan(200)); // TR G
      expect(
        warped.bytes[
            ((warped.height - 1) * warped.width + warped.width - 1) * 4 + 2],
        greaterThan(200),
      ); // BR B
      expect(
        warped.bytes[((warped.height - 1) * warped.width) * 4],
        greaterThan(200),
      ); // BL R
      expect(
        warped.bytes[((warped.height - 1) * warped.width) * 4 + 1],
        greaterThan(200),
      ); // BL G
    });

    test('Magic Color & Adaptive B&W remove heavy illumination shadows', () {
      const w = 100;
      const h = 100;
      final bytes = Uint8List(w * h * 4);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          // Simulate strong horizontal shadow gradient (240 on left -> 115 on right)
          // with a dark ink line at y == 50.
          final paperShade = (240 - (x * 125) ~/ w).clamp(80, 255);
          final isInk = y >= 49 && y <= 51 && x >= 15 && x <= 85;
          final val = isInk ? math.max(15, paperShade - 95) : paperShade;
          final idx = (y * w + x) * 4;
          bytes[idx] = val;
          bytes[idx + 1] = val;
          bytes[idx + 2] = val;
          bytes[idx + 3] = 255;
        }
      }

      final src = RgbaBuffer(bytes: bytes, width: w, height: h);
      final magic = ImageFilters.apply(src, ScanFilterType.magicColor);
      final bw = ImageFilters.apply(src, ScanFilterType.blackAndWhite);

      // Shadowed paper pixel at (x=88, y=20) was ~130 gray; Magic Color & B&W
      // should both lift it to clean white (>240)!
      const shadowPaperIdx = (20 * w + 88) * 4;
      expect(magic.bytes[shadowPaperIdx], greaterThan(240));
      expect(bw.bytes[shadowPaperIdx], equals(255));

      // Ink pixel at (x=80, y=50) under shadow should still binarize to black!
      const shadowInkIdx = (50 * w + 80) * 4;
      expect(bw.bytes[shadowInkIdx], lessThan(30));
    });

    test(
        'Auto Enhance suppresses direct-light glare while preserving text contrast',
        () {
      const w = 120;
      const h = 120;
      final bytes = Uint8List(w * h * 4);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          // Normal paper (185) with a bright direct-light glare hotspot on right half.
          final inGlare = x >= 65 && x <= 112 && y >= 20 && y <= 100;
          final isFaintGlareText =
              inGlare && x >= 82 && x <= 96 && y >= 55 && y <= 63;
          final val = isFaintGlareText ? 210 : (inGlare ? 248 : 185);
          final idx = (y * w + x) * 4;
          bytes[idx] = val;
          bytes[idx + 1] = val;
          bytes[idx + 2] = val;
          bytes[idx + 3] = 255;
        }
      }

      final enhanced = ImageFilters.apply(
        RgbaBuffer(bytes: bytes, width: w, height: h),
        ScanFilterType.enhanced,
      );

      final glareBg = enhanced.bytes[(35 * w + 88) * 4];
      final glareText = enhanced.bytes[(59 * w + 88) * 4];
      expect(glareBg, lessThan(242));
      expect(glareBg - glareText, greaterThan(28));
    });

    test(
        'Auto Enhance sharpens blurred edges without amplifying flat-region noise',
        () {
      const w = 100;
      const h = 100;
      final bytes = Uint8List(w * h * 4);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          int val;
          if (y >= 20 && y <= 32) {
            // Soft blurred ramp from 210 down to 70 across x=48..52.
            if (x <= 47) {
              val = 210;
            } else if (x == 48) {
              val = 185;
            } else if (x == 49) {
              val = 155;
            } else if (x == 50) {
              val = 120;
            } else if (x == 51) {
              val = 90;
            } else {
              val = 70;
            }
          } else {
            // Flat paper region with tiny +/-2 sensor noise.
            val = 200 + (((x + y) % 2 == 0) ? 2 : -2);
          }
          final idx = (y * w + x) * 4;
          bytes[idx] = val;
          bytes[idx + 1] = val;
          bytes[idx + 2] = val;
          bytes[idx + 3] = 255;
        }
      }

      final src = RgbaBuffer(bytes: bytes, width: w, height: h);
      final enhanced = ImageFilters.apply(src, ScanFilterType.enhanced);

      // Edge transition steepness (x=48 vs x=51 at y=26) must sharpen.
      final origStep = bytes[(26 * w + 48) * 4] - bytes[(26 * w + 51) * 4];
      final enhStep =
          enhanced.bytes[(26 * w + 48) * 4] - enhanced.bytes[(26 * w + 51) * 4];
      expect(enhStep, greaterThan(origStep));

      // Flat noise oscillation (x=15 vs x=16 at y=75) must stay suppressed (<= 6).
      final flatDiff = (enhanced.bytes[(75 * w + 15) * 4] -
              enhanced.bytes[(75 * w + 16) * 4])
          .abs();
      expect(flatDiff, lessThanOrEqualTo(6));
    });

    test(
        'Auto Enhance preserves colored stamps and portraits without blowing out',
        () {
      const w = 100;
      const h = 100;
      final bytes = Uint8List(w * h * 4);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final inTealBand = x >= 20 && x <= 80 && y >= 20 && y <= 50;
          final idx = (y * w + x) * 4;
          bytes[idx] = inTealBand ? 24 : 210;
          bytes[idx + 1] = inTealBand ? 128 : 212;
          bytes[idx + 2] = inTealBand ? 118 : 215;
          bytes[idx + 3] = 255;
        }
      }

      final enhanced = ImageFilters.apply(
        RgbaBuffer(bytes: bytes, width: w, height: h),
        ScanFilterType.enhanced,
      );

      const bandIdx = (35 * w + 50) * 4;
      final r = enhanced.bytes[bandIdx];
      final g = enhanced.bytes[bandIdx + 1];
      final b = enhanced.bytes[bandIdx + 2];
      expect(g, greaterThan(r + 60));
      expect(b, greaterThan(r + 50));
      expect(g, lessThan(220));
    });

    test('Headless SmartDocScanner.scanBytes processes JPEG end-to-end',
        () async {
      final canvasImg = img.Image(width: 300, height: 400);
      img.fill(canvasImg, color: img.ColorRgb8(25, 30, 38));
      img.fillRect(
        canvasImg,
        x1: 45,
        y1: 60,
        x2: 255,
        y2: 340,
        color: img.ColorRgb8(242, 244, 246),
      );
      img.fillRect(
        canvasImg,
        x1: 70,
        y1: 110,
        x2: 230,
        y2: 122,
        color: img.ColorRgb8(20, 25, 30),
      );

      final jpegInput =
          Uint8List.fromList(img.encodeJpg(canvasImg, quality: 95));
      final scanned = await SmartDocScanner.scanBytes(
        jpegInput,
        documentType: DocumentType.document,
        filter: ScanFilterType.magicColor,
      );

      expect(scanned.bytes, isNotEmpty);
      expect(scanned.width, closeTo(210, 16));
      expect(scanned.height, closeTo(280, 16));
      expect(scanned.appliedFilter, equals(ScanFilterType.magicColor));
    });

    test(
        'Headless SmartDocScanner.scanBytes with autoCrop: false preserves full frame',
        () async {
      final canvasImg = img.Image(width: 240, height: 320);
      img.fill(canvasImg, color: img.ColorRgb8(25, 30, 38));
      img.fillRect(
        canvasImg,
        x1: 40,
        y1: 50,
        x2: 200,
        y2: 270,
        color: img.ColorRgb8(242, 244, 246),
      );

      final jpegInput =
          Uint8List.fromList(img.encodeJpg(canvasImg, quality: 92));
      final scanned = await SmartDocScanner.scanBytes(
        jpegInput,
        autoCrop: false,
        filter: ScanFilterType.original,
      );

      expect(scanned.width, equals(240));
      expect(scanned.height, equals(320));
      expect(scanned.appliedQuad, equals(NormalizedQuad.fullFrame));
      expect(scanned.appliedFilter, equals(ScanFilterType.original));
    });
  });

  group('ScannerConfig presets & ScanEditorScreen modes', () {
    test('ScannerConfig defaults and named presets match intended flows', () {
      const defaults = ScannerConfig();
      expect(defaults.documentType, equals(DocumentType.auto));
      expect(defaults.autoCrop, isTrue);
      expect(defaults.autoCaptureSteadyDuration,
          equals(const Duration(milliseconds: 1500)));
      expect(defaults.defaultFilter, equals(ScanFilterType.enhanced));
      expect(defaults.effectiveFrameColor, equals(defaults.accentColor));
      expect(defaults.showFrameCornerDots, isTrue);
      expect(defaults.loadingWidget, isNull);
      expect(defaults.showPerspectiveCrop, isFalse);
      expect(defaults.showPreview, isFalse);
      expect(defaults.requiresEditorScreen, isFalse);

      const ekyc = ScannerConfig.ekyc(
        frameColor: Colors.amber,
        showFrameCornerDots: false,
      );
      expect(ekyc.documentType, equals(DocumentType.idCard));
      expect(ekyc.effectiveFrameColor, equals(Colors.amber));
      expect(ekyc.showFrameCornerDots, isFalse);
      expect(ekyc.autoCrop, isTrue);
      expect(ekyc.showPerspectiveCrop, isFalse);
      expect(ekyc.showPreview, isFalse);
      expect(ekyc.defaultFilter, equals(ScanFilterType.enhanced));
      expect(ekyc.requiresEditorScreen, isFalse);

      const direct = ScannerConfig.directDocument(autoCrop: false);
      expect(direct.autoCrop, isFalse);
      expect(direct.requiresEditorScreen, isFalse);

      const interactive = ScannerConfig.interactive();
      expect(interactive.showPerspectiveCrop, isTrue);
      expect(interactive.showPreview, isTrue);
      expect(interactive.allowFilterSelection, isTrue);
      expect(interactive.requiresEditorScreen, isTrue);
    });

    test('ScannerLabels resolves default and customized guidance hints', () {
      const defaults = ScannerLabels();
      expect(
        defaults.textFor(ScanGuidanceHint.searching),
        equals('Position document inside the frame'),
      );
      expect(
        defaults.textFor(ScanGuidanceHint.capturing),
        equals('Capturing!'),
      );

      const custom = ScannerLabels(
        searching: 'Align ID card',
        holdSteady: 'Keep still',
        capturing: 'Done!',
      );
      expect(
          custom.textFor(ScanGuidanceHint.searching), equals('Align ID card'));
      expect(custom.textFor(ScanGuidanceHint.holdSteady), equals('Keep still'));
      expect(custom.textFor(ScanGuidanceHint.capturing), equals('Done!'));
      expect(
        custom.textFor(ScanGuidanceHint.tooDark),
        equals('Lighting is low — try turning on flash'),
      );
    });

    test(
        'QuadOverlayPainter paints nothing when quad is null and draws dots only when enabled',
        () async {
      Future<Uint8List> renderPainter(QuadOverlayPainter painter) async {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, 100, 100));
        painter.paint(canvas, const Size(100, 100));
        final picture = recorder.endRecording();
        final image = await picture.toImage(100, 100);
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        image.dispose();
        return data!.buffer.asUint8List();
      }

      final emptyPixels = await renderPainter(
        const QuadOverlayPainter(
          quad: null,
          steadyProgress: 0.0,
          frameColor: Color(0xFF00FF00),
        ),
      );
      final anyNonZero = emptyPixels.any((b) => b != 0);
      expect(anyNonZero, isFalse);

      const testQuad = NormalizedQuad(
        topLeft: Offset(0.2, 0.2),
        topRight: Offset(0.8, 0.2),
        bottomRight: Offset(0.8, 0.8),
        bottomLeft: Offset(0.2, 0.8),
      );

      final withDots = await renderPainter(
        const QuadOverlayPainter(
          quad: testQuad,
          steadyProgress: 0.5,
          frameColor: Color(0xFFFF0000),
          showCornerDots: true,
        ),
      );
      final withoutDots = await renderPainter(
        const QuadOverlayPainter(
          quad: testQuad,
          steadyProgress: 0.5,
          frameColor: Color(0xFFFF0000),
          showCornerDots: false,
        ),
      );

      // Corner center pixel (20, 20) should be pure white when dots are enabled,
      // and not pure white when dots are disabled.
      const cornerIdx = (20 * 100 + 20) * 4;
      expect(withDots[cornerIdx], equals(255));
      expect(withDots[cornerIdx + 1], equals(255));
      expect(withDots[cornerIdx + 2], equals(255));
      expect(withoutDots[cornerIdx + 1], lessThan(100));
    });

    Uint8List buildTestDocumentJpeg() {
      final canvasImg = img.Image(width: 240, height: 320);
      img.fill(canvasImg, color: img.ColorRgb8(25, 30, 38));
      img.fillRect(
        canvasImg,
        x1: 35,
        y1: 45,
        x2: 205,
        y2: 275,
        color: img.ColorRgb8(242, 244, 246),
      );
      return Uint8List.fromList(img.encodeJpg(canvasImg, quality: 90));
    }

    Future<void> pumpUntil(
      WidgetTester tester,
      bool Function() condition, {
      Duration timeout = const Duration(seconds: 5),
    }) async {
      final deadline = DateTime.now().add(timeout);
      while (!condition()) {
        if (DateTime.now().isAfter(deadline)) {
          throw StateError('Timed out waiting for widget state condition.');
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
    }

    testWidgets('Crop-only mode returns immediately after Confirm Crop',
        (tester) async {
      final jpegBytes = buildTestDocumentJpeg();
      ScannedDocument? poppedResult;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () async {
                    poppedResult = await SmartDocScanner.editImageBytes(
                      context,
                      imageBytes: jpegBytes,
                      config: const ScannerConfig(
                        showPerspectiveCrop: true,
                        showPreview: false,
                      ),
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pump();
      await pumpUntil(
        tester,
        () => find.byType(PerspectiveCropper).evaluate().isNotEmpty,
      );

      expect(find.text('Adjust Corners'), findsOneWidget);
      expect(find.text('Confirm Crop'), findsOneWidget);

      await tester.tap(find.text('Confirm Crop'));
      await tester.pump();
      await pumpUntil(tester, () => poppedResult != null);
      await tester.pumpAndSettle();

      expect(poppedResult, isNotNull);
      expect(poppedResult!.bytes, isNotEmpty);
    });

    testWidgets(
        'Preview-only mode skips cropper and respects allowFilterSelection',
        (tester) async {
      final jpegBytes = buildTestDocumentJpeg();

      await tester.pumpWidget(
        MaterialApp(
          home: ScanEditorScreen(
            rawImageBytes: jpegBytes,
            documentType: DocumentType.idCard,
            config: const ScannerConfig(
              autoCrop: true,
              showPerspectiveCrop: false,
              showPreview: true,
              allowFilterSelection: false,
            ),
          ),
        ),
      );

      await pumpUntil(
        tester,
        () => find.byType(Image).evaluate().isNotEmpty,
      );

      expect(find.text('Preview Scan'), findsOneWidget);
      expect(find.text('Retake'), findsOneWidget);
      expect(find.text('Save Scan'), findsOneWidget);
      expect(find.text('Adjust Crop'), findsNothing);
      expect(find.text('Magic Color'), findsNothing);
    });

    testWidgets('Interactive mode transitions from Next to Preview & Enhance',
        (tester) async {
      final jpegBytes = buildTestDocumentJpeg();

      await tester.pumpWidget(
        MaterialApp(
          home: ScanEditorScreen(
            rawImageBytes: jpegBytes,
            documentType: DocumentType.document,
            config: const ScannerConfig.interactive(),
          ),
        ),
      );

      await pumpUntil(
        tester,
        () => find.byType(PerspectiveCropper).evaluate().isNotEmpty,
      );

      expect(find.text('Adjust Corners'), findsOneWidget);
      expect(find.text('Next'), findsOneWidget);

      await tester.tap(find.text('Next'));
      await tester.pump();
      await pumpUntil(
        tester,
        () => find.text('Preview & Enhance').evaluate().isNotEmpty,
      );

      expect(find.text('Preview & Enhance'), findsOneWidget);
      expect(find.text('Adjust Crop'), findsOneWidget);
      expect(find.text('Magic Color'), findsOneWidget);
      expect(find.text('B&W'), findsOneWidget);
    });
  });

  group('Zero-background & Real-Paper Enhancements', () {
    test('FrameConverter.downsampleCameraPlane matches fromCameraFrame output',
        () {
      const srcW = 64;
      const srcH = 48;
      final bytes = Uint8List(srcW * srcH);
      for (var y = 0; y < srcH; y++) {
        for (var x = 0; x < srcW; x++) {
          bytes[y * srcW + x] = (x * 3 + y * 2) & 0xFF;
        }
      }

      final viaRaw = FrameConverter.fromCameraFrame(
        RawCameraFrame(
          bytes: bytes,
          width: srcW,
          height: srcH,
          bytesPerRow: srcW,
          rotationDegrees: 90,
        ),
        maxDimension: 32,
      );
      final viaDirect = FrameConverter.downsampleCameraPlane(
        bytes: bytes,
        width: srcW,
        height: srcH,
        bytesPerRow: srcW,
        rotationDegrees: 90,
        maxDimension: 32,
      );

      expect(viaDirect.width, equals(viaRaw.width));
      expect(viaDirect.height, equals(viaRaw.height));
      expect(viaDirect.luma, equals(viaRaw.luma));
    });

    test(
        'FrameConverter.remapQuadForAspectRatio maps 9:16 preview to 3:4 photo',
        () {
      // A corner at x=0.10 in a centered 9:16 preview (0.5625) inside a 3:4
      // sensor (0.75) corresponds to 0.5 + (0.10 - 0.5) * (0.5625 / 0.75) = 0.20.
      const previewQuad = NormalizedQuad(
        topLeft: Offset(0.10, 0.15),
        topRight: Offset(0.90, 0.15),
        bottomRight: Offset(0.90, 0.85),
        bottomLeft: Offset(0.10, 0.85),
      );
      final mapped = FrameConverter.remapQuadForAspectRatio(
        previewQuad,
        fromAspectRatio: 9.0 / 16.0,
        toAspectRatio: 3.0 / 4.0,
      );

      expect(mapped.topLeft.dx, closeTo(0.20, 1e-6));
      expect(mapped.topRight.dx, closeTo(0.80, 1e-6));
      expect(mapped.topLeft.dy, closeTo(0.15, 1e-6));
      expect(mapped.bottomLeft.dy, closeTo(0.85, 1e-6));
    });

    test(
        'QuadDetector.detectFromRgba snaps tightly onto text-heavy paper on tan wooden desk',
        () {
      const w = 360;
      const h = 480;
      final bytes = Uint8List(w * h * 4);
      // Paper occupies x=[54..306] (0.15..0.85), y=[60..420] (0.125..0.875)
      // on a light tan/wooden desk with almost similar luminance!
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final inPaper = x >= 54 && x <= 306 && y >= 60 && y <= 420;
          final idx = (y * w + x) * 4;
          if (!inPaper) {
            // Light warm wooden desk (~182 luma, tan hue).
            bytes[idx] = 205;
            bytes[idx + 1] = 175;
            bytes[idx + 2] = 135;
          } else {
            // White paper with dense dark printed text lines.
            final isText = (y % 14 >= 5 && y % 14 <= 8) &&
                x >= 76 &&
                x <= 284 &&
                y >= 88 &&
                y <= 392;
            bytes[idx] = isText ? 32 : 232;
            bytes[idx + 1] = isText ? 34 : 234;
            bytes[idx + 2] = isText ? 38 : 238;
          }
          bytes[idx + 3] = 255;
        }
      }

      final result = QuadDetector.detectFromRgba(
        RgbaBuffer(bytes: bytes, width: w, height: h),
        documentType: DocumentType.document,
      );

      expect(result.hasQuad, isTrue);
      final pts = result.quad!.scaleToSize(const Size(360, 480));
      expect((pts[0] - const Offset(54, 60)).distance, lessThan(8.0));
      expect((pts[1] - const Offset(306, 60)).distance, lessThan(8.0));
      expect((pts[2] - const Offset(306, 420)).distance, lessThan(8.0));
      expect((pts[3] - const Offset(54, 420)).distance, lessThan(8.0));
    });

    RgbaBuffer buildWoodenDeskTextPaperRgba() {
      const w = 360;
      const h = 480;
      final bytes = Uint8List(w * h * 4);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final inPaper = x >= 54 && x <= 306 && y >= 60 && y <= 420;
          final idx = (y * w + x) * 4;
          if (!inPaper) {
            bytes[idx] = 205;
            bytes[idx + 1] = 175;
            bytes[idx + 2] = 135;
          } else {
            final isText = (y % 14 >= 5 && y % 14 <= 8) &&
                x >= 76 &&
                x <= 284 &&
                y >= 88 &&
                y <= 392;
            bytes[idx] = isText ? 32 : 232;
            bytes[idx + 1] = isText ? 34 : 234;
            bytes[idx + 2] = isText ? 38 : 238;
          }
          bytes[idx + 3] = 255;
        }
      }
      return RgbaBuffer(bytes: bytes, width: w, height: h);
    }

    test(
        'QuadDetector.detectFromRgba fast-path refines slightly shifted hintQuad tightly',
        () {
      final rgba = buildWoodenDeskTextPaperRgba();
      const shiftedHint = NormalizedQuad(
        topLeft: Offset(0.17, 0.145),
        topRight: Offset(0.83, 0.105),
        bottomRight: Offset(0.87, 0.855),
        bottomLeft: Offset(0.13, 0.895),
      );

      final result = QuadDetector.detectFromRgba(
        rgba,
        documentType: DocumentType.document,
        hintQuad: shiftedHint,
      );

      expect(result.hasQuad, isTrue);
      final pts = result.quad!.scaleToSize(const Size(360, 480));
      expect((pts[0] - const Offset(54, 60)).distance, lessThan(8.0));
      expect((pts[1] - const Offset(306, 60)).distance, lessThan(8.0));
      expect((pts[2] - const Offset(306, 420)).distance, lessThan(8.0));
      expect((pts[3] - const Offset(54, 420)).distance, lessThan(8.0));
    });

    test(
        'QuadDetector.detectFromRgba falls back to full detection when hintQuad is misaligned',
        () {
      final rgba = buildWoodenDeskTextPaperRgba();
      const wrongHint = NormalizedQuad(
        topLeft: Offset(0.02, 0.02),
        topRight: Offset(0.12, 0.02),
        bottomRight: Offset(0.12, 0.10),
        bottomLeft: Offset(0.02, 0.10),
      );

      final result = QuadDetector.detectFromRgba(
        rgba,
        documentType: DocumentType.document,
        hintQuad: wrongHint,
      );

      expect(result.hasQuad, isTrue);
      final pts = result.quad!.scaleToSize(const Size(360, 480));
      expect((pts[0] - const Offset(54, 60)).distance, lessThan(8.0));
      expect((pts[1] - const Offset(306, 60)).distance, lessThan(8.0));
      expect((pts[2] - const Offset(306, 420)).distance, lessThan(8.0));
      expect((pts[3] - const Offset(54, 420)).distance, lessThan(8.0));
    });

    test(
        'PerspectiveTransformer.trimBackgroundBorders removes desk slivers without clipping ID header banners',
        () {
      const w = 160;
      const h = 200;
      final paperBytes = Uint8List(w * h * 4);
      // 4px dark desk border on top/left/right/bottom around clean white paper.
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final inBorder = x < 4 || x >= w - 4 || y < 4 || y >= h - 4;
          final idx = (y * w + x) * 4;
          paperBytes[idx] = inBorder ? 45 : 242;
          paperBytes[idx + 1] = inBorder ? 38 : 243;
          paperBytes[idx + 2] = inBorder ? 32 : 245;
          paperBytes[idx + 3] = 255;
        }
      }

      final trimmed = PerspectiveTransformer.trimBackgroundBorders(
        RgbaBuffer(bytes: paperBytes, width: w, height: h),
        documentType: DocumentType.document,
      );
      expect(trimmed.width, lessThan(w));
      expect(trimmed.height, lessThan(h));
      // Outer top-left pixel after trim must be bright paper, not desk!
      expect(trimmed.bytes[0], greaterThan(220));

      // Now test an ID card with a full-bleed 28px tall teal header banner at top.
      final idBytes = Uint8List(w * h * 4);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final idx = (y * w + x) * 4;
          if (y < 28) {
            idBytes[idx] = 20;
            idBytes[idx + 1] = 128;
            idBytes[idx + 2] = 118;
          } else {
            idBytes[idx] = 240;
            idBytes[idx + 1] = 242;
            idBytes[idx + 2] = 244;
          }
          idBytes[idx + 3] = 255;
        }
      }
      final idTrimmed = PerspectiveTransformer.trimBackgroundBorders(
        RgbaBuffer(bytes: idBytes, width: w, height: h),
        documentType: DocumentType.idCard,
      );
      // Full-bleed teal banner exceeds ID max trim (1.5%), so it must NOT be clipped.
      expect(idTrimmed.height, equals(h));
      expect(idTrimmed.bytes[1], equals(128));
    });

    test(
        'ImageFilters Auto Enhance converts warm shadowed paper into neutral white real paper with crisp ink',
        () {
      const w = 140;
      const h = 140;
      final bytes = Uint8List(w * h * 4);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          // Warm yellowish tungsten lighting + left-to-right shadow gradient.
          final shade = 1.0 - 0.35 * (x / w);
          final isInk = y >= 65 && y <= 73 && x >= 30 && x <= 110;
          final idx = (y * w + x) * 4;
          if (isInk) {
            bytes[idx] = (68 * shade).round();
            bytes[idx + 1] = (62 * shade).round();
            bytes[idx + 2] = (54 * shade).round();
          } else {
            bytes[idx] = (224 * shade).round();
            bytes[idx + 1] = (206 * shade).round();
            bytes[idx + 2] = (170 * shade).round();
          }
          bytes[idx + 3] = 255;
        }
      }

      final enhanced = ImageFilters.apply(
        RgbaBuffer(bytes: bytes, width: w, height: h),
        ScanFilterType.enhanced,
      );

      // Check both lit paper (x=20, y=20) and shadowed paper (x=120, y=20).
      for (final px in <int>[20, 120]) {
        final idx = (20 * w + px) * 4;
        final r = enhanced.bytes[idx];
        final g = enhanced.bytes[idx + 1];
        final b = enhanced.bytes[idx + 2];
        final luma = (r * 77 + g * 150 + b * 29) >> 8;
        final spread =
            math.max(r, math.max(g, b)) - math.min(r, math.min(g, b));
        expect(luma, greaterThan(235));
        expect(spread, lessThanOrEqualTo(8));
      }

      // Check ink pixel at (x=70, y=69) stays crisp and dark.
      const inkIdx = (69 * w + 70) * 4;
      expect(enhanced.bytes[inkIdx], lessThan(75));
    });

    test(
        'SmartDocScanner.scanBytes handles EXIF-rotated JPEG with wooden desk background cleanly',
        () async {
      // Build a landscape image (400x300) with EXIF Orientation=6 (90° CW -> 300x400 upright)
      // containing a warm-lit paper sheet with dark text on a wooden desk.
      final rawImg = img.Image(width: 400, height: 300);
      img.fill(rawImg, color: img.ColorRgb8(150, 108, 72)); // Wooden desk
      img.fillRect(
        rawImg,
        x1: 50,
        y1: 36,
        x2: 350,
        y2: 264,
        color: img.ColorRgb8(232, 220, 198), // Warm off-white paper
      );
      for (var x = 80; x <= 320; x += 24) {
        img.fillRect(
          rawImg,
          x1: x,
          y1: 66,
          x2: x + 8,
          y2: 234,
          color: img.ColorRgb8(35, 35, 38),
        );
      }
      rawImg.exif.imageIfd.orientation = 6;

      final jpegBytes = Uint8List.fromList(img.encodeJpg(rawImg, quality: 92));
      final scanned = await SmartDocScanner.scanBytes(
        jpegBytes,
        documentType: DocumentType.document,
        filter: ScanFilterType.enhanced,
      );

      // Upright after EXIF 6 should be portrait (~228x300), zero desk background.
      expect(scanned.height, greaterThan(scanned.width));
      expect(scanned.width, closeTo(228, 18));
      expect(scanned.height, closeTo(300, 18));

      final outDecoded = img.decodeImage(scanned.bytes)!;
      final corner = outDecoded.getPixel(4, 4);
      final cornerLuma = (corner.r.toInt() * 77 +
              corner.g.toInt() * 150 +
              corner.b.toInt() * 29) >>
          8;
      expect(cornerLuma, greaterThan(225));
    });

    test(
        'Auto Enhance avoids solarizing large dark portraits and leaves zero colored halos around logos',
        () {
      const w = 220;
      const h = 220;
      final bytes = Uint8List(w * h * 4);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final idx = (y * w + x) * 4;
          // Large dark portrait block (70x70) on paper (210, 210, 210)
          final inPortrait = x >= 25 && x < 95 && y >= 25 && y < 95;
          // Saturated red logo (50x50) on paper
          final inLogo = x >= 130 && x < 180 && y >= 130 && y < 180;
          if (inPortrait) {
            bytes[idx] = 36;
            bytes[idx + 1] = 38;
            bytes[idx + 2] = 42;
          } else if (inLogo) {
            bytes[idx] = 200;
            bytes[idx + 1] = 30;
            bytes[idx + 2] = 30;
          } else {
            bytes[idx] = 210;
            bytes[idx + 1] = 210;
            bytes[idx + 2] = 210;
          }
          bytes[idx + 3] = 255;
        }
      }

      final enhanced = ImageFilters.apply(
        RgbaBuffer(bytes: bytes, width: w, height: h),
        ScanFilterType.enhanced,
      );

      // Center of large dark portrait must remain dark (not solarized/blown out).
      const portraitIdx = (60 * w + 60) * 4;
      expect(enhanced.bytes[portraitIdx], lessThan(65));

      // Paper adjacent to the red logo must remain neutral white (zero cyan halo).
      const nearLogoIdx = (122 * w + 155) * 4;
      final r = enhanced.bytes[nearLogoIdx];
      final g = enhanced.bytes[nearLogoIdx + 1];
      final b = enhanced.bytes[nearLogoIdx + 2];
      final spread = math.max(r, math.max(g, b)) - math.min(r, math.min(g, b));
      expect(spread, lessThanOrEqualTo(6));
      expect(r, greaterThan(232));
    });
  });
}
