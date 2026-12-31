import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_lock/zen_ui_lock.dart';

import 'package:zen_demo_local_client/generated/zen_demo_local/v1/chore.pb.dart';
import 'package:zen_demo_local_client/src/demo_local_app.dart';
import 'package:zen_demo_local_client/src/screens/chore_edit_screen.dart';

import 'two_devices.dart';

/// The whole app on one of two real devices, driven through its screens.
///
/// File I/O never completes under a widget test's fake clock, so every step that reaches the disk
/// runs inside `runAsync` and is followed by a pump.
final class AppHarness {
  final TwoDevices devices;
  final ZenPinLock lock;
  final WidgetTester tester;

  AppHarness._(this.devices, this.lock, this.tester);

  /// Opens the app on the phone, after [seed] made whatever the test needs on the two devices.
  static Future<AppHarness> pump(
    WidgetTester tester, {
    Future<void> Function(TwoDevices devices)? seed,
  }) async {
    final devices = (await tester.runAsync(() => TwoDevices.create(TransportKind.folderCloud)))!;
    if (seed != null) await tester.runAsync(() => seed(devices));
    final lock = (await tester.runAsync(
      () => ZenPinLock.load(storage: ZenMemoryLockStorage(), iterations: 1),
    ))!.dataOrNull!;
    final app = AppHarness._(devices, lock, tester);
    await tester.pumpWidget(DemoLocalApp(session: devices.phone, lock: lock));
    await tester.pumpAndSettle();
    addTearDown(() async => app._whilePumping(devices.dispose));
    return app;
  }

  /// Gives the writes and syncs a tap started time to run, then shows the result.
  ///
  /// A handler's file I/O runs in the test's fake-async zone: each step completes on the real
  /// event loop but its continuation only runs when the test pumps. So real time and pumps
  /// alternate, enough times for a write's several steps and a page transition on a quick disk.
  /// A number of rounds is no promise that a write is over: a test that reads what a tap wrote
  /// follows the tap with [writesLanded], or uses [tapAndCloseForm] on the chore form.
  ///
  /// Not `pumpAndSettle`: a focused text field's cursor blinks forever, so a screen with one never
  /// settles.
  Future<void> settle() async {
    for (var i = 0; i < 24; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Waits until every write a tap asked of the phone's store is on disk, or has failed. A write is
  /// several file operations and the store shows it only after the last, so on a slow disk
  /// [settle]'s rounds run out first.
  ///
  /// The wait is a `put` whose `expect` refuses: it runs in its turn, after everything queued
  /// before it, and writes nothing. Only after a tap that writes: like the write itself it leaves
  /// the store's queue on the fake clock, where a sync run by `tester.runAsync` waits for ever
  /// ([syncDevices]).
  Future<void> writesLanded() async {
    await _whilePumping(
      () => devices.phone.chores.collection.put(
        'barrier',
        Chore(),
        expect: (_) => const ZenValidationError('Only waiting for the writes ahead.'),
      ),
    );
    await tester.pump();
  }

  /// Both devices exchange what they hold (`TwoDevices.sync`), as the test's own step.
  ///
  /// Not `tester.runAsync(devices.sync)`: a write the app made under the test's fake clock leaves
  /// the store's write queue ending in a future created in that fake zone, and Dart delivers a
  /// finished future's listeners on the zone it was created in. A sync run on the real clock alone
  /// would wait on the fake one for ever. While the phone is the one syncing it has to be pumped
  /// too, so this alternates real time and pumps, as [settle] does.
  Future<void> syncDevices() => _whilePumping(devices.sync);

  /// Runs [work] on the test's fake clock and gives it real time and pumps until it finishes.
  Future<void> _whilePumping(Future<void> Function() work) async {
    var finished = false;
    Object? failure;
    StackTrace? trace;
    unawaited(
      work().then<void>(
        (_) => finished = true,
        onError: (Object error, StackTrace stack) {
          failure = error;
          trace = stack;
          finished = true;
        },
      ),
    );
    await _pumpUntil(() => finished, 'The work did not finish');
    if (failure != null) Error.throwWithStackTrace(failure!, trace!);
  }

  /// Gives real time and pumps until [done], and fails saying [otherwise] if it never is.
  Future<void> _pumpUntil(bool Function() done, String otherwise) async {
    // What disk work needs is set by how many times it hops between the fake clock and the real
    // one, not by elapsed time, so a count of rounds says nothing about a hang. A deadline does:
    // the longest sync here takes a few seconds, and a minute without finishing is stuck.
    final deadline = Stopwatch()..start();
    while (!done() && deadline.elapsed < const Duration(seconds: 60)) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    if (!done()) fail('$otherwise in 60 seconds of real time.');
  }

  /// Taps [button] on the chore form and waits until the form has closed.
  ///
  /// The form writes to disk and only then pops, so what [settle]'s fixed rounds leave for the pop
  /// depends on how fast the disk is: on a slow one the form is still there when the test looks.
  Future<void> tapAndCloseForm(String button) async {
    await tapText(button);
    await _pumpUntil(
      () => find.byType(ChoreEditScreen).evaluate().isEmpty,
      'The chore form did not close',
    );
  }

  Future<void> tapText(String text) => tapFinder(find.text(text));

  Future<void> tapFinder(Finder finder) async {
    final target = finder.first;
    // A form is a scrolling list; a button below the fold is out of reach of a tap.
    await tester.ensureVisible(target);
    await tester.pump();
    await tester.tap(target);
    await settle();
  }

  Future<void> tapLabel(String label) async {
    await tester.tap(find.bySemanticsLabel(label).first);
    await settle();
  }
}

/// A chore made on the laptop and synced, then edited on both devices so they disagree about its
/// title: the conflict a person would meet after working offline on two devices.
Future<void> titleConflict(TwoDevices devices) async {
  final chore = Chore(id: devices.laptop.newId(), title: 'Water plants');
  await devices.laptop.chores.save(chore);
  await devices.sync();
  await devices.laptop.chores.save(chore.deepCopy()..title = 'Water the plants');
  await devices.phone.chores.save(chore.deepCopy()..title = 'Water the ferns');
  await devices.sync();
}

/// Two chores on the phone, for the list.
Future<void> twoChores(TwoDevices devices) async {
  await devices.phone.chores.save(
    Chore(id: devices.phone.newId(), title: 'Dishes', note: 'Before 6'),
  );
  await devices.phone.chores.save(Chore(id: devices.phone.newId(), title: 'Laundry', done: true));
}

/// A chore made and synced, then deleted on the laptop while the phone edited its note: the other
/// conflict, a delete against an edit.
Future<void> deleteAgainstEdit(TwoDevices devices) async {
  final chore = Chore(id: devices.laptop.newId(), title: 'Water plants');
  await devices.laptop.chores.save(chore);
  await devices.sync();
  await devices.laptop.chores.collection.delete(chore.id);
  await devices.phone.chores.save(chore.deepCopy()..note = 'Also the basil');
  await devices.sync();
}

/// One chore on both devices, synced.
Future<void> sharedChore(TwoDevices devices) async {
  await devices.laptop.chores.save(Chore(id: devices.laptop.newId(), title: 'Water plants'));
  await devices.sync();
}
