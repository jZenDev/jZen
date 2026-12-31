import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'zen_merge_policy.dart';
import 'zen_proto_fields.dart';

/// The pseudo-field that records whether the record exists. Proto field numbers start at 1, so
/// 0 can never collide with a real field.
@internal
const int existenceField = 0;

/// How much of a record each device has seen: per device, the number of its writes to it.
///
/// Comparing two vectors is what tells an edit that *replaces* another (its author had seen it)
/// from one made *alongside* it (neither author saw the other's). Only the second can be a
/// conflict. Wall-clock time can tell neither, which is why the store never uses it to decide.
@internal
@immutable
final class ZenVersionVector {
  final Map<String, int> counts;

  const ZenVersionVector([this.counts = const {}]);

  /// Whether every write this vector has seen, [other] has seen too.
  bool isCoveredBy(ZenVersionVector other) =>
      counts.entries.every((entry) => (other.counts[entry.key] ?? 0) >= entry.value);

  ZenVersionVector join(ZenVersionVector other) {
    final joined = Map.of(counts);
    other.counts.forEach((device, count) {
      if ((joined[device] ?? 0) < count) joined[device] = count;
    });
    return ZenVersionVector(joined);
  }

  /// This vector advanced by one write on [device].
  ZenVersionVector bump(String device) =>
      ZenVersionVector({...counts, device: (counts[device] ?? 0) + 1});

  /// A total order that means nothing except that every device answers it alike: device by device
  /// in id order, then by count. Zero only for equal vectors.
  int compareTo(ZenVersionVector other) {
    final mine = counts.keys.toList()..sort();
    final theirs = other.counts.keys.toList()..sort();
    for (var i = 0; i < mine.length && i < theirs.length; i++) {
      final byDevice = mine[i].compareTo(theirs[i]);
      if (byDevice != 0) return byDevice;
      final byCount = counts[mine[i]]!.compareTo(other.counts[theirs[i]]!);
      if (byCount != 0) return byCount;
    }
    return mine.length.compareTo(theirs.length);
  }

  @override
  bool operator ==(Object other) =>
      other is ZenVersionVector &&
      other.counts.length == counts.length &&
      counts.entries.every((entry) => other.counts[entry.key] == entry.value);

  @override
  int get hashCode =>
      Object.hashAllUnordered(counts.entries.map((e) => Object.hash(e.key, e.value)));
}

/// One value a field has had: its bytes (null when the field is unset, or for [existenceField]
/// when the record is deleted), the vector of the write that produced it, and who wrote it when.
@internal
@immutable
final class ZenFieldVersion {
  final ZenVersionVector vector;
  final String author;
  final int atMillis;
  final Uint8List? bytes;

  const ZenFieldVersion(this.vector, this.author, this.atMillis, this.bytes);
}

/// The merge policies each collection was declared with, by collection name. The store fills it as
/// collections are declared and every record reads it, so a record loaded or received before the
/// declaration follows it too.
@internal
typedef ZenDeclaredPolicies = Map<String, Map<int, ZenMergePolicy>>;

/// A record as one device knows it: for every field, the versions none of which replaces another.
///
/// Usually each field has exactly one. Several mean devices changed that field without seeing each
/// other's change, to different values. Where the field has a merge policy that can read them all,
/// the record shows the policy's choice among them; otherwise they are a conflict that only a
/// person may settle. The state is merged as a whole between devices ([merge]); merging is
/// repeatable, and devices that have exchanged what they hold hold the same state. Before they
/// have, two that read the same writes in another order can differ in one way: equal values are
/// held as one version, which stays until a write has seen it.
///
/// A policy chooses when the record is *read*, never when it is merged. Folding the chosen value
/// and the others into one version at merge time would leave nothing to take out of the choice
/// when a later write replaces one of them, and devices that had folded before receiving that
/// write would hold another value than devices that had not.
@internal
final class ZenRecordState {
  final String collection;
  final String id;
  final Map<int, List<ZenFieldVersion>> fields;

  /// How this device reads a field with several versions. No part of the record's state: it is
  /// never encoded.
  final ZenDeclaredPolicies policies;

  ZenRecordState(
    this.collection,
    this.id, {
    required this.policies,
    Map<int, List<ZenFieldVersion>>? fields,
  }) : fields = fields ?? {};

