## 0.1.0

* Initial release of `smart_doc_scanner`.
* Pure-Dart real-time quadrilateral edge detection in a background `Isolate` (`YUV420`, `NV21`, and `BGRA8888` camera stream support).
* Presets for `auto`, `document` (A4/Letter), `idCard` (ISO ID-1), `passport` (ISO ID-3), and `receipt`, including rounded-corner 4-edge reconstruction.
* Configurable post-capture pipeline flags (`autoCrop`, `showPerspectiveCrop`, `showPreview`, `allowFilterSelection`) plus `ScannerConfig.ekyc()`, `ScannerConfig.directDocument()`, and `ScannerConfig.interactive()` presets.
* Clean camera screen with detection-only overlay (`frameColor`, `showFrameCornerDots`), customizable `ScannerLabels`, custom `loadingWidget`, and camera preview freeze-frame during post-capture cropping.
* Steady-state auto-shutter (`1.5s` default steady window + autofocus warmup) with EMA corner smoothing and Laplacian blur rejection.
* Interactive 4-point `PerspectiveCropper` widget with convexity validation and a corner magnifier loupe.
* Closed-form 8-DOF homography perspective warp (`PerspectiveTransformer`) and integral-image enhancement filters (`Original`, `Auto Enhance` with anti-blur & direct-light glare reduction, `Magic Color`, `Grayscale`, `Black & White`).
