# Changelog

## Unreleased

- **Fix:** a record deleted and written again no longer gets back a value the delete had seen. A field the new write left unset had no version, so another device's old value merged in with no conflict; it now stays empty, and a value set without seeing the delete conflicts with it unless a merge policy settles the two. `put`, `ZenBatch.put` and a `resolve` that keeps the record in a delete conflict alike; the log format is unchanged. A record already written again before this is not repaired.
- `stated:` on `ZenCollection.put` and `ZenBatch.put`: field numbers the write speaks for even when unset, so a record two devices created apart conflicts where one has a value and the other says there is none, where the value was taken without asking (#385). A write without it behaves as before; the log format is unchanged.
- Two devices holding the same record now encode it in the same bytes, so they stop sending it to each other. Two cases differed: two concurrent versions of one field written by one device in the same millisecond were encoded in either order, and a change several devices made alike could keep a different author and time on devices that merged it in another order (the latest is now kept on all). The log format is unchanged, and so are the values that merge. Two limits: under a merge policy, devices that merged in another order can still hold different values under one version vector and keep sending them; and a device on the earlier version keeps its own author and time, so the resending can continue until it is updated (read from the code, not tested).
- `package:zen_store/testing.dart` with `ZenOfflineTransport`: for tests, a transport that opens the real one only inside an explicit `syncNow` or `eraseEverywhere` and stops it again, so a device is offline between syncs. `pollEvery: null` cannot do that; it was moved here from `zen_demo_local`'s test support so that every package's tests share one (#339, #263).
- `ZenSyncIssue.keychainUnreadable`: this device's Keychain could not be read or written, so the record-name key is missing, usually because the device has not been unlocked since it started. It is not `keychainUnavailable` (iCloud Keychain off) (ADR-095, #341)
- `ZenSyncStartCode`: the closed set of codes a failed sync start carries in `ZenError.internalData['code']` (`sync.refused_by_build`, `sync.needs_folder`, `sync.key_invalid`, `sync.cloudkit_not_entitled`, `sync.unavailable`), and `ZenFolderCloud.start` codes its failure `sync.unavailable`. Error classes are unchanged; an application words the code, never `error.message` (ADR-094, #337).
- `ZenFolderCloud.start` documents that `pollEvery: null` switches off polling only: a running transport still syncs when a record becomes unsent, so a test that needs a device offline stops the transport between syncs (#263).
- **Behaviour change:** `ZenConflict.sides` holds every version in dispute, so one device can have several sides (`ZenConflictSide.device` repeats). A second value attributed to the same device, a record written again after a delete, and an edit that only cleared a field against a delete were hidden; all devices holding the same state now answer the same sides. A device that deleted a record while a disputed edit of its own is still held now has that edit as a side too, so it can be chosen. Do not index sides by device (ADR-089, #286).
- `ZenCollection.resolve(expect:)`: a precondition run inside the write's turn against the conflict as it stands then, so a version nobody was shown is not replaced (#286).
- A top-level proto3 field with implicit presence set to its default is stored as unset, so `description = ''` and `clearDescription()` are one value and no longer conflict; `ZenStore.collection(explicitPresence: {…})` names the `optional` fields, which keep the distinction (#245).
- `expect` on `ZenCollection.put`/`delete` and `ZenBatch.put`/`delete`: a precondition run inside the write's turn against the record as it stands then, so a sync's delete cannot be written over (#251).
- `ZenStore.collection(syncs: false)`: a device-only collection, never sent or accepted by a transport, yet written atomically with synced collections by `writeAll` (#252).
- `ZenStore.writeAll(ZenBatch)`: puts and deletes across collections and shards saved as one — a crash leaves all of the batch or none (a `journal.zen` finished at the next `open`); to a transport it is ordinary per-record changes (ADR-084, #232).
- `ZenPairing`: the 77-character code (QR text behind `zenpair1:`) that carries the sync key to a new device (ADR-077).

## 0.1.0

- Initial release. `ZenStore` and typed `ZenCollection`s over proto messages, AES-256-GCM files
  on the device, merged per field by version vector; `ZenConflict` for what only a person may
  settle, with `conflicts`, `conflictFor` and `resolve`; `ZenSyncTransport` and `ZenSyncStatus`,
  `ZenFolderCloud` (a CloudKit stand-in for development), `ZenSyncReport` and `ZenStorageError`
  (ADR-065).
