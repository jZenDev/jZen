import 'package:meta/meta.dart';

/// A record two devices changed in ways that cannot both be kept, waiting for a person to decide.
///
/// The store never decides one. Edits to different fields merge on their own, and so do equal
/// edits; what is left is either one field set to different values on two devices, or a delete on
/// one device and an edit on another. Every side is kept on disk and on every device until
/// `ZenCollection.resolve` is called, and until then the record refuses `put`, `edit`, `update`,
/// `delete` and `deleteShown` — so a conflict cannot be settled by accident, by whichever screen
/// happens to save next.
@immutable
final class ZenConflict<T> {
  /// The record's collection.
  final String collection;

  /// The record's id.
  final String id;

  /// Every version in dispute: between them, each surviving value of each field in [fields], each
  /// delete, and each edit a delete had not seen — save a field left empty that a write saying the
  /// record exists had since seen, which gets no side of its own. A field its merge policy chooses
  /// for counts one such edit, the choice among them. Devices holding the same state answer the
  /// same sides.
  ///
  /// Ordered newest first by the latest disputed write each side stands for. That is not always
  /// the order of [ZenConflictSide.at], which for a device with one side is its last write to the
  /// record, disputed or not.
  ///
  /// Usually one side per device that took part. **A device can have several**
  /// ([ZenConflictSide.device] repeats), when:
  ///
  /// - two devices set a field to the same value, one merged the two into one version under the
  ///   other's name, and that other device changed the field again before receiving the merge:
  ///   both values are under its name;
  /// - a device edited a field, another edited it without having seen that, and the first then
  ///   deleted the record: it has a delete side, and a value side with the edit it deleted, where
  ///   that is still held;
  /// - two devices deleted the record, one merged the two deletes into one under the other's name,
  ///   and that other device wrote the record again before receiving the merge: it has a value
  ///   side and a delete side.
  ///
  /// So never index sides by device, and never take the number of sides for the number of devices.
  /// To ask whether the sides agree about something, compare the values of all of them.
  final List<ZenConflictSide<T>> sides;

  /// The proto field numbers set to different values on different devices; empty when the
  /// conflict is only a delete against an edit.
  final Set<int> fields;

  /// Whether one side deleted the record while another edited it.
  final bool isDeleteConflict;

  /// Creates a conflict; the store builds these.
  const ZenConflict({
    required this.collection,
    required this.id,
    required this.sides,
    required this.fields,
    required this.isDeleteConflict,
  });

  @override
  String toString() => 'ZenConflict($collection/$id, fields: $fields, sides: $sides)';
}

/// One version a [ZenConflict] is between, and the device it is attributed to.
@immutable
final class ZenConflictSide<T> {
  /// The device's id.
  final String device;

  /// The name a person knows the device by, as that device gave it.
  final String deviceName;

  /// When that device wrote it, by its own clock — for showing, never deciding. For a device with
  /// one side, its last write to the record; for one with several, the write that sets this side
  /// apart (two sides can still share a time).
  final DateTime at;

  /// The record with this side's values of the disputed fields, or null when this side is a
  /// delete. A disputed field this device did not write is shown from its latest version.
  final T? value;

  /// Creates a side; the store builds these.
  const ZenConflictSide({
    required this.device,
    required this.deviceName,
    required this.at,
    required this.value,
  });

  /// Whether this side is a delete.
  bool get isDelete => value == null;

  @override
  String toString() => '$deviceName at $at: ${isDelete ? 'deleted' : value}';
}
