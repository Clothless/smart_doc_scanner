import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

import '../controllers/smart_doc_scanner_controller.dart';
import '../cv/scanner_isolate.dart';
import '../models/scanned_document.dart';
import '../models/scanner_config.dart';
import 'quad_overlay_painter.dart';
import 'scan_editor_screen.dart';

/// Full-screen camera document scanner supporting real-time quad detection,
/// hands-free auto-shutter, preset guides (Document, ID Card, Passport), and
/// interactive crop/filter review.
class SmartDocScannerScreen extends StatefulWidget {
  /// Creates a [SmartDocScannerScreen].
  const SmartDocScannerScreen({
    super.key,
    this.config = const ScannerConfig(),
  });

  /// Configuration controlling presets, auto-shutter timing, filters, and theme.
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
    } else if (state == AppLifecycleState.resumed) {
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
          maxOutputDimension: widget.config.maxOutputDimension,
          jpegQuality: widget.config.jpegQuality,
          sourceFilePath: capture.filePath,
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
          sourceFilePath: capture.filePath,
        ),
      ),
    );

    if (!mounted) return;
    if (result != null) {
      Navigator.of(context).pop(result);
    } else {
      // User tapped Retake -> resume real-time camera edge detection.
      await _controller.startLiveAnalysis();
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = widget.config.accentColor;

    return Scaffold(
      backgroundColor: Colors.black,
      body: ListenableBuilder(
        listenable: _controller,
        builder: (context, _) {
          return Stack(
            fit: StackFit.expand,
            children: <Widget>[
              _buildCameraViewport(accent),
              SafeArea(
                child: Column(
                  children: <Widget>[
                    _buildTopToolbar(accent),
                    const SizedBox(height: 10),
                    _buildGuidanceChip(accent),
                    const Spacer(),
                    if (widget.config.availableDocumentTypes.length > 1)
                      _buildPresetSelector(accent),
                    const SizedBox(height: 16),
                    _buildShutterBar(accent),
                    const SizedBox(height: 20),
                  ],
                ),
              ),
              if (_controller.isCapturing || _processingHeadlessCapture)
                Container(
                  color: Colors.black54,
                  alignment: Alignment.center,
                  child: CircularProgressIndicator(color: accent),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildCameraViewport(Color accent) {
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
        child: CircularProgressIndicator(color: accent),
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
                documentType: _controller.documentType,
                steadyProgress: _controller.steadyProgress,
                accentColor: accent,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopToolbar(Color accent) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: <Widget>[
          IconButton(
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close_rounded, color: Colors.white, size: 28),
            tooltip: 'Close scanner',
          ),
          const Spacer(),
          ActionChip(
            avatar: Icon(
              _controller.autoCaptureEnabled
                  ? Icons.hdr_auto_rounded
                  : Icons.touch_app_rounded,
              size: 18,
              color: _controller.autoCaptureEnabled ? Colors.white : Colors.white70,
            ),
            label: Text(
              _controller.autoCaptureEnabled ? 'Auto' : 'Manual',
              style: TextStyle(
                color: _controller.autoCaptureEnabled ? Colors.white : Colors.white70,
                fontWeight: FontWeight.w600,
              ),
            ),
            backgroundColor: _controller.autoCaptureEnabled
                ? accent.withOpacity(0.85)
                : Colors.black54,
            side: BorderSide.none,
            onPressed: _controller.toggleAutoCapture,
          ),
          if (widget.config.enableTorchToggle) ...<Widget>[
            const SizedBox(width: 8),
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
        ],
      ),
    );
  }

  Widget _buildGuidanceChip(Color accent) {
    final hasLock = _controller.smoothedQuad != null;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: hasLock
            ? accent.withOpacity(0.9)
            : Colors.black.withOpacity(0.65),
        borderRadius: BorderRadius.circular(24),
      ),
      child: Text(
        _controller.guidanceHint.message,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildPresetSelector(Color accent) {
    final types = widget.config.availableDocumentTypes;
    return SizedBox(
      height: 38,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: types.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final preset = types[index];
          final active = preset == _controller.documentType;
          return GestureDetector(
            onTap: () => _controller.setDocumentType(preset),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: active ? accent : Colors.black54,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: active ? accent : Colors.white24,
                ),
              ),
              alignment: Alignment.center,
              child: Text(
                preset.label,
                style: TextStyle(
                  color: active ? Colors.white : Colors.white70,
                  fontSize: 13,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildShutterBar(Color accent) {
    return GestureDetector(
      onTap: _controller.isInitialized && !_controller.isCapturing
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
                color: _controller.steadyProgress > 0 ? accent : Colors.white,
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
