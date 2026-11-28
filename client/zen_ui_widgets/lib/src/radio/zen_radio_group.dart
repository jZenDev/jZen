import 'package:material_ui/material_ui.dart';
import 'package:zen_core/zen_core.dart';

import '../focus_ring.dart';
import 'zen_cupertino_radio_row.dart';

/// One choice in a [ZenRadioGroup].
class ZenRadioOption<T extends Object> {
  /// Creates a choice identified by [value] and shown as [label].
  const ZenRadioOption({
    required this.value,
    required this.label,
    this.subtitle,
    this.enabled = true,
  });

  /// What the app receives when this option is chosen. Unique within its group.
  final T value;

  /// The option's text, and its accessible name.
  final String label;

  /// Optional second line explaining the option; read after the label.
  final String? subtitle;

  /// Whether the option can be chosen. A disabled option stays visible, is announced as
  /// disabled, and is skipped by the keyboard.
  final bool enabled;
}

/// A labelled group of radio options for **one choice from a longer list** — more than the two
/// to four a `ZenSegmentedControl` fits, and without the pop-up of a `ZenSelect`. Cupertino
/// radios on Apple platforms, Material elsewhere.
///
/// The app owns [value]. A null [value] is an explicit "nothing chosen yet": no option is
/// selected and [onChanged] is not called until the user picks one. A radio group never reports
/// null — once a choice is made it can be changed but not cleared; offer a "None" option when
/// that is a real answer. A [value] that matches no enabled option is shown as is and cannot be
/// reached by the keyboard. A null [onChanged] disables the whole group.
///
/// [label] is drawn above the options unless [showLabel] is false, so a caller adds no heading
/// of its own that repeats it. The group is announced as a radio group named [label] either way;
/// each option as one control —
/// "Monthly, radio button, selected, 2 of 3". Tab enters the group on the selected option (the
/// first when nothing is selected) and leaves it; the arrow keys move the choice, skipping
/// disabled options and wrapping at the ends; a [FocusRing] marks the focused option.
///
/// A list that comes from data may hold a single option. It is shown and announced like any
/// other, and a null [value] leaves it unchosen until a tap or Space chooses it; the arrow keys
/// have nowhere to move. A fixed yes/no is a `ZenCheckboxRow`, not a one-option group.
class ZenRadioGroup<T extends Object> extends StatelessWidget {
  /// Creates a group named [label] offering [options].
  const ZenRadioGroup({
    required this.label,
    required this.options,
    required this.value,
    required this.onChanged,
    this.showLabel = true,
    super.key,
  });

  /// What the group chooses; also its accessible name.
  final String label;

  /// Whether [label] is drawn above the options. It names the group either way.
  ///
  /// Pass false only when the screen already draws the same words next to the group, where the
  /// group cannot put them — a prompt's title that stays while the options scroll. Wrap that
  /// text in [ExcludeSemantics], or a screen reader meets the words twice.
  final bool showLabel;

  /// The choices, in display order. At least one, with distinct values.
  final List<ZenRadioOption<T>> options;

  /// The value of the chosen option, or null when none is chosen.
  final T? value;

  /// Called with the value of the option the user chose; null disables the group.
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) {
    assert(options.isNotEmpty, 'a radio group offers at least one option');
    assert(
      options.map((ZenRadioOption<T> option) => option.value).toSet().length == options.length,
      'radio option values must be unique',
    );
    return zenIsApplePlatform
        ? buildCupertinoRadioGroup<T>(
            context,
            label,
            options,
            value,
            onChanged,
            showLabel: showLabel,
          )
        : buildMaterialRadioGroup<T>(
            context,
            label,
            options,
            value,
            onChanged,
            showLabel: showLabel,
          );
  }
}

/// The Material group. Exposed to the package's tests, which cannot reach the branch the host
/// platform did not compile.
Widget buildMaterialRadioGroup<T extends Object>(
  BuildContext context,
  String label,
  List<ZenRadioOption<T>> options,
  T? value,
  ValueChanged<T>? onChanged, {
  bool showLabel = true,
}) {
  return _group<T>(context, label, showLabel, value, onChanged, <Widget>[
    for (final ZenRadioOption<T> option in options)
      FocusRing.wrapping(
        child: RadioListTile<T>(
          value: option.value,
          enabled: onChanged != null && option.enabled,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(option.label),
          subtitle: option.subtitle == null ? null : Text(option.subtitle!),
        ),
      ),
  ]);
}

/// The Cupertino group; see [buildMaterialRadioGroup].
Widget buildCupertinoRadioGroup<T extends Object>(
  BuildContext context,
  String label,
  List<ZenRadioOption<T>> options,
  T? value,
  ValueChanged<T>? onChanged, {
  bool showLabel = true,
}) {
  return _group<T>(context, label, showLabel, value, onChanged, <Widget>[
    for (final ZenRadioOption<T> option in options)
      FocusRing.wrapping(
        child: ZenCupertinoRadioRow<T>(option: option, groupEnabled: onChanged != null),
      ),
  ]);
}

/// The group's shell: the [label], drawn when [showLabel], the options, and the [RadioGroup] that
/// owns the value and the keyboard (Tab into the selected option, arrows to move, Space to choose).
Widget _group<T extends Object>(
  BuildContext context,
  String label,
  bool showLabel,
  T? value,
  ValueChanged<T>? onChanged,
  List<Widget> rows,
) {
  final ThemeData theme = Theme.of(context);
  return RadioGroup<T>(
    groupValue: value,
    onChanged: (T? chosen) {
      if (chosen != null) onChanged?.call(chosen);
    },
    // [RadioGroup] makes the node with the radio group role. This annotation opens no node of
    // its own, so the name lands on that one and the role is never announced unnamed.
    child: Semantics(
      label: label,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          // The group's node already carries the name; the visible text is not a second one.
          if (showLabel)
            ExcludeSemantics(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: Text(label, style: theme.textTheme.titleSmall),
              ),
            ),
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows),
        ],
      ),
    ),
  );
}
