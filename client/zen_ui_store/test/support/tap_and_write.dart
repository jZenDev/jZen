import 'package:flutter_test/flutter_test.dart';
import 'package:protobuf/well_known_types/google/protobuf/api.pb.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_store/zen_store.dart';

/// Taps [target], whose handler writes to one of [stores], waits for the write and shows the
/// result.
///
/// A write is several file operations and the store shows it only after the last, so no fixed
/// wait is long enough on every disk. The wait is a `put` whose `expect` refuses: it takes its
/// turn behind everything queued before it and writes nothing.
///
/// [writes] is how many writes the tap makes one after another. A choice for many records queues
/// each only once the one before has landed, so it takes one wait for each.
///
/// The tap and the wait both run inside `runAsync`, on the real clock. Run on the test's fake
/// clock, the wait would leave the store's write queue there, and a later `runAsync` of store work
/// would never finish.
Future<void> tapAndWaitForWrites(
  WidgetTester tester,
  Finder target,
  Iterable<ZenStore> stores, {
  int writes = 1,
}) async {
  await tester.runAsync(() async {
    await tester.tap(target);
    for (final store in stores) {
      final queue = store.collection('barrier', Api.fromBuffer);
      for (var i = 0; i < writes; i++) {
        await queue.put('barrier', Api(), expect: (_) => const ZenValidationError('Only waiting.'));
        // What follows a landed write, the next write of a choice for many included, runs in
        // microtasks, and all of them have run by the time a timer fires.
        await Future<void>.delayed(Duration.zero);
      }
    }
  });
  await tester.pumpAndSettle();
}
