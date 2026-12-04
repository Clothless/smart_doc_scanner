import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../cv/perspective_transformer.dart';
import '../cv/scanner_isolate.dart';
import '../models/document_type.dart';
import '../models/normalized_quad.dart';
import '../models/scan_filter_type.dart';
import '../models/scanned_document.dart';
import '../models/scanner_config.dart';
import 'perspective_cropper.dart';

enum _EditorStage { crop, enhance }

/// Configurable post-capture studio screen supporting 4-point perspective
/// cropping, preview/review, 90-degree rotation, and optional filter switching.
class ScanEditorScreen extends StatefulWidget {
  /// Creates a [ScanEditorScreen].
  const ScanEditorScreen({
    super.key,
    required this.rawImageBytes,
    required this.config,
    required this.documentType,
    this.hintQuad,
    this.hintAspectRatio,
    this.sourceFilePath,
  });

  /// Raw captured or imported image bytes (JPEG/PNG).
  final Uint8List rawImageBytes;

  /// Scanner configuration controlling crop, preview, filters, and theme.
  final ScannerConfig config;

  /// Active document preset used for aspect-ratio hints and metadata.
  final DocumentType documentType;

  /// Optional live-stream quad detected immediately prior to capture.
  final NormalizedQuad? hintQuad;

  /// Aspect ratio (`width / height`) of the live preview when [hintQuad] was
  /// detected, used to remap into still-photo dimensions.
  final double? hintAspectRatio;

  /// Optional source file path preserved in the returned [ScannedDocument].
  final String? sourceFilePath;

  @override
  State<ScanEditorScreen> createState() => _ScanEditorScreenState();
}

class _ScanEditorScreenState extends State<ScanEditorScreen> {
  PreparedCaptureImage? _prepared;
  NormalizedQuad _quad = NormalizedQuad.defaultInset();
  late ScanFilterType _selectedFilter;
  int _rotationQuarterTurns = 0;
  late _EditorStage _stage;

  RgbaBuffer? _warpedBaseBuffer;
  final Map<ScanFilterType, Uint8List> _filterPreviewCache =
      <ScanFilterType, Uint8List>{};
  Uint8List? _activePreviewJpeg;

