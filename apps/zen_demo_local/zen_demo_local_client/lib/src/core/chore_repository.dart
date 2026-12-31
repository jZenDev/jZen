import 'package:zen_core/zen_core.dart';
import 'package:zen_store/zen_store.dart';

import '../../generated/zen_demo_local/v1/chore.pb.dart';

/// The chore list: one collection in the device's store.
final class ChoreRepository {
  static const String collectionName = 'chores';

  final ZenCollection<Chore> collection;

  ChoreRepository(ZenStore store) : collection = store.collection(collectionName, Chore.fromBuffer);

  /// Every live chore, open ones first, then by title.
  List<Chore> list() {
    final chores = [...(collection.list().dataOrNull ?? const <Chore>[])];
    chores.sort((a, b) {
      if (a.done != b.done) return a.done ? 1 : -1;
      return a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });
    return chores;
  }

  Chore? get(String id) => collection.get(id).dataOrNull;

  Future<ZenResult<Chore>> save(Chore chore) => collection.put(chore.id, chore);

  /// The chore as it is now, to open a form on and to hand back to [edit] or [remove].
  ZenResult<ZenSnapshot<Chore>> open(String id) => collection.snapshot(id);

  /// Saves what the person changed between [opened] (the chore as the form showed it) and [after]
  /// (what they left).
  ///
  /// A field they left alone keeps whatever has arrived since the form opened. A field they
  /// changed that another device also changed since, to another value, is a `ZenConflict` for
  /// them to settle: the save succeeds and the chores screen asks. `ZenCollection.put` would not
  /// do: it counts everything stored when it runs as seen, so the other device's value would be
  /// dropped on every device with nobody asked.
  ///
  /// Fails with [ZenNotFoundError] when the chore was deleted meanwhile, rather than bringing it
  /// back.
  Future<ZenResult<Chore>> edit(ZenSnapshot<Chore> opened, Chore after) =>
      collection.edit(opened, after);

  /// Deletes the chore the form showed as [opened].
  ///
  /// As with [edit], a change another device made since the form opened was not seen by the
  /// person, so it is not deleted with the rest: the chore is left in conflict for them to settle.
  Future<ZenResult<Chore>> remove(ZenSnapshot<Chore> opened) => collection.deleteShown(opened);

  /// Marks the chore done or open again.
  ///
  /// Not an [edit]: done has only two values, so whatever arrived since the list was drawn is
  /// either what the person saw or what they asked for, and there is nothing to ask them.
  Future<ZenResult<Chore>> setDone(String id, {required bool done}) =>
      collection.update(id, (chore) => chore.done = done);
}
