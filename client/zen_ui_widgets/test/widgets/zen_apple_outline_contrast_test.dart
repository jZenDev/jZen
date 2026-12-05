import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zen_ui_widgets/src/checkbox/zen_checkbox_row.dart';
import 'package:zen_ui_widgets/src/radio/zen_radio_group.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart' show FocusRing;

import '../support/a11y.dart';

/// WCAG 2.2 1.4.11 asks 3:1 for the part of a control that identifies it. On Apple platforms that
/// part is the outline `cupertino_ui` draws around an unchecked radio or checkbox, whose default is
/// about 1.5:1 on a light page; the pixels are measured, because the painter's colours are not
/// reachable from the widget tree.
const double nonTextContrast = 3;

enum Pick { one, two }

const List<ZenRadioOption<Pick>> picks = <ZenRadioOption<Pick>>[
  ZenRadioOption<Pick>(value: Pick.one, label: 'One'),
  ZenRadioOption<Pick>(value: Pick.two, label: 'Two'),
];

final Key boundaryKey = UniqueKey();

/// A control under test: the widget to measure and how to build it.
class Case {
  const Case(this.name, this.type, this.build);

  final String name;
  final Type type;
  final Widget Function({required bool enabled, required bool checked, bool mixed}) build;
}

final List<Case> cases = <Case>[
  Case(
    'radio',
    CupertinoRadio<Pick>,
    ({required bool enabled, required bool checked, bool mixed = false}) => Builder(
      builder: (BuildContext context) => buildCupertinoRadioGroup<Pick>(
        context,
        'Plan',
        picks,
        checked ? Pick.one : null,
        enabled ? (_) {} : null,
      ),
    ),
  ),
  Case(
    'checkbox',
    CupertinoCheckbox,
    ({required bool enabled, required bool checked, bool mixed = false}) => Builder(
      builder: (BuildContext context) => buildCupertinoCheckboxRow(
        context,
        'Accept terms',
        null,
        mixed ? null : checked,
        enabled ? (_) {} : null,
      ),
    ),
  ),
];

/// Pumps [child] over a flat [background], inside a boundary that paints nothing else.
Future<void> pumpOver(WidgetTester tester, Widget child, Color background, {ThemeData? theme}) =>
    pumpApp(
      tester,
      RepaintBoundary(
        key: boundaryKey,
        child: ColoredBox(
          color: background,
          child: FocusRing.wrapping(child: child),
        ),
      ),
      theme: theme,
    );

Future<double> measure(WidgetTester tester, Case c, Color background) => strongestContrast(
  tester,
  boundary: find.byKey(boundaryKey),
  // The radio group has two radios; the first is the one chosen when `checked`.
  control: find.byType(c.type).first,
  background: background,
);

void main() {
  for (final Case c in cases) {
    group('Cupertino ${c.name} outline', () {
      for (final MapEntry<String, ThemeData> theme in auditThemes.entries) {
        testWidgets('unchecked reaches 3:1 on the page (${theme.key})', (tester) async {
          await pumpOver(
            tester,
            c.build(enabled: true, checked: false),
            theme.value.scaffoldBackgroundColor,
            theme: theme.value,
          );
          expect(
            await measure(tester, c, theme.value.scaffoldBackgroundColor),
            greaterThanOrEqualTo(nonTextContrast),
          );
        });

        testWidgets('checked still reaches 3:1 (${theme.key})', (tester) async {
          await pumpOver(
            tester,
            c.build(enabled: true, checked: true),
            theme.value.scaffoldBackgroundColor,
            theme: theme.value,
          );
          expect(
            await measure(tester, c, theme.value.scaffoldBackgroundColor),
            greaterThanOrEqualTo(nonTextContrast),
          );
        });
      }

      testWidgets('unchecked reaches 3:1 on a white background', (tester) async {
        await pumpOver(
          tester,
          c.build(enabled: true, checked: false),
          const Color(0xFFFFFFFF),
          theme: ThemeData(brightness: Brightness.light),
        );
        expect(
          await measure(tester, c, const Color(0xFFFFFFFF)),
          greaterThanOrEqualTo(nonTextContrast),
        );
      });

      testWidgets('focused and unchecked still reaches 3:1', (tester) async {
        final ThemeData theme = auditThemes['default light']!;
        await pumpOver(
          tester,
          c.build(enabled: true, checked: false),
          theme.scaffoldBackgroundColor,
          theme: theme,
        );
        await press(tester, LogicalKeyboardKey.tab);
        expect(isRinged(tester, find.byKey(boundaryKey)), isTrue);
        expect(
          await measure(tester, c, theme.scaffoldBackgroundColor),
          greaterThanOrEqualTo(nonTextContrast),
        );
      });
    });
  }

  for (final MapEntry<String, ThemeData> theme in auditThemes.entries) {
    testWidgets('a mixed Cupertino checkbox reaches 3:1 (${theme.key})', (tester) async {
      final Case checkbox = cases.last;
      await pumpOver(
        tester,
        checkbox.build(enabled: true, checked: false, mixed: true),
        theme.value.scaffoldBackgroundColor,
        theme: theme.value,
      );
      expect(
        await measure(tester, checkbox, theme.value.scaffoldBackgroundColor),
        greaterThanOrEqualTo(nonTextContrast),
      );
    });
  }
}