  bool _isBusy = true;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _selectedFilter = widget.config.defaultFilter;
    _stage = widget.config.showPerspectiveCrop
        ? _EditorStage.crop
        : _EditorStage.enhance;
    _prepareImage();
  }

  Future<void> _prepareImage() async {
    setState(() {
      _isBusy = true;
      _errorText = null;
    });
    try {
      final needsDetection =
          widget.config.autoCrop || widget.config.showPerspectiveCrop;
      final maxDim =
          (!widget.config.showPerspectiveCrop && !widget.config.autoCrop)
              ? widget.config.maxOutputDimension
              : 2400;

      final prepared = await DocumentImageProcessor.prepareCapture(
        widget.rawImageBytes,
        documentType: widget.documentType,
        hintQuad: widget.hintQuad,
        hintAspectRatio: widget.hintAspectRatio,
        maxSourceDimension: maxDim,
        runAutoDetection: needsDetection,
      );
      if (!mounted) return;

      if (!widget.config.showPerspectiveCrop) {
        final resolvedQuad = widget.config.autoCrop
            ? prepared.initialQuad
            : NormalizedQuad.fullFrame;
        final RgbaBuffer baseBuffer;
        final Uint8List jpeg;
        if (widget.config.autoCrop) {
          final scanRes = await DocumentImageProcessor.warpFilterAndEncode(
            prepared.rgbaBuffer,
            quad: resolvedQuad,
            documentType: widget.documentType,
            filter: _selectedFilter,
            maxOutputDimension: widget.config.maxOutputDimension,
            rotationQuarterTurns: _rotationQuarterTurns,
            jpegQuality: widget.config.jpegQuality,
            trimBackgroundBorders: widget.config.trimBackgroundBorders,
          );
          baseBuffer = scanRes.warpedBuffer;
          jpeg = scanRes.jpegBytes;
        } else {
          baseBuffer = prepared.rgbaBuffer;
          jpeg = await DocumentImageProcessor.applyFilterAndEncodeJpeg(
            baseBuffer,
            filter: _selectedFilter,
            jpegQuality: widget.config.jpegQuality,
          );
        }
        if (!mounted) return;

        setState(() {
          _prepared = prepared;
          _quad = resolvedQuad;
          _warpedBaseBuffer = baseBuffer;
          _filterPreviewCache
            ..clear()
            ..[_selectedFilter] = jpeg;
          _activePreviewJpeg = jpeg;
          _stage = _EditorStage.enhance;
          _isBusy = false;
        });
        return;
      }

      setState(() {
        _prepared = prepared;
        _quad = prepared.initialQuad;
        _isBusy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorText = 'Could not process image: $e';
        _isBusy = false;
      });
    }
  }

  Future<void> _applyCropAndProceed() async {
    final prepared = _prepared;
    if (prepared == null) return;

    setState(() {
      _isBusy = true;
    });

    try {
      final scanRes = await DocumentImageProcessor.warpFilterAndEncode(
        prepared.rgbaBuffer,
        quad: _quad,
        documentType: widget.documentType,
        filter: _selectedFilter,
        maxOutputDimension: widget.config.maxOutputDimension,
        rotationQuarterTurns: _rotationQuarterTurns,
        jpegQuality: widget.config.jpegQuality,
        trimBackgroundBorders: false,
      );
      final warped = scanRes.warpedBuffer;
      final jpeg = scanRes.jpegBytes;

      if (!mounted) return;

      if (!widget.config.showPreview) {
        Navigator.of(context).pop(
          ScannedDocument(
            bytes: jpeg,
            width: warped.width,
            height: warped.height,
            appliedQuad: _quad,
            appliedFilter: _selectedFilter,
            documentType: widget.documentType,
            rotationQuarterTurns: _rotationQuarterTurns,
            sourceFilePath: widget.sourceFilePath,
          ),
        );
        return;
      }

      setState(() {
        _warpedBaseBuffer = warped;
        _filterPreviewCache
          ..clear()
          ..[_selectedFilter] = jpeg;
        _activePreviewJpeg = jpeg;
        _stage = _EditorStage.enhance;
        _isBusy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorText = 'Perspective crop failed: $e';
        _isBusy = false;
      });
    }
  }

  Future<void> _selectFilter(ScanFilterType filter) async {
    if (_selectedFilter == filter && _activePreviewJpeg != null) return;
    final warped = _warpedBaseBuffer;
    if (warped == null) return;

    final cached = _filterPreviewCache[filter];
    if (cached != null) {
      setState(() {
        _selectedFilter = filter;
        _activePreviewJpeg = cached;
      });
      return;
    }

    setState(() {
      _selectedFilter = filter;
      _isBusy = true;
    });

    final jpeg = await DocumentImageProcessor.applyFilterAndEncodeJpeg(
      warped,
      filter: filter,
      jpegQuality: widget.config.jpegQuality,
    );
    if (!mounted) return;
    setState(() {
      _filterPreviewCache[filter] = jpeg;
      _activePreviewJpeg = jpeg;
      _isBusy = false;
    });
  }

  Future<void> _rotate90Clockwise() async {
    final warped = _warpedBaseBuffer;
    if (warped == null || _isBusy) return;

    setState(() {
      _isBusy = true;
      _rotationQuarterTurns = (_rotationQuarterTurns + 1) % 4;
    });

    final rotated = PerspectiveTransformer.rotateQuarterTurns(warped, 1);
    final jpeg = await DocumentImageProcessor.applyFilterAndEncodeJpeg(
      rotated,
      filter: _selectedFilter,
      jpegQuality: widget.config.jpegQuality,
    );
    if (!mounted) return;
    setState(() {
      _warpedBaseBuffer = rotated;
      _filterPreviewCache
        ..clear()
        ..[_selectedFilter] = jpeg;
      _activePreviewJpeg = jpeg;
      _isBusy = false;
    });
  }

  void _confirmAndReturn() {
    final bytes = _activePreviewJpeg;
    final warped = _warpedBaseBuffer;
    if (bytes == null || warped == null) return;

    Navigator.of(context).pop(
      ScannedDocument(
        bytes: bytes,
        width: warped.width,
        height: warped.height,
        appliedQuad: _quad,
        appliedFilter: _selectedFilter,
        documentType: widget.documentType,
        rotationQuarterTurns: _rotationQuarterTurns,
        sourceFilePath: widget.sourceFilePath,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final accent = widget.config.accentColor;

    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0F172A),
        foregroundColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          tooltip: (_stage == _EditorStage.enhance &&
                  widget.config.showPerspectiveCrop)
              ? 'Back to crop'
              : 'Retake',
          onPressed: () {
            if (_stage == _EditorStage.enhance &&
                widget.config.showPerspectiveCrop) {
              setState(() {
                _stage = _EditorStage.crop;
              });
            } else {
              Navigator.of(context).pop();
            }
          },
        ),
        title: Text(
          _stage == _EditorStage.crop
              ? 'Adjust Corners'
              : (widget.config.allowFilterSelection
                  ? 'Preview & Enhance'
                  : 'Preview Scan'),
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
        actions: <Widget>[
          if (_stage == _EditorStage.crop && _prepared != null)
            TextButton.icon(
              onPressed: _isBusy
                  ? null
                  : () {
                      setState(() {
                        _quad = _quad == _prepared!.initialQuad
                            ? NormalizedQuad.defaultInset(0.02)
                            : _prepared!.initialQuad;
                      });
                    },
              icon: const Icon(Icons.crop_free_rounded, size: 18),
              label: const Text('Auto / Full'),
              style: TextButton.styleFrom(foregroundColor: Colors.white70),
            ),
          if (_stage == _EditorStage.enhance)
            IconButton(
              onPressed: _isBusy ? null : _rotate90Clockwise,
              tooltip: 'Rotate 90°',
              icon: const Icon(Icons.rotate_90_degrees_cw_rounded),
            ),
        ],
      ),
      body: SafeArea(
        child: _errorText != null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    _errorText!,
                    style: const TextStyle(color: Colors.redAccent),
                    textAlign: TextAlign.center,
                  ),
                ),
              )
            : Column(
                children: <Widget>[
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      child: _buildStageCanvas(accent),
                    ),
                  ),
                  _buildBottomControls(accent),
                ],
              ),
      ),
    );
  }

  Widget _buildStageCanvas(Color accent) {
    final loader =
        widget.config.loadingWidget ?? CircularProgressIndicator(color: accent);
    final prepared = _prepared;
    if (prepared == null) {
      return Center(child: loader);
    }

    if (_stage == _EditorStage.crop) {
      return Stack(
        fit: StackFit.expand,
        children: <Widget>[
          PerspectiveCropper(
            imageBytes: prepared.uprightJpegBytes,
            imageSize: Size(
              prepared.rgbaBuffer.width.toDouble(),
              prepared.rgbaBuffer.height.toDouble(),
            ),
            quad: _quad,
            accentColor: accent,
            onQuadChanged: (next) {
              setState(() {
                _quad = next;
              });
            },
          ),
          if (_isBusy)
            Container(
              color: Colors.black45,
              alignment: Alignment.center,
              child: loader,
            ),
        ],
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        if (_activePreviewJpeg != null)
          Center(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.memory(
                _activePreviewJpeg!,
                fit: BoxFit.contain,
                gaplessPlayback: true,
              ),
            ),
          ),
        if (_isBusy)
          Container(
            color: Colors.black38,
            alignment: Alignment.center,
            child: loader,
          ),
      ],
    );
  }

  Widget _buildBottomControls(Color accent) {
    if (_stage == _EditorStage.crop) {
      return Container(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
        decoration: const BoxDecoration(
          color: Color(0xFF1E293B),
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Row(
          children: <Widget>[
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _isBusy ? null : () => Navigator.of(context).pop(),
                icon: const Icon(Icons.replay_rounded),
                label: const Text('Retake'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: Colors.white24),
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              flex: 2,
              child: FilledButton.icon(
                onPressed: _isBusy ? null : _applyCropAndProceed,
                icon: Icon(
                  widget.config.showPreview
                      ? Icons.arrow_forward_rounded
                      : Icons.check_circle_rounded,
                ),
                label: Text(
                  widget.config.showPreview ? 'Next' : 'Confirm Crop',
                ),
                style: FilledButton.styleFrom(
                  backgroundColor: accent,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
      decoration: const BoxDecoration(
        color: Color(0xFF1E293B),
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (widget.config.allowFilterSelection) ...<Widget>[
            SizedBox(
              height: 40,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: ScanFilterType.values.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  final filter = ScanFilterType.values[index];
                  final selected = filter == _selectedFilter;
                  return ChoiceChip(
                    label: Text(filter.label),
                    selected: selected,
                    selectedColor: accent,
                    backgroundColor: const Color(0xFF0F172A),
                    labelStyle: TextStyle(
                      color: selected ? Colors.white : Colors.white70,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    ),
                    onSelected: _isBusy ? null : (_) => _selectFilter(filter),
                  );
                },
              ),
            ),
            const SizedBox(height: 16),
          ],
          Row(
            children: <Widget>[
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _isBusy
                      ? null
                      : () {
                          if (widget.config.showPerspectiveCrop) {
                            setState(() {
                              _stage = _EditorStage.crop;
                            });
                          } else {
                            Navigator.of(context).pop();
                          }
                        },
                  icon: Icon(
                    widget.config.showPerspectiveCrop
                        ? Icons.crop_rounded
                        : Icons.replay_rounded,
                  ),
                  label: Text(
                    widget.config.showPerspectiveCrop
                        ? 'Adjust Crop'
                        : 'Retake',
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: const BorderSide(color: Colors.white24),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                flex: 2,
                child: FilledButton.icon(
                  onPressed: _isBusy ? null : _confirmAndReturn,
                  icon: const Icon(Icons.check_circle_rounded),
                  label: const Text('Save Scan'),
                  style: FilledButton.styleFrom(
                    backgroundColor: accent,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
