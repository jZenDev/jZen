# jZen

[![CI](https://github.com/jZenDev/jZen/actions/workflows/ci.yml/badge.svg)](https://github.com/jZenDev/jZen/actions/workflows/ci.yml)
[![GitHub](https://img.shields.io/badge/GitHub-jZenDev-blue.svg)](https://github.com/jZenDev/jZen)
[![go-task](https://img.shields.io/badge/orchestrated%20with-go--task-00ADD8.svg)](https://taskfile.dev)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

**One protobuf contract drives your Java backend, your Flutter client, and your admin panel —
JSON or binary, over the same endpoints, with nothing to hand-sync.**

## ✨ Why jZen

- 🔄 **Contract-first, always in sync.** Edit one `.proto` model; Java DTOs, Dart messages, and
  admin TypeScript types regenerate together, and `task verify:contracts` fails the build the moment
  any of them drifts.
- 🔀 **Dual-mode transport, one codebase.** A single request header switches the wire format
  between canonical JSON and Protobuf binary — no branching in your resources or your client code.
- 🔐 **Auth and admin, included.** Supabase-backed login, role loading, and a full admin-user CRUD
  surface come from the framework, not something every new app rebuilds.
- 🚀 **Cheap to run, fast to wake.** Ships as a native image on Cloud Run scaled to zero — pennies a
  month idle, and a cold request answers in **~1.5s** (see "Capacity" under Deploy, below).
- 🪶 **Or no server at all.** A *Local* app is the Flutter client alone — no backend, no sign-in —
  with its data on the user's own devices, synced through their iCloud on Apple's platforms and
  through a folder of their choosing elsewhere. Edits merge field by field,
  and anything that cannot merge is put to the person to decide, never silently dropped. An
  optional PIN closes the app instead of a login.
- 🧪 **No mocks at the finish line.** The reference app's end-to-end suite runs against a real
  Supabase + Quarkus stack, the same gate that has to be green before anything ships.

jZen is a **framework/platform for building products**, not a single deployable app.
`server/` (Java/Quarkus) and `client/` (Dart/Flutter) are reusable **framework libraries**;
`apps/<app>/{<app>_client, <app>_server, <app>_admin}` are the **applications** that assemble
them. An application comes in one of two shapes: **full-stack** (client, server and admin panel,
everything below) or **Local** (the client alone, see [jZen Local](#-jzen-local-no-server-no-sign-in)).
There are two reference apps: `zen_demo`, the full-stack one, which doubles as the product
showcase and the living end-to-end test stand, and [`zen_demo_local`](apps/zen_demo_local/README.md),
its Local counterpart.

The stack is Quarkus, PostgreSQL, and Supabase on the server; Flutter on the client;
react-admin for administration; and one contract, declared in protobuf, binding all three. The
one mechanism the rest is arranged around is a **dual-mode transport**: a developer defines a
domain model and one request header, `X-Zen-Transport`, negotiates whether it travels the wire
as canonical proto3 JSON or Protobuf binary — over the same typed endpoints, with no branch in
the resource or the caller.

[`ARCHITECTURE.md`](ARCHITECTURE.md) maps the deeper docs: the philosophy is stated in
[`docs/architecture/MANIFESTO.md`](docs/architecture/MANIFESTO.md) (itself an application of
[`docs/ZEN_ARCHITECTURE.md`](docs/ZEN_ARCHITECTURE.md)); the architecture as built is in
[`docs/architecture/BLUEPRINT.md`](docs/architecture/BLUEPRINT.md); the rules that keep it
honest are in [`docs/architecture/STANDARDS.md`](docs/architecture/STANDARDS.md). **Read those
before non-trivial work — they are the source of truth, and this README only points at them.**

## 🚦 Status — what works, and what does not yet

**The framework is complete and gated; it is not yet production-ready, and the difference is
deliberate.** Everything described below runs today: the transport seam, auth, jobs, email, the
admin surface, the reference app, and the full test and contract-drift gates. What is *not* done
is the last mile to shipping a product:

- **The packages are unpublished.** Everything is `0.1.0` and consumed by **local path** — there
  is no pub.dev, Maven, or npm release yet, so an app outside this repository cannot depend on
  jZen by version.
- **Only the backend has a deploy path**, and it has never actually been run against real GCP.
  The web app and admin panel have no deploy task yet.

The full list, with what "done" means for each, is the appendix in
[`ROADMAP.md`](docs/architecture/ROADMAP.md). Nothing there is a hidden defect — they are stated
boundaries, and this note exists so you meet them here rather than discover them later.

## 🚀 See it run

The fastest way to watch the whole product work end to end is the reference app:

```bash
task run:demo
```

This boots the local Supabase stack, starts the Quarkus backend, and runs `zen_demo` in Chrome
pointed at it. `zen_demo` is both the showcase and the living test stand: the same flows a
human walks through here are asserted headlessly by `task test:e2e` (the release gate) against
the same real stack, with no mocks. See
[`apps/zen_demo/README.md`](apps/zen_demo/README.md) for what it exercises.

## 🪶 jZen Local: no server, no sign-in

Not every product needs a backend. A **Local** app is the client tier alone — for a personal app
whose data belongs on its owner's devices, where a server, a database and an account would be pure
cost. It runs on **iOS, macOS, Android, Windows and Linux** — not the web, which has nowhere durable
to keep an encrypted store offline — and is built from the same packages as any jZen client, plus
the Local packages below. How it syncs follows the platform, chosen at compile time (ADR-073): CloudKit on
iOS 17 and macOS 14, and elsewhere a folder the person's own sync service keeps in step (Dropbox,
OneDrive, Syncthing, ...). [`apps/zen_demo_local`](apps/zen_demo_local/README.md) is the reference
app for the mode — a chore list with no server — and the way to see two devices merge and conflict
on one Mac or PC.

| Package | What it gives a Local app |
|---|---|
| [`zen_store`](client/zen_store/README.md) | The data: proto messages by collection and id, encrypted on the device (no database), fully offline, answering with `ZenResult` like `ZenClient` does. |
| [`zen_store_cloudkit`](client/zen_store_cloudkit/README.md) | The sync: CloudKit in the user's private iCloud database, end-to-end encrypted, plus iOS Data Protection on the store's directory. |
| [`zen_store_key`](client/zen_store_key/README.md) | The store's key on every platform: Keychain, Android Keystore, Windows Credential Manager or libsecret, this device only. |
| [`zen_store_shared_folder`](client/zen_store_shared_folder/README.md) | The sync on Android, Windows and Linux: a folder the person chooses and a sync service of their own keeps in step, one directory per device, every file encrypted. |
| [`zen_store_folder`](client/zen_store_folder/README.md) | Choosing that folder: the system folder dialog on Windows and Linux, the Storage Access Framework on Android. |
| [`zen_store_sync`](client/zen_store_sync/README.md) | The one call that starts sync, choosing CloudKit, the shared folder or `ZenFolderCloud` from the build. |
| [`zen_ui_store`](client/zen_ui_store/README.md) | The choice: a banner and screens where the person picks between devices' versions when they conflict. |
| [`zen_ui_lock`](client/zen_ui_lock/README.md) | The door: an optional PIN in place of a login, with "Forgot PIN?" through Face ID or the device passcode. |

**How sync treats your users' data.** Two devices editing *different* fields of a record merge on
their own, and so do equal edits. Anything else — the same field changed differently on two
devices, or a delete on one against an edit on the other — becomes a **conflict**: every version is
kept, on every device, the record refuses further writes, and `zen_ui_store`'s banner and screens
show the person every version in dispute and let them choose. Nothing is ever resolved by "the last write wins".

**How it is stored.** No database: a set of files in the app's own data directory, each encrypted
with AES-256-GCM under a key kept in the platform's secure storage (Keychain, Keystore, Credential
Manager, libsecret); everything works offline. In iCloud each record
is one CloudKit field encrypted end to end, so Apple holds ciphertext, not the keys — the details
are in [`zen_store`'s README](client/zen_store/README.md#-how-it-is-stored-on-the-device).

**What is not verified.** Everything above is built and tested on a host (a Mac), with two real app
sessions merging through the folder transport. Not run: real CloudKit (needs a paid Apple Developer
Program membership), the Android folder access on a device, camera QR scanning (the typed code works),
a real sync service (Syncthing, Dropbox, OneDrive), and Windows and Linux hardware. Windows has no
Windows Hello for "Forgot PIN?" until `local_auth_windows` builds again (ADR-081, ADR-086). The table is in
[`zen_demo_local`'s README](apps/zen_demo_local/README.md#verification-matrix) and ROADMAP item 9.

What it gives up: rules a server would enforce (a balance, a budget, anything across records) are
the app's to enforce on every device. ADR-065 in [`DECISIONS.md`](docs/architecture/DECISIONS.md)
has the full design and its limits.

## 📦 Repository map

The single most important structural fact: `server/` and `client/` are the **framework
libraries**; `apps/` holds the **applications** that assemble them. The repository root stays
language-neutral — only `Taskfile.yml` lives there; there is no root `pom.xml` or root
`pubspec.yaml`.

| Directory | What it is |
|---|---|
| [`server/`](server/README.md) | Java/Quarkus framework libraries (multi-module Maven): the transport seam, identity, email, jobs. |
| [`client/`](client/README.md) | Dart/Flutter framework libraries (pub workspace): core, transport, identity, the `zen_ui_*` UI packages, and the Local-app packages (`zen_store`, `zen_store_cloudkit`, `zen_ui_store`, `zen_ui_lock`). |
| [`apps/`](apps/zen_demo/README.md) | The applications built on the framework: the `zen_demo` reference app (client + server + admin panel) and `zen_demo_local`, the Local reference app ([client alone](apps/zen_demo_local/README.md)). |
| [`admin/`](admin/README.md) | `@jzen/admin-core`, the reusable react-admin scaffold each app assembles into its own panel. |
| [`proto/`](proto/README.md) | The canonical protobuf contract (`zen.v1`) — the source of truth every language generates from. |
| [`supabase/`](supabase/README.md) | Local Supabase stack config (auth, database, ports). |
| [`scripts/`](scripts/README.md) | One-shot dev-loop helpers the `run:*` tasks shell out to. |
| [`docs/architecture/`](docs/architecture/) | MANIFESTO, BLUEPRINT, STANDARDS, ROADMAP, and the DECISIONS log. The deep reference. |

## 🧭 Orchestration: `task` is the only entry point

[`Taskfile.yml`](Taskfile.yml) ([go-task](https://taskfile.dev), `brew install
go-task/tap/go-task`) is the single orchestrator. It **triggers native tools, never replaces
them** — `mvnw` owns Java, `dart pub` owns Dart, `pnpm` owns TypeScript. Run `task --list` for
the full, always-current set; the commands below are the ones you need first.

It spans three audiences, not just local dev: the `run:*` tasks are the **local** loop; `build`,
`test`, `verify:contracts`, and `verify:docs` are the **CI gates** (wire them into your pipeline);
and `deploy:cloudrun` is **release**. The `desc` in `task --list` tells you which is which.

## 🏁 Quick start — running it

Prerequisites: the Supabase CLI, Docker (running), gcloud, and Google Chrome, which
`task test:client` runs its browser tests in (set `CHROME_EXECUTABLE` to one Flutter does not
find). Everything the build itself consumes is **version-pinned**, and each pin lives in the file
its own ecosystem already reads — there is no universal version manager over the top, for the same
reason the orchestrator does not replace `mvnw`/`dart pub`/`pnpm`:

| Pin | File | Applied by |
|---|---|---|
| JDK (GraalVM CE 25) | [`.sdkmanrc`](.sdkmanrc) | [SDKMAN](https://sdkman.io) — `sdk env` (`sdk env install` first time) |
| Flutter — **and Dart with it** | [`.fvmrc`](.fvmrc) | [FVM](https://fvm.app) — `fvm use` |
| Node | [`.nvmrc`](.nvmrc) | [nvm](https://github.com/nvm-sh/nvm) — `nvm use` |
| pnpm | `packageManager` in `package.json` | [corepack](https://nodejs.org/api/corepack.html) — `corepack enable`, then it is automatic |

**Building for Android needs a JDK too — same version, different distribution.** Android's Gradle
plugin cannot build on a **GraalVM** JDK: its `jdkImage` transform shells out to `jlink`, which
fails there at *every* version (17, 21 and 25 alike). A standard build of the same Java 25 works,
so the version stays aligned across the whole product and only the distribution differs:

```bash
sdk install java 25.0.3-tem
flutter config --jdk-dir "$HOME/.sdkman/candidates/java/25.0.3-tem"
```

`--jdk-dir` is a machine-wide Flutter setting and outranks `JAVA_HOME`, `GRADLE_OPTS` and
`org.gradle.java.home`, so it is the only place worth setting it. Per-target requirements — Xcode,
simulator runtimes, emulator images — are in
[`apps/zen_demo/zen_demo_client/README.md`](apps/zen_demo/zen_demo_client/README.md).

```bash
task doctor
```

`doctor` reads each expected version out of those same files rather than restating it, so a pin
has exactly one home and the check cannot drift from what the tools enforce. It reports `DRIFT`
and exits non-zero on a mismatch, naming the command that fixes it — rather than letting you find
out later as a confusing build failure, or as output that silently differs from everyone else's.
`task format` is the concrete case: the committed Dart layout is what Dart 3.14.0 produces.

The switchers are optional. A matching version installed any other way still passes; they are
only what makes fixing a drift a one-liner. Note SDKMAN ships `sdkman_auto_env=false`, so
`.sdkmanrc` applies when you run `sdk env`, not on `cd`.

Then bring up the backend against a local Supabase stack:

```bash
task run:all
```

`run:all` starts **Supabase and the backend only**; the admin panel is a separate surface you
start on its own. Where each surface comes up:

| Surface | Command | URL |
|---|---|---|
| Backend API (Quarkus dev mode) | `task run:all` / `task run:server` | `http://localhost:8080/api/v1` |
| Reference app (`zen_demo`, in Chrome) | `task run:demo` | backend on `:8085` (see note) |
| Reference app on a phone or desktop | `task run:demo:native` | see [Running natively](#running-natively-ios-simulator-android-emulator-macos) |
| Admin panel (react-admin dev server) | `task run:admin` | `http://localhost:5173` (proxies `/api`) |
| Supabase API / DB / Studio | `task run:supabase` | `54321` / `54322` / `54323` |

Note: `task run:demo` and `task test:e2e` run the backend on `ZEN_APP_PORT` (default `8085`),
deliberately, so a leftover stack shadowing `:8080` cannot interfere. `task run:server` and
`task run:all` use the Quarkus dev default `:8080`.

## 📱 Running natively (iOS Simulator, Android emulator, macOS)

The same `zen_demo` that runs in Chrome also runs as a real app. No paid developer account and no
signing identity are needed for any of this — a simulator, an emulator and a local macOS build are
the boundary, and everything below stays inside it.

Boot whatever you want to run on — an iOS Simulator (Xcode ▸ Open Developer Tool ▸ Simulator), an
Android emulator, or nothing at all for macOS — then start the backend in one terminal and the app
in another:

```bash
task run:all                                              # backend on :8080

ZEN_API_URL=http://localhost:8080 task run:demo:native    # the app
```

**You are not expected to know any device ids.** If one device is attached it is used; if several
are, you get a menu:

```
Several devices are attached:
  1) sdk gphone16k arm64          android  emulator-5554
  2) iPhone 17 Pro                ios      A135450C-6ACC-4F69-B08D-0A662E63D1AF
  3) macOS                        macos    macos
Which one? [1-3]
```

Pass `ZEN_TARGET=<id-or-name>` to skip the question — `ZEN_TARGET="iPhone 17 Pro"` works, and so
does the id. The platform is read from Flutter, not guessed, so nothing needs telling twice.

To run against the **deployed** backend instead of a local one, drop `ZEN_API_URL` and pass your
project: `GCP_PROJECT=<project> task run:demo:native`. The URL is resolved from Cloud Run at that
moment rather than written down anywhere, so there is no stale address to trip over; if nothing
answers, the task says so and names what to set instead of silently building against a dead host.

One wrinkle that is not ours to fix: an **Android emulator** reaches your machine's localhost as
`10.0.2.2`, so a local backend is `ZEN_API_URL=http://10.0.2.2:8080` there.

**To compile every runner without running anything** — the check worth doing after adding or
upgrading a Flutter dependency, since no test suite compiles a runner:

```bash
task build:apps:runners     # every runner this host can build, also part of `task build`
                            # (macOS + iOS on a Mac, Android on either, Linux/Windows on their own hosts)
```

**Testing the email links.** A confirmation or recovery link returns to `zendemo://auth-callback`,
a custom scheme registered per platform. To exercise it from the terminal, take the `token_hash`
from a mailed link (the local mailbox, [docs/EMAIL_AUTH.md](docs/EMAIL_AUTH.md)) and open:

```bash
xcrun simctl openurl booted "zendemo://auth-callback?token_hash=…&type=recovery"
adb shell "am start -a android.intent.action.VIEW -d 'zendemo://auth-callback?token_hash=…&type=recovery'"
open "zendemo://auth-callback?token_hash=…&type=recovery"   # macOS
```

A native build signs in through the same backend the web app uses; the scheme only decides where
the link comes *back* to. It must match in three places or the flow fails quietly — the platform
manifests, `ZEN_AUTH_REDIRECT_URI`, and the server's `AUTH_REDIRECT_URIS` allowlist, which accepts
it only on an exact match. `task verify:deploy` checks the deployed half of that for you.

> **Android needs a non-GraalVM JDK** — see the note above. `run:demo:native` checks before
> building and tells you exactly what to run, because the underlying failure is a `jlink` stack
> trace that names neither the JDK nor the reason.

## 🛠️ Quick start — developing on it

```bash
task deps     # resolve deps for every sub-project (native tools do the work)
task build    # verify:contracts, then build server + client + apps + admin
task test     # every suite, including test:e2e (the live release gate)
```

The workflow that makes jZen coherent is **contract-first**, and it flows one direction:

```
proto/zen/v1/*.proto  ──▶ Java DTOs + Dart messages + OpenAPI schemas
Quarkus resources     ──▶ REST paths/verbs/status ──▶ openapi.json ──▶ admin TypeScript types
```

Edit a model in [`proto/`](proto/README.md) or a resource in `server/`, then:

```bash
task generate          # regenerate everything — always green if the generators succeed
task verify:contracts  # regenerate, then fail if a committed generated file drifted (the CI gate)
```

`task verify:contracts` regenerates every cross-language artifact and **fails if any committed
generated file drifted** — the drift gate. Wire it into CI. (One task, `sync:contracts`, before
ADR-049.)

The golden rules a new contributor trips over first:

- **Generated files are committed across a toolchain boundary and never hand-edited.** Fix the
  `.proto` or the annotation and regenerate; editing a derived artifact is a defect
  `verify:contracts` will catch. See STANDARDS "Code generation".
- **Client config is compile-time.** The Dart/Flutter client uses `String.fromEnvironment`
  (`ZEN_ENV`, `ZEN_PLATFORM`) and conditional imports so the toolchain can tree-shake native
  code out of the web bundle and web code out of the native binary. Runtime config on the
  client is forbidden. The **server** is the deliberate opposite (runtime MicroProfile config).
- **Nothing swallows a failure.** No task hides a red suite; the client surfaces a `ZenError`
  rather than a null payload on a decode failure. See STANDARDS "Failures surface".

Adding an **endpoint** (a proto message, a resource, the dual-mode wiring, the OpenAPI merge)
and adding a **package** both follow the framework/apps split — see
[`server/README.md`](server/README.md) and [`client/README.md`](client/README.md). `task
test:e2e` runs `zen_demo` against the real stack as the integration gate, so a change is not
"done" until that is green.

`task verify:docs` checks this documentation itself: every `task` name mentioned in any README
resolves in `task --list`, and every module's `LICENSE` is byte-identical to the root one.

## 🧩 Building your own app on jZen

jZen is a framework, so the deliverable is *your* application, and you build it by **depending on
the libraries as versioned packages** — never by copying their code. That distinction is the
whole point: an app that depends on `zen_transport 0.1.0` moves to `0.2.0` by bumping a version,
the same way you would with any `dart pub add` / Maven / `pnpm add` dependency. A framework you
copy-pasted could not be upgraded at all. The reference app `zen_demo` is the worked example of
the wiring; read it end to end as the tutorial for *how* the pieces fit — not as a template to
duplicate.

A new app is a folder `apps/<app>/` with up to three surfaces, each **consuming** a tier of the
framework:

- **`<app>_server`** — a Quarkus module that inherits `zen-parent` and resolves the framework
  libraries as Maven dependencies. It owns its own domain resources, `proto/` messages,
  `META-INF/openapi.yaml`, and any app-specific Flyway migrations (band 1000+).
- **`<app>_client`** — a Flutter package that depends on `zen_core` / `zen_transport` /
  `zen_identity` / `zen_ui_*`. It composes the screens **from the framework's controls** (see below)
  and owns only its own wiring and wording.
- **`<app>_admin`** (optional) — a react-admin panel depending on `@jzen/admin-core`.

**How that dependency is expressed, and where it's headed.** Today the framework packages are
**unpublished** (all `0.1.0`, `publish_to: none`), so an app inside this repository consumes them
by **local path** — a `path:` dep into `client/`, a `<relativePath>` inheritance for Maven, a
source alias for the admin scaffold. That path dependency *is* the distribution mechanism for now
(STANDARDS "Package modularity"). **The goal is publication** — `zen_*` to pub.dev, the Java
modules to a Maven registry, `@jzen/*` to npm — at which point an external app depends on a
registry version instead of a path, and `0.1.0 → 0.2.0` is a version bump like any other. Until
then, an out-of-repo app points at a local checkout or a private registry; it never vendors the
source.

Register an in-repo app client in `apps/pubspec.yaml`'s workspace and the app server under the
`apps/*/…_server` build, and the same `task build` / `task test` cover it. The framework
resources you inherit for free (auth, admin-user management, the jobs trigger) are in
[`server/README.md`](server/README.md); what each surface assembles is in
[`apps/zen_demo/README.md`](apps/zen_demo/README.md). Testing is the same story as the reference
app: unit suites per surface, plus your own live end-to-end suite modelled on `zen_demo`'s — a
second app gets its *own* e2e gate.

### 🎛️ Build screens from the framework's controls, not raw Material

An app's Flutter screens are **assembled from the framework's UI packages** — `zen_ui_widgets` for the
generic controls, `zen_ui_identity` for sign-in/register/profile, `zen_ui_navigation` for the shell.
The framework owns how a control looks on each platform (Cupertino on Apple, Material elsewhere), how
it is announced, where focus shows and its contrast — to WCAG 2.2 AA — and your app supplies content
and callbacks. Hand-rolling these per screen is how apps drift and how accessibility gaps get copied
nine times; fixing a control once in the framework fixes it in every app.

| You need | Use (`package:zen_ui_widgets/zen_ui_widgets.dart`) | Not |
|---|---|---|
| A dialog or sheet for a form/detail | `showAdaptivePresentation` | `showDialog`, `showModalBottomSheet` |
| Actions on a list item | `ZenListItemActions` with labeled `ZenListItemAction`s | hand-rolled platform-specific row actions |
| An action button | `ZenButton` (`primary` / `secondary` / `text`) | `ElevatedButton`, `FilledButton`, `OutlinedButton`, `TextButton` |
| One choice from a list | `ZenSelect<T>` | `DropdownButton`, `DropdownButtonFormField` |
| A few exclusive options | `ZenSegmentedControl<T>` | `SegmentedButton` |
| A boolean setting | `ZenSwitchRow` | `SwitchListTile` |
| A date, or a from/to period | `ZenDateField`, `ZenDateRangeField` | `showDatePicker`, two loose pickers |
| A text input | `ZenTextField` | `TextField`, `TextFormField` |
| A loading spinner | `ZenProgressIndicator` | `CircularProgressIndicator` |
| A decimal number, or a min/max pair | `ZenAmountField` + `normalizeAmount`, `ZenAmountRangeField` | `TextField` with a numeric keyboard |

Never branch on platform to pick Cupertino or Material for these — the package does it on a
compile-time constant so a build keeps only the idiom it takes. What a number *means* (minor units,
currency) stays in your app. If a generic control you need is missing, add it to `zen_ui_widgets`
(with its accessibility tests) rather than hand-rolling it. The full rule is
[`STANDARDS.md`](docs/architecture/STANDARDS.md) "Client UI: the framework's controls first"; the
controls are in [`client/zen_ui_widgets`](client/zen_ui_widgets/README.md).

**If you use a coding agent on your app**, put this in its instructions (your `CLAUDE.md`,
`AGENTS.md` or equivalent) — jZen's own agent files are not shipped with the packages, so your agent
will not learn it any other way:

```markdown
## UI controls

Build Flutter screens from the jZen framework's controls, never raw Material equivalents:
`ZenListItemActions` with `ZenListItemAction` for item actions; `ZenButton` (not
ElevatedButton/FilledButton/OutlinedButton/TextButton), `ZenSelect<T>` (not
DropdownButton), `ZenSegmentedControl<T>`, `ZenSwitchRow`, `ZenDateField` / `ZenDateRangeField` (not
showDatePicker), `ZenTextField` (not TextField/TextFormField), `ZenAmountField` / `ZenAmountRangeField`
(+ `normalizeAmount`), `ZenProgressIndicator` (not CircularProgressIndicator), and
`showAdaptivePresentation` (not showDialog/showModalBottomSheet), all from
`package:zen_ui_widgets/zen_ui_widgets.dart`. Sign-in and the shell come from `zen_ui_identity` and
`zen_ui_navigation`. Never branch on platform to pick Cupertino vs Material. Do not wrap these in
`Semantics(label:, button:)`: they already announce once. Money semantics (minor units, currency)
stay in the app; read `normalizeAmount(text)`. If a generic control is missing, add it to
`zen_ui_widgets` upstream rather than hand-rolling it in the app.
```

## 🚢 Deploy

**One task deploys the whole stack**, as a single Quarkus **native image** on Cloud Run:

```bash
task deploy:cloudrun
```

- **Backend, web app and admin panel — one container, one origin.** `deploy:cloudrun` stages both
  frontends before the native build (`build:web` → `/`, `build:web:admin` → `/admin/`) so the image
  serves them same-origin with the API. Same-origin is not a convenience: it is what lets the
  session cookie work without CORS credentials, and `StaticCacheHeaders` keeps the fixed-name entry
  files revalidating so a redeploy is not invisible to returning browsers.
- **Native mobile/desktop — later.** App-store and notarized-build pipelines are outside what the
  framework automates, and that one *is* fine to leave to each app.

> **Deployed and exercised; not published.** The stack has run on real Cloud Run against real
> Supabase — several defects in [`ROADMAP.md`](docs/architecture/ROADMAP.md) ("Defects surfaced by
> the first real deployment") were found only that way, and `task verify:deploy` asserts the
> deployment contract against a live service. What has *not* happened is **publishing**: no pub.dev
> or npm package, deliberately, until a second product has bent the API.

### ⚖️ Capacity: the defaults, and the reason for each

The Cloud Run deploy runs a **single instance by design** — a deliberate cost floor, not a scaling
ceiling. These are **defaults, not constants**: they are `vars` in `Taskfile.yml`, so an
application overrides them without touching the framework. The values below are sized for
`zen_demo`'s target (~2K MAU); nobody else has to live with them.

| Flag | Default | Why this default | What changing it costs |
|---|---|---|---|
| `--min-instances` | `0` | Nothing is paid while the service sits idle. The price is a cold start on the first request after a quiet period — **measured at ~1.49s mean** (see below). | Setting `1` removes cold starts and buys latency, at the cost of a warm instance around the clock. **Invalidates nothing.** |
| `--max-instances` | `1` | A ceiling the bill cannot escape. It is also why an attack on this service costs availability rather than money. | Raising it above `1` **silently breaks three pieces of in-process state**: any burst rate limiter, `JobScheduler`'s overlap guard, and any in-memory cache — none of them fails loudly. |
| `--concurrency` | `200` | Requests one instance serves at once. With `--max-instances=1`, this is the entire capacity of the service. | A pure capacity trade-off, no invariant attached. Together with `--timeout` it decides how cheap a denial-of-service is. |
| `--timeout` | `300s` | Cloud Run's per-request ceiling. | Lower is safer: the shorter the timeout, the more traffic an attacker needs to keep every slot occupied. No invariant attached. |
| `--memory` / `--cpu` | `256Mi` / `1` | What the native image needs for the target load. | Raise it if your application's workload is heavier. |

**What a cold start actually costs, on the live service:**

| | Measured |
|---|---|
| Cold request, end to end | **~1.5s** |
| Warm request, time to first byte | **~26ms** |
| Web app, fully loaded (warm) | 125ms, ~2.5 MB over 11 requests |

Method and full numbers: [`docs/plans/implemented/PERFORMANCE-REMEDIATION.md`](docs/plans/implemented/PERFORMANCE-REMEDIATION.md).

Two things worth knowing before you copy these defaults:

- **A ~1.5s first request is the deal `--min-instances=0` buys you.** Whether that is acceptable
  is a product decision.
- **In this deployment the instance is almost never warm.** The only recurring traffic is the
  hourly Cloud Scheduler tick, so the container starts, serves it, and scales back to zero — 24
  cold starts a day, and a real visitor arriving between ticks pays the full cold-start cost. An
  application with steady traffic will see this far less; one with none will see it every time.

Two consequences of scale-to-zero that are easy to miss, and that no test will catch:

- **Scheduled work must be driven from outside the container.** With `--min-instances=0` there is
  no thread alive at the hour a cron names, so an in-process `@Scheduled` usually does not fire —
  and when it does, that is an accident of traffic. One Cloud Scheduler entry calls an
  authenticated trigger endpoint instead (`zen-jobs`).
- **In-process state does not survive an idle period.** Anything whose window outlives the
  instance — a login-attempt counter, a daily quota — belongs in Postgres. Short-window state (a
  per-second burst counter) is fine in memory, because the traffic that would exceed it is what
  keeps the instance alive in the first place.

The `deploy:cloudrun` task summary (`task --summary deploy:cloudrun`) lists the required Secret
Manager secrets and the one-time scheduler setup. See STANDARDS "Deployment model" for the full
reasoning behind this posture.

## 📄 Licence and contribution

jZen is licensed under the **Apache License 2.0** — see [`LICENSE`](LICENSE). Each framework
library and application module carries a byte-identical copy in its own directory. The product
is versioned in lockstep: every package and module shares one version (`0.1.0` today), which
*is* the product version (STANDARDS "Versioning").

Decisions that change an earlier architecture document are recorded, with justification, in
[`docs/architecture/DECISIONS.md`](docs/architecture/DECISIONS.md) — an append-only archive.
Before non-trivial work, read the architecture set and follow STANDARDS; that is the whole of
the contribution guide.
