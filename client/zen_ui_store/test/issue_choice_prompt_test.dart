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

  Widget screen({String label = question, int candidates = 2}) => conflictApp(
    home: ZenIssueScreen(
      issue: ZenIssue(
        id: 'ask',
        title: 'Record has no account',
        description: 'Its account was deleted elsewhere.',
        actions: [
          ZenIssueAction.choose(
            label: label,
            choices: [for (var i = 1; i <= candidates; i++) ('$i', 'Account $i')],
            run: (_) async => const ZenResult.ok(null),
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
  }) async {
    await tester.pumpWidget(screen(label: label, candidates: candidates));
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

  testWidgets('a screen reader hears the question once, as the radio group name', (tester) async {
    final handle = tester.ensureSemantics();
    await openPrompt(tester);

    // The whole tree: the open prompt hides the screen underneath, button included.
    final saying = <SemanticsNode>[];
    bool visit(SemanticsNode node) {
      final data = node.getSemanticsData();
      if (!node.isMergedIntoParent && '${data.label} ${data.value}'.contains(question)) {
        saying.add(node);
      }
      node.visitChildren(visit);
      return true;
    }

    visit(tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!);

    expect(saying, hasLength(1));
    expect(saying.single.label, question);
    expect(saying.single.role, SemanticsRole.radioGroup);

    await expectLater(tester, meetsGuideline(textContrastGuideline));
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    handle.dispose();
  });
}
