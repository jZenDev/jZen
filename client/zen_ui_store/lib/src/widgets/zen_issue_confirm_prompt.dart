import 'package:material_ui/material_ui.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import '../l10n/generated/store_localizations.dart';
import '../state/zen_issue_source.dart';

/// Asks whether to go ahead with an issue action; pops true to go ahead, or nothing on cancel.
class ZenIssueConfirmPrompt extends StatelessWidget {
  /// The application's question.
  final ZenIssueConfirmation confirmation;

  const ZenIssueConfirmPrompt({super.key, required this.confirmation});

  @override
  Widget build(BuildContext context) {
    final messages = StoreLocalizations.of(context);
    final theme = Theme.of(context);
    // One scroll view for all of it: a long message at a large text scale on a landscape phone
    // must not push either button out of reach.
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(confirmation.title, style: theme.textTheme.titleMedium),
          ),
          const SizedBox(height: 8),
          Text(confirmation.message, style: theme.textTheme.bodyLarge),
          const SizedBox(height: 16),
          ZenButton(
            label: confirmation.confirmLabel,
            onPressed: () => Navigator.of(context).pop(true),
          ),
          const SizedBox(height: 8),
          ZenButton(
            label: messages.cancelButton,
            variant: ZenButtonVariant.text,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }
}
