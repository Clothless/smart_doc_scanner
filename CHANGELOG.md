## 0.1.2

* **Post-Capture Speed & Latency Optimizations**:
  * Added a `hintQuad` fast-path in `QuadDetector.detectFromRgba` with zero-copy pixel sampling in `QuadDetector.refineQuad`, snapping directly onto locked live corners and falling back to full 5-mask RGB+Canny detection only when misaligned.
  * Optimized `ImageFilters` (`Auto Enhance`, `Magic Color`, `Grayscale`) and `EdgeDetector.gaussianBlur5x5` by eliminating per-pixel `clamp` overhead, precomputing tile interpolation coordinates, short-circuiting zero-weight branches, and fusing unsharp-mask sharpening into the final output pass.
  * Added warm worker-isolate reuse (`LiveScannerIsolate.isRunning`, `SmartDocScannerController.workerIsolate`, and optional `workerIsolate` parameter on `DocumentImageProcessor.scanBytes`) to eliminate isolate spawn overhead during headless post-capture processing.
  * Skipped redundant `pausePreview()` camera session teardown during headless capture (`!config.requiresEditorScreen`) and hardened `SmartDocScannerController.dispose()` to stop active image streaming before disposing the camera controller.

## 0.1.1

* **Faster Capture & Processing Pipeline**:
  * Replaced pure-Dart full-resolution JPEG decoding and throwaway re-encoding with hardware-accelerated `ui.instantiateImageCodec` decoding (with fast JPEG/PNG header dimension & EXIF orientation probing) and single-isolate `DocumentImageProcessor.scanBytes` / `warpFilterAndEncode` execution.
  * Switched output encoding to `JpegChroma.yuv420`, optimized `PerspectiveTransformer.warp` with fixed-point bilinear interpolation, and eliminated double-decoding inside `PerspectiveCropper` via `RawImage`.
  * Downsampled live camera preview frames directly on the camera buffer (`FrameConverter.downsampleCameraPlane`) to avoid multi-megabyte UI-thread buffer copies, and overlapped `xFile.readAsBytes()` with `pausePreview()`.
* **Zero-Background Cropping & Outer-Edge Snapping**:
  * Added separable `5x5` grayscale closing (`EdgeDetector.grayscaleClose5x5`) and `open3x3` to erase dense printed text and sever desk clutter bridges during detection.
  * Added multi-channel RGB gradients, paper-whiteness, and border-contrast masks (`EdgeDetector.buildPaperMasksFromRgb` / `RgbaPaperMasks`), preview-to-photo `hintQuad` aspect-ratio remapping (`FrameConverter.remapQuadForAspectRatio`), and outer-edge 1D normal-profile refinement (`QuadDetector.detectFromRgba` & `QuadDetector.refineQuad`).
  * Added conservative post-warp border trimming (`PerspectiveTransformer.trimBackgroundBorders` and `ScannerConfig.trimBackgroundBorders`) to remove residual desk slivers without clipping colored ID banners.
* **Halo-Free Real-Paper Enhancement**:
  * Upgraded `Auto Enhance`, `Magic Color`, and `Grayscale` filters with global neutral paper white-balance and converged luminance-only background leveling for smooth shadow removal, continuous glare recovery, crisp dark ink, and zero color halos or portrait solarization.
* **Configuration & Exports**:
  * Added `ScannerConfig.resolutionPreset` (defaulting to `ResolutionPreset.veryHigh`) and `ScannerConfig.trimBackgroundBorders` (defaulting to `true`), and exported `ResolutionPreset`, `WarpedScanResult`, and `RgbaPaperMasks`.

## 0.1.0

* Initial release of `smart_doc_scanner`.
* Pure-Dart real-time quadrilateral edge detection in a background `Isolate` (`YUV420`, `NV21`, and `BGRA8888` camera stream support).
* Presets for `auto`, `document` (A4/Letter), `idCard` (ISO ID-1), `passport` (ISO ID-3), and `receipt`, including rounded-corner 4-edge reconstruction.
* Configurable post-capture pipeline flags (`autoCrop`, `showPerspectiveCrop`, `showPreview`, `allowFilterSelection`) plus `ScannerConfig.ekyc()`, `ScannerConfig.directDocument()`, and `ScannerConfig.interactive()` presets.
* Clean camera screen with detection-only overlay (`frameColor`, `showFrameCornerDots`), customizable `ScannerLabels`, custom `loadingWidget`, and camera preview freeze-frame during post-capture cropping.
* Steady-state auto-shutter (`1.5s` default steady window + autofocus warmup) with EMA corner smoothing and Laplacian blur rejection.
* Interactive 4-point `PerspectiveCropper` widget with convexity validation and a corner magnifier loupe.
* Closed-form 8-DOF homography perspective warp (`PerspectiveTransformer`) and integral-image enhancement filters (`Original`, `Auto Enhance` with anti-blur & direct-light glare reduction, `Magic Color`, `Grayscale`, `Black & White`).
