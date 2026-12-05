import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zen_ui_lock/zen_ui_lock.dart';

import 'package:zen_demo_local_client/generated/zen_demo_local/v1/chore.pb.dart';
import 'package:zen_demo_local_client/src/demo_local_app.dart';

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

  /// Lets the writes and syncs a tap started finish, then shows the result.
  ///
  /// A handler's file I/O runs in the test's fake-async zone: each step completes on the real
  /// event loop but its continuation only runs when the test pumps. So real time and pumps
  /// alternate, enough times for a write's several steps and a page transition.
  ///
  /// Not `pumpAndSettle`: a focused text field's cursor blinks forever, so a screen with one never
  /// settles.
  Future<void> settle() async {
    for (var i = 0; i < 24; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 50));
    }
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
    // What the work needs is set by how many times it hops between the fake clock and the real
    // one, not by elapsed time, so a count of rounds says nothing about a hang. A deadline does:
    // the longest sync here takes a few seconds, and a minute without finishing is stuck.
    final deadline = Stopwatch()..start();
    while (!finished && deadline.elapsed < const Duration(seconds: 60)) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    if (!finished) fail('The work did not finish in 60 seconds of real time.');
    if (failure != null) Error.throwWithStackTrace(failure!, trace!);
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
  await devices.laptop.chores.remove(chore.id);
  await devices.phone.chores.save(chore.deepCopy()..note = 'Also the basil');
  await devices.sync();
}

/// One chore on both devices, synced.
Future<void> sharedChore(TwoDevices devices) async {
  await devices.laptop.chores.save(Chore(id: devices.laptop.newId(), title: 'Water plants'));
  await devices.sync();
}
