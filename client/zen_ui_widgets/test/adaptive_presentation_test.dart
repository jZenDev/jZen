// The dispatch is on compile-time constants, so this asserts the one branch the host platform
// this run was compiled for (`task test:client` passes ZEN_PLATFORM), against the constants
// themselves. `presenters_test.dart` covers the four presentations.
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

void main() {
  testWidgets('shows a presentation that matches the platform constants', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () =>
                showAdaptivePresentation<void>(context, builder: (_) => const Text('content')),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('content'), findsOneWidget);
    expect(
      find.byType(BottomSheet),
      zenIsMobile && !zenIsApplePlatform ? findsOneWidget : findsNothing,
    );
    expect(
      find.byType(Dialog),
      !zenIsMobile && !zenIsApplePlatform ? findsOneWidget : findsNothing,
    );
    expect(
      find.byType(CupertinoPopupSurface),
      !zenIsMobile && zenIsApplePlatform ? findsOneWidget : findsNothing,
    );
  });

  // The acceptance test of the landscape-notch fix, through the public entry point: on iOS the
  // sheet spans the window, so what it shows must be moved in from the notch and the home
  // indicator. Other platforms present a Material sheet or a dialog, covered in
  // `presenters_test.dart`.
  testWidgets('on a landscape iPhone the content clears the notch and the home indicator', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(844, 390);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(left: 47, right: 47, bottom: 21);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () => showAdaptivePresentation<void>(
              context,
              builder: (_) => const Padding(
                padding: EdgeInsets.all(16),
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: SizedBox(key: Key('edge'), width: double.infinity, height: 48),
                ),
              ),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    final Rect edge = tester.getRect(find.byKey(const Key('edge')));
    expect(edge.left, greaterThanOrEqualTo(47));
    expect(edge.right, lessThanOrEqualTo(844 - 47));
    // A Material sheet adds a safe area to the top and sides only, so the bottom inset is
    // asserted where the presentation is the Cupertino sheet.
    if (zenIsMobile && zenIsApplePlatform) {
      expect(edge.bottom, lessThanOrEqualTo(390 - 21));
    }
  });
}
