import 'dart:async';
import 'dart:io';

import 'package:protobuf/well_known_types/google/protobuf/api.pb.dart';
import 'package:test/test.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_store/testing.dart';
import 'package:zen_store/zen_store.dart';

Api item(String name) => Api(name: name);

final List<int> key = List.generate(32, (i) => i);

void main() {
  late Directory root;

  setUp(() async => root = await Directory.systemTemp.createTemp('zen_offline_transport_test'));
  tearDown(() async => root.delete(recursive: true));

  Directory dir(String name) => Directory('${root.path}/$name');

  Future<ZenStore> open(String name) async =>
      (await ZenStore.open(dir(name), deviceName: 'device $name', key: key)).dataOrNull!;

  ZenCollection<Api> items(ZenStore store) => store.collection('items', Api.fromBuffer);

  Future<ZenResult<ZenSyncTransport>> startOn(ZenStore store) =>
      ZenFolderCloud.start(store, dir('cloud'), pollEvery: null);

  /// Every file the shared folder holds and how long it is: a device that sent nothing leaves this
  /// unchanged.
  Map<String, int> folderContents() => {
    for (final entity in dir('cloud').listSync(recursive: true))
      if (entity is File) entity.path: entity.lengthSync(),
  };

  /// Lets every microtask and every timer a background sync could hang on run, for real.
  Future<void> drain() async {
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
  }

  group('a device on a ZenOfflineTransport', () {
    test('is offline between syncs: a write reaches no one until it syncs', () async {
      final a = await open('a');
      final b = await open('b');
      final onA = ZenOfflineTransport(() => startOn(a));
      final onB = ZenOfflineTransport(() => startOn(b));
      addTearDown(onA.stop);
      addTearDown(onB.stop);
      await onA.syncNow();
      await onB.syncNow();
      final before = folderContents();

      await items(a).put('1', item('written offline'));
      await drain();

      // Written and waiting to go, and nowhere else: not in the folder, and not on b even after b
      // syncs, because there is nothing for it to fetch yet.
      expect(a.unsent, {'items:1'});
      expect(folderContents(), before);
      await onB.syncNow();
      await drain();
      expect(items(b).get('1').errorOrNull, isA<ZenNotFoundError>());
      expect(folderContents(), before);
      expect(a.unsent, {'items:1'});

      // a's own sync is what sends it, and b's is what fetches it.
      await onA.syncNow();
      expect(a.unsent, isEmpty);
      expect(folderContents(), isNot(before));
      expect(items(b).get('1').errorOrNull, isA<ZenNotFoundError>());
      await onB.syncNow();
      expect(items(b).get('1').dataOrNull?.name, 'written offline');
    });

    test('runs nothing between syncs: its transport is stopped again after each one', () async {
      final a = await open('a');
      final started = <ZenSyncTransport>[];
      final transport = ZenOfflineTransport(() async {
        final result = await startOn(a);
        started.add(result.dataOrNull!);
        return result;
      });
      addTearDown(transport.stop);

      await transport.syncNow();
      await transport.syncNow();

      expect(started, hasLength(2));
      expect(started.map((t) => t.status), everyElement(ZenSyncStatus.off));
    });

    test('keeps the status its last sync reached', () async {
      final a = await open('a');
      final transport = ZenOfflineTransport(() => startOn(a));
      addTearDown(transport.stop);
      expect(transport.status, ZenSyncStatus.off);

      await transport.syncNow();

      expect(transport.status.state, ZenSyncState.upToDate);
    });

    test(
      'says so when the real transport cannot be started, rather than reading as synced',
      () async {
        final transport = ZenOfflineTransport(
          () async => const ZenResult.err(ZenStorageError('no folder')),
        );
        addTearDown(transport.stop);

        await expectLater(transport.syncNow(), throwsStateError);

        expect(transport.status.state, ZenSyncState.unavailable);
        expect(transport.status.message, 'no folder');
      },
    );

    test('erases everywhere through the real transport, online only for the call', () async {
      final a = await open('a');
      final b = await open('b');
      final onA = ZenOfflineTransport(() => startOn(a));
      final onB = ZenOfflineTransport(() => startOn(b));
      addTearDown(onA.stop);
      addTearDown(onB.stop);
      await items(a).put('1', item('x'));
      await onA.syncNow();
      await onB.syncNow();

      expect((await onA.eraseEverywhere()).isSuccess, isTrue);
      expect(a.erasedEverywhere, isTrue);
      expect(b.erasedEverywhere, isFalse);
      await onB.syncNow();

      expect(b.erasedEverywhere, isTrue);
      expect(onB.status.issue, ZenSyncIssue.erasedEverywhere);
    });

    test('does nothing once stopped, and reports off', () async {
      final a = await open('a');
      final transport = ZenOfflineTransport(() => startOn(a));
      await transport.syncNow();

      await transport.stop();
      await items(a).put('1', item('after stop'));
      await transport.syncNow();

      expect(transport.status, ZenSyncStatus.off);
      expect(a.unsent, {'items:1'});
      expect((await transport.eraseEverywhere()).errorOrNull, isA<ZenStorageError>());
    });
  });

  test('a sync queued before stop does not open the real transport after it', () async {
    final a = await open('a');
    final firstOpening = Completer<void>();
    final release = Completer<void>();
    var opened = 0;
    final transport = ZenOfflineTransport(() async {
      opened++;
      if (opened == 1) {
        firstOpening.complete();
        await release.future;
      }
      return startOn(a);
    });
    final first = transport.syncNow();
    await firstOpening.future;
    final queued = transport.syncNow();
    final erasing = transport.eraseEverywhere();

    final stopping = transport.stop();
    release.complete();
    await Future.wait([first, queued, stopping]);

    expect(opened, 1);
    expect((await erasing).errorOrNull, isA<ZenStorageError>());
    expect(a.erasedEverywhere, isFalse);
    expect(transport.status, ZenSyncStatus.off);
  });

  test(
    'a running transport with pollEvery: null is not offline: it sends in the background',
    () async {
      // The flaw ZenOfflineTransport exists for, shown so that the proof above is known to be able
      // to fail: the same write, with the transport left running.
      final a = await open('a');
      final running = (await startOn(a)).dataOrNull!;
      addTearDown(running.stop);
      await running.syncNow();
      final before = folderContents();

      await items(a).put('1', item('sent on its own'));

      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (a.unsent.isNotEmpty && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(a.unsent, isEmpty);
      expect(folderContents(), isNot(before));
    },
  );
}
