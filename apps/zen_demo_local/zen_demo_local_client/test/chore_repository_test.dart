import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_store/zen_store.dart';

import 'package:zen_demo_local_client/generated/zen_demo_local/v1/chore.pb.dart';
import 'package:zen_demo_local_client/src/core/chore_repository.dart';

void main() {
  late Directory root;
  late ZenStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('zen_demo_local_repo');
    store = (await ZenStore.open(root, deviceName: 'Test', key: List.filled(32, 1))).dataOrNull!;
  });

  tearDown(() async {
    await store.close();
    await root.delete(recursive: true);
  });

  test('open chores come first, then by title regardless of case', () async {
    final chores = ChoreRepository(store);
    await chores.save(Chore(id: 'a', title: 'zebra', done: true));
    await chores.save(Chore(id: 'b', title: 'banana'));
    await chores.save(Chore(id: 'c', title: 'Apple'));

    expect(chores.list().map((c) => c.title), ['Apple', 'banana', 'zebra']);
  });

  test('a removed chore is gone from the list', () async {
    final chores = ChoreRepository(store);
    await chores.save(Chore(id: 'a', title: 'Dishes'));
    await chores.remove(chores.open('a').dataOrNull!);

    expect(chores.list(), isEmpty);
    expect(chores.get('a'), isNull);
  });

  test('an edit applies only what changed to the chore as it is now', () async {
    final chores = ChoreRepository(store);
    await chores.save(Chore(id: 'a', title: 'Dishes', note: 'old'));
    final opened = chores.open('a').dataOrNull!;
    // Meanwhile (a sync) the priority changed in the store.
    await chores.save(opened.value.deepCopy()..priority = Priority.PRIORITY_HIGH);

    await chores.edit(opened, opened.value.deepCopy()..note = 'new');

    final now = chores.get('a')!;
    expect(now.note, 'new');
    expect(now.priority, Priority.PRIORITY_HIGH);
  });

  test('an edit of a chore that is gone fails instead of making it again', () async {
    final chores = ChoreRepository(store);
    await chores.save(Chore(id: 'a', title: 'Dishes'));
    final opened = chores.open('a').dataOrNull!;
    await chores.collection.delete('a');

    final result = await chores.edit(opened, opened.value.deepCopy()..note = 'x');

    expect(result.errorOrNull, isA<ZenNotFoundError>());
    expect(chores.get('a'), isNull);
  });

  test('marking done a chore already marked done meanwhile asks nothing', () async {
    final otherRoot = await Directory.systemTemp.createTemp('zen_demo_local_repo_other');
    final otherStore = (await ZenStore.open(
      otherRoot,
      deviceName: 'Other',
      key: List.filled(32, 1),
    )).dataOrNull!;
    addTearDown(() async {
      await otherStore.close();
      await otherRoot.delete(recursive: true);
    });
    final chores = ChoreRepository(store);
    final others = ChoreRepository(otherStore);
    await chores.save(Chore(id: 'a', title: 'Dishes'));
    await otherStore.receive([_sent(store, 'chores:a')]);
    await others.setDone('a', done: true);

    final received = store.receive([_sent(otherStore, 'chores:a')]);
    final marked = chores.setDone('a', done: true);
    await received;

    expect((await marked).isSuccess, isTrue);
    expect(chores.get('a')!.done, isTrue);
    expect(store.conflictCount, 0);
  });

  test('an edit keeps what a write queued ahead of it changed', () async {
    final chores = ChoreRepository(store);
    await chores.save(Chore(id: 'a', title: 'Dishes', note: 'old'));
    final opened = chores.open('a').dataOrNull!;

    final other = chores.save(opened.value.deepCopy()..priority = Priority.PRIORITY_HIGH);
    final edit = chores.edit(opened, opened.value.deepCopy()..note = 'new');
    expect((await other).isSuccess, isTrue);
    expect((await edit).isSuccess, isTrue);

    final now = chores.get('a')!;
    expect(now.note, 'new');
    expect(now.priority, Priority.PRIORITY_HIGH);
  });

  test('an edit keeps what a sync queued ahead of it brought', () async {
    final otherRoot = await Directory.systemTemp.createTemp('zen_demo_local_repo_other');
    final otherStore = (await ZenStore.open(
      otherRoot,
      deviceName: 'Other',
      key: List.filled(32, 1),
    )).dataOrNull!;
    addTearDown(() async {
      await otherStore.close();
      await otherRoot.delete(recursive: true);
    });
    final chores = ChoreRepository(store);
    final others = ChoreRepository(otherStore);
    await chores.save(Chore(id: 'a', title: 'Dishes', note: 'old'));
    final opened = chores.open('a').dataOrNull!;
    await otherStore.receive([_sent(store, 'chores:a')]);
    await others.save(opened.value.deepCopy()..priority = Priority.PRIORITY_HIGH);

    final received = store.receive([_sent(otherStore, 'chores:a')]);
    final edit = chores.edit(opened, opened.value.deepCopy()..note = 'new');
    expect((await received).dataOrNull?.problems, isEmpty);
    expect((await edit).isSuccess, isTrue);

    final now = chores.get('a')!;
    expect(now.note, 'new');
    expect(now.priority, Priority.PRIORITY_HIGH);
    expect(store.conflictCount, 0);
  });

  test('an edit queued behind a delete fails instead of making the chore again', () async {
    final chores = ChoreRepository(store);
    await chores.save(Chore(id: 'a', title: 'Dishes'));
    final opened = chores.open('a').dataOrNull!;

    final removed = chores.collection.delete('a');
    final edit = chores.edit(opened, opened.value.deepCopy()..note = 'x');
    expect((await removed).isSuccess, isTrue);

    expect((await edit).errorOrNull, isA<ZenNotFoundError>());
    expect(chores.get('a'), isNull);
  });
}

ZenIncomingRecord _sent(ZenStore from, String name) =>
    ZenIncomingRecord(name, from.outgoing(name)!.payload, null);
