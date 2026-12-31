import 'dart:io';
import 'dart:typed_data';

import 'package:protobuf/well_known_types/google/protobuf/type.pb.dart';
import 'package:test/test.dart';
import 'package:zen_store/src/zen_proto_fields.dart';
import 'package:zen_store/src/zen_record_state.dart';
import 'package:zen_store/src/zen_store_log.dart';
import 'package:zen_store/zen_store.dart';

// Field stands in for an application's message: `number` (3) holds "when" as an integer,
// `packed` (8) holds a bool and `name` (4) is a field with no policy.
final List<int> key = List.generate(32, (i) => i);

void main() {
  late Directory root;
  setUp(() async => root = await Directory.systemTemp.createTemp('zen_store_convergence_test'));
  tearDown(() async => root.delete(recursive: true));

  Future<ZenStore> device(String deviceName, {String? directory}) async {
    final store = (await ZenStore.open(
      Directory('${root.path}/${directory ?? deviceName}'),
      deviceName: deviceName,
      key: key,
    )).dataOrNull!;
    addTearDown(store.close);
    return store;
  }

  /// What a transport does: hands [from]'s copy of the record to [to].
  Future<void> send(ZenOutgoingRecord from, ZenStore to) async {
    final received = await to.receive([ZenIncomingRecord(from.name, from.payload, null)]);
    expect(received.dataOrNull?.problems, isEmpty);
  }

  /// Sends each of [first] and [second] what the other holds until neither has anything left to
  /// send, which takes a few rounds at most.
  Future<void> settle(ZenStore first, ZenStore second) async {
    var rounds = 0;
    do {
      for (final (from, to) in [(first, second), (second, first)]) {
        final record = from.outgoing('entries:1')!;
        await send(record, to);
        await from.acknowledge([ZenAcknowledgedRecord(record.name, record.payload, null)]);
      }
    } while ((first.unsent.isNotEmpty || second.unsent.isNotEmpty) && ++rounds < 5);

    expect(first.outgoing('entries:1')!.payload, second.outgoing('entries:1')!.payload);
    expect(first.unsent, isEmpty, reason: 'the record is sent again for good');
    expect(second.unsent, isEmpty, reason: 'the record is sent again for good');
  }

  test('a delete that saw the chosen value offers the choice among those it did not', () async {
    ZenCollection<Field> entries(ZenStore store) =>
        store.collection('entries', Field.fromBuffer, mergePolicies: {3: ZenMergePolicy.latest});
    final a = await device('a');
    final b = await device('b');
    final c = await device('c');
    final d = await device('d');
    final e = await device('e');
    for (final store in [a, b, c, d, e]) {
      entries(store);
    }
    await entries(a).put('1', Field(name: 'x'));
    for (final store in [b, c, d]) {
      await send(a.outgoing('entries:1')!, store);
    }
    await entries(a).put('1', Field(name: 'x', number: 9));
    await entries(b).put('1', Field(name: 'x', number: 2));
    await entries(c).put('1', Field(name: 'x', number: 3));
    await send(a.outgoing('entries:1')!, d);
    await entries(d).delete('1');
    // E holds all three values before it learns of the delete, which saw only the 9.
    for (final from in [a, b, c, d]) {
      await send(from.outgoing('entries:1')!, e);
    }

    // The one card with a value is C's, for its unseen 3, and shows the record as it reads.
    final sides = entries(e).conflictFor('1').dataOrNull!.sides;
    final kept = sides.where((side) => side.value != null).single;
    expect(kept.deviceName, 'c');
    expect(kept.value!.number, entries(e).get('1').dataOrNull!.number);
    expect(sides, hasLength(2));
  });

  const cases = {
    'or': (8, ZenMergePolicy.or),
    'earliest': (3, ZenMergePolicy.earliest),
    'latest': (3, ZenMergePolicy.latest),
  };
  for (final MapEntry(key: name, value: (field, policy)) in cases.entries) {
    // `wins` is the value the policy prefers, `loses` the one it gives up.
    final (Field wins, Field loses) = switch (name) {
      'or' => (Field(packed: true), Field(packed: false)),
      'earliest' => (Field(number: 5), Field(number: 10)),
      _ => (Field(number: 10), Field(number: 5)),
    };

    ZenCollection<Field> entries(ZenStore store) =>
        store.collection('entries', Field.fromBuffer, mergePolicies: {field: policy});

    void expectValue(ZenStore store, Field expected) {
      final value = entries(store).get('1').dataOrNull!;
      expect((value.number, value.packed), (expected.number, expected.packed));
      expect(store.conflictCount, 0);
    }

    group(name, () {
      test('a value a later write replaced does not win, whatever order it arrives in', () async {
        final a = await device('a');
        final b = await device('b');
        final c = await device('c');
        for (final store in [a, b, c]) {
          entries(store);
        }

        // C writes the value the policy prefers. A, having seen it, writes the other one. B
        // writes that other one too, having seen neither.
        await entries(c).put('1', wins);
        final fromC = c.outgoing('entries:1')!;
        await send(fromC, a);
        await entries(a).put('1', loses);
        // Proto3 writes no bytes for `false`, so a first write of it records nothing: B clears a
        // flag it set itself.
        if (name == 'or') await entries(b).put('1', wins);
        await entries(b).put('1', loses);
        final fromA = a.outgoing('entries:1')!;
        final fromB = b.outgoing('entries:1')!;

        // C chooses between its own value and B's before it learns that A replaced its own.
        await send(fromB, c);
        expectValue(c, wins);
        await send(fromA, c);
        await send(fromB, a);
        await settle(a, c);
        expectValue(a, loses);
        expectValue(c, loses);

        const orders = [
          [0, 1, 2],
          [0, 2, 1],
          [1, 0, 2],
          [1, 2, 0],
          [2, 0, 1],
          [2, 1, 0],
        ];
        for (final order in orders) {
          final reader = await device('reader', directory: 'reader${order.join()}');
          entries(reader);
          for (final i in order) {
            await send([fromA, fromB, fromC][i], reader);
          }
          expectValue(reader, loses);
        }
      });

      test('writing the value the policy shows is not an edit of the field', () async {
        final a = await device('a');
        final b = await device('b');
        final c = await device('c');
        final d = await device('d');
        for (final store in [a, b, c, d]) {
          entries(store);
        }
        await entries(c).put('1', wins);
        await send(c.outgoing('entries:1')!, a);
        await entries(a).put('1', loses);
        if (name == 'or') await entries(b).put('1', wins);
        await entries(b).put('1', loses);
        await send(c.outgoing('entries:1')!, d);
        await send(b.outgoing('entries:1')!, d);
        expectValue(d, wins);

        // D changes another field, carrying the value it was shown along.
        await entries(d).put('1', wins.deepCopy()..name = 'x');
        await send(a.outgoing('entries:1')!, d);
        expectValue(d, loses);
        expect(entries(d).get('1').dataOrNull!.name, 'x');
      });

      // A, B and C hold the record; then A and B each set the field and C deletes it.
      Future<(ZenStore, ZenStore, ZenStore)> editedAndDeleted() async {
        final a = await device('a');
        final b = await device('b');
        final c = await device('c');
        for (final store in [a, b, c]) {
          entries(store);
        }
        await entries(a).put('1', Field(name: 'x'));
        await send(a.outgoing('entries:1')!, b);
        await send(a.outgoing('entries:1')!, c);
        await entries(a).put('1', wins.deepCopy()..name = 'x');
        if (name == 'or') await entries(b).put('1', wins.deepCopy()..name = 'x');
        await entries(b).put('1', loses.deepCopy()..name = 'x');
        return (a, b, c);
      }

      test('a delete against two values the policy chooses between offers one', () async {
        final (a, b, c) = await editedAndDeleted();
        await entries(c).delete('1');
        await send(a.outgoing('entries:1')!, c);
        await send(b.outgoing('entries:1')!, c);

        final sides = entries(c).conflictFor('1').dataOrNull!.sides;
        final kept = sides.where((side) => side.value != null).single;
        expect((kept.value!.number, kept.value!.packed), (wins.number, wins.packed));
        expect(sides, hasLength(2));
      });

      test('a delete that saw the chosen value still offers the record for the other', () async {
        final (a, b, c) = await editedAndDeleted();
        await send(a.outgoing('entries:1')!, c);
        await entries(c).delete('1');
        await send(b.outgoing('entries:1')!, c);

        final sides = entries(c).conflictFor('1').dataOrNull!.sides;
        expect(sides.where((side) => side.value != null).single.deviceName, 'b');
        expect(sides, hasLength(2));
      });

      test('the choice holds for a record read from disk again', () async {
        final a = await device('a');
        final b = await device('b');
        entries(a);
        entries(b);
        if (name == 'or') await entries(b).put('1', wins);
        await entries(b).put('1', loses);
        await entries(a).put('1', wins);
        await send(b.outgoing('entries:1')!, a);
        await a.close();

        final reopened = await device('a');
        expectValue(reopened, wins);
      });

      test('a record folded at merge time and one that was not end with one value', () async {
        // Earlier versions folded the policy's choice into one version under the joined vector,
        // so two devices can already hold the same writes with different values.
        final joined = const ZenVersionVector().bump('a').bump('b').bump('c');
        Uint8List payload(Field value) => encodePayload(
          ZenRecordState(
            'entries',
            '1',
            policies: const {},
            fields: {
              existenceField: [ZenFieldVersion(joined, 'a', 1, Uint8List(0))],
              field: [ZenFieldVersion(joined, 'a', 1, splitFields(value.writeToBuffer())[field])],
            },
          ),
          const {},
        );

        final a = await device('a');
        final c = await device('c');
        entries(a);
        entries(c);
        await send(ZenOutgoingRecord('entries:1', payload(loses), null), a);
        await send(ZenOutgoingRecord('entries:1', payload(wins), null), c);

        await settle(a, c);
        expectValue(a, wins);
        expectValue(c, wins);
      });
    });
  }

  group('a merge policy on a record written again after a delete', () {
    ZenCollection<Field> entries(ZenStore store) => store.collection(
      'entries',
      Field.fromBuffer,
      mergePolicies: {3: ZenMergePolicy.latest, 8: ZenMergePolicy.or},
    );

    Future<(ZenStore, ZenStore)> pair() async {
      final a = await device('a');
      final b = await device('b');
      entries(a);
      entries(b);
      await entries(a).put('1', Field(name: 'x'));
      await send(a.outgoing('entries:1')!, b);
      return (a, b);
    }

    Future<void> writeAgain(ZenStore store) async {
      await entries(store).delete('1');
      await entries(store).put('1', Field(name: 'x'));
    }

    for (final bFirst in [false, true]) {
      final order = bFirst ? 'B' : 'A';

      test('or keeps a flag set without seeing the delete, $order sending first', () async {
        final (a, b) = await pair();
        await entries(b).put('1', Field(name: 'x', packed: true));
        await writeAgain(a);

        await (bFirst ? settle(b, a) : settle(a, b));

        for (final store in [a, b]) {
          expect(entries(store).conflicts().dataOrNull, isEmpty);
          expect(entries(store).get('1').dataOrNull, Field(name: 'x', packed: true));
        }
      });

      test('latest leaves it to a person, $order sending first', () async {
        final (a, b) = await pair();
        await entries(b).put('1', Field(name: 'x', number: 5));
        await writeAgain(a);

        await (bFirst ? settle(b, a) : settle(a, b));

        for (final store in [a, b]) {
          final conflict = entries(store).conflicts().dataOrNull!.single;
          expect(conflict.fields, {3});
          expect(conflict.sides.map((side) => side.value!.number), unorderedEquals([0, 5]));
        }
      });
    }

    test('no value the delete had seen comes back from a device holding only one', () async {
      final (a, b) = await pair();
      final c = await device('c');
      entries(c);
      // Two versions of the flag made apart: A set and cleared it, B set it.
      await entries(a).put('1', Field(name: 'x', packed: true));
      await entries(a).put('1', Field(name: 'x'));
      await entries(b).put('1', Field(name: 'x', packed: true));
      await send(b.outgoing('entries:1')!, c);
      await send(b.outgoing('entries:1')!, a);
      await writeAgain(a);

      await settle(a, c);

      for (final store in [a, c]) {
        expect(entries(store).conflicts().dataOrNull, isEmpty);
        expect(entries(store).get('1').dataOrNull, Field(name: 'x'));
      }
    });

    test('a delete conflict offers an edit the policy would pass over for an empty field', () {
      // A deleted and wrote the record again, leaving the flag empty; B set it to an explicit
      // false, which `or` ranks level with empty, earlier; C deleted, seeing neither.
      final base = const ZenVersionVector().bump('a');
      final deleted = base.bump('a');
      final record = ZenRecordState(
        'entries',
        '1',
        policies: const {
          'entries': {8: ZenMergePolicy.or},
        },
        fields: {
          existenceField: [
            ZenFieldVersion(base.bump('c'), 'c', 30, null),
            ZenFieldVersion(deleted.bump('a'), 'a', 20, Uint8List(0)),
          ],
          8: [
            ZenFieldVersion(deleted, 'a', 15, null),
            ZenFieldVersion(base.bump('b'), 'b', 10, Uint8List.fromList([0x40, 0])),
          ],
        },
      );

      expect(record.conflictSides.map((side) => side.author), unorderedEquals(['a', 'b', 'c']));
    });
  });
}
