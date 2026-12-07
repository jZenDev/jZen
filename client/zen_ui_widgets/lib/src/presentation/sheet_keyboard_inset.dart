import 'package:flutter/widgets.dart';

/// Ends a sheet's content at the top of the software keyboard.
///
/// A sheet runs to the bottom of the screen, so the keyboard is drawn over its lower part. A form
/// that fits the sheet has nothing to scroll, which leaves its last fields and buttons out of
/// reach; giving the content only the room above the keyboard lets its scroll view bring them
/// back. The inset is then removed from [child]'s `MediaQuery`, so content that pads for the
/// keyboard itself (a `Scaffold` does) does not do it a second time.
class SheetKeyboardInset extends StatelessWidget {
  const SheetKeyboardInset({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: MediaQuery.removeViewInsets(context: context, removeBottom: true, child: child),
    );
  }
}
