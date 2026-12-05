import 'package:material_ui/material_ui.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import '../l10n/generated/store_localizations.dart';

/// Asks which of an issue action's candidates to use; pops the chosen id, or nothing on cancel.
class ZenIssueChoicePrompt extends StatefulWidget {
  /// The action's label, shown as the question; it also names the candidates' radio group.
  final String title;

  /// The candidates as (id, label).
  final List<(String, String)> choices;

  const ZenIssueChoicePrompt({super.key, required this.title, required this.choices});

  @override
  State<ZenIssueChoicePrompt> createState() => _ZenIssueChoicePromptState();
}

class _ZenIssueChoicePromptState extends State<ZenIssueChoicePrompt> {
  String? _chosen;

  @override
  Widget build(BuildContext context) {
    // The room the presentation gives the prompt, not the screen's height: a dialog is inset
    // from the window and a sheet from the safe area, so only the constraint is what is left.
    return LayoutBuilder(
      builder: (context, constraints) {
        // Every presentation bounds the height; a prompt with a scroll view and a `Flexible`
        // could not be laid out without one.
        assert(constraints.hasBoundedHeight, 'the choice prompt needs a bounded height');
        final room = constraints.maxHeight;
        return room < _compactBelow ? _compact(context) : _tall(context, room);
      },
    );
  }

  /// Below this height, in logical pixels, the question, the candidates and the buttons share
  /// one scroll view. A landscape phone leaves under 340 and a large text scale makes the two
  /// buttons alone more than half of that; pinning them (and the question) would leave the
  /// candidates a sliver or nothing, so the action could not be completed. Taller prompts keep
  /// the question and buttons in sight while only the candidates scroll.
  static const double _compactBelow = 480;

  /// The question as the visible heading. The radio group carries the same words as its name,
  /// so callers keep this out of the semantics tree — the scroll view around it too, which
  /// would otherwise reach a screen reader as an empty, unnamed scrollable.
  Widget _question(BuildContext context) =>
      Text(widget.title, style: Theme.of(context).textTheme.titleMedium);

  Widget _candidates() => ZenRadioGroup<String>(
    label: widget.title,
    showLabel: false,
    options: [for (final (id, label) in widget.choices) ZenRadioOption(value: id, label: label)],
    value: _chosen,
    onChanged: (id) => setState(() => _chosen = id),
  );

  List<Widget> _buttons(BuildContext context) {
    final messages = StoreLocalizations.of(context);
    return [
      ZenButton(
        label: messages.issueContinue,
        onPressed: _chosen == null ? null : () => Navigator.of(context).pop(_chosen),
      ),
      const SizedBox(height: 8),
      ZenButton(
        label: messages.cancelButton,
        variant: ZenButtonVariant.text,
        onPressed: () => Navigator.of(context).pop(),
      ),
    ];
  }

  /// Everything scrolls together, so the whole question can be read and every candidate and
  /// both buttons can be brought into view however little height there is.
  ///
  /// On a landscape iPhone the sheet spans the full width, so the notch and the home indicator
  /// are cleared here, with the sides and bottom of the safe area added to the margin.
  Widget _compact(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.all(16) + MediaQuery.paddingOf(context).copyWith(top: 0),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ExcludeSemantics(child: _question(context)),
        const SizedBox(height: 12),
        _candidates(),
        const SizedBox(height: 16),
        ..._buttons(context),
      ],
    ),
  );

  Widget _tall(BuildContext context, double room) => Padding(
    padding: const EdgeInsets.all(16),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Outside the candidates' scroll view, so the question stays while they scroll. A long
        // question at a large text scale would push the buttons off the prompt, so past a
        // quarter of its height the question scrolls by itself.
        ExcludeSemantics(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: room / 4),
            child: SingleChildScrollView(primary: false, child: _question(context)),
          ),
        ),
        const SizedBox(height: 12),
        Flexible(child: SingleChildScrollView(child: _candidates())),
        const SizedBox(height: 16),
        ..._buttons(context),
      ],
    ),
  );
}
