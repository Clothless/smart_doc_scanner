import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:smart_doc_scanner/smart_doc_scanner.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SmartDocScannerDemoApp());
}

class SmartDocScannerDemoApp extends StatelessWidget {
  const SmartDocScannerDemoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Smart Doc Scanner Demo',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF10B981),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: const DemoHomePage(),
    );
  }
}

class DemoHomePage extends StatefulWidget {
  const DemoHomePage({super.key});

  @override
  State<DemoHomePage> createState() => _DemoHomePageState();
}

class _DemoHomePageState extends State<DemoHomePage> {
  final List<ScannedDocument> _scans = <ScannedDocument>[];
  bool _generatingSample = false;

  bool _autoCrop = true;
  bool _showPerspectiveCrop = false;
  bool _showPreview = false;

  ScannerConfig _buildCustomConfig({
    DocumentType initialType = DocumentType.auto,
  }) {
    return ScannerConfig(
      documentType: initialType,
      autoCrop: _autoCrop,
      showPerspectiveCrop: _showPerspectiveCrop,
      showPreview: _showPreview,
      allowFilterSelection: _showPreview,
    );
  }

  Future<void> _launchWithConfig(ScannerConfig config) async {
    final result = await SmartDocScanner.scan(context, config: config);
    if (result != null && mounted) {
      setState(() {
        _scans.insert(0, result);
      });
    }
  }

  /// Generates a synthetic tilted & shadowed ID card image so developers can
  /// verify auto-crop, perspective cropper + loupe, preview, and filters even
  /// without a physical camera.
  Future<void> _launchSampleSimulator() async {
    setState(() {
      _generatingSample = true;
    });
    try {
      final pngBytes = await _renderSyntheticSkewedDocumentPng();
      if (!mounted) return;

      final config = _buildCustomConfig(initialType: DocumentType.idCard);
      final ScannedDocument? result;
      if (!config.requiresEditorScreen) {
        result = await SmartDocScanner.scanBytes(
          pngBytes,
          documentType: DocumentType.idCard,
          autoCrop: config.autoCrop,
          filter: config.defaultFilter,
        );
      } else {
        result = await SmartDocScanner.editImageBytes(
          context,
          imageBytes: pngBytes,
          config: config,
          documentType: DocumentType.idCard,
        );
      }

      final scanned = result;
      if (scanned != null && mounted) {
        setState(() {
          _scans.insert(0, scanned);
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _generatingSample = false;
        });
      }
    }
  }

