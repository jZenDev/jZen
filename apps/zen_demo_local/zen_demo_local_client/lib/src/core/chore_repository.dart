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

  Future<ZenResult<Chore>> remove(String id) => collection.delete(id);

  /// Applies to the chore as it is *now* only what the person changed between [before] (what the
  /// form showed when it opened) and [after] (what they left), and saves that.
  ///
  /// `ZenCollection.put` counts every field that differs from the stored record as this device's
  /// edit. Saving [after] whole would therefore send back, as a fresh edit, a field another device
  /// changed while the form was open: a silent last-writer-wins. `ZenCollection.update` starts
  /// from the record as it stands in the write's own turn, so a sync or a write queued before this
  /// one keeps every field the person left alone. A field the person did change takes their value,
  /// including over another device's value that arrived while the form was open.
  ///
  /// Fails with [ZenNotFoundError] when the chore was deleted meanwhile, rather than bringing it
  /// back.
  Future<ZenResult<Chore>> edit(Chore before, Chore after) =>
      collection.update(before.id, (current) {
        if (after.title != before.title) current.title = after.title;
        if (after.note != before.note) current.note = after.note;
        if (after.done != before.done) current.done = after.done;
        if (after.priority != before.priority) current.priority = after.priority;
      });
}
