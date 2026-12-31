import 'dart:io';

import 'package:protobuf/well_known_types/google/protobuf/api.pb.dart';
import 'package:protobuf/well_known_types/google/protobuf/type.pbenum.dart';
import 'package:test/test.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_store/zen_store.dart';

// Api stands in for an application's message: `name` is field 1 and `version` field 4.
const int _nameField = 1;

final List<int> key = List.generate(32, (i) => i);

/// `ZenCollection.edit`: what a person changed in a record they were shown, written against the
/// version they were shown (ADR-104).
void main() {
  late Directory root;

  setUp(() async => root = await Directory.systemTemp.createTemp('zen_store_edit_test'));
  tearDown(() async => root.delete(recursive: true));

  Future<ZenStore> open(String name) async {
    final result = await ZenStore.open(
      Directory('${root.path}/$name'),
      deviceName: 'device $name',
      key: key,
    );
    return result.dataOrNull ?? (throw StateError('open failed: ${result.errorOrNull}'));
  }

  ZenCollection<Api> items(ZenStore store, {Map<int, ZenMergePolicy> policies = const {}}) =>
      store.collection('items', Api.fromBuffer, mergePolicies: policies);

  ZenIncomingRecord from(ZenStore store) =>
      ZenIncomingRecord('items:r', store.outgoing('items:r')!.payload, null);

  Future<void> send(ZenStore source, ZenStore target) async {
    expect((await target.receive([from(source)])).dataOrNull?.problems, isEmpty);
  }

  ZenSnapshot<Api> shown(ZenStore store) => items(store).snapshot('r').dataOrNull!;

  /// A and B both hold `r`.
  Future<(ZenStore, ZenStore)> shared([Api? record]) async {
    final a = await open('a');
    final b = await open('b');
    await items(a).put('r', record ?? Api(name: 'Dishes', version: 'v'));
    await send(a, b);
    return (a, b);
  }

  Set<String?> names(ZenStore store) => {
    for (final side in items(store).conflictFor('r').dataOrNull!.sides) side.value?.name,
  };

  test('a value that arrived for a changed field is kept beside it, on both devices', () async {
    final (a, b) = await shared();
    final opened = shown(a);
    await items(b).put('r', Api(name: 'Theirs', version: 'v'));
    await send(b, a);

    final saved = await items(a).edit(opened, opened.value.deepCopy()..name = 'Mine');

    expect(saved.isSuccess, isTrue);
    expect(items(a).conflictFor('r').dataOrNull?.fields, {_nameField});
    expect(names(a), {'Mine', 'Theirs'});
    await send(a, b);
    expect(names(b), {'Mine', 'Theirs'});
    expect(b.outgoing('items:r')!.payload, a.outgoing('items:r')!.payload);
  });

  test('a receive queued ahead of the save is just as much unseen', () async {
    final (a, b) = await shared();
    final opened = shown(a);
    await items(b).put('r', Api(name: 'Theirs', version: 'v'));

    final received = send(b, a);
    final saved = items(a).edit(opened, opened.value.deepCopy()..name = 'Mine');
    await received;

    expect((await saved).isSuccess, isTrue);
    expect(names(a), {'Mine', 'Theirs'});
  });

  test('a value that arrived for a field the person left alone stays', () async {
    final (a, b) = await shared();
    final opened = shown(a);
    await items(b).put('r', Api(name: 'Theirs', version: 'v'));
    await send(b, a);

    await items(a).edit(opened, opened.value.deepCopy()..version = 'v2');

    final now = items(a).get('r').dataOrNull!;
    expect((now.name, now.version), ('Theirs', 'v2'));
    expect(a.conflictCount, 0);
    await send(a, b);
    expect(items(b).get('r').dataOrNull, now);
  });

  test('the same value on both devices is not a conflict', () async {
    final (a, b) = await shared();
    final opened = shown(a);
    await items(b).put('r', Api(name: 'Both', version: 'v'));
    await send(b, a);

    await items(a).edit(opened, opened.value.deepCopy()..name = 'Both');

    expect(a.conflictCount, 0);
    expect(items(a).get('r').dataOrNull?.name, 'Both');
  });

  test('clearing a field another device has changed since is a conflict', () async {
    final (a, b) = await shared();
    final opened = shown(a);
    await items(b).put('r', Api(name: 'Theirs', version: 'v'));
    await send(b, a);

    await items(a).edit(opened, opened.value.deepCopy()..clearName());

    expect(names(a), {'', 'Theirs'});
  });

  test(
    'a value put into a field that was empty when shown does not cover one that arrived',
    () async {
      final (a, b) = await shared(Api(version: 'v'));
      final opened = shown(a);
      await items(b).put('r', Api(name: 'Theirs', version: 'v'));
      await send(b, a);

      await items(a).edit(opened, opened.value.deepCopy()..name = 'Mine');

      expect(names(a), {'Mine', 'Theirs'});
    },
  );

  test("this device's own write made in between is replaced, not disputed", () async {
    final (a, b) = await shared();
    final opened = shown(a);
    await items(a).put('r', Api(name: 'Earlier', version: 'v'));

    await items(a).edit(opened, opened.value.deepCopy()..name = 'Later');

    expect(a.conflictCount, 0);
    expect(items(a).get('r').dataOrNull?.name, 'Later');
    await send(a, b);
    expect(b.conflictCount, 0);
    expect(items(b).get('r').dataOrNull?.name, 'Later');
  });

  test("an own write made after another device's value arrived stands beside the edit", () async {
    final (a, b) = await shared();
    final opened = shown(a);
    await items(b).put('r', Api(name: 'Theirs', version: 'v'));
    await send(b, a);
    await items(a).update('r', (record) => record.name = 'OwnLater');

    await items(a).edit(opened, opened.value.deepCopy()..name = 'Mine');

    expect(names(a), {'Mine', 'OwnLater'});
    await send(a, b);
    expect(names(b), {'Mine', 'OwnLater'});
  });

  test("an own write of another field does not count another device's value as seen", () async {
    final (a, b) = await shared();
    final opened = shown(a);
    await items(b).put('r', Api(name: 'Theirs', version: 'v'));
    await send(b, a);
    await items(a).update('r', (record) => record.version = 'v2');

    await items(a).edit(opened, opened.value.deepCopy()..name = 'Mine');

    expect(names(a), {'Mine', 'Theirs'});
    await send(a, b);
    expect(names(b), {'Mine', 'Theirs'});
  });

  test('a later write sees the edit and replaces it without asking', () async {
    final (a, b) = await shared();
    final opened = shown(a);
    await items(b).put('r', Api(name: 'Dishes', version: 'b'));
    await send(b, a);
    await items(a).edit(opened, opened.value.deepCopy()..name = 'Mine');

    await items(a).update('r', (record) => record.name = 'After');
    await send(a, b);

    expect((a.conflictCount, b.conflictCount), (0, 0));
    expect(items(b).get('r').dataOrNull, Api(name: 'After', version: 'b'));
  });

  test("a field's merge policy settles what arrived in between", () async {
    final a = await open('a');
    final b = await open('b');
    // Field 7, `syntax`, is an enum: a number, which `latest` can order.
    const latest = {7: ZenMergePolicy.latest};
    final ofA = items(a, policies: latest);
    final ofB = items(b, policies: latest);
    await ofA.put('r', Api(name: 'r'));
    await send(a, b);
    final opened = ofA.snapshot('r').dataOrNull!;
    await ofB.put('r', Api(name: 'r', syntax: Syntax.SYNTAX_EDITIONS));
    await send(b, a);

    await ofA.edit(opened, opened.value.deepCopy()..syntax = Syntax.SYNTAX_PROTO3);

    expect(a.conflictCount, 0);
    expect(ofA.get('r').dataOrNull?.syntax, Syntax.SYNTAX_EDITIONS);
    await send(a, b);
    expect(ofB.get('r').dataOrNull, ofA.get('r').dataOrNull);
  });

  test('a snapshot changed in place is still an edit', () async {
    final (a, _) = await shared();
    final opened = shown(a);
    opened.value.name = 'Mine';

    await items(a).edit(opened, opened.value);

    expect(items(a).get('r').dataOrNull?.name, 'Mine');
  });

  test('a record deleted since the snapshot is not brought back', () async {
    final (a, b) = await shared();
    final opened = shown(a);
    await items(b).delete('r');
    await send(b, a);

    final saved = await items(a).edit(opened, opened.value.deepCopy()..name = 'Mine');

    expect(saved.errorOrNull, isA<ZenNotFoundError>());
    expect(items(a).get('r').errorOrNull, isA<ZenNotFoundError>());
  });

  test('a record in conflict refuses the edit', () async {
    final (a, b) = await shared();
    final opened = shown(a);
    await items(a).put('r', Api(name: 'Ours', version: 'v'));
    await items(b).put('r', Api(name: 'Theirs', version: 'v'));
    await send(b, a);

    final saved = await items(a).edit(opened, opened.value.deepCopy()..name = 'Mine');

    expect(saved.errorOrNull, isA<ZenConflictError>());
    expect(names(a), {'Ours', 'Theirs'});
  });

  test('a snapshot of another store or collection is refused', () async {
    final (a, b) = await shared();
    final opened = shown(a);

    final elsewhere = await items(b).edit(opened, Api(name: 'Mine'));
    final other = await a.collection('others', Api.fromBuffer).edit(opened, Api(name: 'Mine'));

    expect(elsewhere.errorOrNull, isA<ZenValidationError>());
    expect(other.errorOrNull, isA<ZenValidationError>());
    expect(items(b).get('r').dataOrNull?.name, 'Dishes');
  });

  group('a delete of a record as it was shown', () {
    test('leaves a change that arrived in between for a person, on both devices', () async {
      final (a, b) = await shared();
      final opened = shown(a);
      await items(b).put('r', Api(name: 'Theirs', version: 'v'));
      await send(b, a);

      final deleted = await items(a).deleteShown(opened);

      expect(deleted.dataOrNull?.name, 'Theirs');
      final conflict = items(a).conflictFor('r').dataOrNull!;
      expect(conflict.isDeleteConflict, isTrue);
      expect(names(a), {null, 'Theirs'});
      // The rest of the record is still there to keep.
      expect(items(a).get('r').dataOrNull, Api(name: 'Theirs', version: 'v'));
      await send(a, b);
      expect(names(b), {null, 'Theirs'});
      expect(b.outgoing('items:r')!.payload, a.outgoing('items:r')!.payload);
    });

    test('a receive queued ahead of it is just as much unseen', () async {
      final (a, b) = await shared();
      final opened = shown(a);
      await items(b).put('r', Api(name: 'Theirs', version: 'v'));

      final received = send(b, a);
      final deleted = items(a).deleteShown(opened);
      await received;

      expect((await deleted).isSuccess, isTrue);
      expect(names(a), {null, 'Theirs'});
    });

    test('deletes without asking when nothing else arrived', () async {
      final (a, b) = await shared();
      final opened = shown(a);
      // This device's own write in between is its own to delete.
      await items(a).put('r', Api(name: 'Earlier', version: 'v'));

      await items(a).deleteShown(opened);

      expect(a.conflictCount, 0);
      expect(items(a).get('r').errorOrNull, isA<ZenNotFoundError>());
      await send(a, b);
      expect(b.conflictCount, 0);
      expect(items(b).get('r').errorOrNull, isA<ZenNotFoundError>());
      // The deleting device keeps no more of the record than the one that received the delete.
      expect(b.outgoing('items:r')!.payload, a.outgoing('items:r')!.payload);
    });

    test('a record deleted or in conflict by then is left as it is', () async {
      final (a, b) = await shared();
      final opened = shown(a);
      await items(a).put('r', Api(name: 'Ours', version: 'v'));
      await items(b).put('r', Api(name: 'Theirs', version: 'v'));
      await send(b, a);

      expect((await items(a).deleteShown(opened)).errorOrNull, isA<ZenConflictError>());
      expect(names(a), {'Ours', 'Theirs'});

      await items(a).resolve('r', null);
      expect((await items(a).deleteShown(opened)).errorOrNull, isA<ZenNotFoundError>());
    });

    test('a snapshot of another store is refused', () async {
      final (a, b) = await shared();
      final opened = shown(a);

      expect((await items(b).deleteShown(opened)).errorOrNull, isA<ZenValidationError>());
      expect(items(b).get('r').dataOrNull?.name, 'Dishes');
    });
  });

  test('there is no snapshot of a record that is not there', () async {
    final store = await open('a');

    expect(items(store).snapshot('r').errorOrNull, isA<ZenNotFoundError>());
  });

  test('the conflict an edit leaves is there after a restart', () async {
    final (a, b) = await shared();
    final opened = shown(a);
    await items(b).put('r', Api(name: 'Theirs', version: 'v'));
    await send(b, a);
    await items(a).edit(opened, opened.value.deepCopy()..name = 'Mine');
    await a.close();

    final again = await open('a');

    expect(names(again), {'Mine', 'Theirs'});
  });
}
