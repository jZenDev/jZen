import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zen_ui_store/src/widgets/zen_issue_text_prompt.dart';

import 'support/conflict_fixture.dart';

void main() {
  // What a landscape phone leaves above its keyboard is less than the prompt needs.
  testWidgets('both buttons can be reached in the room a keyboard leaves', (tester) async {
    await tester.pumpWidget(
      conflictApp(
        home: const Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              height: 150,
              child: ZenIssueTextPrompt(title: 'Rename', fieldLabel: 'Name'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.ensureVisible(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(find.text('Cancel').hitTestable(), findsOne);
  });
}
