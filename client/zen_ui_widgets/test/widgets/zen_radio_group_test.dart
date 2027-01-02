import 'dart:ui' show CheckedState, SemanticsRole;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/src/radio/zen_radio_group.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart' show FocusRing;

import '../support/a11y.dart';

enum Plan { monthly, quarterly, yearly, lifetime }

const List<ZenRadioOption<Plan>> options = <ZenRadioOption<Plan>>[
  ZenRadioOption<Plan>(value: Plan.monthly, label: 'Monthly'),
  ZenRadioOption<Plan>(value: Plan.quarterly, label: 'Quarterly', enabled: false),
  ZenRadioOption<Plan>(value: Plan.yearly, label: 'Yearly', subtitle: 'Two months free'),
  ZenRadioOption<Plan>(value: Plan.lifetime, label: 'Lifetime'),
];

typedef Build =
    Widget Function(
      BuildContext context,
      String label,
      List<ZenRadioOption<Plan>> options,
      Plan? value,
      ValueChanged<Plan>? onChanged, {
      bool showLabel,
    });

const List<ZenRadioOption<Plan>> single = <ZenRadioOption<Plan>>[
  ZenRadioOption<Plan>(value: Plan.monthly, label: 'Monthly'),
];

final Map<String, Build> builds = <String, Build>{
  'material': buildMaterialRadioGroup<Plan>,
  'cupertino': buildCupertinoRadioGroup<Plan>,
};

Widget radioGroup(
  Build build, {
  Plan? value,
  ValueChanged<Plan>? onChanged,
  List<ZenRadioOption<Plan>> choices = options,
  bool showLabel = true,
}) => Builder(
  builder: (BuildContext context) =>
      build(context, 'Billing', choices, value, onChanged, showLabel: showLabel),
);

/// Every semantics node whose label says [text].
List<SemanticsNode> nodesSaying(WidgetTester tester, String text) {
  final List<SemanticsNode> found = <SemanticsNode>[];
  bool visit(SemanticsNode node) {
    if (node.label.contains(text)) found.add(node);
    node.visitChildren(visit);
    return true;
  }

  visit(rootSemantics(tester));
  return found;
}

/// The radio nodes the user can land on: every merged node that offers a tap and is a member of
/// a mutually exclusive group.
List<SemanticsData> radios(WidgetTester tester) => nodesWith(
  tester,
  SemanticsAction.tap,
).where((SemanticsData d) => d.flagsCollection.isInMutuallyExclusiveGroup).toList();