  Future<Uint8List> _renderSyntheticSkewedDocumentPng() async {
    const w = 900.0;
    const h = 1200.0;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, w, h));

    // Dark wooden desk background.
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, w, h),
      Paint()..color = const Color(0xFF1E242B),
    );

    // Perspective-skewed ID card polygon.
    final cardPath = Path()
      ..moveTo(135, 340)
      ..lineTo(775, 305)
      ..lineTo(810, 745)
      ..lineTo(105, 780)
      ..close();

    canvas.save();
    canvas.clipPath(cardPath);

    // Unevenly lit off-white card surface (darker shadow on right side).
    canvas.drawRect(
      const Rect.fromLTWH(80, 280, 760, 520),
      Paint()
        ..shader = ui.Gradient.linear(
          const Offset(120, 320),
          const Offset(800, 760),
          const <Color>[Color(0xFFF6F7F9), Color(0xFFB5BCC6)],
        ),
    );

    // Header band & mock MRZ lines.
    canvas.save();
    canvas.translate(450, 540);
    canvas.rotate(-0.055);
    canvas.drawRect(
      const Rect.fromLTWH(-340, -210, 680, 62),
      Paint()..color = const Color(0xFF0F766E),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(-300, -110, 150, 185),
        const Radius.circular(12),
      ),
      Paint()..color = const Color(0xFF475569),
    );
    final linePaint = Paint()..color = const Color(0xFF1E293B);
    for (var i = 0; i < 4; i++) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(-115, -95.0 + i * 38, 360.0 - (i % 2) * 70, 16),
          const Radius.circular(4),
        ),
        linePaint,
      );
    }
    for (var i = 0; i < 2; i++) {
      canvas.drawRect(
        Rect.fromLTWH(-300, 120.0 + i * 28, 600, 13),
        Paint()..color = const Color(0xFF0F172A),
      );
    }
    canvas.restore();
    canvas.restore();

    final picture = recorder.endRecording();
    final image = await picture.toImage(w.toInt(), h.toInt());
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return byteData!.buffer.asUint8List();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('smart_doc_scanner'),
        centerTitle: false,
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const Text(
                    'Quick-Launch Workflows',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Choose a ready-made direct pipeline (eKYC / CamScanner-style) '
                    'or customize post-capture flags below.',
                    style: TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: <Widget>[
                      FilledButton.icon(
                        onPressed: () => _launchWithConfig(
                          const ScannerConfig.ekyc(
                            documentType: DocumentType.idCard,
                          ),
                        ),
                        icon: const Icon(Icons.badge_outlined),
                        label: const Text('eKYC ID (Direct)'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: () => _launchWithConfig(
                          const ScannerConfig.ekyc(
                            documentType: DocumentType.passport,
                          ),
                        ),
                        icon: const Icon(Icons.menu_book_outlined),
                        label: const Text('Passport (Direct)'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _launchWithConfig(
                          const ScannerConfig.directDocument(),
                        ),
                        icon: const Icon(Icons.document_scanner_rounded),
                        label: const Text('CamScanner Direct'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _launchWithConfig(
                          const ScannerConfig.interactive(),
                        ),
                        icon: const Icon(Icons.tune_rounded),
                        label: const Text('Full Interactive'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const Text(
                    'Custom Pipeline Flags',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Auto-Crop Detected Document'),
                    subtitle: const Text(
                      'Disable to return the raw upright frame uncropped',
                    ),
                    value: _autoCrop,
                    onChanged: (v) => setState(() => _autoCrop = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Perspective Crop UI'),
                    subtitle: const Text(
                      'Show 4-point corner editor & loupe after capture',
                    ),
                    value: _showPerspectiveCrop,
                    onChanged: (v) => setState(() => _showPerspectiveCrop = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Preview & Filters UI'),
                    subtitle: const Text(
                      'Show final review screen before returning scan',
                    ),
                    value: _showPreview,
                    onChanged: (v) => setState(() => _showPreview = v),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: <Widget>[
                      FilledButton.icon(
                        onPressed: () =>
                            _launchWithConfig(_buildCustomConfig()),
                        icon: const Icon(Icons.camera_alt_rounded),
                        label: const Text('Custom Scan'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed:
                            _generatingSample ? null : _launchSampleSimulator,
                        icon: const Icon(Icons.science_outlined),
                        label: Text(
                          _generatingSample
                              ? 'Preparing sample...'
                              : 'Synthetic Skewed ID Sample',
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          Text(
            'Captured Scans (${_scans.length})',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 12),
          if (_scans.isEmpty)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 48),
              alignment: Alignment.center,
              child: const Text(
                'No scans yet. Choose a preset above to begin!',
                style: TextStyle(color: Colors.white54),
              ),
            )
          else
            ..._scans.map(_buildScanCard),
        ],
      ),
    );
  }

  Widget _buildScanCard(ScannedDocument doc) {
    final kb = (doc.bytes.lengthInBytes / 1024).toStringAsFixed(1);
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: Container(
              color: Colors.black38,
              child: Image.memory(doc.bytes, fit: BoxFit.contain),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: <Widget>[
                Chip(label: Text(doc.documentType.label)),
                const SizedBox(width: 8),
                Chip(label: Text(doc.appliedFilter.label)),
                const Spacer(),
                Text(
                  '${doc.width}x${doc.height} ($kb KB)',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.white.withAlpha(166),
                    fontFeatures: const <ui.FontFeature>[
                      ui.FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
