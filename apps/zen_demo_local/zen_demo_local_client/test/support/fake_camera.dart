import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

/// A stand-in camera: a test says what it sees, or why it cannot start.
final class FakeCamera extends MobileScannerPlatform {
  final StreamController<BarcodeCapture?> codes = StreamController<BarcodeCapture?>.broadcast();
  MobileScannerException? failure;

  @override
  Stream<BarcodeCapture?> get barcodesStream => codes.stream;

  @override
  Stream<TorchState> get torchStateStream => const Stream.empty();

  @override
  Stream<double> get zoomScaleStateStream => const Stream.empty();

  @override
  Future<MobileScannerViewAttributes> start(StartOptions startOptions) async {
    if (failure case final refused?) throw refused;
    return const MobileScannerViewAttributes(
      cameraDirection: CameraFacing.back,
      currentTorchMode: TorchState.unavailable,
      size: Size(640, 480),
    );
  }

  @override
  Widget buildCameraView() => const SizedBox.expand();

  @override
  Future<void> updateScanWindow(Rect? window) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}

  void show(String text) => codes.add(BarcodeCapture(barcodes: [Barcode(rawValue: text)]));
}
