import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../apple_row.dart';
import 'zen_radio_group.dart';

/// The diameter of the disc `CupertinoRadio` paints inside its 18 px box: twice `_kOuterRadius`
/// (7) in `cupertino_ui` 1.1.6's `radio.dart`, a private constant, so a version that changes it
/// leaves the ring off the disc until this follows.
const double _discDiameter = 14;

/// One Cupertino option of a `ZenRadioGroup`: the row is the tap target, the [CupertinoRadio]
/// inside is the single focus stop and the node that carries the radio semantics, and the row's
/// text is merged into it.
///
/// Internal to the package: not exported.
class ZenCupertinoRadioRow<T extends Object> extends StatelessWidget {
  /// Creates the row for [option].
  const ZenCupertinoRadioRow({required this.option, required this.groupEnabled, super.key});

  /// The choice this row shows.
  final ZenRadioOption<T> option;

  /// False when the whole group is disabled.
  final bool groupEnabled;

  @override
  Widget build(BuildContext context) {
    final RadioGroupRegistry<T>? group = RadioGroup.maybeOf<T>(context);
    final bool enabled = groupEnabled && option.enabled;
    final bool selected = group?.groupValue == option.value;
    final ColorScheme colors = Theme.of(context).colorScheme;
    return MergeSemantics(
      child: buildAppleRow(
        context,
        label: option.label,
        subtitle: option.subtitle,
        enabled: enabled,
        // Not the radio's own tap target: the whole row is one, so a label tap chooses too.
        onTap: enabled ? () => group?.onChanged(option.value) : null,
        focusable: false,
        control: IgnorePointer(
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              CupertinoRadio<T>(value: option.value, enabled: enabled, activeColor: colors.primary),
              // `cupertino_ui` draws an unchosen radio as a white disc with a 0.3 px
              // (209, 209, 214) outline and takes neither colour from the caller, so the
              // outline that identifies the control is about 1.5:1 against a light page, short of
              // the 3:1 WCAG 1.4.11 asks. This ring is drawn over it at the disc's own radius, in
              // the theme's outline colour, which Material 3 keeps at 3:1 or more against the
              // surface in light and dark. A chosen radio is a filled disc and needs none; a
              // disabled one is exempt from the criterion.
              if (enabled && !selected)
                DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: colors.outline, width: 1.5),
                  ),
                  child: const SizedBox.square(dimension: _discDiameter),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
