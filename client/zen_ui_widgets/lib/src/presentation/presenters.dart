import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import 'sheet_keyboard_inset.dart';

/// The widest a dialog grows. Form and detail content reads badly stretched across a desktop
/// window, and Material's own dialog default (280 minimum, no maximum) would let it.
const double zenDialogMaxWidth = 560;

/// The margin a dialog keeps from the window edge; a sheet is full height and handles the safe
/// area itself.
const EdgeInsets _dialogInset = EdgeInsets.symmetric(horizontal: 40, vertical: 24);

/// Material bottom sheet, full height. Android.
///
/// Full height because the content is a form or a detail view, and a sheet that grows and
/// shrinks with it is worse than one that already fills the screen. The sheet keeps that height
/// when the keyboard opens; only the content's room ends above it ([SheetKeyboardInset]).
Future<T?> presentMaterialSheet<T>(
  BuildContext context,
  WidgetBuilder builder,
  bool barrierDismissible,
) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    isDismissible: barrierDismissible,
    enableDrag: barrierDismissible,
    constraints: const BoxConstraints.expand(),
    builder: (BuildContext context) => SheetKeyboardInset(child: Builder(builder: builder)),
  );
}

/// Cupertino sheet. iOS.
///
/// The sheet spans the full width of the window, so the notch of a landscape iPhone sits at one
/// side of the content and the home indicator below it, in portrait and landscape alike. The
/// content is kept clear of both with a [SafeArea] on the sides and the bottom, so a portrait
/// sheet now ends above the home indicator (34 px on a 390x844 iPhone) where it used to run
/// under it. The surface colour still runs to the edges, so a caller that paints its own page
/// colour over the whole sheet shows a strip of the surface colour under it. The top is left to
/// the sheet, which positions itself below the status bar. A dialog is not wrapped, because
/// [_dialogInset] already keeps it away from the window edge. The content also ends above the
/// software keyboard ([SheetKeyboardInset]).
Future<T?> presentCupertinoSheet<T>(
  BuildContext context,
  WidgetBuilder builder,
  bool barrierDismissible,
) {
  return showCupertinoSheet<T>(
    context: context,
    enableDrag: barrierDismissible,
    // The content's own scrolling is its business: the controller only matters for coupling a
    // scroll view to the drag-to-dismiss gesture, which a caller can do with its own.
    scrollableBuilder: (BuildContext context, ScrollController _) {
      return _CupertinoSurface(
        child: SheetKeyboardInset(
          child: SafeArea(top: false, child: Builder(builder: builder)),
        ),
      );
    },
  );
}

/// Material dialog. Linux, Windows and web.
Future<T?> presentMaterialDialog<T>(
  BuildContext context,
  WidgetBuilder builder,
  bool barrierDismissible,
) {
  return showDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    builder: (BuildContext context) {
      return Dialog(
        insetPadding: _dialogInset,
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: zenDialogMaxWidth),
          child: Builder(builder: builder),
        ),
      );
    },
  );
}

/// Cupertino dialog. macOS.
///
/// Flutter's Cupertino widgets emulate iOS, not AppKit, so this is "closer to native than
/// Material on a Mac", not a claim of pixel-correct macOS. A dedicated macOS kit is a separate
/// decision.
Future<T?> presentCupertinoDialog<T>(
  BuildContext context,
  WidgetBuilder builder,
  bool barrierDismissible,
) {
  return showCupertinoDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    builder: (BuildContext context) {
      return Center(
        child: Padding(
          padding: _dialogInset,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: zenDialogMaxWidth),
            child: CupertinoPopupSurface(
              child: _CupertinoSurface(child: Builder(builder: builder)),
            ),
          ),
        ),
      );
    },
  );
}

/// The surface content sits on inside a Cupertino presentation.
///
/// Callers write ordinary Material widgets (a `TextField`, a `ListTile`), and those need a
/// `Material` ancestor that neither Cupertino route provides (and without one, text renders
/// with the yellow double underline of a missing style). It is transparent, so the Cupertino
/// surface behind it is what shows.
class _CupertinoSurface extends StatelessWidget {
  const _CupertinoSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: CupertinoColors.systemBackground.resolveFrom(context),
      child: Material(type: MaterialType.transparency, child: child),
    );
  }
}
