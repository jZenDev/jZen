import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zen_ui_navigation/src/widgets/navigation_mobile.dart';

import '../support/a11y.dart';

/// The phone bar's unselected labels are small text, so WCAG asks 4.5:1 of them. The iOS bar's own
/// default inactive grey is 2.71:1 over its background, and an application cannot change it, so
/// the framework has to. Compiled for iOS (`task test:client:mobile`) this pins the Cupertino bar;
/// compiled for Android it pins the Material one.
void main() {
  for (final Brightness brightness in Brightness.values) {
    testWidgets('the phone bar meets the text contrast guideline in ${brightness.name} mode', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();

      await pumpNavigation(
        tester,
        (BuildContext context) => buildMobileNavigation(
          context: context,
          selectedIndex: 0,
          onItemSelected: (_) {},
          items: auditItems(),
        ),
        size: const Size(390, 844),
        theme: ThemeData(brightness: brightness),
      );

      await expectLater(tester, meetsGuideline(textContrastGuideline));
      // Disposed in the body: the binding checks for a live handle before teardowns run.
      handle.dispose();
    });
  }
}