  /// A copy that a write or a merge can change without touching this one.
  ZenRecordState copy() => ZenRecordState(
    collection,
    id,
    policies: policies,
    fields: {for (final entry in fields.entries) entry.key: List.of(entry.value)},
  );

  ZenMergePolicy? _policyFor(int field) => policies[collection]?[field];

  /// The version [field] shows: its only one, or its merge policy's choice among several. Null
  /// for a field with no version, or whose versions are a person's to settle.
  ZenFieldVersion? resolved(int field) {
    final versions = fields[field];
    if (versions == null) return null;
    if (versions.length == 1) return versions.single;
    final policy = _policyFor(field);
    return policy == null ? null : applyMergePolicy(policy, versions);
  }

  /// Every write any device has made to this record that this device has seen.
  ZenVersionVector get vector {
    var joined = const ZenVersionVector();
    for (final versions in fields.values) {
      for (final version in versions) {
        joined = joined.join(version.vector);
      }
    }
    return joined;
  }

  ZenFieldVersion? get _existence {
    final versions = fields[existenceField];
    return versions != null && versions.length == 1 ? versions.single : null;
  }

  /// The deletes of the record still held, as the one version a merge of equal versions makes of
  /// them; null when there is none, which is so unless the record is deleted or in delete
  /// conflict.
  ZenFieldVersion? get _deletion {
    final deletes = fields[existenceField]?.where((version) => version.bytes == null).toList();
    return deletes == null || deletes.isEmpty ? null : mergeVersions(deletes).single;
  }

  /// The real fields devices changed to different values that no merge policy chooses between.
  Set<int> get conflictingFields => {
    for (final field in fields.keys)
      if (field != existenceField && resolved(field) == null) field,
  };

  /// One device deleted the record while another, not having seen the delete, edited it.
  bool get isDeleteConflict {
    if (fields[existenceField] case final versions? when versions.length > 1) return true;
    final existence = _existence;
    if (existence == null || existence.bytes != null) return false;
    return fields.entries.any(
      (entry) =>
          entry.key != existenceField &&
          entry.value.any((version) => !version.vector.isCoveredBy(existence.vector)),
    );
  }

  bool get isInConflict => isDeleteConflict || conflictingFields.isNotEmpty;

  /// Deleted, and nobody's edit is waiting to bring it back.
  bool get isDeleted => !isInConflict && _existence?.bytes == null;

  /// The record's bytes: each field as [resolved], and each conflicting field taken from its
  /// latest version so that a record in conflict is still shown, never hidden. Callers that care
  /// which version is shown read the conflict instead; nothing here decides it. [chosen] overrides
  /// the fields it names.
  Uint8List visibleBytes({Map<int, ZenFieldVersion> chosen = const {}}) => joinFields({
    for (final entry in fields.entries)
      if (entry.key != existenceField)
        entry.key: ?(chosen[entry.key] ?? resolved(entry.key) ?? _latest(entry.value)).bytes,
  });

