// Each presenter is exercised directly. The public entry point picks one on compile-time
// constants, so a single test run only ever reaches the branch of the host platform it was
// compiled for; calling the four presenters covers every idiom on every host.
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zen_ui_widgets/src/presentation/presenters.dart';

typedef Presenter = Future<Object?> Function(
  BuildContext context,
  WidgetBuilder builder,
  bool barrierDismissible,
);

/// Pumps an app with one button that opens [present]ed content, and returns the future's result
/// holder so a test can read what the overlay closed with.
Future<List<Object?>> _open(
  WidgetTester tester,
  Presenter present, {
  bool dismissible = true,
}) async {
  tester.view.physicalSize = const Size(1200, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final List<Object?> result = <Object?>[];
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (BuildContext context) => TextButton(
          onPressed: () => present(
            context,
            (BuildContext context) => Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const TextField(key: Key('field')),
                TextButton(
                  onPressed: () => Navigator.of(context).pop('done'),
                  child: const Text('Save'),
                ),
              ],
            ),
            dismissible,
          ).then(result.add),
          child: const Text('Open'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
  return result;
}

void main() {
  final Map<String, Presenter> presenters = <String, Presenter>{
    'material sheet': presentMaterialSheet<Object?>,
    'cupertino sheet': presentCupertinoSheet<Object?>,
    'material dialog': presentMaterialDialog<Object?>,
    'cupertino dialog': presentCupertinoDialog<Object?>,
  };

  for (final MapEntry<String, Presenter> entry in presenters.entries) {
    group(entry.key, () {
      testWidgets('shows the content, with a working Material text field', (tester) async {
        await _open(tester, entry.value);

        expect(find.text('Save'), findsOneWidget);
        // A TextField throws without a Material ancestor, so getting here proves the surface.
        await tester.enterText(find.byKey(const Key('field')), 'hello');
        expect(find.text('hello'), findsOneWidget);
      });

      testWidgets('completes with the value the content pops', (tester) async {
        final List<Object?> result = await _open(tester, entry.value);

        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();

        expect(find.text('Save'), findsNothing);
        expect(result, <Object?>['done']);
      });
    });
  }

  group('dismissal', () {
    testWidgets('a dialog closes on a tap outside, with null', (tester) async {
      final List<Object?> result = await _open(tester, presentMaterialDialog<Object?>);

      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      expect(find.text('Save'), findsNothing);
      expect(result, <Object?>[null]);
    });

    testWidgets('barrierDismissible: false keeps a dialog open on a tap outside', (tester) async {
      await _open(tester, presentMaterialDialog<Object?>, dismissible: false);

      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      expect(find.text('Save'), findsOneWidget);
    });

    testWidgets('barrierDismissible: false keeps a Cupertino dialog open', (tester) async {
      await _open(tester, presentCupertinoDialog<Object?>, dismissible: false);

      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      expect(find.text('Save'), findsOneWidget);
    });
  });

  group('dialog size', () {
    testWidgets('a Material dialog never grows past the maximum width', (tester) async {
      await _open(tester, presentMaterialDialog<Object?>);

      expect(tester.getSize(find.byType(Column)).width, lessThanOrEqualTo(zenDialogMaxWidth));
    });

    testWidgets('a Cupertino dialog never grows past the maximum width', (tester) async {
      await _open(tester, presentCupertinoDialog<Object?>);

      expect(
        tester.getSize(find.byType(CupertinoPopupSurface)).width,
        lessThanOrEqualTo(zenDialogMaxWidth),
      );
    });
  });

  testWidgets('a Material sheet fills the height of the screen', (tester) async {
    await _open(tester, presentMaterialSheet<Object?>);

    expect(tester.getSize(find.byType(BottomSheet)).height, 900);
  });

  // A landscape iPhone: the notch takes 47 px at each side and the home indicator 21 px below.
  group('on a landscape phone with a notch', () {
    const Size screen = Size(844, 390);
    const double side = 47;
    const double bottom = 21;

    /// Opens [present]ed content that is one button-sized box with a 16 px margin, so its edges
    /// are what the content itself would draw, and returns that box's rectangle.
    Future<Rect> openAndMeasure(
      WidgetTester tester,
      Presenter present, {
      Size size = screen,
      FakeViewPadding padding = const FakeViewPadding(left: side, right: side, bottom: bottom),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.view.padding = padding;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () => present(
                context,
                (BuildContext context) => const Padding(
                  padding: EdgeInsets.all(16),
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: SizedBox(key: Key('edge'), width: double.infinity, height: 48),
                  ),
                ),
                true,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      return tester.getRect(find.byKey(const Key('edge')));
    }

    testWidgets('a Cupertino sheet keeps its content inside the side insets', (tester) async {
      final Rect edge = await openAndMeasure(tester, presentCupertinoSheet<Object?>);

      expect(edge.left, greaterThanOrEqualTo(side));
      expect(edge.right, lessThanOrEqualTo(screen.width - side));
    });

    testWidgets('a Cupertino sheet keeps its last control above the bottom inset', (tester) async {
      final Rect edge = await openAndMeasure(tester, presentCupertinoSheet<Object?>);

      expect(edge.bottom, lessThanOrEqualTo(screen.height - bottom));
    });

    testWidgets('a Cupertino sheet still paints its surface under the notch', (tester) async {
      await openAndMeasure(tester, presentCupertinoSheet<Object?>);

      final Finder surface = find
          .ancestor(of: find.byKey(const Key('edge')), matching: find.byType(ColoredBox))
          .last;
      expect(tester.getRect(surface).left, 0);
      expect(tester.getRect(surface).right, screen.width);
    });

    testWidgets('a Material sheet keeps its content inside the side insets', (tester) async {
      final Rect edge = await openAndMeasure(tester, presentMaterialSheet<Object?>);

      expect(edge.left, greaterThanOrEqualTo(side));
      expect(edge.right, lessThanOrEqualTo(screen.width - side));
    });

    // Neither dialog wraps its content in a safe area of its own. A Material dialog is clear of a
    // notch because `showDialog` adds the safe area outside it; a Cupertino dialog because the
    // window edge it keeps (`_dialogInset`, 40 px at the sides), plus the 16 px margin the
    // content draws itself, already exceeds the 47 px notch. In a window narrow enough that the dialog is as wide
    // as that allows, the offset is exact, so it is asserted directly rather than inferred from
    // a centred, at most 560 px wide dialog.
    final Map<String, (Presenter, double)> dialogs = <String, (Presenter, double)>{
      'Material dialog': (presentMaterialDialog<Object?>, side + 40 + 16),
      'Cupertino dialog': (presentCupertinoDialog<Object?>, 40 + 16),
    };
    for (final MapEntry<String, (Presenter, double)> dialog in dialogs.entries) {
      testWidgets('a ${dialog.key} starts its content ${dialog.value.$2} px from the window edge', (
        tester,
      ) async {
        const Size narrow = Size(600, 390);
        final Rect edge = await openAndMeasure(tester, dialog.value.$1, size: narrow);

        expect(edge.left, dialog.value.$2);
        expect(edge.right, narrow.width - dialog.value.$2);
        expect(edge.left, greaterThanOrEqualTo(side));
      });
    }

    // A portrait iPhone has no side insets, but the home indicator is 34 px tall: the sheet's
    // content now ends above it, where it used to run under it.
    testWidgets('a portrait Cupertino sheet keeps its last control above the 34 px indicator', (
      tester,
    ) async {
      const Size portrait = Size(390, 844);
      final Rect edge = await openAndMeasure(
        tester,
        presentCupertinoSheet<Object?>,
        size: portrait,
        padding: const FakeViewPadding(top: 47, bottom: 34),
      );

      expect(edge.bottom, portrait.height - 34 - 16);
      expect(edge.left, 16);
      expect(edge.right, portrait.width - 16);
    });
  });
}
