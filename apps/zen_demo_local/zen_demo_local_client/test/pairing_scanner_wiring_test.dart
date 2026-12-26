import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:zen_demo_local_client/src/l10n/generated/local_localizations.dart';
import 'package:zen_demo_local_client/src/widgets/shared_folder_controls.dart';
import 'package:zen_store/zen_store.dart';
import 'package:zen_ui_store/zen_ui_store.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'support/bare_session.dart';
import 'support/fake_camera.dart';

/// That the app's own join screen has the camera behind it: a code scanned there joins the device.
void main() {
  testWidgets('a scanned code joins the device', (tester) async {
    MobileScannerController.resetPlatformSessionOwner();
    final camera = FakeCamera();
    MobileScannerPlatform.instance = camera;
    final session = await openBareSession(tester);
    final key = List<int>.generate(32, (i) => i);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [
          ...LocalDemoLocalizations.localizationsDelegates,
          storeLocaleDelegate,
          zenWidgetsLocaleDelegate,
        ],
        supportedLocales: LocalDemoLocalizations.supportedLocales,
        home: Scaffold(body: SharedFolderControls(session: session)),
      ),
    );

    // Not `pumpAndSettle`: adopting the key is file I/O, which completes only on the real clock.
    Future<void> settle() async {
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await tester.tap(find.widgetWithText(ZenButton, 'Join another device'));
    await settle();
    await tester.tap(find.widgetWithText(ZenButton, 'Scan with Camera'));
    await settle();
    camera.show('zenpair1:${ZenPairing.offer(key, now: DateTime.now()).text}');
    await settle();

    expect(session.syncKey, key);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