void main() {
  testWidgets('the public widget follows the compile-time platform', (tester) async {
    await pumpApp(
      tester,
      ZenRadioGroup<Plan>(label: 'Billing', options: options, value: null, onChanged: (_) {}),
    );
    expect(find.byType(RadioListTile<Plan>), zenIsApplePlatform ? findsNothing : findsNWidgets(4));
    expect(find.text('Billing'), findsOneWidget);
  });

  testWidgets('the public widget can leave its label undrawn', (tester) async {
    await pumpApp(
      tester,
      ZenRadioGroup<Plan>(
        label: 'Billing',
        showLabel: false,
        options: options,
        value: null,
        onChanged: (_) {},
      ),
    );
    expect(find.text('Billing'), findsNothing);
    expect(find.text('Monthly'), findsOneWidget);
  });

  for (final MapEntry<String, List<ZenRadioOption<Plan>>> rejected
      in <String, List<ZenRadioOption<Plan>>>{
        'no options': const <ZenRadioOption<Plan>>[],
        'duplicate values': const <ZenRadioOption<Plan>>[
          ZenRadioOption<Plan>(value: Plan.monthly, label: 'A'),
          ZenRadioOption<Plan>(value: Plan.monthly, label: 'B'),
        ],
      }.entries) {
    testWidgets('rejects a group with ${rejected.key}', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ZenRadioGroup<Plan>(
            label: 'Billing',
            options: rejected.value,
            value: null,
            onChanged: (_) {},
          ),
        ),
      );
      expect(tester.takeException(), isAssertionError);
    });
  }

  testWidgets('accepts a single option, as a list that comes from data may hold', (tester) async {
    await pumpApp(
      tester,
      ZenRadioGroup<Plan>(
        label: 'Billing',
        options: const <ZenRadioOption<Plan>>[
          ZenRadioOption<Plan>(value: Plan.monthly, label: 'Monthly'),
        ],
        value: null,
        onChanged: (_) {},
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('Monthly'), findsOneWidget);
  });

  for (final MapEntry<String, Build> entry in builds.entries) {
    group(entry.key, () {
      testWidgets('each option is one named radio; only the chosen one is selected', (
        tester,
      ) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        await pumpApp(tester, radioGroup(entry.value, value: Plan.yearly, onChanged: (_) {}));

        final List<SemanticsData> nodes = radios(tester);
        expect(nodes, hasLength(3), reason: 'the disabled option has no tap action');
        for (final SemanticsData data in nodes) {
          expect(data.flagsCollection.isInMutuallyExclusiveGroup, isTrue);
          final bool yearly = data.label.contains('Yearly');
          expect(
            data.flagsCollection.isChecked,
            yearly ? CheckedState.isTrue : CheckedState.isFalse,
            reason: data.label,
          );
          expect(isEnabled(data), isTrue);
        }
        expect(nodes.map((d) => occurrences(d.label, 'Yearly')).reduce((a, b) => a + b), 1);
        handle.dispose();
      });

      testWidgets('the group is named once and a disabled option reads as disabled', (
        tester,
      ) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        await pumpApp(tester, radioGroup(entry.value, value: Plan.monthly, onChanged: (_) {}));

        final SemanticsNode quarterly = tester.getSemantics(find.text('Quarterly').first);
        expect(isEnabled(quarterly.getSemanticsData()), isFalse);
        expect(quarterly.getSemanticsData().hasAction(SemanticsAction.tap), isFalse);

        final Iterable<String> labels = <String>[
          for (final SemanticsData d in nodesWith(tester, SemanticsAction.tap)) d.label,
        ];
        expect(labels.where((String l) => l.contains('Billing')), isEmpty);
        // Named exactly once across the whole tree, on the node that is the radio group.
        final List<SemanticsNode> named = nodesSaying(tester, 'Billing');
        expect(named, hasLength(1));
        expect(named.single.label, 'Billing');
        expect(named.single.role, SemanticsRole.radioGroup);
        handle.dispose();
      });

      testWidgets('a null value selects nothing and reports nothing', (tester) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        final List<Plan> seen = <Plan>[];
        await pumpApp(tester, radioGroup(entry.value, onChanged: seen.add));
        for (final SemanticsData data in radios(tester)) {
          expect(data.flagsCollection.isChecked, CheckedState.isFalse, reason: data.label);
        }
        expect(seen, isEmpty);
        handle.dispose();
      });

      testWidgets('tapping an option or its label chooses it once', (tester) async {
        final List<Plan> seen = <Plan>[];
        await pumpApp(tester, radioGroup(entry.value, value: Plan.monthly, onChanged: seen.add));
        await tester.tap(find.text('Yearly'));
        expect(seen, <Plan>[Plan.yearly]);
        await tester.tap(find.text('Lifetime'));
        expect(seen, <Plan>[Plan.yearly, Plan.lifetime]);
      });

      testWidgets('a disabled option cannot be chosen', (tester) async {
        final List<Plan> seen = <Plan>[];
        await pumpApp(tester, radioGroup(entry.value, value: Plan.monthly, onChanged: seen.add));
        await tester.tap(find.text('Quarterly'));
        expect(seen, isEmpty);
      });

      testWidgets('a disabled group offers no tap action and cannot be chosen', (tester) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        await pumpApp(tester, radioGroup(entry.value, value: Plan.monthly));
        expect(radios(tester), isEmpty);
        await tester.tap(find.text('Yearly'));
        await press(tester, LogicalKeyboardKey.tab);
        expect(isRinged(tester, find.byType(FocusRing).first), isFalse);
        handle.dispose();
      });

      testWidgets('Tab enters on the selected option, arrows move the choice and skip disabled', (
        tester,
      ) async {
        Plan? chosen = Plan.yearly;
        await pumpApp(
          tester,
          StatefulBuilder(
            builder: (BuildContext context, StateSetter set) => Column(
              children: <Widget>[
                radioGroup(
                  entry.value,
                  value: chosen,
                  onChanged: (Plan p) => set(() => chosen = p),
                ),
                const TextField(key: Key('after')),
              ],
            ),
          ),
        );
        Finder ring(String label) =>
            find.ancestor(of: find.text(label), matching: find.byType(FocusRing));

        await press(tester, LogicalKeyboardKey.tab);
        expect(isRinged(tester, ring('Yearly').first), isTrue, reason: 'lands on the selection');

        await press(tester, LogicalKeyboardKey.arrowDown);
        expect(chosen, Plan.lifetime);
        expect(isRinged(tester, ring('Lifetime').first), isTrue);

        await press(tester, LogicalKeyboardKey.arrowDown);
        expect(chosen, Plan.monthly, reason: 'wraps around');
        await press(tester, LogicalKeyboardKey.arrowDown);
        expect(chosen, Plan.yearly, reason: 'the disabled Quarterly is skipped');
        await press(tester, LogicalKeyboardKey.arrowUp);
        expect(chosen, Plan.monthly);

        // One tab stop for the whole group.
        await press(tester, LogicalKeyboardKey.tab);
        expect(
          FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<TextField>(),
          isNotNull,
        );
      }, semanticsEnabled: false);

      testWidgets('with nothing selected Tab lands on the first enabled option', (tester) async {
        await pumpApp(tester, radioGroup(entry.value, onChanged: (_) {}));
        await press(tester, LogicalKeyboardKey.tab);
        final Finder first = find.ancestor(
          of: find.text('Monthly'),
          matching: find.byType(FocusRing),
        );
        expect(isRinged(tester, first.first), isTrue);
      }, semanticsEnabled: false);

      testWidgets('a single option is one named radio that starts unchosen', (tester) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        Plan? chosen;
        final List<Plan> seen = <Plan>[];
        await pumpApp(
          tester,
          StatefulBuilder(
            builder: (BuildContext context, StateSetter set) => radioGroup(
              entry.value,
              value: chosen,
              onChanged: (Plan p) {
                seen.add(p);
                set(() => chosen = p);
              },
              choices: single,
            ),
          ),
        );

        SemanticsData only() => radios(tester).single;
        expect(only().label, contains('Monthly'));
        expect(only().flagsCollection.isChecked, CheckedState.isFalse);
        expect(isEnabled(only()), isTrue);
        expect(seen, isEmpty);

        await tester.tap(find.text('Monthly'));
        await tester.pumpAndSettle();
        expect(seen, <Plan>[Plan.monthly]);
        expect(only().flagsCollection.isChecked, CheckedState.isTrue);
        handle.dispose();
      });

      testWidgets('a single option: Tab lands on it, arrows stay, Space chooses', (tester) async {
        Plan? chosen;
        final List<Plan> seen = <Plan>[];
        await pumpApp(
          tester,
          StatefulBuilder(
            builder: (BuildContext context, StateSetter set) => Column(
              children: <Widget>[
                radioGroup(
                  entry.value,
                  value: chosen,
                  onChanged: (Plan p) {
                    seen.add(p);
                    set(() => chosen = p);
                  },
                  choices: single,
                ),
                const TextField(key: Key('after')),
              ],
            ),
          ),
        );
        final Finder ring = find.ancestor(
          of: find.text('Monthly'),
          matching: find.byType(FocusRing),
        );

        await press(tester, LogicalKeyboardKey.tab);
        expect(isRinged(tester, ring.first), isTrue);
        for (final LogicalKeyboardKey arrow in <LogicalKeyboardKey>[
          LogicalKeyboardKey.arrowDown,
          LogicalKeyboardKey.arrowUp,
          LogicalKeyboardKey.arrowLeft,
          LogicalKeyboardKey.arrowRight,
        ]) {
          await press(tester, arrow);
        }
        expect(seen, isEmpty, reason: 'there is nothing to move to');
        expect(isRinged(tester, ring.first), isTrue);

        await press(tester, LogicalKeyboardKey.space);
        expect(seen, <Plan>[Plan.monthly]);

        await press(tester, LogicalKeyboardKey.tab);
        expect(
          FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<TextField>(),
          isNotNull,
        );
        expect(tester.takeException(), isNull);
      }, semanticsEnabled: false);

      testWidgets('long labels fit at 200% on a narrow screen', (tester) async {
        await pumpApp(
          tester,
          radioGroup(
            entry.value,
            value: Plan.monthly,
            onChanged: (_) {},
            choices: const <ZenRadioOption<Plan>>[
              ZenRadioOption<Plan>(
                value: Plan.monthly,
                label: 'A very long localized option label that has to wrap across lines',
                subtitle: 'And an equally long explanation that also has to wrap on a small screen',
              ),
              ZenRadioOption<Plan>(value: Plan.yearly, label: 'Short'),
            ],
          ),
          size: const Size(260, 900),
          textScale: 2,
        );
        expect(tester.takeException(), isNull);
      });

      testWidgets('each option is at least 48 logical pixels tall', (tester) async {
        await pumpApp(tester, radioGroup(entry.value, value: Plan.monthly, onChanged: (_) {}));
        for (final Element e in find.byType(FocusRing).evaluate()) {
          expect(e.size!.height, greaterThanOrEqualTo(48));
        }
      });

      testWidgets('a hidden label is not drawn and still names the radio group, once', (
        tester,
      ) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        await pumpApp(
          tester,
          radioGroup(entry.value, value: Plan.yearly, onChanged: (_) {}, showLabel: false),
        );

        expect(find.text('Billing'), findsNothing);
        final List<SemanticsNode> named = nodesSaying(tester, 'Billing');
        expect(named, hasLength(1));
        expect(named.single.label, 'Billing');
        expect(named.single.role, SemanticsRole.radioGroup);
        expect(radios(tester), hasLength(3));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        handle.dispose();
      });

      testWidgets('with a hidden label Tab, arrows and the focus ring work as before', (
        tester,
      ) async {
        Plan? chosen = Plan.yearly;
        await pumpApp(
          tester,
          StatefulBuilder(
            builder: (BuildContext context, StateSetter set) => radioGroup(
              entry.value,
              value: chosen,
              onChanged: (Plan p) => set(() => chosen = p),
              showLabel: false,
            ),
          ),
        );
        Finder ring(String label) =>
            find.ancestor(of: find.text(label), matching: find.byType(FocusRing));

        await press(tester, LogicalKeyboardKey.tab);
        expect(isRinged(tester, ring('Yearly').first), isTrue);
        await press(tester, LogicalKeyboardKey.arrowDown);
        expect(chosen, Plan.lifetime);
        expect(isRinged(tester, ring('Lifetime').first), isTrue);
      }, semanticsEnabled: false);

      if (entry.key == 'cupertino') {
        testWidgets('does not paint a Material splash or highlight', (tester) async {
          await pumpApp(tester, radioGroup(entry.value, value: Plan.monthly, onChanged: (_) {}));
          for (final InkWell ink in tester.widgetList<InkWell>(find.byType(InkWell))) {
            expect(ink.splashFactory, NoSplash.splashFactory);
            expect(ink.highlightColor, Colors.transparent);
          }
        });
      }

      for (final MapEntry<String, ThemeData> theme in auditThemes.entries) {
        testWidgets('only a disabled option greys its text (${theme.key})', (tester) async {
          const List<ZenRadioOption<Plan>> choices = <ZenRadioOption<Plan>>[
            ZenRadioOption<Plan>(value: Plan.monthly, label: 'Monthly', subtitle: 'Cancel anytime'),
            ZenRadioOption<Plan>(
              value: Plan.yearly,
              label: 'Yearly',
              subtitle: 'Two months free',
              enabled: false,
            ),
          ];
          final ColorScheme colors = theme.value.colorScheme;
          final Color grey = theme.value.disabledColor;

          await pumpApp(
            tester,
            radioGroup(entry.value, choices: choices, onChanged: (_) {}),
            theme: theme.value,
          );
          expect(paintedColor(tester, 'Monthly'), colors.onSurface);
          expect(paintedColor(tester, 'Cancel anytime'), colors.onSurfaceVariant);
          expect(paintedColor(tester, 'Yearly'), grey);
          expect(paintedColor(tester, 'Two months free'), grey);

          // A null onChanged disables every option, whatever each one says.
          await pumpApp(tester, radioGroup(entry.value, choices: choices), theme: theme.value);
          expect(paintedColor(tester, 'Monthly'), grey);
          expect(paintedColor(tester, 'Cancel anytime'), grey);
        });

        testWidgets('meets AA text contrast (${theme.key})', (tester) async {
          final SemanticsHandle handle = tester.ensureSemantics();
          await pumpApp(
            tester,
            radioGroup(entry.value, value: Plan.yearly, onChanged: (_) {}),
            theme: theme.value,
          );
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          handle.dispose();
        });
      }
    });
  }
}
