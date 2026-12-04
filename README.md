# smart_doc_scanner

A **100% Pure-Dart** automatic document, ID card, and passport scanner for Flutter (`Android` & `iOS`).

Built without custom native C++/OpenCV binaries — combining Flutter's official `camera` stream with fast background-isolate computer vision, steady-state auto-shutter, interactive 4-point perspective cropping with a corner magnifier loupe, 8-DOF projective homography warp, and $O(1)$ integral-image enhancement filters.

---

## Features

- **Real-Time Edge & Quad Detection**: Runs in a background `Isolate` with automatic frame-dropping for smooth 60 FPS camera previews.
- **Paper, ID Cards, Passports & Receipts**: Specialized `DocumentType` presets (`auto`, `document`, `idCard` ISO ID-1, `passport` ISO ID-3, `receipt`) including 4-line corner reconstruction for **rounded-corner ID cards & passports**.
- **Hands-Free Auto-Shutter**: Exponential Moving Average (EMA) corner stabilization + Laplacian blur rejection automatically snaps the photo once held steady.
- **Interactive 4-Point Perspective Cropper**: Convexity-guarded corner handles with a **dynamic zooming magnifier loupe** that moves out of the way of your finger.
- **Integral-Image Document Filters**:
  - `ScanFilterType.original` — True-color perspective-rectified image
  - `ScanFilterType.magicColor` — Removes uneven desk shadows while boosting colored stamps, photos & signatures
  - `ScanFilterType.grayscale` — Auto-leveled luminance grayscale
  - `ScanFilterType.blackAndWhite` — Adaptive Sauvola local thresholding for crisp black text on white paper

---

## Platform Setup

### Android (`android/app/src/main/AndroidManifest.xml`)
Ensure `minSdk` is `21` or higher and declare camera permission:
```xml
<uses-permission android:name="android.permission.CAMERA" />
```

### iOS (`ios/Runner/Info.plist`)
Add the camera usage description:
```xml
<key>NSCameraUsageDescription</key>
<string>Camera access is required to scan documents, ID cards, and passports.</string>
```

---

## Quick Start

### 1. Launch Full-Screen Camera Scanner
```dart
import 'package:smart_doc_scanner/smart_doc_scanner.dart';

final ScannedDocument? scan = await SmartDocScanner.scan(
  context,
  config: const ScannerConfig(
    initialDocumentType: DocumentType.auto,
    enableAutoCapture: true,
    defaultFilter: ScanFilterType.magicColor,
  ),
);

if (scan != null) {
  // Display or upload scan.bytes (JPEG Uint8List)
  Image.memory(scan.bytes);
}
```

### 2. Scan a Specific Preset (ID Card or Passport)
```dart
final idScan = await SmartDocScanner.scan(
  context,
  config: const ScannerConfig(
    initialDocumentType: DocumentType.idCard,
    availableDocumentTypes: [DocumentType.idCard],
  ),
);
```

### 3. Crop & Enhance Existing Image Bytes (Gallery / File)
```dart
final edited = await SmartDocScanner.editImageBytes(
  context,
  imageBytes: pickedBytes,
  documentType: DocumentType.passport,
);
```

### 4. Headless Pure-Dart Scan (No UI)
```dart
final scanned = await SmartDocScanner.scanBytes(
  rawJpegBytes,
  documentType: DocumentType.document,
  filter: ScanFilterType.blackAndWhite,
);
```

---

## License

MIT License — see [LICENSE](LICENSE).