  /// The sides of the conflict, empty when there is none, newest first by the latest disputed
  /// write each stands for — which is not always the order of [ZenRecordSide.atMillis].
  ///
  /// Between them they hold **every** version in dispute: each surviving value of each conflicting
  /// field, each delete, and each edit a delete had not seen — save a field left empty that a
  /// write saying the record exists had since seen, which gets no side of its own, and except that
  /// a field its merge policy chooses for counts one such edit, the choice among them. A device
  /// has one value side, unless two versions of a disputed field carry its name — it wrote the
  /// field again without having received the merge that attributed an equal edit to it — in which
  /// case it has one side per value, so none is hidden behind another. A delete is always a side
  /// of its own, so a device
  /// has both where it deleted the record while a disputed edit of its own is still held, or
  /// where a merged delete carries its name and it has since written the record again.
  ///
  /// The answer depends only on the versions held, never on the order a merge listed them in, so
  /// devices holding the same state answer the same sides.
  List<ZenRecordSide> get conflictSides {
    if (!isInConflict) return const [];
    final deletions = [
      if (isDeleteConflict) ...?fields[existenceField]?.where((version) => version.bytes == null),
    ]..sort(_newestFirst);
    final disputed = {
      for (final field in conflictingFields.toList()..sort())
        field: fields[field]!.toList()..sort(_newestFirst),
    };
    // What the writes saying the record exists had seen between them. A field with no value that
    // they had seen is part of those writes, not an edit of its own: [write] leaves such a
    // version, under the deleter's name, for each field a delete emptied. Between them, because a
    // merge makes one version of the empty fields two writes leave over two deletes.
    final written = [...?fields[existenceField]?.where((version) => version.bytes != null)]
        .fold(const ZenVersionVector(), (seen, write) => seen.join(write.vector));
    bool partOfAWrite(ZenFieldVersion version) =>
        version.bytes == null && version.vector.isCoveredBy(written);
    // What puts a device on a value side: its versions of the disputed fields, and its edits a
    // delete had not seen — clearing a field is such an edit, so its null bytes count here, while
    // in the existence field null bytes are the delete itself.
    final edits = <ZenFieldVersion>[
      for (final versions in disputed.values) ...versions,
      if (isDeleteConflict)
        for (final field in fields.keys) ..._unseenBy(field, deletions, partOfAWrite),
    ]..sort(_newestFirst);

    final authors = {for (final version in deletions.followedBy(edits)) version.author}.toList()
      ..sort();
    final ranked = <(ZenFieldVersion, ZenRecordSide)>[];
    for (final author in authors) {
      final own = <(ZenFieldVersion, Map<int, ZenFieldVersion>?)>[];
      final authored = edits.where((version) => version.author == author).toList();
      if (authored.isNotEmpty) {
        // This device's distinct values of each disputed field, latest first.
        final values = {
          for (final MapEntry(key: field, value: versions) in disputed.entries)
            field: _distinctValues(versions.where((version) => version.author == author)),
        }..removeWhere((_, versions) => versions.isEmpty);
        final count = values.values.fold(1, (most, v) => v.length > most ? v.length : most);
        for (var i = 0; i < count; i++) {
          // What ranks and dates a side: for the first, the device's latest edit in dispute; for
          // a further one, the latest value no side before it shows. A field with fewer values
          // than there are sides repeats its oldest, so each side is still a whole record.
          final introduced = i == 0
              ? authored
              : ([
                  for (final versions in values.values)
                    if (i < versions.length) versions[i],
                ]..sort(_newestFirst));
          own.add((
            introduced.first,
            {
              for (final MapEntry(key: field, value: versions) in values.entries)
                field: versions[i < versions.length ? i : versions.length - 1],
            },
          ));
        }
      }
      final deletion = deletions.where((version) => version.author == author).firstOrNull;
      if (deletion != null) own.add((deletion, null));
      for (final (rank, chosen) in own) {
        // A device with one side is dated by its last write to the record; with several, each is
        // dated by what sets it apart.
        final at = own.length == 1 ? _lastWriteBy(author) : rank.atMillis;
        ranked.add((rank, ZenRecordSide(author, at, chosen)));
      }
    }
    // Ties keep the order built above (by device, then values before the delete), which `sort`
    // alone would not promise.
    final order = List.generate(ranked.length, (i) => i)
      ..sort((a, b) {
        final byRank = _newestFirst(ranked[a].$1, ranked[b].$1);
        return byRank != 0 ? byRank : a.compareTo(b);
      });
    return [for (final i in order) ranked[i].$2];
  }

  /// The edits of [field] that none of [deletions] had seen, leaving out what is [partOfAWrite]
  /// rather than an edit of its own. Where the field's merge policy chooses among its versions,
  /// only its choice among those edits: the others show no value of their own, so a side for each
  /// would offer the same record twice. What is part of a write is left out before the policy
  /// chooses, so that a choice falling on it cannot hide the edits beside it.
  List<ZenFieldVersion> _unseenBy(
    int field,
    List<ZenFieldVersion> deletions,
    bool Function(ZenFieldVersion version) partOfAWrite,
  ) {
    final unseen = [
      for (final version in fields[field]!)
        if ((field != existenceField || version.bytes != null) &&
            !partOfAWrite(version) &&
            deletions.every((deletion) => !version.vector.isCoveredBy(deletion.vector)))
          version,
    ];
    final policy = _policyFor(field);
    if (unseen.length < 2 || policy == null || resolved(field) == null) return unseen;
    return [applyMergePolicy(policy, unseen)!];
  }

  /// The latest time [author] wrote to this record.
  int _lastWriteBy(String author) => fields.values
      .expand((versions) => versions)
      .where((version) => version.author == author)
      .fold(0, (latest, version) => version.atMillis > latest ? version.atMillis : latest);

