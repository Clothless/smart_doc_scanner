/// Presets for different physical document categories.
///
/// Each preset configures aspect-ratio hints, overlay guide dimensions, and
/// minimum area coverage tailored to paper sheets, ID cards, passports, or
/// variable-length receipts.
enum DocumentType {
  /// Automatically detects any quadrilateral document without forcing a fixed
  /// aspect ratio.
  auto(
    label: 'Auto',
    targetAspectRatio: null,
    guideWidthFactor: 0.84,
    minAreaFraction: 0.08,
    snapOutputAspectRatio: false,
  ),

  /// Standard paper sheets (ISO A4: 210 x 297 mm, US Letter: 8.5 x 11 in).
  document(
    label: 'Document',
    targetAspectRatio: 210.0 / 297.0,
    guideWidthFactor: 0.82,
    minAreaFraction: 0.12,
    snapOutputAspectRatio: false,
  ),

  /// Credit-card-sized identity cards, driver licenses, and badges
  /// (ISO/IEC 7810 ID-1: 85.60 x 53.98 mm).
  idCard(
    label: 'ID Card',
    targetAspectRatio: 85.60 / 53.98,
    guideWidthFactor: 0.88,
    minAreaFraction: 0.06,
    snapOutputAspectRatio: true,
  ),

  /// Passports and travel booklets (ISO/IEC 7810 ID-3: 125 x 88 mm single page).
  passport(
    label: 'Passport',
    targetAspectRatio: 125.0 / 88.0,
    guideWidthFactor: 0.88,
    minAreaFraction: 0.08,
    snapOutputAspectRatio: true,
  ),

  /// Narrow or long thermal receipts with unconstrained aspect ratio.
  receipt(
    label: 'Receipt',
    targetAspectRatio: null,
    guideWidthFactor: 0.72,
    minAreaFraction: 0.06,
    snapOutputAspectRatio: false,
  );

  const DocumentType({
    required this.label,
    required this.targetAspectRatio,
    required this.guideWidthFactor,
    required this.minAreaFraction,
    required this.snapOutputAspectRatio,
  });

  /// Human-readable display label shown in the scanner mode selector.
  final String label;

  /// Expected `width / height` ratio when held upright in portrait camera view,
  /// or `null` if unconstrained.
  final double? targetAspectRatio;

  /// Fraction of the preview width (`0.0` to `1.0`) occupied by the visual
  /// alignment guide box.
  final double guideWidthFactor;

  /// Minimum fraction of the camera frame area (`0.0` to `1.0`) that a valid
  /// detected quadrilateral must cover.
  final double minAreaFraction;

  /// Whether perspective warp should snap the output image aspect ratio to
  /// [targetAspectRatio] when close to the physical ISO standard.
  final bool snapOutputAspectRatio;
}
