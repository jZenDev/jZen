import 'dart:io';

import 'package:protobuf/protobuf.dart';
import 'package:protobuf/well_known_types/google/protobuf/api.pb.dart';
import 'package:protobuf/well_known_types/google/protobuf/duration.pb.dart' as pb;
import 'package:test/test.dart';
import 'package:zen_store/testing.dart';
import 'package:zen_store/zen_store.dart';

// Three well-known messages stand in for an application's, one per field type: a string
// (`Api.version`, 4), a bool (`Method.requestStreaming`, 3) and an int64 (`Duration.seconds`, 1).
const int _versionField = 4;
const int _streamingField = 3;
const int _secondsField = 1;

final List<int> key = List.generate(32, (i) => i);

typedef Device = (ZenStore, ZenSyncTransport);

void main() {
  late Directory root;

  setUp(() async => root = await Directory.systemTemp.createTemp('zen_store_stated_test'));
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
    for (var round = 0; round < 2; round++) {
      for (final (_, cloud) in devices) {
        await cloud.syncNow();
      }
    }
  }

  ZenCollection<Api> apis(ZenStore store) => store.collection('apis', Api.fromBuffer);

  for (final bFirst in [false, true]) {
    group('record r created apart, ${bFirst ? 'B' : 'A'} syncing first', () {
      late Device a;
      late Device b;

      setUp(() async {
        a = await device('a');
        b = await device('b');
      });

      Future<void> sync() => syncAll(bFirst ? [b, a] : [a, b]);

      /// A creates `r` with [set], B creates it empty and states [field]; both must then hold one
      /// conflict on that field, between A's value and unset.
      Future<void> expectConflict<T extends GeneratedMessage>(
        T Function(List<int>) decode,
        T set,
        T empty,
        int field,
      ) async {
        ZenCollection<T> records(Device d) => d.$1.collection('records', decode);
        await records(a).put('r', set);
        await records(b).put('r', empty, stated: {field});
        await sync();

        for (final d in [a, b]) {
          final conflict = records(d).conflicts().dataOrNull!.single;
          expect(conflict.fields, {field});
          expect(conflict.isDeleteConflict, isFalse);
          expect(
            conflict.sides.map((side) => side.value!.getField(field)),
            unorderedEquals([set.getField(field), empty.getField(field)]),
          );
        }
      }

      test('a string against a stated absence is a conflict', () async {
        await expectConflict(Api.fromBuffer, Api(version: 'x'), Api(name: ''), _versionField);
      });

      test('a bool against a stated false is a conflict', () async {
        await expectConflict(
          Method.fromBuffer,
          Method(requestStreaming: true),
          Method(requestStreaming: false),
          _streamingField,
        );
      });

      test('an int64 against a stated zero is a conflict', () async {
        await expectConflict(
          pb.Duration.fromBuffer,
          pb.Duration()..seconds += 100,
          pb.Duration(),
          _secondsField,
        );
      });

      test('two stated absences agree', () async {
        await apis(a.$1).put('r', Api(name: 'n'), stated: {_versionField});
        await apis(b.$1).put('r', Api(name: 'n'), stated: {_versionField});
        await sync();

        for (final d in [a, b]) {
          expect(apis(d.$1).conflicts().dataOrNull, isEmpty);
          expect(apis(d.$1).get('r').dataOrNull, Api(name: 'n'));
        }
      });

      test('an absence nobody stated takes the other value', () async {
        await apis(a.$1).put('r', Api(version: 'x'));
        await apis(b.$1).put('r', Api());
        await sync();

        for (final d in [a, b]) {
          expect(apis(d.$1).conflicts().dataOrNull, isEmpty);
          expect(apis(d.$1).get('r').dataOrNull?.version, 'x');
        }
      });

      test('a value set after the statement was seen replaces it', () async {
        await apis(a.$1).put('r', Api(name: 'n'));
        await apis(b.$1).put('r', Api(name: 'n'), stated: {_versionField});
        await sync();
        await apis(a.$1).put('r', Api(name: 'n', version: 'x'));
        await sync();

        for (final d in [a, b]) {
          expect(apis(d.$1).conflicts().dataOrNull, isEmpty);
          expect(apis(d.$1).get('r').dataOrNull?.version, 'x');
        }
      });

      test('a batch states fields as a put does', () async {
        await apis(a.$1).put('r', Api(version: 'x'));
        final batch = ZenBatch()..put(apis(b.$1), 'r', Api(), stated: {_versionField});
        expect((await b.$1.writeAll(batch)).isSuccess, isTrue);
        await sync();

        for (final d in [a, b]) {
          expect(apis(d.$1).conflicts().dataOrNull!.single.fields, {_versionField});
        }
      });
    });
  }

  test('a stated absence survives closing and reopening the store', () async {
    final (a, cloudA) = await device('a');
    final (b, cloudB) = await device('b');
    await apis(b).put('r', Api(), stated: {_versionField});
    await cloudB.stop();
    await b.close();

    final reopened = await open('b');
    final again = ZenOfflineTransport(
      () => ZenFolderCloud.start(reopened, Directory('${root.path}/cloud'), pollEvery: null),
    );
    addTearDown(again.stop);
    await apis(a).put('r', Api(version: 'x'));
    await syncAll([(a, cloudA), (reopened, again)]);

    for (final store in [a, reopened]) {
      expect(apis(store).conflicts().dataOrNull!.single.fields, {_versionField});
    }
  });

  test('the stated numbers are those given when the write was asked for', () async {
    final store = await open('a');
    final records = apis(store);
    final stated = {_versionField};
    final batch = ZenBatch()..put(records, 'batched', Api(), stated: stated);
    final put = records.put('put', Api(), stated: stated);
    stated.clear();
    await put;
    await store.writeAll(batch);

    final other = await open('b');
    await apis(other).put('put', Api(version: 'x'));
    await apis(other).put('batched', Api(version: 'x'));
    for (final id in ['put', 'batched']) {
      final name = 'apis:$id';
      await store.receive([ZenIncomingRecord(name, other.outgoing(name)!.payload, null)]);
    }

    expect(records.conflicts().dataOrNull!.map((conflict) => conflict.id), ['batched', 'put']);
  });

  test('a number that is not a field of the message is refused', () async {
    final records = apis(await open('a'));

    expect(() => records.put('r', Api(), stated: {99}), throwsArgumentError);
    expect(() => ZenBatch().put(records, 'r', Api(), stated: {99}), throwsArgumentError);
    expect(records.list().dataOrNull, isEmpty);
  });
}
