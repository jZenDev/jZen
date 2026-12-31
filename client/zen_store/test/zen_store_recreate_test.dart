import 'dart:io';

import 'package:protobuf/well_known_types/google/protobuf/api.pb.dart';
import 'package:test/test.dart';
import 'package:zen_store/testing.dart';
import 'package:zen_store/zen_store.dart';

// A delete drops the record's field versions. These tests are about the write that brings the
// record back: a field it leaves unset must not be filled again by a value the delete had seen.
// `Api.name` (1) and `Api.version` (4) are two independent text fields.
const int _versionField = 4;

// `Method.requestStreaming` (3) stands for a bool that merges by `ZenMergePolicy.or`.
const int _streamingField = 3;

final List<int> key = List.generate(32, (i) => i);

typedef Device = (ZenStore, ZenSyncTransport);

void main() {
  late Directory root;

  setUp(() async => root = await Directory.systemTemp.createTemp('zen_store_recreate_test'));
  tearDown(() async => root.delete(recursive: true));

  Future<ZenStore> open(String name) async {
    final result = await ZenStore.open(
      Directory('${root.path}/$name'),
      deviceName: 'device $name',
      key: key,
    );
    return result.dataOrNull ?? (throw StateError('open failed: ${result.errorOrNull}'));
  }

  Future<Device> device(String name) async {
    final store = await open(name);
    final transport = ZenOfflineTransport(
      () => ZenFolderCloud.start(store, Directory('${root.path}/cloud'), pollEvery: null),
    );
    addTearDown(transport.stop);
    return (store, transport);
  }

  Future<void> syncAll(List<Device> devices) async {
    for (var round = 0; round < 3; round++) {
      for (final (_, cloud) in devices) {
        await cloud.syncNow();
      }
    }
  }

  ZenCollection<Api> apis(Device d) => d.$1.collection('apis', Api.fromBuffer);

  /// Every one of [devices] holds [expected] under `r`, with no conflict and nothing left to send.
  void expectAgreed(List<Device> devices, Api expected) {
    for (final d in devices) {
      expect(apis(d).conflicts().dataOrNull, isEmpty, reason: d.$1.deviceName);
      expect(apis(d).get('r').dataOrNull, expected, reason: d.$1.deviceName);
      expect(d.$1.unsent, isEmpty, reason: d.$1.deviceName);
    }
  }

  /// The one way to write each of the two write paths.
  final paths = <String, Future<void> Function(Device, Api)>{
    'put': (d, value) async {
      final result = await apis(d).put('r', value);
      expect(result.isSuccess, isTrue, reason: '${result.errorOrNull}');
    },
    'batch': (d, value) async {
      final batch = ZenBatch()..put(apis(d), 'r', value);
      final result = await d.$1.writeAll(batch);
      expect(result.isSuccess, isTrue, reason: '${result.errorOrNull}');
    },
  };

  Future<void> delete(Device d) async {
    final result = await apis(d).delete('r');
    expect(result.isSuccess, isTrue, reason: '${result.errorOrNull}');
  }

  for (final MapEntry(key: path, value: write) in paths.entries) {
    for (final bFirst in [false, true]) {
      group('$path, ${bFirst ? 'B' : 'A'} syncing first', () {
        late Device a;
        late Device b;

        setUp(() async {
          a = await device('a');
          b = await device('b');
          await write(a, Api(name: 'n', version: 'old'));
          await syncAll([a, b]);
        });

        Future<void> sync() => syncAll(bFirst ? [b, a] : [a, b]);

        test('a record deleted and written again keeps the unset field empty', () async {
          await delete(a);
          await write(a, Api(name: 'n'));
          await sync();

          expectAgreed([a, b], Api(name: 'n'));
        });

        test('the same when the delete was synced first', () async {
          await delete(a);
          await sync();
          await write(a, Api(name: 'n'));
          await sync();

          expectAgreed([a, b], Api(name: 'n'));
        });

        test('the same when another device than the deleting one writes it again', () async {
          final stale = await device('c');
          await syncAll([stale, a, b]);
          await delete(a);
          await sync();
          await write(b, Api(name: 'n'));
          await syncAll([a, b, stale]);

          expectAgreed([a, b, stale], Api(name: 'n'));
        });

        test('an edit the delete never saw conflicts with the empty field', () async {
          await delete(a);
          await write(a, Api(name: 'n'));
          await write(b, Api(name: 'n', version: 'new'));
          await sync();

          for (final d in [a, b]) {
            final conflict = apis(d).conflicts().dataOrNull!.single;
            expect(conflict.fields, {_versionField});
            expect(conflict.isDeleteConflict, isFalse);
            expect(conflict.sides.map((side) => side.value!.version), unorderedEquals(['', 'new']));
          }
        });
      });
    }

    group(path, () {
      late Device a;
      late Device b;

      setUp(() async {
        a = await device('a');
        b = await device('b');
        await write(a, Api(name: 'n', version: 'old'));
        await syncAll([a, b]);
        await delete(a);
        await syncAll([a, b]);
      });

      test('two devices writing it again alike agree', () async {
        await write(a, Api(name: 'n'));
        await write(b, Api(name: 'n'));
        await syncAll([a, b]);

        expectAgreed([a, b], Api(name: 'n'));
      });

      // As with a record first created on two devices: a field one of them never set says nothing.
      test('a value set by one of two devices writing it again is taken', () async {
        await write(a, Api(name: 'n'));
        await write(b, Api(name: 'n', version: 'new'));
        await syncAll([a, b]);

        expectAgreed([a, b], Api(name: 'n', version: 'new'));
      });

      test('a value set after the empty field was seen replaces it', () async {
        await write(a, Api(name: 'n'));
        await syncAll([a, b]);
        await write(b, Api(name: 'n', version: 'new'));
        await syncAll([a, b]);

        expectAgreed([a, b], Api(name: 'n', version: 'new'));
      });
    });
  }

  test('a field stated on the writing again conflicts with a value set apart', () async {
    final a = await device('a');
    final b = await device('b');
    await apis(a).put('r', Api(version: 'old'));
    await syncAll([a, b]);
    await apis(a).delete('r');
    await syncAll([a, b]);
    await apis(a).put('r', Api(name: 'n'), stated: {_versionField});
    await apis(b).put('r', Api(name: 'n', version: 'new'));
    await syncAll([a, b]);

    for (final d in [a, b]) {
      expect(apis(d).conflicts().dataOrNull!.single.fields, {_versionField});
    }
  });

  test('an empty field stays empty after the store is reopened and written again', () async {
    final a = await device('a');
    final b = await device('b');
    await apis(a).put('r', Api(name: 'n', version: 'old'));
    await syncAll([a, b]);
    await apis(a).delete('r');
    await apis(a).put('r', Api(name: 'n'));
    await a.$2.stop();
    await a.$1.close();

    final store = await open('a');
    final transport = ZenOfflineTransport(
      () => ZenFolderCloud.start(store, Directory('${root.path}/cloud'), pollEvery: null),
    );
    addTearDown(transport.stop);
    final reopened = (store, transport);
    await apis(reopened).put('r', Api(name: 'm'));
    await syncAll([reopened, b]);

    expectAgreed([reopened, b], Api(name: 'm'));
  });

  test('a delete chosen in a conflict is not undone by writing the record again', () async {
    final a = await device('a');
    final b = await device('b');
    final stale = await device('c');
    await apis(a).put('r', Api(name: 'n', version: 'old'));
    await syncAll([a, b, stale]);
    await apis(a).delete('r');
    await apis(b).put('r', Api(name: 'n', version: 'edited'));
    await syncAll([a, b]);
    expect((await apis(a).resolve('r', null)).isSuccess, isTrue);
    await apis(a).put('r', Api(name: 'n'));
    await syncAll([a, b, stale]);

    expectAgreed([a, b, stale], Api(name: 'n'));
  });

  test('a value kept over a delete does not bring back what the delete had seen', () async {
    final a = await device('a');
    final b = await device('b');
    final stale = await device('c');
    await apis(a).put('r', Api(name: 'n', version: 'old'));
    await syncAll([a, stale]);
    await apis(a).delete('r');
    // B never saw the record: it creates the same id, which the delete never saw either.
    await apis(b).put('r', Api(name: 'm'));
    await syncAll([a, b]);
    expect((await apis(a).resolve('r', Api(name: 'm'))).isSuccess, isTrue);
    await syncAll([a, b, stale]);

    expectAgreed([a, b, stale], Api(name: 'm'));
  });

  // Neither had seen the other's delete, so neither empty field says anything about the other's
  // value: the person is asked.
  test('a value set against an empty field after deletes made apart is a conflict', () async {
    final a = await device('a');
    final b = await device('b');
    await apis(a).put('r', Api(name: 'n', version: 'old'));
    await syncAll([a, b]);
    await apis(a).delete('r');
    await apis(b).delete('r');
    await apis(a).put('r', Api(name: 'n', version: 'new'));
    await apis(b).put('r', Api(name: 'n'));
    await syncAll([a, b]);

    for (final d in [a, b]) {
      expect(apis(d).conflicts().dataOrNull!.single.fields, {_versionField});
    }
  });

  test('a device that only deleted is given no value side', () async {
    final a = await device('a');
    final b = await device('b');
    final c = await device('c');
    await apis(a).put('r', Api(name: 'n', version: 'old'));
    await syncAll([a, b, c]);
    await apis(a).delete('r');
    await syncAll([a, c]);
    await apis(b).delete('r');
    await apis(c).put('r', Api(name: 'm'));
    await syncAll([c, a]);
    await syncAll([b, a, c]);

    for (final d in [a, b, c]) {
      final sides = apis(d).conflicts().dataOrNull!.single.sides;
      expect(
        sides.map((side) => (side.deviceName, side.value?.name)),
        unorderedEquals([('device b', null), ('device c', 'm')]),
        reason: d.$1.deviceName,
      );
    }
  });

  // The empty fields two recreations leave merge into one version that neither write alone had
  // seen, only the two of them together.
  test('nor after the record is written again over two deletes made apart', () async {
    final stores = {for (final name in 'abcde'.split('')) name: await open(name)};
    ZenCollection<Api> of(String name) => stores[name]!.collection('apis', Api.fromBuffer);
    Future<void> deliver(String from, String to) async {
      final payload = stores[from]!.outgoing('apis:r')!.payload;
      await stores[to]!.receive([ZenIncomingRecord('apis:r', payload, null)]);
    }

    await of('a').put('r', Api(name: 'n', version: 'old'));
    for (final other in ['b', 'c', 'd', 'e']) {
      await deliver('a', other);
    }
    for (final name in ['a', 'b', 'e']) {
      await of(name).delete('r');
    }
    await deliver('a', 'c');
    await deliver('b', 'd');
    await of('c').put('r', Api(name: 'm'));
    await of('d').put('r', Api(name: 'm'));
    await deliver('c', 'e');
    await deliver('d', 'e');

    expect(
      of('e')
          .conflicts()
          .dataOrNull!
          .single
          .sides
          .map((side) => (side.deviceName, side.value?.name)),
      unorderedEquals([('device c', 'm'), ('device d', 'm'), ('device e', null)]),
    );
  });

  test('a flag merged by or stays unset when the record is written again', () async {
    final a = await device('a');
    final b = await device('b');
    ZenCollection<Method> methods(Device d) => d.$1.collection(
      'methods',
      Method.fromBuffer,
      mergePolicies: {_streamingField: ZenMergePolicy.or},
    );
    await methods(a).put('r', Method(name: 'n', requestStreaming: true));
    await syncAll([a, b]);
    await methods(a).delete('r');
    await methods(a).put('r', Method(name: 'n'));
    await syncAll([a, b]);

    for (final d in [a, b]) {
      expect(methods(d).conflicts().dataOrNull, isEmpty);
      expect(methods(d).get('r').dataOrNull, Method(name: 'n'));
    }
  });
}
