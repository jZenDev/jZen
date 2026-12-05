import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zen_ui_store/src/state/zen_conflict_sweep.dart';
import 'package:zen_ui_store/zen_ui_store.dart';

import 'support/conflict_fixture.dart';
import 'support/devices_fixture.dart';

/// Two devices a person named alike, settled many records at a time: each is told apart on the
/// list row, in the intro and on its button, called the same thing everywhere, and a button keeps
/// the version of the device it names.
void main() {
  late DevicesFixture fixture;

  tearDown(() async => fixture.dispose());

  /// Two phones both named "iPhone" and a Mac; the phones change r1 and r2 differently.
  Future<void> setUp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    fixture = (await tester.runAsync(() async {
      final f = await DevicesFixture.create(
        ['iPhone', 'iPhone', 'Work Mac'],
        keys: ['phone A', 'phone B', 'mac'],
      );
      await f.seed(['r1', 'r2']);
      for (final id in ['r1', 'r2']) {
        await f.edit('phone A', id, 'A-$id');
        await f.edit('phone B', id, 'B-$id');
      }
      await f.syncAll();
      return f;
    }))!;
  }

  /// How the screens number a phone: by the order of the phones' ids, which is the same on every
  /// device, so a phone has one number wherever it is named.
  String numbered(String phone) {
    final ids = [fixture['phone A'].deviceId, fixture['phone B'].deviceId]..sort();
    return 'iPhone #${ids.indexOf(fixture[phone].deviceId) + 1}';
  }

  Widget list(String from) => conflictApp(
    home: ZenConflictsScreen(store: fixture[from], sources: [fixture.source(from)]),
  );

  Future<void> tapAndWrite(WidgetTester tester, Finder target) async {
    await tester.runAsync(() async {
      await tester.tap(target);
      await Future<void>.delayed(const Duration(milliseconds: 600));
    });
    await tester.pumpAndSettle();
  }

  testWidgets('from the third device, the row, the intro and both buttons tell the phones apart', (
    tester,
  ) async {
    await setUp(tester);
    final a = numbered('phone A');
    await tester.pumpWidget(list('mac'));

    expect(find.text('Settle all 2 changed on iPhone #1 and iPhone #2'), findsOneWidget);
    // Each record's own line calls the same two devices the same two things.
    // The order they are listed in is the conflict's own (newest write first), so only the pair
    // is fixed.
    final lines = [
      for (final text in tester.widgetList<Text>(find.textContaining(' · ')))
        text.data!.split(' · '),
    ];
    expect(lines, hasLength(2));
    for (final line in lines) {
      expect(line.toSet(), {'iPhone #1', 'iPhone #2'});
    }

    await tester.tap(find.textContaining('Settle all 2'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('2 items were changed differently on iPhone #1 and iPhone #2.'),
      findsOneWidget,
    );
    expect(find.text("Keep iPhone #1's version for all 2"), findsOneWidget);
    expect(find.text("Keep iPhone #2's version for all 2"), findsOneWidget);

    await tapAndWrite(tester, find.text("Keep $a's version for all 2"));
    await tester.runAsync(fixture.syncAll);
    for (final id in ['r1', 'r2']) {
      expect(fixture.items('mac').get(id).dataOrNull?.version, 'A-$id');
    }
  });

  testWidgets("from one of the pair, this device is numbered as the other devices number it", (
    tester,
  ) async {
    await setUp(tester);
    final mine = numbered('phone A');
    final other = numbered('phone B');
    await tester.pumpWidget(list('phone A'));

    expect(find.text('Settle all 2 changed on $mine and $other'), findsOneWidget);
    await tester.tap(find.textContaining('Settle all 2'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('2 items were changed differently on $mine and $other.'),
      findsOneWidget,
    );
    expect(find.text("Keep this device's version ($mine) for all 2"), findsOneWidget);
    expect(find.text("Keep $other's version for all 2"), findsOneWidget);

    await tapAndWrite(tester, find.text("Keep $other's version for all 2"));
    await tester.runAsync(fixture.syncAll);
    for (final device in ['phone A', 'phone B', 'mac']) {
      for (final id in ['r1', 'r2']) {
        expect(fixture.items(device).get(id).dataOrNull?.version, 'B-$id');
      }
    }
  });

  testWidgets("keeping this device's version keeps what this device wrote", (tester) async {
    await setUp(tester);
    final mine = numbered('phone B');
    await tester.pumpWidget(list('phone B'));
    await tester.tap(find.textContaining('Settle all 2'));
    await tester.pumpAndSettle();

    await tapAndWrite(tester, find.text("Keep this device's version ($mine) for all 2"));
    await tester.runAsync(fixture.syncAll);
    for (final id in ['r1', 'r2']) {
      expect(fixture.items('mac').get(id).dataOrNull?.version, 'B-$id');
    }
  });

  testWidgets('a record opened from the list heads each card with the number the list gave', (
    tester,
  ) async {
    await setUp(tester);
    await tester.pumpWidget(list('mac'));
    await tester.tap(find.text('Record r1'));
    await tester.pumpAndSettle();

    // Both phones wrote under one name; "version 1 of 2" would have been whichever wrote last, so
    // the cards carry the same numbers as the list row instead.
    expect(find.textContaining(RegExp(r'version \d of \d')), findsNothing);
    for (final phone in ['phone A', 'phone B']) {
      final card = find.ancestor(
        of: find.textContaining('${numbered(phone)}, '),
        matching: find.byType(ZenConflictSideCard),
      );
      expect(card, findsOneWidget);
      expect(find.descendant(of: card, matching: find.text('Keep this version')), findsOneWidget);
    }

    // The card numbered for phone B keeps phone B's value, whichever order the cards are in.
    final cardB = find.ancestor(
      of: find.textContaining('${numbered('phone B')}, '),
      matching: find.byType(ZenConflictSideCard),
    );
    await tapAndWrite(tester, find.descendant(of: cardB, matching: find.text('Keep this version')));
    await tester.runAsync(fixture.syncAll);
    expect(fixture.items('mac').get('r1').dataOrNull?.version, 'B-r1');
  });

  testWidgets('two sweeps over different same-named pairs never read alike', (tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // Phones A and B disagree on r1 and r2, phones C and D on r3 and r4: all four are "iPhone".
    fixture = (await tester.runAsync(() async {
      final f = await DevicesFixture.create(
        ['iPhone', 'iPhone', 'iPhone', 'iPhone', 'Work Mac'],
        keys: ['A', 'B', 'C', 'D', 'mac'],
      );
      await f.seed(['r1', 'r2', 'r3', 'r4']);
      for (final id in ['r1', 'r2']) {
        await f.edit('A', id, 'A-$id');
        await f.edit('B', id, 'B-$id');
      }
      for (final id in ['r3', 'r4']) {
        await f.edit('C', id, 'C-$id');
        await f.edit('D', id, 'D-$id');
      }
      await f.syncAll();
      return f;
    }))!;
    final views = fixture.source('mac').views(notSet: '-').dataOrNull!;
    final sweeps = ZenConflictSweep.of(views, thisDevice: fixture['mac'].deviceId);
    expect(sweeps, hasLength(2));

    await tester.pumpWidget(list('mac'));
    final rows = [
      for (final text in tester.widgetList<Text>(find.textContaining('Settle all 2'))) text.data!,
    ];
    expect(rows, hasLength(2));
    expect(rows.toSet(), hasLength(2));
    // Four phones, four numbers: no phone is called the same thing as another.
    final names = rows.expand((row) => RegExp(r'iPhone #\d').allMatches(row)).map((m) => m[0]);
    expect(names.toSet(), hasLength(4));
  });

  testWidgets('distinct names keep their wording, with no number', (tester) async {
    fixture = (await tester.runAsync(() async {
      final f = await DevicesFixture.create(['My iPhone', 'Work Mac']);
      await f.seed(['r1', 'r2']);
      for (final id in ['r1', 'r2']) {
        await f.edit('My iPhone', id, 'phone-$id');
        await f.edit('Work Mac', id, 'mac-$id');
      }
      await f.syncAll();
      return f;
    }))!;
    await tester.pumpWidget(list('My iPhone'));

    expect(find.text('Settle all 2 changed on My iPhone and Work Mac'), findsOneWidget);
    expect(find.textContaining('#'), findsNothing);
  });

  testWidgets('the numbers read in Ukrainian', (tester) async {
    await setUp(tester);
    await tester.pumpWidget(
      conflictApp(
        locale: 'uk',
        home: ZenConflictsScreen(store: fixture['mac'], sources: [fixture.source('mac')]),
      ),
    );

    expect(find.textContaining('iPhone №1 і iPhone №2'), findsOneWidget);
  });
}
