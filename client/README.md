# client/ — the Dart/Flutter framework libraries

[![jZen](https://img.shields.io/badge/jZen-monorepo-blue.svg)](https://github.com/jZenDev/jZen)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](../LICENSE)

**Flutter framework libraries that tree-shake by design: only the code your target platform needs ships.**

`client/` is the Dart/Flutter side of the jZen **framework**: a [pub
workspace](https://dart.dev/tools/pub/workspaces) of reusable **library** packages. The
applications that assemble them live under [`apps/`](../apps/zen_demo/README.md), a *second*
workspace that path-depends into these libraries. The two workspaces resolve independently, and
the repository root stays language-neutral (ADR-001).

Every package shares one product version (`0.1.0` today) — jZen is versioned in lockstep
(STANDARDS "Versioning").

## 📦 Packages

| Package | Responsibility |
|---|---|
| `zen_core` | Universal result types (`ZenResult`/`ZenError`), value objects, logging, and `ZenLocales` (the supported-locale declaration). Framework-free — depends only on `meta` and small standard libraries, and that isolation is defended, not tolerated. |
| `zen_transport` | The dual-mode `ZenClient` and `ZenWebSocket`, the compile-time codec selector, and the generated Protobuf messages (`lib/generated/`). |
| `zen_identity` | The `IdentityRepository` contract and its Supabase-backed implementation, called over `zen_transport`. |
| [`zen_secure_store`](zen_secure_store/README.md) | The Keychain/Keystore-backed `TokenStore` that keeps the session's refresh token in the OS credential store. |
| [`zen_store`](zen_store/README.md) | **jZen Local.** Encrypted, offline-first persistence: proto messages by collection and id, merged across devices field by field, with real conflicts handed to the person (ADR-065). Pure Dart; includes `ZenFolderCloud`, the CloudKit stand-in for development. |
| [`zen_store_cloudkit`](zen_store_cloudkit/README.md) | **jZen Local.** CloudKit sync (`CKSyncEngine`, end-to-end encrypted fields) and iOS Data Protection, on iOS 17 and macOS 14. A Swift package. |
| [`zen_store_key`](zen_store_key/README.md) | **jZen Local.** The store's key on every platform (Keychain, Keystore, Credential Manager, libsecret), never made over existing files. |
| [`zen_store_shared_folder`](zen_store_shared_folder/README.md) | **jZen Local.** Sync over a folder the person chooses and a sync service of their own keeps in step (Android, Windows, Linux): one directory per device, every file encrypted. Pure Dart. |
| [`zen_save_file`](zen_save_file/README.md) | **jZen Local.** `zenSaveFile(name, bytes)`: save data to a file the person chooses, through the system save sheet on iOS, Android and desktop and a download on the web. |
| [`zen_store_folder`](zen_store_folder/README.md) | **jZen Local.** Choosing the sync folder and reaching it: the system folder dialog on Windows and Linux, the Storage Access Framework on Android. |
| [`zen_store_sync`](zen_store_sync/README.md) | **jZen Local.** The one call that starts sync: `ZenSync.start` picks CloudKit, the shared folder or `ZenFolderCloud` from `ZEN_PLATFORM` and `ZEN_SYNC`, refusing the web and other unsupported combinations. |
| [`zen_ui_store`](zen_ui_store/README.md) | **jZen Local.** The banner and screens where the person chooses between devices' versions of a record in conflict. |
| [`zen_ui_lock`](zen_ui_lock/README.md) | **jZen Local.** An optional PIN in place of a sign-in: the lock, its screens, and the gate that covers the app. |
| [`zen_ui_identity`](zen_ui_identity/README.md) | Adaptive Flutter UI for the identity flows (login, register, profile, roles). Speaks the `zen_identity` contract only. |
| [`zen_ui_navigation`](zen_ui_navigation/README.md) | Adaptive, responsive navigation layer (`ZenNavigation`). |
| [`zen_ui_widgets`](zen_ui_widgets/README.md) | Shared adaptive widgets — `showAdaptivePresentation`, buttons, select, segmented control, switch row, date and amount fields (with range pairs), and the shared `FocusRing`; Cupertino on Apple platforms, Material elsewhere. |

A **Local** app (jZen Local: no server, no sign-in) uses `zen_core`, the `zen_ui_*` packages and the ones
marked above, and none of `zen_transport`, `zen_identity`, `zen_secure_store` or `zen_ui_identity`.

`zen_core`, `zen_transport`, and `zen_identity` are documented here; the other packages
carry their own READMEs because they are shaped for eventual pub.dev publication (they already
ship their own `LICENSE`), which gives them an audience the monorepo view does not serve. `zen_ui_navigation`
and `zen_ui_identity` also have an `example/` app demonstrating them in isolation.

## 🎛️ Apps use these controls, not raw Material

An application's screens are assembled from `zen_ui_widgets` (buttons, select, segmented control,
switch row, date and amount fields with range pairs, `showAdaptivePresentation`), `zen_ui_identity` and
`zen_ui_navigation` — never hand-rolled `ElevatedButton` / `DropdownButton` / `showDatePicker`, and
never a platform branch to choose Cupertino or Material. The controls own the idiom, the focus ring and
the announcement (WCAG 2.2 AA), so one fix reaches every app. A generic control that is missing is
added to `zen_ui_widgets`, not written per app. The widget-for-widget table, and a block to paste into
your coding agent's instructions, are in the root [`README`](../README.md#-build-screens-from-the-frameworks-controls-not-raw-material);
the rule is STANDARDS "Client UI: the framework's controls first".

## ⚙️ Client config is compile-time (the load-bearing rule)

The Dart/Flutter client keeps **compile-time config** (`String.fromEnvironment`) and
`if (dart.library.io)` / `if (dart.library.html)` conditional imports. This is not a
limitation: it is what lets the toolchain **tree-shake** native-only code (the Protobuf binary
path) out of the JS/Wasm web bundle, and web-only code out of the AOT-native binary. No native
code in a web bundle, and vice versa.

Consequently, **runtime config on the client is forbidden.** The build defines are:

| Define | Values | Meaning |
|---|---|---|
| `ZEN_ENV` | `dev` / `prd` | selects the default wire codec (dev → JSON; prd native → Protobuf; prd web → JSON). |
| `ZEN_PLATFORM` | `ios` / `android` / `web` / `macos` / `windows` / `linux` | the target platform; the UI packages assert it is set. |
| `ZEN_API_URL` | a URL | the backend base URL a runnable app or the e2e suite targets. |

The default codec is **computed** by `selectDefaultCodec()`, never hardcoded — a literal
default would silently disable the negotiation seam on whichever platform it is wrong for
(STANDARDS "Failures surface"). See
[`../docs/architecture/STANDARDS.md`](../docs/architecture/STANDARDS.md) "Client config is
compile-time".

## 🌐 Localization is typed and generated

Every package that renders text owns its own `lib/src/l10n/*.arb` and generates typed accessors
with `flutter gen-l10n` — never a runtime string-key lookup (ADR-009). `ZenLocales` in `zen_core`
declares what jZen itself **ships** (`shipped = {en, uk}`, fallback `en`), mirroring the server;
the **supported** set belongs to the application (ADR-044), which may include locales jZen has no
strings for — each framework delegate degrades to the fallback for those rather than refusing
them. An application composes the delegates in `MaterialApp.localizationsDelegates` and supplies
**no wording**.

Unlike the generated Protobuf messages, this output is **built, not committed** (gen-l10n ships
inside the Flutter SDK, so there is no toolchain boundary to carry it across). `task
generate:l10n` produces it; `task verify:contracts` fails if any of it is ever tracked.

## 🚀 Building, testing, running

From the repository root:

```bash
task deps:client     # resolve the pub workspace
task build:client    # flutter pub get, generate l10n, then dart analyze the whole workspace
task test:client     # run every package's Dart/Flutter tests
task test:client:mobile  # every Flutter suite (client/ and apps/) for ios, android and macos
```

`task test:client` iterates the workspace members (neither `dart test` nor `flutter test`
aggregates a workspace): a Flutter package runs under `flutter test` with the host `ZEN_PLATFORM`
and `ZEN_ENV=dev`; a pure-Dart package runs under `dart test`. It then runs the browser tests of
`zen_save_file` and `zen_transport` in headless Chrome, compiled to WebAssembly, so it needs Chrome
(`CHROME_EXECUTABLE` names one that Flutter does not find). To run one package's tests directly:

```bash
cd client/zen_transport && dart test test/zen_client_test.dart
```

`ZEN_PLATFORM` is compile-time, so a host run never builds the mobile side of a platform branch.
`task test:client:mobile` runs every Flutter suite under `client/` and `apps/` again with `ios`,
`android` and `macos`, on the Dart VM (no device needed), and CI runs it. A test written for one platform
says so in code, with an `if` or a `skip:` on a `zenIs*` constant.

The transport codec selector is compile-time, so it is tested by **recompiling** per
env/platform: `task test:client:matrix` runs the `dev → json`, `prd native → protobuf`,
`prd web → json` rows.

To run a package's `example/` app on a given platform, pass the define (see each `zen_ui_*`
README):

```bash
cd client/zen_ui_navigation/example
flutter run -d chrome --dart-define=ZEN_PLATFORM=web
```
