import 'package:material_ui/material_ui.dart';
import 'package:zen_core/zen_core.dart';

import 'zen_message_toast.dart';
import 'zen_message_timer.dart';

/// How long a message stays up. Longer with a screen reader or switch access on
/// (`accessibleNavigation`), where reaching and reading it takes more time (WCAG 2.2.1).
const Duration zenMessageDuration = Duration(seconds: 4);

/// Shows a transient [message] over the current screen: a snack bar on Material, a toast on
/// Apple platforms, which have no snack bar.
///
/// It does not depend on the screen having a `Scaffold`, so it works the same under a
/// [ZenPageScaffold]'s Cupertino branch, where a `ScaffoldMessenger` has nothing to show it on.
/// A message replaces any still showing. [backgroundColor] paints the message (an error's colour,
/// say); its text colour is chosen for contrast against it.
///
/// [actionLabel] and [onAction] add one action to the message, such as "Undo" after a delete: a
/// button named [actionLabel] that calls [onAction] and dismisses the message. Give both or
/// neither. The action is a keyboard-reachable button with the framework's focus ring. A message
/// with an action expires after four seconds, paused while hovered, pressed, or focused.
/// With accessible navigation enabled, it stays until acted on, dismissed, or replaced.
///
/// [context] must sit below the app's `Navigator` (any screen does) and, on Apple, have an
/// `Overlay`; without one this throws rather than showing nothing.
void showZenMessage(
  BuildContext context,
  String message, {
  Color? backgroundColor,
  String? actionLabel,
  VoidCallback? onAction,
}) {
  assert(
    (actionLabel == null) == (onAction == null),
    'actionLabel and onAction go together: a label with nothing to call, or a call nobody can '
    'reach',
  );
  zenIsApplePlatform
      ? showCupertinoZenMessage(
          context,
          message,
          backgroundColor: backgroundColor,
          actionLabel: actionLabel,
          onAction: onAction,
        )
      : showMaterialZenMessage(
          context,
          message,
          backgroundColor: backgroundColor,
          actionLabel: actionLabel,
          onAction: onAction,
        );
}

/// Removes the message [showZenMessage] is showing, at once and without running its action; does
/// nothing when there is none.
///
/// For when what the message is about is gone before the message is: another person has signed in,
/// say, and must not be offered the first one's "Undo". A message with an action has no timer under
/// accessible navigation, so nothing else would take it down. A message shown right after this
/// appears as usual.
///
/// [context] may be any below the `MaterialApp`, including in its `builder`; it need not be the one
/// the message was shown from. In an app that adds a `ScaffoldMessenger` of its own, it must reach
/// the same one. On Material this removes that messenger's current snack bar, whoever showed it, as
/// showing a message does.
void dismissZenMessage(BuildContext context) =>
    zenIsApplePlatform ? dismissCupertinoZenMessage() : dismissMaterialZenMessage(context);

/// The text colour for [background]: black or white, whichever reads better. Null [background] is
/// the theme's `inverseSurface`, whose own pair is used.
Color _foregroundFor(ColorScheme scheme, Color? background) => background == null
    ? scheme.onInverseSurface
    : ThemeData.estimateBrightnessForColor(background) == Brightness.dark
    ? Colors.white
    : Colors.black;

/// The Material message. Exposed to the package's tests, which cannot reach the branch the host
/// platform did not compile.
void showMaterialZenMessage(
  BuildContext context,
  String message, {
  Color? backgroundColor,
  String? actionLabel,
  VoidCallback? onAction,
}) {
  final Color foreground = _foregroundFor(Theme.of(context).colorScheme, backgroundColor);
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
  dismissMaterialZenMessage(context);
  if (actionLabel == null) {
    messenger.showSnackBar(SnackBar(content: Text(message), backgroundColor: backgroundColor));
    return;
  }
  final bool accessible = MediaQuery.accessibleNavigationOf(context);
  messenger.showSnackBar(
    SnackBar(
      duration: const Duration(days: 365),
      backgroundColor: backgroundColor,
      content: ZenMessageTimer(
        duration: accessible ? null : zenMessageDuration,
        onExpire: messenger.hideCurrentSnackBar,
        child: Row(
          children: <Widget>[
            Expanded(child: Text(message)),
            TextButton(
              onPressed: () {
                messenger.hideCurrentSnackBar();
                onAction!();
              },
              style: TextButton.styleFrom(
                foregroundColor: backgroundColor == null
                    ? Theme.of(context).colorScheme.inversePrimary
                    : foreground,
              ),
              child: Text(actionLabel),
            ),
            IconButton(
              onPressed: messenger.hideCurrentSnackBar,
              icon: const Icon(Icons.close),
              color: foreground,
              tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
            ),
          ],
        ),
      ),
    ),
  );
}

/// Removes the Material message; see [showMaterialZenMessage].
void dismissMaterialZenMessage(BuildContext context) =>
    ScaffoldMessenger.of(context).removeCurrentSnackBar();

/// The toast on screen, if any: one at a time, so a new message replaces it.
OverlayEntry? _showing;

/// Removes [entry] if it is still the one showing. A toast's action may itself dismiss or replace
/// the toast, which then asks to be dismissed again; an entry can be removed only once.
void _dismiss(OverlayEntry entry) {
  if (!identical(_showing, entry)) return;
  _showing = null;
  entry.remove();
  entry.dispose();
}

/// Removes the Apple message; see [showMaterialZenMessage].
void dismissCupertinoZenMessage() {
  final OverlayEntry? entry = _showing;
  if (entry != null) _dismiss(entry);
}

/// The Apple message; see [showMaterialZenMessage].
void showCupertinoZenMessage(
  BuildContext context,
  String message, {
  Color? backgroundColor,
  String? actionLabel,
  VoidCallback? onAction,
}) {
  final OverlayState overlay = Overlay.of(context, rootOverlay: true);
  final FocusNode focusParent = FocusScope.of(context);
  final ColorScheme scheme = Theme.of(context).colorScheme;
  final Color background = backgroundColor ?? scheme.inverseSurface;
  final Color foreground = _foregroundFor(scheme, backgroundColor);
  final Duration? duration = actionLabel != null && MediaQuery.accessibleNavigationOf(context)
      ? null
      : MediaQuery.accessibleNavigationOf(context)
      ? zenMessageDuration * 3
      : zenMessageDuration;

  dismissCupertinoZenMessage();

  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (BuildContext context) => ZenMessageToast(
      message: message,
      background: background,
      foreground: foreground,
      duration: duration,
      focusParent: focusParent,
      actionLabel: actionLabel,
      onAction: onAction,
      onDismiss: () => _dismiss(entry),
    ),
  );
  _showing = entry;
  overlay.insert(entry);
}
