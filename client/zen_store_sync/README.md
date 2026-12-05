# zen_store_sync

[![jZen](https://img.shields.io/badge/jZen-monorepo-blue.svg)](https://github.com/jZenDev/jZen)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

**The one call a jZen Local application makes to start sync.** The build's `ZEN_PLATFORM` and
`ZEN_SYNC` choose the transport at compile time; the application reads neither.

```dart
final sync = await ZenSync.start(
  store,
  cloudKitContainerId: 'iCloud.com.example.app',   // iOS, macOS
  sharedFolder: access,                            // Android, Windows, Linux: the chosen folder
  syncKey: pairedKey,                              // null until the device is paired
);
```

| `ZEN_PLATFORM` | `ZEN_SYNC` unset | `folder` | `cloudkit` |
|---|---|---|---|
| `ios`, `macos` | CloudKit | `ZenFolderCloud` | CloudKit |
| `android`, `windows`, `linux` | shared folder | `ZenFolderCloud` | refused |
| `web`, unset, unknown | refused | refused | refused |

A refusal is a `ZenValidationError` that says which define is wrong, never a transport that syncs
nothing. `ZEN_SYNC=folder` also needs `ZEN_SYNC_FOLDER`.

**Every failure of `start` carries one code** in `ZenError.internalData['code']`, from the closed
set `ZenSyncStartCode` (`zen_store`); the error class is unchanged. An application words each code
in its own languages and never shows `error.message`, which is English for a developer:

| Code | Cause |
|---|---|
| `sync.refused_by_build` | This build can never sync (the web, an unknown platform, `ZEN_SYNC=cloudkit` off Apple, a release build carrying `ZEN_SYNC`, `ZEN_SYNC=folder` without `ZEN_SYNC_FOLDER`). A different build helps. |
| `sync.needs_folder` | The shared folder is the transport and no `sharedFolder` was passed: the person has not chosen one. |
| `sync.key_invalid` | The stored `syncKey` is not 32 bytes: it is damaged, and the device is paired again. |
| `sync.cloudkit_not_entitled` | The app is not signed for CloudKit or its container (ADR-090). |
| `sync.unavailable` | The transport cannot run here and none of the above says why (CloudKit without its plugin, the platform refusing the start, a `ZEN_SYNC=folder` directory that cannot be created). Retrying does not help on its own. |

No iCloud account is not a start failure: sync starts and `ZenSyncTransport.status` says
`ZenSyncIssue.noAccount`.

This is the only package that names both `zen_store_cloudkit` and `zen_store_shared_folder`, so
neither depends on the other. Why, and what is not verified: ADR-079.

The package imports `dart:io`, so a web compile fails at that import rather than at runtime; the
web is refused either way (ADR-073).
