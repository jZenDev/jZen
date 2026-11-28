import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_store/src/widgets/zen_issue_choice_prompt.dart';
import 'package:zen_ui_store/zen_ui_store.dart';

import 'support/conflict_fixture.dart';

/// The question a choice action asks is its label, and the person meets it once.
void main() {
  const question = 'Move to account';

  Widget screen() => conflictApp(
    home: ZenIssueScreen(
      issue: ZenIssue(
        id: 'ask',
        title: 'Record has no account',
        description: 'Its account was deleted elsewhere.',
        actions: [
          ZenIssueAction.choose(
            label: question,
            choices: [('a', 'Savings'), ('b', 'Wallet')],
            run: (_) async => const ZenResult.ok(null),
          ),
        ],
      ),
      onDone: () {},
    ),
  );

  Future<void> openPrompt(WidgetTester tester) async {
    await tester.pumpWidget(screen());
    await tester.tap(find.text(question));
    await tester.pumpAndSettle();
  }

  testWidgets('the question is visible exactly once inside the prompt', (tester) async {
    await openPrompt(tester);

    expect(
      find.descendant(of: find.byType(ZenIssueChoicePrompt), matching: find.text(question)),
      findsOne,
    );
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
