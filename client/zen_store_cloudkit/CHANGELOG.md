# Changelog

## Unreleased

- A record-name key the Keychain cannot load is reported as `ZenSyncIssue.keychainUnreadable` instead of `other` with only the platform's English text; a missing entitlement stays `other`. A test fails if an issue string the Swift side sends is not a `ZenSyncIssue` (ADR-095, #341)
- `ZenCloudKitSync.start` codes a missing entitlement `sync.cloudkit_not_entitled` and a missing plugin or any other platform refusal `sync.unavailable` (`ZenSyncStartCode`); error classes are unchanged. No iCloud account stays a status (`ZenSyncIssue.noAccount`), not a start failure (ADR-094, #337).

## 0.1.0

- Initial release. `ZenCloudKitSync`: `CKSyncEngine` against the user's private database, each
  record end-to-end encrypted in `encryptedValues`; `ZenKeychainStoreKey`: the store's key in the
  Keychain and iOS Data Protection on its directory. iOS 17 and macOS 14 (ADR-065).

## Unreleased

- An app that is not signed for CloudKit (no iCloud services entitlement, no `CloudKit` in it, the
  container not listed) no longer crashes at start: `ZenCloudKitSync.start` fails naming the cause
  (ADR-090, #285).
- A change the store cannot write now waits and is retried, and CloudKit's change token is saved
  only after it. A record this version of the app cannot read holds the token back too. The status
  that says so is no longer replaced by `upToDate`. `ZenCloudKitSync.start` takes `retryEvery`
  (ADR-088, #284).
- A record whose save was refused is handed to the engine again after the merge, not only at the
  next launch or edit.
- A reset of the cloud copy reaches the store before the engine starts, and kept system fields are
  used only for the record and zone they name.

- Record names are an HMAC of `<collection>:<id>` under a key in a synchronizable Keychain item;
  the plain name moves into the encrypted state. Records live in a new zone `<zone>_v2`; the old
  zone is deleted after the device uploads again (ADR-083, #236).

- `ZenKeychainStoreKey` moved to `zen_store_key` as `ZenDeviceStoreKey` (every platform needs it,
  not only Apple's). `protectDirectory` stays here as `ZenDataProtection.protectDirectory` (ADR-075).
