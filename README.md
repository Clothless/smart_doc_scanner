# smart_doc_scanner

A **100% Pure-Dart** automatic document, ID card, and passport scanner for Flutter (`Android` & `iOS`).

Built without custom native C++/OpenCV binaries — combining Flutter's official `camera` stream with fast background-isolate computer vision, steady-state auto-shutter, optional 4-point perspective cropping with a corner magnifier loupe, optional preview/filter review, and $O(1)$ integral-image enhancement filters.

---

## Features

- **Configurable Post-Capture Pipeline**:
  - **Direct Return (eKYC / CamScanner-style)**: Automatically detects, perspective-crops, and returns `ScannedDocument` immediately after shutter (`autoCrop: true`, `showPerspectiveCrop: false`, `showPreview: false`).
  - **Raw Uncropped Return**: Optionally disable `autoCrop: false` to return the upright camera image directly with zero cropping.
  - **Crop-Only Mode**: Show only the 4-point perspective cropper (`showPerspectiveCrop: true`, `showPreview: false`) and return immediately on confirm.
  - **Preview-Only Mode**: Auto-crop and show a lightweight Retake / Rotate / Save preview (`showPerspectiveCrop: false`, `showPreview: true`, with optional `allowFilterSelection`).
  - **Full Studio Mode**: Both interactive 4-point cropping + preview/filter studio (`ScannerConfig.interactive()`).
- **Clean, Unobstructed Camera UI**:
  - No idle guide box cluttering the screen — the polygon overlay appears **only when a document is actively detected**.
  - Customizable `frameColor`, `showFrameCornerDots`, `ScannerLabels` (guidance texts), and `loadingWidget`.
  - Freezes the camera preview on the captured frame with the progress indicator overlay while cropping completes.
- **Fast Hardware-Decoded Pipeline**: Uses native `ui.instantiateImageCodec` decoding with EXIF orientation probing, single-isolate detection/warp/filter/`yuv420` JPEG encoding, and zero-copy live camera frame downsampling for smooth 60 FPS previews and rapid post-shutter turnaround.
- **Tight Zero-Background Cropping**: Combines text-erasing `5×5` grayscale closing, RGB border-contrast & paper-whiteness masks, outer-edge 1D normal-profile quad refinement, preview-to-photo aspect-ratio remapping, and conservative post-warp border trimming (`trimBackgroundBorders`).
- **Paper, ID Cards, Passports & Receipts**: Specialized `DocumentType` presets (`auto`, `document`, `idCard` ISO ID-1, `passport` ISO ID-3, `receipt`) including 4-line corner reconstruction for **rounded-corner ID cards & passports** and configurable `resolutionPreset`.
- **Hands-Free Auto-Shutter**: Exponential Moving Average (EMA) corner stabilization + warmup settling + Laplacian blur rejection waits until the document is steadily framed (`1.5s` default) before snapping.
- **Halo-Free Real-Paper Filters**: `Original`, `Auto Enhance` (global neutral white-balance, converged luminance shadow leveling, continuous glare recovery, and crisp dark ink without color halos), `Magic Color`, `Grayscale`, and adaptive Sauvola `Black & White`.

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

### 1. Direct eKYC ID / Passport Scan (Auto-Crop & Return Immediately)
```dart
import 'package:smart_doc_scanner/smart_doc_scanner.dart';

final ScannedDocument? idCard = await SmartDocScanner.scan(
  context,
  config: const ScannerConfig.ekyc(
    documentType: DocumentType.idCard, // or DocumentType.passport
    frameColor: Colors.tealAccent,
    showFrameCornerDots: true,
    labels: ScannerLabels(searching: 'Place your ID card in view'),
  ),
);
```

### 2. Direct Document Scan (CamScanner / PDF Builder Capture)
```dart
final ScannedDocument? page = await SmartDocScanner.scan(
  context,
  config: const ScannerConfig.directDocument(
    autoCrop: true, // set false to capture full upright frame uncropped
    defaultFilter: ScanFilterType.magicColor,
  ),
);
```

### 3. Full Interactive Mode (4-Point Crop + Preview & Filters)
```dart
final ScannedDocument? scan = await SmartDocScanner.scan(
  context,
  config: const ScannerConfig.interactive(),
);
```

### 4. Custom Mix (e.g., Auto-Crop + Preview Only, No Manual Cropper)
```dart
final ScannedDocument? scan = await SmartDocScanner.scan(
  context,
  config: const ScannerConfig(
    autoCrop: true,
    showPerspectiveCrop: false,
    showPreview: true,
    allowFilterSelection: true,
  ),
);
```

### 5. Edit Existing Image Bytes or Run Headless
```dart
// Interactive editor on existing image bytes
final edited = await SmartDocScanner.editImageBytes(
  context,
  imageBytes: pickedBytes,
  documentType: DocumentType.passport,
);

// Headless pure-Dart pipeline (no UI)
final scanned = await SmartDocScanner.scanBytes(
  rawJpegBytes,
  documentType: DocumentType.document,
  autoCrop: true,
  filter: ScanFilterType.blackAndWhite,
);
```

---

## License

MIT License — see [LICENSE](LICENSE).
