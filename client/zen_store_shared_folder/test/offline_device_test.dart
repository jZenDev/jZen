import 'dart:io';

import 'package:test/test.dart';
import 'package:zen_core/zen_core.dart';

import 'support/devices.dart';

/// `openDevice(offline: true)` must make a device offline for real: `pollEvery: null` does not, so
/// a test that calls a device offline on that alone has its writes sent in the background.
void main() {
  late Directory root;
  late Directory shared;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('zen_shared_folder_offline_test');
    shared = Directory('${root.path}/folder');
  });
  tearDown(() async => root.delete(recursive: true));

  /// Every file the shared folder holds and how long it is: a device that sent nothing leaves this
  /// unchanged.
  Map<String, int> contents() => {
    for (final file in filesUnder(shared)) file.path: file.lengthSync(),
  };

  /// Lets every microtask and every timer a background sync could hang on run, for real.
  Future<void> drain() async {
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
  }

  test('an offline device sends nothing and receives nothing until it syncs', () async {
    final a = await openDevice(root, 'a', offline: true);
    final b = await openDevice(root, 'b', offline: true);
    await syncAll([a, b]);
    final before = contents();
    final writes = a.access.writes.length;

    await a.items.put('1', item('written offline'));
    await drain();

    // Written, waiting to go, and nowhere else: not in the folder, not on b, even after b syncs.
    expect(a.store.unsent, {'items:1'});
    expect(contents(), before);
    expect(a.access.writes, hasLength(writes));
    await b.transport.syncNow();
    await drain();
    expect(b.items.get('1').errorOrNull, isA<ZenNotFoundError>());
    expect(contents(), before);

    // a's own sync is what sends it, and b's is what fetches it.
    await a.transport.syncNow();
    expect(a.store.unsent, isEmpty);
    expect(contents(), isNot(before));
    expect(b.items.get('1').errorOrNull, isA<ZenNotFoundError>());
    await b.transport.syncNow();
    expect(b.items.get('1').dataOrNull?.name, 'written offline');
  });

  test('a running device is not offline: the same write is sent in the background', () async {
    // The flaw the offline device exists for, shown so that the proof above is known to be able
    // to fail: the same write, with the transport left running.
    final a = await openDevice(root, 'a');
    await a.sync.syncNow();
    await a.sync.whenIdle();
    final before = contents();

    await a.items.put('1', item('sent on its own'));

    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (a.store.unsent.isNotEmpty && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(a.store.unsent, isEmpty);
    expect(contents(), isNot(before));
  });

  test('an offline device has no running transport to ask', () async {
    final a = await openDevice(root, 'a', offline: true);

    expect(a.offline, isTrue);
    expect(() => a.sync, throwsStateError);
  });
}
