import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:zen_demo_local_client/src/core/pairing_scanner_builder.dart';
import 'package:zen_demo_local_client/src/l10n/generated/local_localizations.dart';
import 'package:zen_demo_local_client/src/widgets/pairing_scanner.dart';

/// The scanner against a stand-in camera: what it hands over, what it says when the camera is
/// refused, and that both are legible and named. A real camera is not exercised here.
class _Camera extends MobileScannerPlatform {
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

void main() {
  late _Camera camera;
  late List<String> received;

  setUp(() {
    // The plugin serialises camera sessions in a static; left over from the previous test it is a
    // future of that test's clock, which never completes again.
    MobileScannerController.resetPlatformSessionOwner();
    camera = _Camera();
    MobileScannerPlatform.instance = camera;
    received = [];
  });

  Future<void> open(WidgetTester tester, {Brightness brightness = Brightness.light}) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: brightness),
        localizationsDelegates: LocalDemoLocalizations.localizationsDelegates,
        supportedLocales: LocalDemoLocalizations.supportedLocales,
        home: Scaffold(
          body: SizedBox(height: 320, child: PairingScanner(onCode: received.add)),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a code in view is handed over once', (tester) async {
    await open(tester);
    camera.show('zenpair1:first');
    camera.show('zenpair1:first');
    await tester.pumpAndSettle();
    camera.show('zenpair1:second');
    await tester.pumpAndSettle();
    expect(received, ['zenpair1:first', 'zenpair1:second']);
  });

  testWidgets('the camera view is named', (tester) async {
    final handle = tester.ensureSemantics();
    await open(tester);
    expect(find.bySemanticsLabel(RegExp('point it at the QR code')), findsOneWidget);
    handle.dispose();
  });

  for (final brightness in Brightness.values) {
    testWidgets('a refused camera says so legibly, ${brightness.name}', (tester) async {
      final handle = tester.ensureSemantics();
      camera.failure = const MobileScannerException(
        errorCode: MobileScannerErrorCode.permissionDenied,
      );
      await open(tester, brightness: brightness);
      expect(find.textContaining('type the code instead'), findsOneWidget);
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      handle.dispose();
    });
  }

  testWidgets('a camera that fails says why at 200% text', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    camera.failure = const MobileScannerException(errorCode: MobileScannerErrorCode.genericError);
    await open(tester);
    expect(find.textContaining('could not start'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('only the platforms with a camera plugin offer it', () {
    for (final platform in TargetPlatform.values) {
      final offered = pairingScanner(platform) != null;
      expect(
        offered,
        platform == TargetPlatform.android ||
            platform == TargetPlatform.iOS ||
            platform == TargetPlatform.macOS,
        reason: platform.name,
      );
    }
  });
}
