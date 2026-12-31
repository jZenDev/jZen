import 'package:meta/meta.dart';
import 'package:protobuf/protobuf.dart';

import 'zen_collection.dart' show ZenCollection;
import 'zen_record_state.dart';
import 'zen_store.dart';

/// A record as it was at one moment: what to show a person who is about to edit it, and what
/// [ZenCollection.edit] and [ZenCollection.deleteShown] write against.
///
/// Take it when a form opens and hand the same one back when the form is saved or the record
/// deleted from it. It does not follow later changes.
@immutable
final class ZenSnapshot<T extends GeneratedMessage> {
  /// The record's collection.
  final String collection;

  /// The record's id.
  final String id;

  /// The record as it was read. Changing this copy does not change what [ZenCollection.edit]
  /// compares with: fill the form from it, or pass a changed deep copy back.
  final T value;

  /// The store it was read from.
  @internal
  final ZenStore store;

  /// The record's versions as they were read, which no one else holds.
  @internal
  final ZenRecordState record;

  /// Use [ZenCollection.snapshot].
  @internal
  const ZenSnapshot.internal(this.store, this.collection, this.id, this.value, this.record);
}
