import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:protobuf/protobuf.dart';
import 'package:zen_core/zen_core.dart';

import 'zen_batch.dart' show ZenBatch;
import 'zen_conflict.dart';
import 'zen_proto_fields.dart';
import 'zen_record_state.dart';
import 'zen_snapshot.dart';
import 'zen_storage_error.dart';
import 'zen_store.dart';

/// The records of one kind in a [ZenStore], read and written as the proto message [T].
///
/// Every call answers with a [ZenResult], as `ZenClient` does, so a repository written against a
/// server can keep its shape when it is pointed at a store instead. Reads come from memory and
/// are synchronous; a write's future completes once it is on disk.
///
/// A record in conflict ([conflicts]) is still read — with each disputed field taken from its
/// latest version, so nothing disappears from a screen — but it refuses [put], [edit], [update],
/// [delete] and [deleteShown] with a [ZenConflictError] until [resolve] settles it.
final class ZenCollection<T extends GeneratedMessage> {
  final ZenStore _store;
  final T Function(List<int> bytes) _decode;
  final ZenPresence _explicitPresence;

  /// The collection's name, the same on every device.
  final String name;

  /// Use [ZenStore.collection].
  @internal
  ZenCollection.internal(this._store, this.name, this._decode, this._explicitPresence);

  /// [value]'s top-level fields as the store versions them: proto3 implicit-presence fields at
  /// their default are left out ([splitMessage]).
  @internal
  Map<int, Uint8List> fieldsOf(T value) => splitMessage(value, _explicitPresence);

  /// Every field number of [value]'s message, which a write bringing a deleted record back speaks
  /// for ([ZenRecordState.write]).
  @internal
  Set<int> declaredFields(T value) => value.info_.fieldInfo.keys.toSet();

  /// An unchangeable copy of [stated], taken when the write is asked for, not when it runs.
  /// Throws an [ArgumentError] for a number that is not a field of [value]'s message.
  @internal
  Set<int> statedFields(T value, Set<int> stated) {
    for (final tag in stated) {
      if (value.info_.fieldInfo[tag] == null) {
        throw ArgumentError.value(
          tag,
          'stated',
          'the message ${value.info_.qualifiedMessageName} has no field $tag',
        );
      }
    }
    return Set.unmodifiable(stated);
  }

  /// [fields] (from [fieldsOf]) with every field that means what the stored record already holds
  /// replaced by the stored bytes, so that it is not an edit.
  ///
  /// A record written before presence was normalised (before a nested message's defaults were
  /// left out, say) holds bytes that differ from what [fieldsOf] gives now for the same value;
  /// compared as they are, a read-modify-write of one field would version the others as well, and
  /// conflict with a device that has not changed. The stored record is read through [fieldsOf]
  /// and a field equal to its normalised form is left as stored.
  @internal
  Map<int, Uint8List> reconcile(Map<int, Uint8List> fields, ZenRecordState? current) {
    if (current == null || current.isDeleted) return fields;
    final Map<int, Uint8List> normalised;
    try {
      normalised = fieldsOf(_decode(current.visibleBytes()));
    } on InvalidProtocolBufferException {
      // Not a swallowed failure: this only decides what counts as unchanged. An unreadable stored
      // record is about to be overwritten by this very write, the worst case is the old
      // behaviour (every field versioned), and [get] and [list] still surface the decode error
      // to anything that reads the record.
      return fields;
    }
    final out = {...fields};
    for (final field in current.fields.keys) {
      if (field == existenceField) continue;
      final stored = current.resolved(field)?.bytes;
      if (stored == null) continue;
      if (_sameBytes(fields[field], normalised[field])) out[field] = stored;
    }
    return out;
  }

