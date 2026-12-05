# zen_store_cloudkit

[![jZen](https://img.shields.io/badge/jZen-monorepo-blue.svg)](https://github.com/jZenDev/jZen)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

**CloudKit sync and Data Protection for a jZen Local application, on iOS 17 and macOS 14.**

Two things a Local app's `zen_store` needs from Apple's APIs, and nothing else:

- **`ZenCloudKitSync`** — the `ZenSyncTransport` a release build uses. `CKSyncEngine` against the
  user's private database, one CloudKit record per store record in a custom zone, the record's
  whole state in one `encryptedValues` field: encrypted on the device with keys in the user's
  iCloud Keychain, so Apple holds ciphertext whether or not Advanced Data Protection is on.
- **`ZenDataProtection.protectDirectory`** — iOS Data Protection `complete` on the store's
  directory, so its files are unreadable while the phone is locked. macOS has no such class; the
  store's own encryption covers it there.

The store's key is not here: every platform needs one, so it is `zen_store_key`'s
`ZenDeviceStoreKey` (ADR-075).

See `docs/architecture/DECISIONS.md` ADR-065.

## 🧘 Why this is its own package

A plugin imports `dart:ui`, and `dart test` cannot load `dart:ui`, so putting this in `zen_store`
would move that package's suite off the Dart VM — the same reason `zen_secure_store` is not part
of `zen_transport`.

## 🧩 Why `CKSyncEngine`

It is Apple's, and it owns what a hand-written sync loop would own badly: change tracking,
batching, retries, push-triggered fetches and change tokens. This plugin only hands it records and
hands back what it fetched, saved or refused. The merge stays `zen_store`'s: a save CloudKit refuses
because another device saved first comes back with the server's copy, the store merges it — or
records a conflict for the person — and sends it again.

## 🛟 A write that fails

The engine's state — which holds the change token — is saved only after everything delivered
before it (ADR-088). If the store cannot write (a full disk, a locked phone under Data Protection
`complete`), the change waits, `status` stays `unavailable` with the cause, and it is written at the
next retry, `syncNow` or local write. An app that quits first, or has more waiting than the 16 MiB
it keeps, starts again from the old state, from which CloudKit should deliver the change again. A
record from a newer version of the app holds the state back the same way until the app is updated.

None of this has been run against real CloudKit: that it delivers again what the saved state does
not cover is what `CKSyncEngine` is for, not something a test here shows.

## 📦 Swift Package Manager only

The plugin ships `darwin/zen_store_cloudkit/Package.swift` and no podspec. SwiftPM is Flutter's
default for iOS and macOS since 3.44, and the CocoaPods registry goes read-only on 2026-12-02. An
app created with a current Flutter is already on SwiftPM; an older one turns it on with
`flutter config --enable-swift-package-manager`.

## 🚀 Use

```dart
final directory = await getApplicationSupportDirectory();
await ZenDataProtection.protectDirectory(directory);   // before the store writes anything
final key = (await ZenDeviceStoreKey.load(dataDirectory: directory)).dataOrNull!;
final store = (await ZenStore.open(directory, deviceName: "Alex's iPhone", key: key)).dataOrNull!;

// One call, for every platform. The build's ZEN_PLATFORM and ZEN_SYNC choose the transport at
// compile time (STANDARDS "Client config is compile-time", ADR-079): CloudKit here on iOS and
// macOS, `ZenFolderCloud` with `ZEN_SYNC=folder` in development. The app reads neither define.
final sync = (await ZenSync.start(
  store,
  cloudKitContainerId: 'iCloud.com.example.app',
)).dataOrNull!;          // `ZenSync` is zen_store_sync's; this package is only the CloudKit transport
```

A missing iCloud account is not a start failure: sync starts and its `status` says why it is
waiting. Every reason sync stops — no account, iCloud Keychain off, this device's Keychain not
readable yet (`keychainUnreadable`: usually the device has not been unlocked since it started), the
account switched, the cloud data deleted, storage full, a record from a newer app version — is a `ZenSyncStatus` that
`zen_ui_store`'s `ZenSyncStatusBanner` shows. An account switch stops sync rather than uploading one
person's data into another's account; deleted cloud data stops sync rather than deleting the
device's.

## 🔑 What the app must declare

The CloudKit capability with one container, in each runner's entitlements
(`ios/Runner/*.entitlements`, `macos/Runner/*.entitlements`), the container created in the Apple
Developer portal and enabled for the app id:

```xml
<key>com.apple.developer.icloud-container-identifiers</key>
<array><string>iCloud.com.example.app</string></array>
<key>com.apple.developer.icloud-services</key>
<array><string>CloudKit</string></array>
```

An app without them still runs. `CKContainer` would end its process, so the plugin first reads
what the app is signed with, and `ZenSync.start` answers a `ZenUnknownError` coded `sync.cloudkit_not_entitled` (`ZenSyncStartCode`)
whose message names what is missing: the CloudKit service, the container (listed under `icloud-container-identifiers`), or, with no container
id passed, an application identifier (ADR-090). The check uses only public calls and refuses only
on what it has read: if it cannot read the signature, it lets sync start, as before. A build
that does not link the plugin, or any other refusal by the platform, is coded `sync.unavailable`. No
iCloud account is not a start failure: sync starts and `status` says `ZenSyncIssue.noAccount`. It has not
been run on a real device or in an App Store build.

Adding the CloudKit capability in Xcode also adds Push Notifications, which `CKSyncEngine` uses to
learn of other devices' changes. Both need a **paid Apple Developer Program membership**; until
then, develop two-device sync through `ZenFolderCloud` in `zen_store`.

## 🧪 Test

```sh
cd client/zen_store_cloudkit && flutter test
```

The suite drives the Dart half against every message the Swift half sends — fetched, saved,
refused, status, a reset of the cloud copy, a record from a newer version — with a real `ZenStore`
underneath — one whose directory it makes unwritable, for the failures — and pins
`protectDirectory`. The Swift targets with no Flutter dependency, `ZenRecordNames`,
`ZenDeliveryLedger` and `ZenCloudKitAccess`, have XCTest suites. `task test:client:swift` runs them (on
macOS; part of `task test` and of CI's `macos-runner` job). `swift test` in the package fails, since its
manifest refers to a `FlutterFramework` that a Flutter build generates, so the task copies the
Flutter-free targets into a scratch package in a temporary directory. It reads the targets from
`Package.swift`: a new Flutter-free test target is picked up by being declared, and one that needs
Flutter, or sets anything the scratch manifest would drop (compile settings, resources), fails the task
instead of being skipped. Syncing through real CloudKit needs a signed
build on two devices and is not covered by any suite here.
