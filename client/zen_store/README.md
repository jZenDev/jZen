# zen_store

[![jZen](https://img.shields.io/badge/jZen-monorepo-blue.svg)](https://github.com/jZenDev/jZen)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

**A jZen Local app's data, encrypted on the user's own devices — and no edit is ever dropped
without them knowing.**

Proto messages stored by collection and id in a directory on this device, encrypted with a key the
app keeps in the Keychain, and kept in step with the user's other devices by a sync transport
(CloudKit, via `zen_store_cloudkit`). Every call answers with a `ZenResult`, as `ZenClient` does.
See `docs/architecture/DECISIONS.md` ADR-065.

## 🚀 Use

```dart
final store = (await ZenStore.open(
  directory,                       // the app's own, e.g. Application Support
  deviceName: "Alex's iPhone",     // what the other devices show in a conflict
  key: key,                        // 32 bytes from the Keychain (ZenDeviceStoreKey)
)).dataOrNull!;
final accounts = store.collection('accounts', Account.fromBuffer);

await accounts.put(store.newId(), Account(name: 'Cash'));
final all = accounts.list();             // ZenResult<List<Account>>, ordered by id
accounts.changes.listen((_) => ...);     // a local write or a sync changed it

// Optional: without a transport the store is local-only. One call on every platform
// (`zen_store_sync`, ADR-079): the build's ZEN_PLATFORM picks CloudKit or the shared folder, and
// ZEN_SYNC=folder picks ZenFolderCloud in development. The app reads neither define.
final sync = await ZenSync.start(
  store,
  cloudKitContainerId: 'iCloud.com.example.app',   // iOS, macOS
  sharedFolder: access,                            // Android, Windows, Linux
  syncKey: pairedKey,
);
```

Sync runs on its own once started: a local write is handed to the transport at once, and other
devices' changes arrive and merge in the background. `store.conflictCount` says when the person
must choose; `zen_ui_store`'s `ZenConflictBanner` shows it.

## 💾 How it is stored on the device

**No database — not SQLite, not Hive or Isar.** The store is a set of files in the directory the
app passes to `ZenStore.open`:

| File | Holds |
|---|---|
| `device.id` | This device's random id, made on first open. |
| `meta.zen` | The device names, which records wait to be sent, and the transport's change token. |
| `records/00.zen` … `records/3f.zen` | The records, sharded by a hash of their name into 64 files, each record versioned per proto field. |
| `journal.zen` | Only while a `writeAll` batch is being written: the files it will replace, whole. Finished at the next `open`. |

- **Encrypted, always.** Every file but `device.id` is AES-256-GCM with the key passed to `open`
  and a fresh nonce per write, the file's own name bound in as associated data so files cannot be
  swapped. The key lives in the platform's secret storage, this device only (`zen_store_key`'s
  `ZenDeviceStoreKey`); this package takes it as bytes and never stores it. On iOS the directory
  also gets Data Protection `complete` (`ZenDataProtection.protectDirectory`).
- **Offline first, always.** Every read and write works with no network and no iCloud account.
- **Everything is held in memory.** `open` decrypts and parses the files; every read after that is
  a map lookup, which is why reads are synchronous.
- **A write rewrites only its shard, atomically**: a temporary file, flushed, then renamed over
  the old one, so a crash or a full disk leaves the previous file, never half of one. A write's
  future completes only once that is on disk.
- **Where:** the app's own data directory — `getApplicationSupportDirectory()` from
  `path_provider`, not `Documents` (visible in the Files app) and not a cache directory (which the
  system may empty).

Being pure Dart keeps the suite on the Dart VM running the real cipher (`cryptography`, which uses
CryptoKit on Apple platforms once `zen_store_cloudkit` registers it). `zen_ui_lock`'s PIN is a door
in front of the app, not the key to these files.

**What it costs, measured** on a Mac under the Dart VM, with the cipher in pure Dart — a phone runs
it through CryptoKit, so treat these as a ceiling, not a promise:

| Records | On disk | Open | List all | One write |
|---|---|---|---|---|
| 1,000 | 0.5 MB | 61 ms | 13 ms | 3 ms |
| 10,000 | 5.2 MB | 374 ms | 27 ms | 9 ms |
| 50,000 | 26.2 MB | 2.9 s | 147 ms | 43 ms |

A write stays small because it rewrites one of 64 shards; sync sends only the changed record.
Opening decrypts everything, so it grows with the data: invisible to a few thousand records, a
noticeable launch past tens of thousands.

## 🔄 How sync merges

- A transport implements `ZenSyncTransport`. The store tracks which records this device changed and
  no transport has confirmed (`unsent`), hands each out as an opaque payload — the record's whole
  state — merges each payload it receives, and keeps the transport's change token in `meta.zen`.
- A record is versioned **per proto field**. Each version carries a version vector — per device,
  how many of its writes it had seen — which tells an edit that *replaced* another from one made
  *alongside* it. Wall-clock time is shown to the person and never used to decide.
- **Merged on their own:** edits to different fields of one record; the same value set on two
  devices; anything edited after seeing the other device's change.
- **A conflict, for the person:** one field set to different values on two devices, unless it has a
  [merge policy](#-same-intent-different-times), or a delete on one device against an edit on
  another that never saw it.

## 🧪 Developing sync without an Apple account

`ZenFolderCloud` emulates CloudKit in a folder on disk — change tags, a refused save that returns
the server's copy, change tokens — under a file lock. It stores payloads as they are and uploads
nothing: **development only**, never what a release build syncs through.

Two builds given the same folder sync as two devices. The application's tasks bake the choice in
at compile time (ADR-072):

```sh
task zen:run:client DEVICE=macos ZEN_SYNC=folder ZEN_SYNC_FOLDER="$FOLDER"
task zen:run:client DEVICE=<simulator-udid> CLIENT_PLATFORM=ios ZEN_SYNC=folder ZEN_SYNC_FOLDER="$FOLDER"
```

`ZenSync.start` reads `ZEN_SYNC` and `ZEN_SYNC_FOLDER` itself; an application does not.

**Which folder.** An iOS Simulator app is a process on the Mac and reaches the Mac's files. A
sandboxed macOS app — Flutter's default — reaches only its own container, so pick a folder inside
it, `~/Library/Containers/<bundle id>/Data/Documents/zen-cloud` (no space in the path: the defines are
word-split, and the task refuses one), and give both builds that absolute path; or add a read-write exception for the folder to the macOS Debug
entitlements only.

## 🕰️ Same intent, different times

By default two different values of one field are a conflict. A field that records *when* the same
thing happened (a reset revoked on two devices, a goal completed on two) has no answer a person
could give to "which time?". Declare it per collection:

```dart
final resets = store.collection('resets', Reset.fromBuffer, mergePolicies: {
  4: ZenMergePolicy.earliest,   // revoked_at: a timestamp or integer
  5: ZenMergePolicy.latest,     // last_seen_at
  6: ZenMergePolicy.or,         // is_read: true if any write not yet replaced set it
});
```

**A time together with who recorded it** is a nested message, and a time without its author is half
a record. Name the sub-field to order by; the **whole** winning version is kept, so the author
always belongs to the time beside it:

```dart
// message Revocation { string by = 1; int64 at_ms = 2; }  — field 7 of Reset
mergePolicies: {7: ZenMergePolicy.earliestBy(2)}   // or latestBy(2); a Timestamp sub-field works too
```

A side that cleared the message, or a version whose ordering sub-field is unset or unreadable, stays
a conflict. When two versions tie on the sub-field, the later write and then the device id decide —
read from the versions alone, so every device agrees.

The policy chooses **when the record is read**. Every value stays stored, on every device, until a
later write replaces it, and a replaced value is out of the choice. So a shown value can go back
after a sync: `is_read` set on one device and then cleared by a device that had seen it reads
`false`, even where it showed `true` a moment earlier. `or` means "true if any write not yet
replaced set it". Writing back the value the policy shows is not an edit of that field.

A policy reads only the **values**, never the write order, the device or the clock label; it is not
a last-writer-wins rule. Devices that have exchanged their records show the same answer. Before that,
two that received the same writes in a different order can differ, because equal values written on
two devices are stored as one version when the two meet. A side that cleared a timestamp (or a value
the policy cannot read) is a different intent and stays a conflict. Declare the same policies on
every device and every launch, right after opening the store: until a collection is declared, its
differing values read as conflicts. Declaring a collection twice with different policies throws.

## ⚖️ Conflicts

`zen_ui_store` gives the person the screens to settle them — `ZenConflictBanner` and what it
opens — so an app normally only places the banner. Underneath, it is this:

```dart
for (final conflict in accounts.conflicts().dataOrNull!) {
  // conflict.sides: every version in dispute, newest first — deviceName, at, value (null = deleted)
  final choice = await askThePerson(conflict);
  await accounts.resolve(conflict.id, choice);    // null deletes; syncs to every device
}
```

**`sides` is complete, and is not one per device** (ADR-089). Between them the sides hold every
surviving value of every field in `conflict.fields`, every delete, and every edit a delete had not
seen (save a field left empty that a later write of the record had seen, which gets no side of its
own). A field with a [merge policy](#-same-intent-different-times) counts only the policy's choice
among those edits, so another of them may get no side, and a side shows that field as the record
reads it. Devices holding the same state answer the same sides. Usually each device has one. It has
several when:

- two devices wrote the same value, one merged them into a single version under the other's name,
  and that other device changed the field again before receiving the merge;
- a device edited a field, another edited it without having seen that, and the first then deleted
  the record: it has a delete side, and a value side with the edit it deleted, where that is still
  held;
- two devices deleted the record, one merged the two deletes under the other's name, and that other
  device wrote the record again before receiving the merge: it has a value side and a delete side.

So do not look a side up by device or count sides as devices, and to
ask whether the sides agree about something — an amount, a reference to a record you are about to
delete — compare **all** of them:

```dart
final amounts = {for (final side in conflict.sides) side.value?.amount};  // null: deleted
```

With several disputed fields, each value appears in some side, though not every combination does.
The order is newest first by the disputed write each side stands for, which is not always the order
of `at`.

**Save only against what was shown.** A sync can change the conflict while a person decides, and
`resolve` replaces every version. Pass `expect`, which runs inside the write's turn, after anything
queued before it, and refuse when the sides are no longer the ones you showed. `zen_ui_store`'s
screens do this for you; an application with its own screen writes the comparison. Compare each
side's device and **encoded bytes** (a message holding a NaN is not `==` itself), counting
repeats:

```dart
// dart:convert for base64Encode.
String shownSides(ZenConflict<Account> conflict) => ([
  for (final side in conflict.sides)
    '${side.device} ${side.isDelete ? 'deleted' : base64Encode(side.value!.writeToBuffer())}',
]..sort()).join('\n');

await accounts.resolve(
  conflict.id,
  choice,
  expect: (now) =>
      shownSides(now) == shownSides(conflict) ? null : const ZenConflictError('changed'),
);
```

`ZenConflictsScreen` also settles many at once: when two devices disagree on several records (one
bank statement imported on both, each row differing in its category), a row offers "keep this
device's version for all N" or the other device's, after naming the count and both devices. Only a
plain disagreement between exactly those two devices, one version each, is swept in; a delete
against an edit, a record a third device also changed, or one with several versions from one device
is named and left for its own choice. A record that changed
after it was shown is skipped, and the screen says how many it settled.

Until it is resolved a record in conflict is still **shown** (each disputed field from its latest
version, so nothing vanishes from a screen), every side stays on disk on every device, and the
record **refuses `put`, `edit`, `update`, `delete` and `deleteShown`** with a `ZenConflictError` —
so no screen can settle it by accident by saving over it.

## 📦 Many records, one write

A `put` writes one record. An operation that is many records by nature — deleting an account with
all of its entries, committing an import of N rows — goes through `writeAll`, so a crash or a full
disk leaves all of it or none of it, never a half-deleted account:

```dart
final batch = ZenBatch()..delete(accounts, 'a1');
for (final entry in entries.list().dataOrNull!.where((e) => e.accountId == 'a1')) {
  batch.delete(entries, entry.id);
}
final result = await store.writeAll(batch);   // one ZenResult
```

Every operation is checked first, as it would be alone (a missing delete, a record in conflict),
and one refusal writes nothing. The atomicity is **on this device**: a batch reaches other devices
as ordinary per-record changes, so there a screen can briefly show part of it.

## 🔒 Checking a rule at write time

A rule checked with `get` and then written with `put` is checked *outside* the store's write turn:
a sync's `receive` already queued runs between the two, and a delete from another device would be
written over, bringing the record back. Pass the rule as `expect` and it runs inside the turn,
against the record as it stands then (null when absent or deleted); a `ZenError` it returns refuses
the write — and, in a `ZenBatch`, the whole batch:

```dart
await records.put(id, edited, expect: (current) =>
    current == null ? const ZenNotFoundError('The record was deleted.') : null);
```

That guards against a delete, not against another device's edit: the `put` still counts whatever is
stored as seen. Save what a person typed into a form with `edit`, below.

To change some fields and keep the rest, use `update`, not a `get` followed by `put`: the record
`put` is given was read outside the turn, so what a sync or another write queued in between would be
written over as this device's own newer edit. `update` hands your change the record as it stands in
the turn, and fails with a `ZenNotFoundError` when it is gone:

```dart
await records.update(id, (record) => record.note = 'New note');
```

The change must be synchronous: what it sets after an `await` is not saved. `ZenBatch` has no
`update`, so in a batch use `put`, with an `expect` that refuses when the stored record is no longer
the one you started from. It has no `edit` or `deleteShown` either (below), so a form saved or
deleted through a batch needs the same `expect`, on `put` or `delete`: without it, another device's
change that arrived while the form was open is lost unasked. With it the whole batch is refused, and
no conflict is recorded.

`update` is for a value the program works out: its write counts as having seen all that is stored.
For a form a person fills in, that is not true. A sync can bring another device's value while the
form is open, and saving over it would drop it unasked. Take a `snapshot` when the form opens, fill
the form from it, and hand it back to `edit`:

```dart
final opened = records.snapshot(id).dataOrNull!;   // the form shows opened.value
// ... the person types; a sync may run ...
await records.edit(opened, opened.value.deepCopy()..note = typed);
```

Only the fields the person changed are written, each as having seen what the snapshot had seen. If
another device's different value for one of them arrived in between, the record is in conflict with
both, on every device, as if it had arrived just after the save (ADR-104). What arrived for the
other fields stays.

A delete from the same form goes through `deleteShown(opened)`, for the same reason: `delete` takes
with it whatever arrived while the form was open, where `deleteShown` leaves the record in conflict
between the delete and that change.

## 📵 Device-only collections

`store.collection('sessions', Session.fromBuffer, syncs: false)` is never sent to a transport,
never in `unsent`, and a record of that name arriving from one is refused, yet `writeAll` saves it
together with synced collections in one atomic step, encrypted like the rest. Declare it the same
way on every launch, before sync starts.

## 🧩 Proto3 presence

A plain proto3 field (scalar or enum, not `optional`) set to its default is stored as unset, because
proto3 defines them as one value; otherwise `description = ''` on one device and `clearDescription()`
on another would conflict about nothing. The Dart runtime cannot tell an `optional` field apart, so
name those in `collection(..., explicitPresence: {4})`: there "set to the default" and "unset" stay
different. The rule applies inside a message field too: a plain scalar or enum at its default in a
nested message is left out of that message's bytes, so two devices writing one group with and
without an explicit default agree. Name a nested `optional` field with `explicitNested`, the
message field's number and a `ZenPresence` for what is inside it:
`collection(..., explicitNested: {8: ZenPresence({2})})` is field 2 inside message field 8, and
`ZenPresence({}, {6: ZenPresence({1})})` goes one level deeper. Declarations are checked against
the message type and throw for a field that is not there. A `oneof` member keeps its presence
(`kind_int = 0` is a choice). A message field itself and repeated and map fields are always
explicit; **messages inside repeated or map fields are not normalised**, a deliberate non-goal:
their elements are versioned as written. A record stored before this rule is read through it
before a write, so editing one field does not version the others.

### A field that is empty on purpose

A record **created** without a field says nothing about it. So when another device created the same
id on its own, with a value there, the merge takes that value and asks nobody. That is what you
want where two devices each fill in their own part of a record under a derived id. It is wrong where
both hold the whole record (rows moved in from a server, keeping their ids): one side's "no note" is
then as much a fact as the other's note. Name those fields in the write:

```dart
await records.put(id, value, stated: {4, 7});   // ZenBatch.put takes it too
```

A stated field that is unset and has no version yet is versioned as empty, exactly as clearing it
would be, so a different value on another device is a conflict. A field with a merge policy follows
the policy, as a cleared one does: `or` reads the empty side as `false`, so another device's `true`
wins without asking. Two devices that both state it agree. It is a property of one write, unlike
`explicitPresence`: other writes to the field need not repeat it, and it changes nothing for a field
that is set or already versioned. Numbers are top-level field numbers; one the message does not have
throws.

### A record written again after a delete

A delete drops the record's field values. Writing the same id again, with `put` or by resolving a
delete conflict in favour of a value, speaks for every field of the message: a field the new value
leaves unset stays empty, and a value the delete had seen, still held by another device, does not
come back. A value another device set without having seen the delete is a conflict with the empty
field, unless the field's merge policy settles the two (`or` takes the `true`). Where the delete
had dropped the field's version, the empty side carries the name of the device that deleted; a
field named in `stated:` is versioned by the write itself. Two devices that each `put` the record
again after seeing the same delete combine as two that each create one: a field one of them left
unset, and did not state, takes the other's value. After deletes made apart, neither having seen
the other, such a field is a conflict, again unless a merge policy settles it. A field that this
version of the message does not declare, set by a newer version of the application, is not
covered, and its old value can merge back (ADR-102).

## ⚠️ What it does not do

- **Rules across records are the application's.** A balance, a budget, a uniqueness constraint:
  there is no server to enforce them, and per-field merging cannot see them. Two devices can each
  make a valid edit whose combination breaks one; check after a sync.
- **A field is the unit.** A repeated or nested field merges as a whole: two devices adding
  different items to one list is a conflict on that field, not a combined list.
- **Tombstones are kept.** Purging one safely needs every device to have seen it.
- **Lost keys mean lost data.** If the user loses every device and their iCloud Keychain, nobody
  can read the data — the other face of nobody else being able to.

## 🚦 Why a sync start failed

`ZenSyncStartCode` is the closed set of strings a failed start carries in `ZenError.internalData['code']`:
`sync.refused_by_build`, `sync.needs_folder`, `sync.key_invalid`, `sync.cloudkit_not_entitled`,
`sync.unavailable`. Every transport (`ZenFolderCloud`, `zen_store_shared_folder`, `zen_store_cloudkit`)
and `ZenSync.start` use it, and the error classes are unchanged. An application words each code in
its own languages and never shows `error.message`. `ZenSyncStartCode.of(error)` reads the code
(null when the error is not a start failure). A cause that arises while sync runs, such as no iCloud
account, is a `ZenSyncIssue` on `status`, not a start failure.

## 🛟 When a file is damaged

`ZenStore.open` refuses to open over a file it cannot decrypt — the wrong key, damage, tampering —
and writes nothing, so the user's data is never replaced by an empty store. `ZenStore.erase` is the
deliberate way back, on the person's say: what was synced returns from the other devices, what was
not is gone. An incoming record that cannot be read, including one from a newer version of the
app, is skipped and named in `ZenSyncReport.problems`; the others still merge.

## 🧪 Test

```sh
cd client/zen_store && dart test
```

`package:zen_store/testing.dart` is test support for the packages that depend on this one: it holds
`ZenOfflineTransport`, which is online only inside an explicit sync, so a test can say a device is
offline between syncs (`pollEvery: null` does not make one). Import it from tests only:
`task verify:boundaries` fails if any library source depends on it, so nothing in a release build
refers to it.