  /// The first of [versions] to hold each value.
  static List<ZenFieldVersion> _distinctValues(Iterable<ZenFieldVersion> versions) {
    final distinct = <ZenFieldVersion>[];
    for (final version in versions) {
      if (!distinct.any((kept) => _sameBytes(kept.bytes, version.bytes))) distinct.add(version);
    }
    return distinct;
  }

  /// Merges [other]'s knowledge of the same record into this one. Returns whether anything changed.
  bool merge(ZenRecordState other) {
    var changed = false;
    for (final entry in other.fields.entries) {
      final merged = mergeVersions([...?fields[entry.key], ...entry.value], _policyFor(entry.key));
      if (!_sameVersions(fields[entry.key], merged)) {
        fields[entry.key] = merged;
        changed = true;
      }
    }
    if (_dropDeletedFields()) changed = true;
    return changed;
  }

  /// Records one write by [device]: every field in [newFields] that differs from what is shown,
  /// and the record's existence (null [newFields] is a delete). With [settle], every field is
  /// rewritten, which is how a person's resolution replaces all the versions in conflict.
  ///
  /// An absent field that has no version yet records nothing, so another device's value for it
  /// merges in unopposed. A field in [stated] is versioned even then, with null bytes like a
  /// cleared field: the writer says it is empty, and a different value elsewhere is a conflict.
  ///
  /// A write that brings a deleted record back — a put over a delete, or a resolution that keeps
  /// the record in a delete conflict — versions every field in [declared], the message's own,
  /// that it leaves absent and that has no version. The delete dropped their versions, so with
  /// nothing in their place a value the delete had seen, still held by another device, would merge
  /// back in. Such a version is the delete's (its vector, author and time), not this write's: it
  /// replaces what the delete had seen and nothing else. An edit made without seeing the delete
  /// conflicts with it, another device writing the record again replaces it as it would an unset
  /// field of a new record, and every device writing the record again produces the same
  /// version.
  void write(
    String device,
    int atMillis,
    Map<int, Uint8List>? newFields, {
    bool settle = false,
    Set<int> stated = const {},
    Set<int> declared = const {},
  }) {
    final next = vector.bump(device);
    ZenFieldVersion version(Uint8List? bytes) => ZenFieldVersion(next, device, atMillis, bytes);

    final exists = newFields != null;
    // Read before the existence version below is replaced.
    final undone = exists ? _deletion : null;
    if (settle || isDeleted == exists || fields[existenceField] == null) {
      fields[existenceField] = [version(exists ? Uint8List(0) : null)];
    }
    if (!exists) {
      _dropDeletedFields();
      return;
    }
    final written = {...fields.keys, ...newFields.keys, ...stated, if (undone != null) ...declared}
      ..remove(existenceField);
    for (final field in written) {
      // Writing what a merge policy already shows is no edit, so the versions it chose among
      // stay: a write that was not one must not replace them.
      final shown = resolved(field);
      final bytes = newFields[field];
      final unchanged = shown != null && _sameBytes(shown.bytes, bytes);
      if (undone != null &&
          !fields.containsKey(field) &&
          bytes == null &&
          !stated.contains(field)) {
        fields[field] = [ZenFieldVersion(undone.vector, undone.author, undone.atMillis, null)];
      } else if (settle || !unchanged) {
        // A field with neither a version nor bytes reaches here only because it was stated.
        fields[field] = [version(bytes)];
      }
    }
  }

  /// Records one write by [device] made by a person who was shown [seen] — this record as it was
  /// then: of the fields in [changed], each with its bytes from [newFields] (none for one the
  /// person cleared), or of a delete, when [newFields] is null.
  ///
  /// What it writes has seen what [seen] had, and counts past this device's own writes, so it
  /// covers those of them that had seen nothing newer from another device. It has seen nothing
  /// else that arrived since. So it merges with what the record holds now as another device's
  /// write would. It replaces what was shown and stands beside what was not: for a field, a
  /// conflict where the values differ and no merge policy chooses; for a delete, a delete
  /// conflict. A write of fields leaves the others, and whether the record exists, alone.
  void writeFrom(
    ZenRecordState seen,
    String device,
    int atMillis,
    Map<int, Uint8List>? newFields, {
    Set<int> changed = const {},
  }) {
    // A device's writes are ordered, so this one counts past all of them, not only past the ones
    // [seen] had: a count used twice would name two different writes.
    final own = ZenVersionVector({device: vector.counts[device] ?? 0});
    final next = seen.vector.join(own).bump(device);
    void add(int field, Uint8List? bytes) => fields[field] = mergeVersions([
      ...?fields[field],
      ZenFieldVersion(next, device, atMillis, bytes),
    ], _policyFor(field));

    if (newFields == null) {
      add(existenceField, null);
      _dropDeletedFields();
      return;
    }
    for (final field in changed) {
      add(field, newFields[field]);
    }
  }

