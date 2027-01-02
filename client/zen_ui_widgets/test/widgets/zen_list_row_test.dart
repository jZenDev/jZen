import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/src/list/zen_list_row.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import '../support/a11y.dart';

Widget buildTestListRow(
  BuildContext context,
  String title,
  String? subtitle,
  VoidCallback? onTap, {
  required bool isApple,
  Widget? leading,
  Widget? trailing,
  bool enabled = true,
}) {
  final row = ZenListRow(
    title: title,
    subtitle: subtitle,
    onTap: onTap,
    leading: leading,
    trailing: trailing,
    enabled: enabled,
  );
  return isApple ? buildCupertinoListRow(context, row) : buildMaterialListRow(context, row);
}

void main() {
  for (final isApple in [true, false]) {
    testWidgets('rich row supports independent action and keyboard (isApple: $isApple)', (
      tester,
    ) async {
      var taps = 0;
      var actions = 0;
      await pumpApp(
        tester,
        Builder(
          builder: (context) => buildTestListRow(
            context,
            'Account',
            'Details',
            () => taps++,
            isApple: isApple,
            leading: const Icon(Icons.account_balance),
            trailing: IconButton(
              onPressed: () => actions++,
              icon: const Icon(Icons.edit),
              tooltip: 'Edit',
            ),
          ),
        ),
      );
      expect(find.byType(isApple ? CupertinoListTile : ListTile), findsOneWidget);
      await tester.tap(find.byTooltip('Edit'));
      expect(actions, 1);
      expect(taps, 0);
      await tester.tap(find.text('Account'));
      expect(taps, 1);
      await press(tester, LogicalKeyboardKey.tab);
      await press(tester, LogicalKeyboardKey.enter);
      expect(taps, 2);
    });

    testWidgets('disabled and non-interactive rows (isApple: $isApple)', (tester) async {
      var taps = 0;
      await pumpApp(
        tester,
        Builder(
          builder: (context) => buildTestListRow(
            context,
            'Account',
            null,
            () => taps++,
            isApple: isApple,
            enabled: false,
          ),
        ),
      );
      await tester.tap(find.text('Account'));
      expect(taps, 0);
      expect(
        tester.getSemantics(find.text('Account')),
        matchesSemantics(
          label: 'Account',
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          hasSelectedState: !isApple,
        ),
      );
    });

    testWidgets('a disabled row is one unavailable button (isApple: $isApple)', (tester) async {
      await pumpApp(
        tester,
        Builder(
          builder: (context) => Column(
            children: [
              const Text('Heading'),
              buildTestListRow(
                context,
                'Account',
                'Details',
                () {},
                isApple: isApple,
                leading: const Icon(Icons.account_balance),
                enabled: false,
              ),
            ],
          ),
        ),
      );
      final row = tester.getSemantics(find.text('Account'));
      expect(tester.getSemantics(find.text('Details')), same(row));
      expect(
        row,
        matchesSemantics(
          label: 'Account\nDetails',
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          hasSelectedState: !isApple,
        ),
      );
    });

    testWidgets('a row without an action is not a button (isApple: $isApple)', (tester) async {
      for (final enabled in [true, false]) {
        await pumpApp(
          tester,
          Builder(
            builder: (context) => buildTestListRow(
              context,
              'Account',
              null,
              null,
              isApple: isApple,
              enabled: enabled,
            ),
          ),
        );
        final data = tester.getSemantics(find.text('Account')).getSemanticsData();
        expect(data.label, 'Account');
        expect(data.flagsCollection.isButton, isFalse);
      }
    });

    testWidgets('trailing action of a disabled row still works (isApple: $isApple)', (
      tester,
    ) async {
      var taps = 0;
      var actions = 0;
      await pumpApp(
        tester,
        Builder(
          builder: (context) => buildTestListRow(
            context,
            'Account',
            null,
            () => taps++,
            isApple: isApple,
            trailing: IconButton(
              onPressed: () => actions++,
              icon: const Icon(Icons.edit),
              tooltip: 'Edit',
            ),
            enabled: false,
          ),
        ),
      );
      await tester.tap(find.byTooltip('Edit'));
      await tester.tap(find.text('Account'));
      expect(actions, 1);
      expect(taps, 0);
      final tappable = nodesWith(tester, SemanticsAction.tap);
      expect(tappable, hasLength(1));
      expect(isEnabled(tappable.single), isTrue);
    });

    testWidgets('long text fits narrow row (isApple: $isApple)', (tester) async {
      await pumpApp(
        tester,
        Center(
          child: SizedBox(
            width: 200,
            child: Builder(
              builder: (context) => buildTestListRow(
                context,
                'A long localized account name ' * 5,
                'A long localized description ' * 5,
                null,
                isApple: isApple,
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    });
  }
  for (final brightness in Brightness.values) {
    for (final width in [600.0, 254.0]) {
      testWidgets('disabled Cupertino row is grey ($brightness, $width)', (tester) async {
        Future<Map<String, Color?>> colors({required bool enabled}) async {
          await pumpApp(
            tester,
            CupertinoTheme(
              data: CupertinoThemeData(brightness: brightness),
              child: Center(
                child: SizedBox(
                  width: width,
                  child: Builder(
                    builder: (context) => buildTestListRow(
                      context,
                      'Account',
                      'Details',
                      () {},
                      isApple: true,
                      leading: const Icon(Icons.account_balance),
                      trailing: const Text('12'),
                      enabled: enabled,
                    ),
                  ),
                ),
              ),
            ),
          );
          Color? painted(Finder text) => tester
              .widget<RichText>(find.descendant(of: text, matching: find.byType(RichText)))
              .text
              .style
              ?.color;
          return {
            'title': painted(find.text('Account')),
            'subtitle': painted(find.text('Details')),
            'trailing': painted(find.text('12')),
            'icon': painted(find.byIcon(Icons.account_balance)),
          };
        }

        final grey = brightness == Brightness.light
            ? CupertinoColors.inactiveGray.color
            : CupertinoColors.inactiveGray.darkColor;
        final enabled = await colors(enabled: true);
        final disabled = await colors(enabled: false);
        for (final slot in disabled.keys) {
          expect(disabled[slot]?.toARGB32(), grey.toARGB32(), reason: slot);
          expect(enabled[slot]?.toARGB32(), isNot(grey.toARGB32()), reason: slot);
        }
      });
    }
  }

  testWidgets('a working trailing button keeps its colour in a disabled Cupertino row', (
    tester,
  ) async {
    Future<Color?> iconColor({required bool enabled}) async {
      await pumpApp(
        tester,
        Builder(
          builder: (context) => buildTestListRow(
            context,
            'Account',
            null,
            () {},
            isApple: true,
            trailing: ZenIconButton(icon: Icons.edit, label: 'Edit', onPressed: () {}),
            enabled: enabled,
          ),
        ),
      );
      return tester
          .widget<RichText>(
            find.descendant(of: find.byIcon(Icons.edit), matching: find.byType(RichText)),
          )
          .text
          .style
          ?.color;
    }

    expect(await iconColor(enabled: false), await iconColor(enabled: true));
  });

  if (zenIsMobile) {
    for (final isApple in [true, false]) {
      testWidgets('item actions stay on a disabled row (isApple: $isApple)', (tester) async {
        await pumpApp(
          tester,
          Builder(
            builder: (context) => ZenListItemActions(
              showActionsLabel: 'Show',
              hideActionsLabel: 'Hide',
              actions: [ZenListItemAction(icon: Icons.delete, label: 'Delete', onPressed: () {})],
              child: buildTestListRow(
                context,
                'Account',
                'Details',
                () {},
                isApple: isApple,
                enabled: false,
              ),
            ),
          ),
        );
        final data = tester.getSemantics(find.text('Account')).getSemanticsData();
        expect(data.label, 'Account\nDetails');
        expect(data.flagsCollection.isButton, isTrue);
        expect(data.customSemanticsActionIds, hasLength(1));
      });
    }
  }

  testWidgets('a disabled Cupertino row keeps a colour the caller set', (tester) async {
    const own = Color(0xFF123456);
    await pumpApp(
      tester,
      Builder(
        builder: (context) => buildCupertinoListRow(
          context,
          const ZenListRow(
            titleContent: Text('Account', style: TextStyle(color: own)),
            enabled: false,
          ),
        ),
      ),
    );
    final text = tester.widget<RichText>(
      find.descendant(of: find.text('Account'), matching: find.byType(RichText)),
    );
    expect(text.text.style?.color, own);
  });

  testWidgets('Cupertino row reflows a trailing amount at 254 pixels', (tester) async {
    const title = 'A long localized account name';
    const subtitle = '30 October 2026 — a long localized note';
    const amount = '12 345 678,90 ₴';
    for (final scale in [1.0, 2.0]) {
      await pumpApp(
        tester,
        MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: Center(
            child: SizedBox(
              width: 254,
              child: Builder(
                builder: (context) => buildTestListRow(
                  context,
                  title,
                  subtitle,
                  () {},
                  isApple: true,
                  leading: const Icon(Icons.account_balance),
                  trailing: const Text(amount),
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text(amount), findsOneWidget);
      expect(tester.getSemantics(find.text(amount)).label, contains(amount));
    }
  });

  testWidgets('reflowed trailing control remains independently operable', (tester) async {
    var taps = 0;
    var actions = 0;
    await pumpApp(
      tester,
      Center(
        child: SizedBox(
          width: 254,
          child: Builder(
            builder: (context) => buildTestListRow(
              context,
              'Account',
              'Details',
              () => taps++,
              isApple: true,
              leading: const Icon(Icons.account_balance),
              trailing: IconButton(
                onPressed: () => actions++,
                icon: const Icon(Icons.edit),
                tooltip: 'Edit',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('Edit'));
    expect(actions, 1);
    expect(taps, 0);
    await tester.tap(find.text('Account'));
    expect(taps, 1);
    await press(tester, LogicalKeyboardKey.tab);
    await press(tester, LogicalKeyboardKey.tab);
    await press(tester, LogicalKeyboardKey.enter);
    expect(actions, 2);
    expect(taps, 1);
  });
  testWidgets('public row selects platform', (tester) async {
    await pumpApp(tester, const ZenListRow(title: 'Account'));
    expect(find.byType(zenIsApplePlatform ? CupertinoListTile : ListTile), findsOneWidget);
  });
}
