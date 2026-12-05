import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

import '../controllers/smart_doc_scanner_controller.dart';
import '../cv/scanner_isolate.dart';
import '../models/scanned_document.dart';
import '../models/scanner_config.dart';
import 'quad_overlay_painter.dart';
import 'scan_editor_screen.dart';

/// Full-screen camera document scanner supporting real-time quad detection,
/// steady-state auto-shutter, freeze-frame processing, and optional crop/preview
/// review.
class SmartDocScannerScreen extends StatefulWidget {
  /// Creates a [SmartDocScannerScreen].
  const SmartDocScannerScreen({
    super.key,
    this.config = const ScannerConfig(),
  });

  /// Configuration controlling detection, overlay styling, labels, and flows.
  final ScannerConfig config;

  @override
  State<SmartDocScannerScreen> createState() => _SmartDocScannerScreenState();
}

class _SmartDocScannerScreenState extends State<SmartDocScannerScreen>
    with WidgetsBindingObserver {
  late final SmartDocScannerController _controller;
  bool _processingHeadlessCapture = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = SmartDocScannerController(
      config: widget.config,
      onAutoCapture: _handleRawCapture,
    )..initialize();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_controller.isInitialized) return;
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      _controller.stopLiveAnalysis();
    } else if (state == AppLifecycleState.resumed &&
        !_processingHeadlessCapture &&
        !_controller.isCapturing) {
      _controller.startLiveAnalysis();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  Future<void> _onManualShutterPressed() async {
    final capture = await _controller.capturePhoto();
    if (capture != null && mounted) {
      await _handleRawCapture(capture);
    }
  }

  Future<void> _handleRawCapture(RawPhotoCapture capture) async {
    if (!mounted) return;

    if (!widget.config.requiresEditorScreen) {
      setState(() {
        _processingHeadlessCapture = true;
      });
      try {
        final scanned = await DocumentImageProcessor.scanBytes(
          capture.bytes,
          documentType: capture.documentType,
          autoCrop: widget.config.autoCrop,
          filter: widget.config.defaultFilter,
          hintQuad: capture.detectedQuad,
          hintAspectRatio: capture.previewAspectRatio,
          trimBackgroundBorders: widget.config.trimBackgroundBorders,
          maxOutputDimension: widget.config.maxOutputDimension,
          jpegQuality: widget.config.jpegQuality,
          sourceFilePath: capture.filePath,
          workerIsolate: _controller.workerIsolate,
        );
        if (!mounted) return;
        Navigator.of(context).pop(scanned);
      } catch (_) {
        if (!mounted) return;
        setState(() {
          _processingHeadlessCapture = false;
        });
        await _controller.startLiveAnalysis();
      }
      return;
    }

    final result = await Navigator.of(context).push<ScannedDocument>(
      MaterialPageRoute<ScannedDocument>(
        builder: (_) => ScanEditorScreen(
          rawImageBytes: capture.bytes,
          config: widget.config,
          documentType: capture.documentType,
          hintQuad: capture.detectedQuad,
          hintAspectRatio: capture.previewAspectRatio,
          sourceFilePath: capture.filePath,
        ),
      ),
    );

    if (!mounted) return;
    if (result != null) {
      Navigator.of(context).pop(result);
    } else {
      // User tapped Retake -> resume camera preview and real-time edge detection.
      await _controller.startLiveAnalysis();
    }
  }

  Widget _buildProgressIndicator(Color accent) {
    return widget.config.loadingWidget ??
        CircularProgressIndicator(color: accent);
  }

  @override
  Widget build(BuildContext context) {
    final accent = widget.config.accentColor;
    final frameColor = widget.config.effectiveFrameColor;

    return Scaffold(
      backgroundColor: Colors.black,
      body: ListenableBuilder(
        listenable: _controller,
        builder: (context, _) {
          final isProcessing =
              _controller.isCapturing || _processingHeadlessCapture;

          return Stack(
            fit: StackFit.expand,
            children: <Widget>[
              _buildCameraViewport(accent, frameColor),
              SafeArea(
                child: Column(
                  children: <Widget>[
                    _buildTopToolbar(),
                    const SizedBox(height: 10),
                    _buildGuidanceChip(frameColor),
                    const Spacer(),
                    _buildShutterBar(frameColor, isProcessing: isProcessing),
                    const SizedBox(height: 24),
                  ],
                ),
              ),
              if (isProcessing)
                AbsorbPointer(
                  child: Container(
                    color: Colors.black38,
                    alignment: Alignment.center,
                    child: _buildProgressIndicator(accent),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildCameraViewport(Color accent, Color frameColor) {
    if (_controller.errorMessage != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(
                Icons.videocam_off_rounded,
                color: Colors.white54,
                size: 48,
              ),
              const SizedBox(height: 16),
              Text(
                _controller.errorMessage!,
                style: const TextStyle(color: Colors.white70, fontSize: 15),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }

    final cam = _controller.cameraController;
    if (!_controller.isInitialized || cam == null || !cam.value.isInitialized) {
      return Center(
        child: _buildProgressIndicator(accent),
      );
    }

    // CameraController.value.previewSize is reported in landscape sensor dims;
    // swap width/height for portrait display.
    final previewSize = cam.value.previewSize;
    final portraitRatio = previewSize != null
        ? (previewSize.height / previewSize.width)
        : (3.0 / 4.0);

    return Center(
      child: AspectRatio(
        aspectRatio: portraitRatio,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            CameraPreview(cam),
            CustomPaint(
              painter: QuadOverlayPainter(
                quad: _controller.smoothedQuad,
                steadyProgress: _controller.steadyProgress,
                frameColor: frameColor,
                showCornerDots: widget.config.showFrameCornerDots,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopToolbar() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: <Widget>[
          IconButton(
            onPressed: () => Navigator.of(context).pop(),
            icon:
                const Icon(Icons.close_rounded, color: Colors.white, size: 28),
            tooltip: 'Close scanner',
          ),
          const Spacer(),
          if (widget.config.enableTorchToggle)
            IconButton(
              onPressed: _controller.toggleTorch,
              tooltip: 'Toggle flash',
              icon: Icon(
                _controller.torchEnabled
                    ? Icons.flash_on_rounded
                    : Icons.flash_off_rounded,
                color: _controller.torchEnabled ? Colors.amber : Colors.white,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildGuidanceChip(Color frameColor) {
    final hasLock = _controller.smoothedQuad != null;
    final text = widget.config.labels.textFor(_controller.guidanceHint);

    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color:
            hasLock ? frameColor.withAlpha(230) : Colors.black.withAlpha(166),
        borderRadius: BorderRadius.circular(24),
      ),
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildShutterBar(Color frameColor, {required bool isProcessing}) {
    return GestureDetector(
      onTap: _controller.isInitialized && !isProcessing
          ? _onManualShutterPressed
          : null,
      child: SizedBox(
        width: 78,
        height: 78,
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            SizedBox(
              width: 76,
              height: 76,
              child: CircularProgressIndicator(
                value: _controller.steadyProgress > 0
                    ? _controller.steadyProgress
                    : 1.0,
                strokeWidth: 4.5,
                color:
                    _controller.steadyProgress > 0 ? frameColor : Colors.white,
                backgroundColor: Colors.white24,
              ),
            ),
            Container(
              width: 60,
              height: 60,
              decoration: const BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
