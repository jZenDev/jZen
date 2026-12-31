import 'dart:io';
import 'dart:typed_data';

import 'package:protobuf/well_known_types/google/protobuf/api.pb.dart';
import 'package:protobuf/well_known_types/google/protobuf/source_context.pb.dart';
import 'package:test/test.dart';
import 'package:zen_store/src/zen_record_state.dart';
import 'package:zen_store/src/zen_store_log.dart';
import 'package:zen_store/zen_store.dart';

/// Devices holding the same record state must encode the same bytes: `ZenStore.receive` compares
/// encoded payloads to decide whether to send a record again, so two orders of one state make two
/// devices send it back and forth for good.
void main() {
  group('versions that share their author and millisecond', () {
    ZenFieldVersion version(Map<String, int> vector, List<int>? bytes) => ZenFieldVersion(
      ZenVersionVector(vector),
      'phone',
      3000,
      bytes == null ? null : Uint8List.fromList(bytes),
    );

    /// The payload of a record whose field 1 lists [versions] in the order given.
    Uint8List encoded(List<ZenFieldVersion> versions) => encodePayload(
      ZenRecordState('items', '1', policies: const {}, fields: {1: versions}),
      const {'phone': 'Phone'},
    );

    final cases = {
      'holding different values': [
        version({'laptop': 1, 'phone': 1}, [1]),
        version({'phone': 2}, [2]),
      ],
      'one of them unset': [
        version({'laptop': 1, 'phone': 1}, [1]),
        version({'phone': 2}, null),
      ],
      // A third value keeps the two equal ones from merging into one.
      'holding one value': [
        version({'laptop': 1, 'phone': 1}, [1]),
        version({'phone': 2}, [1]),
        version({'phone': 1, 'tablet': 1}, [2]),
      ],
    };

    for (final MapEntry(key: name, value: versions) in cases.entries) {
      test('$name, encode the same bytes in any order', () {
        expect(mergeVersions(versions), hasLength(versions.length), reason: 'all of them survive');
        expect(encoded(versions.reversed.toList()), encoded(versions));
      });
    }
  });

  group('two stores', () {
    late Directory root;
    var clock = 1000;

    setUp(() async => root = await Directory.systemTemp.createTemp('zen_store_canonical'));
    tearDown(() async => root.delete(recursive: true));

    Future<ZenStore> open(String name) async {
      final store = (await ZenStore.open(
        Directory('${root.path}/$name'),
        deviceName: name,
        key: List.generate(32, (i) => i),
        now: () => clock,
      )).dataOrNull!;
      addTearDown(store.close);
      return store;
    }

    ZenCollection<Api> items(ZenStore store) => store.collection('items', Api.fromBuffer);

    Future<void> sync(ZenStore store) async {
      final cloud = (await ZenFolderCloud.start(
        store,
        Directory('${root.path}/cloud'),
        pollEvery: null,
      )).dataOrNull!;
      await cloud.syncNow();
      await cloud.stop();
    }

    Future<void> syncAll(List<ZenStore> stores) async {
      for (var round = 0; round < 3; round++) {
        for (final store in stores) {
          await sync(store);
        }
      }
    }

    Future<void> put(ZenStore store, String group, {required int at}) async {
      clock = at;
      final value = Api(
        name: 'Groceries',
        sourceContext: SourceContext(fileName: group),
      );
      expect((await items(store).put('1', value)).errorOrNull, isNull);
    }

    test('stop sending a record they both hold in full', () async {
      final laptop = await open('Laptop');
      final phone = await open('Phone');
      await put(laptop, 'wallet -1000', at: 1000);
      await syncAll([laptop, phone]);
      // Both make the same change, the laptop merges the two into one version attributed to the
      // phone, and the phone, not having received that, changes it again in the same millisecond.
      await put(laptop, 'bank -1000', at: 2000);
      await put(phone, 'bank -1000', at: 3000);
      await sync(phone);
      await sync(laptop);
      await put(phone, 'bank -1800', at: 3000);

      await syncAll([laptop, phone]);

      expect(
        laptop.outgoing('items:1')!.payload,
        phone.outgoing('items:1')!.payload,
        reason: 'one state, one encoding',
      );
      expect(laptop.unsent, isEmpty);
      expect(phone.unsent, isEmpty);
    });

    /// What a transport does with one record: hands [payload] to [to].
    Future<void> deliver(List<int> payload, ZenStore to) async {
      final report = await to.receive([
        ZenIncomingRecord('items:1', Uint8List.fromList(payload), null),
      ]);
      expect(report.errorOrNull, isNull);
    }

    Uint8List payloadOf(ZenStore store) => store.outgoing('items:1')!.payload;

    test('settle on one attribution of a change they merged in different orders', () async {
      final laptop = await open('Laptop');
      final phone = await open('Phone');
      final tablet = await open('Tablet');
      await put(tablet, 'wallet -1000', at: 100);
      await deliver(payloadOf(tablet), laptop);
      await deliver(payloadOf(tablet), phone);
      // Phone and tablet make one change apart; the tablet's clock runs ahead. The laptop, having
      // seen the tablet's, changes the value and back, so its write replaces the tablet's.
      await put(tablet, 'bank -1000', at: 5000);
      await put(phone, 'bank -1000', at: 1000);
      await deliver(payloadOf(tablet), laptop);
      await put(laptop, 'safe -1000', at: 2000);
      await put(laptop, 'bank -1000', at: 2001);
      final fromLaptop = payloadOf(laptop);

      // The tablet merges the phone's first, the laptop's second; the laptop only the phone's.
      await deliver(payloadOf(phone), tablet);
      await deliver(fromLaptop, tablet);
      await deliver(payloadOf(phone), laptop);
      for (var round = 0; round < 3; round++) {
        await deliver(payloadOf(tablet), laptop);
        await deliver(payloadOf(laptop), tablet);
      }

      expect(payloadOf(laptop), payloadOf(tablet), reason: 'one state, one encoding');
      expect(laptop.unsent, isEmpty);
      expect(tablet.unsent, isEmpty);
    });
  });
}