  static bool _sameBytes(Uint8List? a, Uint8List? b) {
    if (a == null || b == null) return a == b;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// [expect] as a check the store runs against the record as it stands when a write takes its
  /// turn: the decoded record, or null when it is absent or deleted. Null when there is no
  /// [expect].
  @internal
  ZenError? Function(ZenRecordState? current)? checkFor(ZenError? Function(T? current)? expect) {
    if (expect == null) return null;
    return (current) {
      if (current == null || current.isDeleted) return expect(null);
      return switch (_read(current.id, current.visibleBytes())) {
        ZenSuccess(:final data) => expect(data),
        ZenFailure(:final error) => error,
      };
    };
  }

  /// The store this collection is a view of, which a [ZenBatch] checks against the one it is
  /// written to.
  @internal
  ZenStore get owner => _store;

  /// The record [id], or a [ZenNotFoundError] if it does not exist or was deleted.
  ZenResult<T> get(String id) {
    final record = _store.recordFor(name, id);
    if (record == null || record.isDeleted) return ZenResult.err(_notFound(id));
    return _read(id, record.visibleBytes());
  }

  /// Every record in the collection, ordered by id.
  ZenResult<List<T>> list() {
    final values = <T>[];
    for (final record in _store.recordsIn(name)) {
      if (record.isDeleted) continue;
      switch (_read(record.id, record.visibleBytes())) {
        case ZenSuccess(:final data):
          values.add(data);
        case ZenFailure(:final error):
          return ZenResult.err(error);
      }
    }
    return ZenResult.ok(values);
  }

  /// Creates or replaces the record [id] with [value], and returns [value].
  ///
  /// Only the fields that differ from the stored record count as this device's edit, which is
  /// what lets another device's edit to a different field survive the next sync. A proto3
  /// field set to its default counts as unset ([ZenStore.collection]'s `explicitPresence`).
  ///
  /// [expect], if given, runs inside the write's turn — after everything queued before it, a
  /// sync's `receive` included — with the record as it stands then (null when absent or
  /// deleted); a [ZenError] it returns refuses the write and is the result. Check a rule here, not
  /// with a [get] before the call: a delete arriving from another device between the two would
  /// otherwise be written over, bringing the record back.
  ///
  /// [stated] names fields, by proto field number, that this write says something about even when
  /// [value] leaves them unset. A record created without a field otherwise says nothing about it,
  /// so a value another device gave the same id on its own is taken without asking. State a field
  /// where "empty" is a fact rather than an omission (rows moved in from another system, say); the
  /// two then conflict, unless the field's merge policy settles them (`ZenMergePolicy.or`
  /// reads empty as false). It changes nothing for a field that is set or already has a version,
  /// and a number that is not a field of the message throws an [ArgumentError].
  Future<ZenResult<T>> put(
    String id,
    T value, {
    ZenError? Function(T? current)? expect,
    Set<int> stated = const {},
  }) {
    final absent = statedFields(value, stated);
    if (invalidId(id) case final error?) return Future.value(ZenResult.err(error));
    final fields = fieldsOf(value);
    final declared = declaredFields(value);
    final check = checkFor(expect);
    return _store.write<T>(
      name,
      id,
      (current) {
        if (current != null && current.isInConflict) return ZenResult.err(_inConflict(id));
        if (check?.call(current) case final error?) return ZenResult.err(error);
        return ZenResult.ok((reconcile(fields, current), value));
      },
      stated: absent,
      declared: declared,
    );
  }

  /// The record [id] as it is now, to show a person who is about to edit it and to hand to
  /// [edit] when they save, or [deleteShown] when they delete it. Fails as [get] does.
  ZenResult<ZenSnapshot<T>> snapshot(String id) {
    final record = _store.recordFor(name, id);
    if (record == null || record.isDeleted) return ZenResult.err(_notFound(id));
    return switch (_read(id, record.visibleBytes())) {
      ZenSuccess(:final data) => ZenResult.ok(
        ZenSnapshot.internal(_store, name, id, data, record.copy()),
      ),
      ZenFailure(:final error) => ZenResult.err(error),
    };
  }

  /// Saves what a person changed in a record they were shown: each field of [value] that differs
  /// from what [opened] held. Returns [value].
  ///
  /// Those fields are written as having seen what the person saw, not what the record holds by
  /// the time they save. So where another device's value for one of them arrived in between, and
  /// differs, the record is left in conflict ([conflicts]) with both, on every device — unless
  /// the field's merge policy chooses. The fields the person left alone are not written, so what
  /// arrived for them stays.
  ///
  /// A write this device made in between is replaced too, unless it was made after another
  /// device's write to the record had arrived: it had seen that write, so it is not covered
  /// either, and stands beside the edit as a conflict where the two values differ.
  ///
  /// Use this for a form. [put] and [update] write over whatever is stored when they run, as if
  /// it had been seen, which is right only for a value the program works out from it.
  ///
  /// Fails with a [ZenNotFoundError] when the record is deleted by then, with a
  /// [ZenConflictError] when it is in conflict, and with a [ZenValidationError] for a snapshot of
  /// another collection or store.
  Future<ZenResult<T>> edit(ZenSnapshot<T> opened, T value) {
    final id = opened.id;
    if (_foreign(opened) case final error?) return Future.value(ZenResult.err(error));
    // Decoded again, so that a caller who changed `opened.value` in place still has an edit.
    final Map<int, Uint8List> shown;
    switch (_read(id, opened.record.visibleBytes())) {
      case ZenSuccess(:final data):
        shown = fieldsOf(data);
      case ZenFailure(:final error):
        return Future.value(ZenResult.err(error));
    }
    final fields = fieldsOf(value);
    final changed = {
      for (final field in {...shown.keys, ...fields.keys})
        if (!_sameBytes(shown[field], fields[field])) field,
    };
    return _store.write<T>(name, id, (current) {
      if (current == null || current.isDeleted) return ZenResult.err(_notFound(id));
      if (current.isInConflict) return ZenResult.err(_inConflict(id));
      return ZenResult.ok((fields, value));
    }, from: (seen: opened.record, changed: changed));
  }

  /// Changes part of the record [id]: [change] edits the record as it stands, which is then
  /// written and returned.
  ///
  /// [change] runs inside the write's turn — after everything queued before it, a sync's
  /// `receive` included — on its own copy of the record. It must be synchronous: what it sets
  /// after an `await` is not saved.
  ///
  /// Use this, not a [get] followed by [put], to keep what is stored and set only some fields:
  /// what lands between those two is written over as if this device had seen it, with no
  /// conflict, and a delete is undone.
  ///
  /// The write counts as having seen all that is stored. For what a person changed in a record
  /// they were shown earlier, use [edit].
  ///
  /// Fails with a [ZenNotFoundError] when there is no record by then, rather than making one, and
  /// with a [ZenConflictError] when it is in conflict. [change] is not called in either case.
  Future<ZenResult<T>> update(String id, void Function(T record) change) {
    return _store.write<T>(name, id, (current) {
      if (current == null || current.isDeleted) return ZenResult.err(_notFound(id));
      if (current.isInConflict) return ZenResult.err(_inConflict(id));
      switch (_read(id, current.visibleBytes())) {
        case ZenSuccess(:final data):
          change(data);
          return ZenResult.ok((reconcile(fieldsOf(data), current), data));
        case ZenFailure(:final error):
          return ZenResult.err(error);
      }
    });
  }

  /// Deletes the record [id] and returns what it held, or a [ZenNotFoundError] if there is none.
  ///
  /// A delete syncs like any write. If another device edits the record without having seen the
  /// delete, the record comes back as a conflict for a person to settle, never silently gone.
  ///
  /// [expect] is as for [put], and runs once the record is known to exist.
  Future<ZenResult<T>> delete(String id, {ZenError? Function(T? current)? expect}) {
    final check = checkFor(expect);
    return _store.write<T>(name, id, (current) {
      if (current == null || current.isDeleted) return ZenResult.err(_notFound(id));
      if (current.isInConflict) return ZenResult.err(_inConflict(id));
      if (check?.call(current) case final error?) return ZenResult.err(error);
      return switch (_read(id, current.visibleBytes())) {
        ZenSuccess(:final data) => ZenResult.ok((null as Map<int, Uint8List>?, data)),
        ZenFailure(:final error) => ZenResult.err(error),
      };
    });
  }

  /// Deletes a record a person was shown, and returns what it held.
  ///
  /// As [edit] does, the delete counts as having seen what [opened] held, not what the record
  /// holds by the time they delete it. So where another device changed it in between, the record
  /// is left in conflict ([conflicts]) between the delete and that change, on every device.
  ///
  /// Use this for a delete a person asks for on a form; [delete] deletes whatever is stored when
  /// it runs. Fails as [edit] does.
  Future<ZenResult<T>> deleteShown(ZenSnapshot<T> opened) {
    final id = opened.id;
    if (_foreign(opened) case final error?) return Future.value(ZenResult.err(error));
    return _store.write<T>(name, id, (current) {
      if (current == null || current.isDeleted) return ZenResult.err(_notFound(id));
      if (current.isInConflict) return ZenResult.err(_inConflict(id));
      return switch (_read(id, current.visibleBytes())) {
        ZenSuccess(:final data) => ZenResult.ok((null as Map<int, Uint8List>?, data)),
        ZenFailure(:final error) => ZenResult.err(error),
      };
    }, from: (seen: opened.record, changed: const {}));
  }

  /// Every record in this collection waiting for a person to choose between devices' versions.
  ZenResult<List<ZenConflict<T>>> conflicts() {
    final found = <ZenConflict<T>>[];
    for (final record in _store.recordsIn(name)) {
      if (!record.isInConflict) continue;
      switch (_conflict(record)) {
        case ZenSuccess(:final data):
          found.add(data);
        case ZenFailure(:final error):
          return ZenResult.err(error);
      }
    }
    return ZenResult.ok(found);
  }

  /// The conflict on record [id], or null when it has none.
  ZenResult<ZenConflict<T>?> conflictFor(String id) {
    final record = _store.recordFor(name, id);
    if (record == null || !record.isInConflict) return const ZenResult.ok(null);
    return switch (_conflict(record)) {
      ZenSuccess(:final data) => ZenResult.ok(data),
      ZenFailure(:final error) => ZenResult.err(error),
    };
  }

  /// Settles the conflict on [id] with the person's choice: [value] — one side's, or a version
  /// they combined — or null to delete the record. The choice replaces every side on every device
  /// at its next sync. Fails with a [ZenValidationError] when [id] is not in conflict, because a
  /// resolution is never the way to make an ordinary write.
  ///
  /// [expect], if given, runs inside the write's turn — after everything queued before it, a
  /// sync's `receive` included — with the conflict as it stands then; a [ZenError] it returns
  /// refuses the resolution and is the result. A resolution replaces every version, so when a
  /// person chose between sides they were shown, check here that those are still the sides. A
  /// [conflictFor] before the call cannot: a version arriving in between would be replaced without
  /// anyone having seen it.
  Future<ZenResult<T?>> resolve(
    String id,
    T? value, {
    ZenError? Function(ZenConflict<T> current)? expect,
  }) {
    final fields = value == null ? null : fieldsOf(value);
    final declared = value == null ? const <int>{} : declaredFields(value);
    return _store.write<T?>(
      name,
      id,
      (current) {
        if (current == null || !current.isInConflict) {
          return ZenResult.err(ZenValidationError('$name/$id has no conflict to resolve.'));
        }
        if (expect != null) {
          switch (_conflict(current)) {
            case ZenSuccess(:final data):
              if (expect(data) case final error?) return ZenResult.err(error);
            case ZenFailure(:final error):
              return ZenResult.err(error);
          }
        }
        return ZenResult.ok((fields, value));
      },
      settle: true,
      declared: declared,
    );
  }

  /// Fires whenever this collection's contents or conflicts change, by a local write or a sync.
  Stream<void> get changes => _store.changes.where((names) => names.contains(name));

  ZenResult<ZenConflict<T>> _conflict(ZenRecordState record) {
    final sides = <ZenConflictSide<T>>[];
    for (final side in record.conflictSides) {
      T? value;
      if (side.versions case final versions?) {
        switch (_read(record.id, record.visibleBytes(chosen: versions))) {
          case ZenSuccess(:final data):
            value = data;
          case ZenFailure(:final error):
            return ZenResult.err(error);
        }
      }
      sides.add(
        ZenConflictSide(
          device: side.author,
          deviceName: _store.nameOf(side.author),
          at: DateTime.fromMillisecondsSinceEpoch(side.atMillis),
          value: value,
        ),
      );
    }
    return ZenResult.ok(
      ZenConflict(
        collection: name,
        id: record.id,
        sides: sides,
        fields: record.conflictingFields,
        isDeleteConflict: record.isDeleteConflict,
      ),
    );
  }

  ZenResult<T> _read(String id, Uint8List bytes) {
    try {
      return ZenResult.ok(_decode(bytes));
    } on InvalidProtocolBufferException catch (e, stack) {
      return ZenResult.err(
        ZenStorageError('$name/$id is not a readable ${T.toString()}: $e', stackTrace: stack),
      );
    }
  }

  /// Why [opened] cannot be written from here, or null when it can.
  ZenValidationError? _foreign(ZenSnapshot<T> opened) {
    if (identical(opened.store, _store) && opened.collection == name) return null;
    return ZenValidationError(
      'The snapshot of ${opened.collection}/${opened.id} is not of this $name.',
    );
  }

  /// A record id travels as part of a CloudKit record name, which is printable ASCII of at most
  /// 255 characters; an id that would not fit is refused here rather than at the first sync.
  @internal
  static ZenValidationError? invalidId(String id) {
    if (id.isEmpty || id.length > 190 || !id.codeUnits.every((c) => c > 0x20 && c < 0x7f)) {
      return ZenValidationError('"$id" is not a record id: 1 to 190 printable ASCII characters.');
    }
    return null;
  }

  ZenNotFoundError _notFound(String id) => ZenNotFoundError('$name/$id does not exist.');

  ZenConflictError _inConflict(String id) => ZenConflictError(
    '$name/$id was changed differently on two devices; resolve the conflict before writing it.',
  );
}