  /// A deleted record keeps only its tombstone: field versions the delete had seen can never be
  /// shown again. Not while the delete is in conflict, though — then the fields the delete had
  /// seen are the rest of the edited record, and keeping the edit must keep them too.
  bool _dropDeletedFields() {
    final existence = _existence;
    if (existence == null || existence.bytes != null || isDeleteConflict) return false;
    final before = fields.length;
    fields.removeWhere(
      (field, versions) =>
          field != existenceField &&
          versions.every((version) => version.vector.isCoveredBy(existence.vector)),
    );
    return fields.length != before;
  }

  static ZenFieldVersion _latest(List<ZenFieldVersion> versions) =>
      (versions.toList()..sort(_newestFirst)).first;

  /// A total order over values: the later write, then the device id, then the bytes — so that two
  /// versions one device wrote in the same millisecond are not ordered by how a merge happened to
  /// list them.
  static int _newestFirst(ZenFieldVersion a, ZenFieldVersion b) {
    final byTime = b.atMillis.compareTo(a.atMillis);
    if (byTime != 0) return byTime;
    final byAuthor = b.author.compareTo(a.author);
    return byAuthor != 0 ? byAuthor : compareBytes(b.bytes, a.bytes);
  }
}

/// One side of a record in conflict.
@internal
@immutable
final class ZenRecordSide {
  /// The device whose side this is.
  final String author;

  /// When that device wrote it, by its own clock.
  final int atMillis;

  /// The versions of the disputed fields this side holds, or null when it is a delete.
  final Map<int, ZenFieldVersion>? versions;

  const ZenRecordSide(this.author, this.atMillis, this.versions);
}

/// The versions of one field that survive a merge: every version not replaced by another, and,
/// where all survivors hold the same value, that value once — two devices making the same change
/// is not a conflict. Devices that merged such changes in another order can name another author
/// and time for the one vector and value; the latest of them is kept, on every device.
///
/// Two different values under one vector are what an earlier version of the store left behind: it
/// folded a [policy]'s choice into a version at merge time, so a device that folded and one that
/// did not can hold the same writes with different values. Neither replaces the other, so the
/// policy picks one, the same on every device.
@internal
List<ZenFieldVersion> mergeVersions(List<ZenFieldVersion> versions, [ZenMergePolicy? policy]) {
  final survivors = <ZenFieldVersion>[];
  for (final candidate in versions) {
    final replaced = versions.any(
      (other) =>
          !identical(other, candidate) &&
          candidate.vector.isCoveredBy(other.vector) &&
          candidate.vector != other.vector,
    );
    if (replaced) continue;
    final same = survivors.indexWhere((kept) => kept.vector == candidate.vector);
    if (same < 0) {
      survivors.add(candidate);
    } else if (_sameBytes(survivors[same].bytes, candidate.bytes)) {
      if (ZenRecordState._newestFirst(candidate, survivors[same]) < 0) survivors[same] = candidate;
    } else if (policy != null) {
      survivors[same] = applyMergePolicy(policy, [survivors[same], candidate]) ?? survivors[same];
    }
  }
  if (survivors.length > 1 && survivors.every((v) => _sameBytes(v.bytes, survivors.first.bytes))) {
    final latest = ZenRecordState._latest(survivors);
    final joined = survivors.fold(const ZenVersionVector(), (vv, v) => vv.join(v.vector));
    return [ZenFieldVersion(joined, latest.author, latest.atMillis, latest.bytes)];
  }
  return survivors;
}

bool _sameVersions(List<ZenFieldVersion>? a, List<ZenFieldVersion> b) {
  if (a == null || a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i].vector != b[i].vector ||
        a[i].author != b[i].author ||
        a[i].atMillis != b[i].atMillis ||
        !_sameBytes(a[i].bytes, b[i].bytes)) {
      return false;
    }
  }
  return true;
}

bool _sameBytes(List<int>? a, List<int>? b) {
  if (a == null || b == null) return a == b;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
