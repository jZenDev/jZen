import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_store/src/widgets/zen_issue_choice_prompt.dart';
import 'package:zen_ui_store/zen_ui_store.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'support/conflict_fixture.dart';

/// The question a choice action asks is its label, and the person meets it once.
void main() {
  const question = 'Move to account';

  Widget screen({String label = question, int candidates = 2, void Function(String id)? onRun}) =>
      conflictApp(
        home: ZenIssueScreen(
          issue: ZenIssue(
            id: 'ask',
            title: 'Record has no account',
            description: 'Its account was deleted elsewhere.',
            actions: [
              ZenIssueAction.choose(
                label: label,
                choices: [for (var i = 1; i <= candidates; i++) ('$i', 'Account $i')],
                run: (id) async {
                  onRun?.call(id);
                  return const ZenResult.ok(null);
                },
              ),
            ],
          ),
          onDone: () {},
        ),
      );

  Future<void> openPrompt(
    WidgetTester tester, {
    String label = question,
    int candidates = 2,
    void Function(String id)? onRun,
  }) async {
    await tester.pumpWidget(screen(label: label, candidates: candidates, onRun: onRun));
    // On a narrow screen at a large text scale the action's button starts below the fold.
    await tester.scrollUntilVisible(find.text(label), 100);
    await tester.ensureVisible(find.text(label));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
    expect(find.byType(ZenIssueChoicePrompt), findsOne);
  }

  Finder inPrompt(Finder matching) =>
      find.descendant(of: find.byType(ZenIssueChoicePrompt), matching: matching);

  void phone(WidgetTester tester, Size size, {double textScale = 1}) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  /// The nodes, not merged into a parent, that say [text] — the whole tree, since the open
  /// prompt hides the screen underneath, button included.
  List<SemanticsNode> sayingOf(WidgetTester tester, String text) {
    final saying = <SemanticsNode>[];
    bool visit(SemanticsNode node) {
      final data = node.getSemanticsData();
      if (!node.isMergedIntoParent && '${data.label} ${data.value}'.contains(text)) {
        saying.add(node);
      }
      node.visitChildren(visit);
      return true;
    }

    visit(tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!);
    return saying;
  }

  /// How many scrollables a screen reader meets in the whole tree.
  int scrollablesHeard(WidgetTester tester) {
    var count = 0;
    bool visit(SemanticsNode node) {
      if (!node.isMergedIntoParent &&
          node.getSemanticsData().flagsCollection.hasImplicitScrolling) {
        count++;
      }
      node.visitChildren(visit);
      return true;
    }

    visit(tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!);
    return count;
  }

  testWidgets('the question is visible exactly once inside the prompt', (tester) async {
    await openPrompt(tester);

    expect(inPrompt(find.text(question)), findsOne);
  });

  testWidgets('the question is set as the prompt\'s title, in line with its buttons', (
    tester,
  ) async {
    await openPrompt(tester);

    final title = inPrompt(find.text(question));
    final theme = Theme.of(tester.element(title));
    expect(tester.widget<Text>(title).style, theme.textTheme.titleMedium);
    expect(
      tester.getTopLeft(title).dx,
      tester.getTopLeft(inPrompt(find.byType(ZenButton)).first).dx,
    );
  });

  testWidgets('the question stays in sight while a long list of candidates scrolls', (
    tester,
  ) async {
    phone(tester, const Size(390, 760));
    await openPrompt(tester, candidates: 60);
    final title = inPrompt(find.text(question));
    final before = tester.getRect(title);
    final first = tester.getRect(find.text('Account 1'));

    await tester.drag(find.text('Account 3'), const Offset(0, -900));
    await tester.pumpAndSettle();

    expect(tester.getRect(find.text('Account 1')).top, lessThan(first.top - 500), reason: 'moved');
    expect(tester.getRect(title), before);
    expect(title.hitTestable(), findsOne);
  });

  testWidgets('a long question at 200% on a narrow screen scrolls and leaves room to answer', (
    tester,
  ) async {
    const long = 'Move every record of this deleted account to another one';
    phone(tester, const Size(320, 640), textScale: 2);
    await openPrompt(tester, label: long);

    expect(tester.takeException(), isNull);
    expect(find.text('Account 1').hitTestable(), findsOne);
    for (final button in ['Continue', 'Cancel']) {
      expect(inPrompt(find.text(button)).hitTestable(), findsOne, reason: button);
    }

    // The rest of the question is reached by scrolling it, not lost.
    final title = inPrompt(find.text(long));
    final position = Scrollable.of(tester.element(title)).position;
    expect(position.maxScrollExtent, greaterThan(0));
    // Dragged by its viewport: the clipped text's own centre lies below it.
    await tester.drag(
      find.ancestor(of: title, matching: find.byType(Scrollable)).first,
      const Offset(0, -600),
    );
    await tester.pumpAndSettle();
    expect(position.pixels, position.maxScrollExtent);
  });

  testWidgets('a long question that scrolls by itself is not a scrollable of its own to a '
      'screen reader', (tester) async {
    final handle = tester.ensureSemantics();
    phone(tester, const Size(320, 640), textScale: 2);
    await openPrompt(tester, label: 'Move every record of this deleted account to another one');

    // Only the candidates' scroll view is announced; the question's is excluded with its text.
    expect(scrollablesHeard(tester), 1);
    handle.dispose();
  });

  testWidgets('on a short screen the prompt is one scrollable to a screen reader', (tester) async {
    final handle = tester.ensureSemantics();
    phone(tester, const Size(568, 320), textScale: 2);
    await openPrompt(tester);

    expect(scrollablesHeard(tester), 1);
    handle.dispose();
  });

  testWidgets('on a short screen the prompt keeps clear of a notch at its sides', (tester) async {
    phone(tester, const Size(844, 390));
    tester.view.padding = const FakeViewPadding(left: 47, right: 47, bottom: 21);
    addTearDown(tester.view.resetPadding);
    await openPrompt(tester);

    expect(tester.getTopLeft(inPrompt(find.text(question))).dx, greaterThanOrEqualTo(47 + 16));
    expect(tester.getTopRight(inPrompt(find.text('Continue'))).dx, lessThanOrEqualTo(844 - 47));
    expect(tester.getBottomLeft(inPrompt(find.text('Continue'))).dy, lessThanOrEqualTo(390 - 21));
  });

  testWidgets('a screen reader hears the question once, as the radio group name', (tester) async {
    final handle = tester.ensureSemantics();
    await openPrompt(tester);

    final saying = sayingOf(tester, question);

    expect(saying, hasLength(1));
    expect(saying.single.label, question);
    expect(saying.single.role, SemanticsRole.radioGroup);

    await expectLater(tester, meetsGuideline(textContrastGuideline));
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    handle.dispose();
  });

  // A short landscape phone leaves little height, and a large text scale takes most of it: the
  // action must still be completable. The presentation follows ZEN_PLATFORM at compile time, so
  // each platform is this same matrix run under its own `--dart-define`.
  group('on a short landscape screen at a large text scale', () {
    const short = 'Move to account';
    const long = 'Move every record of this deleted account to another one';
    final sizes = [const Size(844, 390), const Size(667, 375), const Size(568, 320)];

    for (final size in sizes) {
      for (final scale in [2.0, 3.0]) {
        for (final label in [short, long]) {
          final cell =
              '${size.width.toInt()}x${size.height.toInt()}, text ${scale.toInt()}x, '
              '${label == short ? 'short' : 'long'} question';

          testWidgets('$cell: read, choose, continue', (tester) async {
            final handle = tester.ensureSemantics();
            phone(tester, size, textScale: scale);
            String? run;
            await openPrompt(tester, label: label, candidates: 3, onRun: (id) => run = id);

            // The whole question can be read: its start sits in the prompt's viewport, and
            // scrolling brings its end in as well.
            final title = inPrompt(find.text(label));
            final viewport = find.ancestor(of: title, matching: find.byType(Scrollable)).first;
            final position = Scrollable.of(tester.element(title)).position;
            position.jumpTo(0);
            await tester.pump();
            expect(
              tester.getRect(title).top,
              greaterThanOrEqualTo(tester.getRect(viewport).top),
              reason: 'start of the question',
            );
            final hidden = tester.getRect(title).bottom - tester.getRect(viewport).bottom;
            if (hidden > 0) {
              position.jumpTo(hidden.clamp(0, position.maxScrollExtent));
              await tester.pump();
            }
            expect(
              tester.getRect(title).bottom,
              lessThanOrEqualTo(tester.getRect(viewport).bottom),
              reason: 'end of the question',
            );
            position.jumpTo(0);
            await tester.pump();

            // Announced once, as the radio group's name.
            expect(sayingOf(tester, label), hasLength(1));

            // The last candidate can be brought into view, tapped and confirmed.
            for (final candidate in ['Account 1', 'Account 3']) {
              await tester.ensureVisible(inPrompt(find.text(candidate)));
              await tester.pumpAndSettle();
              expect(inPrompt(find.text(candidate)).hitTestable(), findsOne, reason: candidate);
            }
            await tester.tap(inPrompt(find.text('Account 3')));
            await tester.pumpAndSettle();

            // Cancel is reachable as well, before Continue is used.
            await tester.ensureVisible(inPrompt(find.text('Cancel')));
            await tester.pumpAndSettle();
            expect(inPrompt(find.text('Cancel')).hitTestable(), findsOne);

            await tester.ensureVisible(inPrompt(find.text('Continue')));
            await tester.pumpAndSettle();
            await tester.tap(inPrompt(find.text('Continue')));
            await tester.pumpAndSettle();

            expect(tester.takeException(), isNull);
            expect(run, '3');
            handle.dispose();
          });
        }

        testWidgets(
          '${size.width.toInt()}x${size.height.toInt()}, text ${scale.toInt()}x: Cancel closes '
          'it without an answer',
          (tester) async {
            phone(tester, size, textScale: scale);
            await openPrompt(tester);

            await tester.ensureVisible(inPrompt(find.text('Cancel')));
            await tester.pumpAndSettle();
            await tester.tap(inPrompt(find.text('Cancel')));
            await tester.pumpAndSettle();

            expect(tester.takeException(), isNull);
            expect(find.byType(ZenIssueChoicePrompt), findsNothing);
          },
        );
      }
    }
  });
}
