/// Post-processing image enhancement filters tailored for scanned documents.
enum ScanFilterType {
  /// Unmodified true-color perspective-corrected scan.
  original('Original'),

  /// Illumination-normalized color enhancement that whitens shadowed paper
  /// backgrounds while keeping ink, photos, and stamps vivid.
  magicColor('Magic Color'),

  /// Contrast-stretched luminance grayscale scan.
  grayscale('Grayscale'),

  /// Adaptive local-thresholded binary scan ideal for crisp text documents.
  blackAndWhite('B&W');

  const ScanFilterType(this.label);

  /// Display name for UI filter chips.
  final String label;
}
