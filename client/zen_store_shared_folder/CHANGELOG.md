# Changelog

## Unreleased

- `ZenSharedFolderSync.start` documents that `pollEvery: null` switches off polling only: a running transport still syncs when a record becomes unsent, so a test that needs a device offline stops the transport between syncs (#263).

## 0.1.0

- Initial release. `ZenSharedFolderSync`: a `ZenSyncTransport` over a synced folder, one
  subfolder per device, every file AES-256-GCM encrypted with a key derived from the shared sync
  key and its path bound in as associated data. `ZenFolderAccess` with `ZenDirectoryAccess` for
  `dart:io` (ADR-076).
