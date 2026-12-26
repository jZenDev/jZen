# jZen Roadmap

The build order, from the first skeleton to the finished framework. Each step
is independently shippable and independently testable — a change to one package must be
provable in isolation (the atomic-upgrade rule in [`STANDARDS.md`](./STANDARDS.md)).

Status legend: ✅ done · ▶ next · ☐ pending

## Step 0 — Skeleton ✅

Delivered by this pass. No migrated source; structure and orchestration only.

- Directory layout, multi-module Maven backend, Dart pub workspace, `admin`
  scaffold, `supabase/config.toml`, the four architecture docs, and `Taskfile.yml`.
- **Verified:** `server/` builds all backend modules green (`./mvnw package`); the Dart
  workspace resolves (`dart pub get`); `admin` builds (`pnpm build`); the Taskfile
  parses and `task doctor` reports the toolchain; the `verify:contracts` gate catches a
  drifted generated file.

## Step 1 — Walking skeleton ✅

The first executable proof of the hardest mechanism: dual-mode transport end to end.
Delivered.

- `proto/zen/v1/health.proto` — one `HealthStatus` message, compiled to Java in the new
  `zen-proto` leaf module (a dependency-free module for generated code, so the protobuf
  plugin never has to resolve an unbuilt internal jar).
- `zen-transport` seam: `ZenTransportFormat`, `ZenTransportFilter` (@PreMatching, gated
  to `api/`), `ZenTransportResponseFilter`, and Protobuf + ProtoJson
  `MessageBodyWriter`/`Reader` for `com.google.protobuf.Message`.
- `zen-app` `HealthResource` returning `Response` with an `@APIResponse` ref; static
  `META-INF/openapi.yaml` supplies the clean schema.
- **The OpenAPI/protobuf problem spiked and resolved.** A bare-proto return type produced 130+
  garbage schemas;
  the `Response` + static-merge approach yields exactly 1 clean `HealthStatus` schema,
  which `openapi-typescript` turns into a usable TS type. Two findings folded into
  BLUEPRINT.md / STANDARDS.md: drop server-side `quarkus-rest-jackson`, and every library
  module needs a Jandex index.
- The negotiation header is `X-Zen-Transport`.
- **Verified:** a `@QuarkusTest` (`HealthResourceTest`, Dev Services Postgres) asserts
  both modes green; a live server confirmed the exit test —
  `curl -H "X-Zen-Transport: protobuf"` returns 20 bytes of parseable protobuf,
  `-H "X-Zen-Transport: json"` returns `{"status":"ok","service":"zen-demo-server",...}` canonical
  proto3 JSON, both echoing the negotiated `X-Zen-Transport` header; no header defaults to
  JSON.

## Step 2 — Core Dart packages ✅

Port the foundation, Firestore-free.

- `zen_core`: the result types, logging, value objects, guards, and the compile-time
  `ZEN_*` env/platform constants. No GCP or Firebase constants.
- `zen_localization`, a runtime string-key localization service. *(Retired in step 7b —
  see below and [`DECISIONS.md`](./DECISIONS.md) ADR-009.)*
- `zen_transport`: the `X-Zen-Transport` negotiation, a generated-protobuf binary codec, and
  no envelope. `ZenClient` takes its default format from `selectDefaultCodec()` and surfaces a
  `ZenError` on a decode failure rather than a silent null.
- **Compile-time config (`String.fromEnvironment`) and conditional-import selectors** —
  they tree-shake native/web code out of the wrong bundle and are mandatory for the client.
- Land packages flat under `client/` and add each to `client/pubspec.yaml`'s `workspace:`
  list as it arrives.
- **Verified:** all three landed flat under `client/` and registered in the workspace at
  `0.1.0`. The `X-Zen-Transport` header, the Protobuf
  binary codec (generated Dart messages committed under
  `client/zen_transport/lib/generated/`, `writeToBuffer`/`toProto3Json`), and the
  compile-time `selectDefaultCodec()` selector are all in place; the `ZenTransport` facade,
  the envelope are gone. Both client invariants hold (default codec via `selectDefaultCodec`;
  a decode failure surfaces a `ZenError` from `common.proto`, never `null`).
  `task doctor` is green; `task build:client` analyzes
  clean; `task test:client` passes 179 tests (`zen_core` 85, `zen_localization` 55,
  `zen_transport` 39); `task test:client:matrix` proves the codec selector per
  `ZEN_ENV`/platform (dev→json, prd-native→protobuf, web→json); `task sync:contracts`
  reports "Contracts in sync" and its drift gate rejects a hand-edited generated file.

## Step 3 — Identity on Supabase ✅

- Backend: port `SupabaseAuthClient` (re-pointed at Supabase Auth / GoTrue REST),
  `SessionService` (one normally-named `zen_access_token` cookie per token, no packing and no
  session filter), `RoleAugmentor` (role loaded from the `users` table, not the
  JWT), and the `User` entity into `zen-identity`. A `MapStruct` mapper maps `User` → the
  `Identity` proto; the `AuthResource` (login, register, restore-password, logout, **refresh**,
  get-current-identity) lives in `zen-app` and returns typed proto, with a `ZenError` error
  path. Flyway `V1__init_identity.sql` + `V2__row_level_security.sql` (the RLS guarded on
  `auth.uid()` so it is a no-op on the Dev Services database). The `users` table keeps the
  payment (`is_premium`) and GDPR (`analytics_consent`, `deletion_warning_*`) compliance
  columns as first-class scaffold concerns (see [`BLUEPRINT.md`](./BLUEPRINT.md) "Persistence").
- Dart: `zen_identity`, with a `SupabaseIdentityRepository` that implements the declared
  `IdentityRepository` interface exactly over `zen_transport`'s `ZenClient`.
- `zen_ui_navigation` (the adaptive navigation shell) and `zen_ui_identity`
  (provider-agnostic; choosing Supabase is a one-line `identityRepositoryProvider` override in
  the app), plus their two example apps. New proto: `proto/zen/v1/identity.proto`
  (`Identity`, `LoginRequest`, `RegisterRequest`, `RestorePasswordRequest`).
- **Verified:** `task test:server` is green — `AuthResourceTest` round-trips
  login/register/logout as typed proto in **both** transport modes, asserts the cookies
  (`zen_access_token` / `zen_refresh_token`, one token each, nothing packed) and
  a `ZenError` error path, and `RoleAugmentorTest` proves the role is loaded from the `users`
  table (no JWT present). `task test:client` passes the ported identity/UI suites and the
  `SupabaseIdentityRepository` tests. `task sync:contracts` regenerates and its drift gate is
  green; `dart analyze` is clean.

## Step 4 — the reference app: showcase + living test stand ✅

> **Reframed during delivery (see [`DECISIONS.md`](./DECISIONS.md) ADR-001).** jZen is a
> **framework**: `server/` + `client/` are libraries, and the reference app is a full-stack
> example under `apps/zen_demo/{zen_demo_client, zen_demo_server}` that *assembles* them — not a
> Flutter package driving "the one backend." `zen_demo_server` is the relocated `zen-app`; auth
> moved into the `zen-identity` framework library so every app inherits it. Because both sides
> assemble the framework, `task test:e2e` is a **framework** end-to-end gate (each product app,
> e.g. `workspaces`, gets its own).

`zen_demo` is not throwaway sample code. It is the breathing minimum: a real end-to-end
system, no mocks, no stubs, no TODOs. It has two first-class jobs, both hard requirements:

1. **Product showcase** — the canonical, runnable demonstration of jZen: the Flutter UI
   packages, Supabase auth, localization, and both transport modes, driving the real
   backend. It is what a newcomer runs first and what the README points to.
2. **Living end-to-end test stand** — it exercises the *real* Quarkus + Supabase stack, no
   stubs, so it is the integration/e2e harness the unit tests can't be. It is wired into
   CI: a green `zen_demo` run is a release gate.

Deliverables:

- `zen_demo_client`, a Flutter app assembling the framework packages against the Quarkus
  server.
- The demo's wire contracts as proto messages in `proto/zen/v1/*.proto`, consumed through
  generated Dart clients.
- The demo endpoints `GET /api/v1/demo/{ping,terms,profile}` plus the **WebSocket echo** at
  `/api/v1/demo/ws`.
- **The WebSocket echo is a first-class product feature**, not a test fixture: jZen ships a
  Quarkus `quarkus-websockets-next` endpoint and drives it from `zen_demo` through
  `zen_transport`'s `ZenWebSocket` (binary Protobuf frames). It is part of what the reference
  app demonstrates and what the e2e stand asserts.
- **End-to-end coverage, asserted:** login/register/logout via Supabase, a round-trip in
  **both** transport modes (`X-Zen-Transport: json` and `protobuf`), a localized surface, the
  WebSocket echo, and at least one error path returning a `ZenError`. No mocks — it hits the
  live stack.
- **Taskfile targets:** `task run:demo` (boot Supabase + server + the demo for a manual
  walkthrough) and `task test:e2e` (headless: bring the stack up, run the demo's
  integration suite, tear down, propagate the exit code). `test:e2e` joins `task test` and
  the CI gate.

## Step 5 — Admin panel ✅

- Split the admin into a reusable framework scaffold (`@jzen/admin-core` in `admin/`:
  data provider, auth provider, login page) and a per-app panel
  (`apps/zen_demo/zen_demo_admin`) that registers domain resources typed off the generated
  `openapi-typescript` schema (ADR-005).
- Real `users` resource (list / show / edit) driven by a framework `AdminUserResource` in
  `zen-identity`; `ra-data-simple-rest` pagination wired to the backend's `Content-Range`
  convention (a bare JSON array body + a declared `AdminUser` proto per element).
- Supabase session auth via the framework endpoints (`POST /auth/login`, `GET /auth/identity`,
  `POST /auth/logout`), httpOnly cookie, admin-role gated.
- Administration is react-admin only; there is no Flutter admin panel.

## Step 6 — Email ✅

> **Shaped during delivery (see [`DECISIONS.md`](./DECISIONS.md) ADR-007).** The framework sends,
> the application speaks: `zen-email` owns the mechanism, each app owns every word a user reads.
> `zen-identity` publishes CDI events instead of sending mail, so it gains no dependency on
> `zen-email` and an app opts in by observing.

- `zen-email` `EmailService` (new) over `quarkus-mailer`, wiring Brevo via `SMTP_HOST` — Brevo is
  only an SMTP host, so nothing in the Java is provider-specific. `send(LocalizedEmail)` resolves
  the locale, renders, sends, and **never throws**: mail is a side effect of a business action and
  must never fail it.
- **Localized from the start (TA / BLUEPRINT "Email"):** per-locale Qute templates
  (`mail/welcome_{en,uk}.html`, `mail/deletion_warning_{en,uk}.html`,
  `mail/final_warning_{en,uk}.html`) with subjects from a Qute `@MessageBundle`
  (`MailMessages` + the `@Localized("uk")` variant); `EmailService` resolves the recipient's locale
  from `users.language`, seeded at registration from `Accept-Language`. The supported set lives once,
  in `zen.core.i18n.ZenLocales` (`{en, uk}`, fallback `en`), which `DemoResource` now also uses.
  No mail string is hardcoded English.
- **On the client, the locale is ambient too:** `ZenClient` takes a `language` callback and emits
  `Accept-Language` on every request beside `X-Request-ID` and `X-Zen-Transport`, so the language
  the user picked in `zen_demo` reaches `POST /auth/register` without any repository growing a
  locale argument (and a per-call `headers:` entry still overrides it). Without this the reference
  app could not actually demonstrate the feature: every registration from the UI would have landed
  as `en`.
- **GDPR data retention**, using the `users` columns the scaffold already carried: `UserRetentionJob`
  + `UserRetentionService` in `zen-identity` warn a dormant account, warn it finally, then anonymise
  it, publishing `AccountDeletionWarning` for the app to localize. **Off by default** (the library's
  own `META-INF/microprofile-config.properties`); `zen_demo_server` enables it in dev, and pins it
  off in `%prod` because an in-process cron cannot work under `--min-instances=0` — see ADR-007 and
  the new STANDARDS "Deployment model" rule. Signing back in clears the warning stamps, so an
  account whose owner has demonstrably returned falls out of the deletion pipeline.
- **Left open on purpose, and tracked as step 7a below:**
  retention therefore does not yet *run* in production, so the GDPR obligation is not discharged
  there. Step 6 delivers the cycle and proves it; step 7a delivers the guaranteed trigger that
  makes it fire, and closes the related hole where a warning that failed to send still advances the
  clock toward anonymisation.
- **Verified:** `task build:server`, `build:client` (`dart analyze` clean) and `build:apps` green;
  the backend suite is **34 tests, 0 failures** (11 new), and `task test:client` is green with 5 new
  Dart tests pinning the ambient `Accept-Language` (emitted, omitted when unset, re-read per request
  so a mid-session switch applies, overridable per call, and carried by `registerWithEmail`). `WelcomeEmailTest` asserts the Ukrainian subject *and* body for
  `Accept-Language: uk-UA`, English for none or an unsupported tag, that the header seeds
  `users.language`, and that a repeat signup greets nobody twice; `UserRetentionTest` walks the
  whole cycle including the premium exemption and the `anon!_%` escape; `EmailFailureTest` proves
  registration returns 200 with the mail server unreachable. No test touches SMTP — the mailer is
  mocked and `MockMailbox` is what the assertions read. Manually confirmed against live Supabase +
  Quarkus dev: `uk-UA` → `users.language = uk` + "Ласкаво просимо до jZen", `en-US` → `en` +
  "Welcome to jZen".

## Step 7 — Guaranteed scheduled work, deferred packages, framework improvements ✅

The first item was **required before any production deployment that stores personal data** and is
**done** (7a below), as is the one committed framework improvement (7b, typed client i18n). The
candidate-capability list is now **settled rather than open** (7c): every candidate has a
disposition, the verdict on all six remaining ones is "no", and nothing was added. See
[`DECISIONS.md`](./DECISIONS.md) ADR-010. **The step is complete and Step 8 is unblocked.**

### 7a — Guaranteed scheduled work (`zen-jobs`) — REQUIRED, not deferred ✅

> **Shaped during delivery (see [`DECISIONS.md`](./DECISIONS.md) ADR-008).** An external scheduler
> calls one authenticated endpoint; the framework runs whatever is due, deciding due-ness from each
> job's persisted `last_run_at` rather than from a timer having fired. Retention is the first job;
> the mechanism is general.

**Delivered.**

- `server/zen-jobs` framework library: `ZenJob` (all an app implements), `JobState` (Panache over
  the `zen_jobs` table, Flyway `V100`), `JobSchedule` (the pure due-ness rule), `JobScheduler` (the
  master tick — sequential execution, per-run outcome recording, in-process overlap guard), and
  `JobClock` (an injected `Clock` so scheduling is tested against a driven clock, never a sleep).
- One authenticated trigger, `POST /api/v1/jobs/trigger` (`JobTriggerResource`, a framework
  resource discovered from the Jandex-indexed jar like `AuthResource`). Its credential is a
  shared-secret header (`X-Zen-Job-Token`), compared in constant time and **failing closed** when
  unconfigured; the service is served `--allow-unauthenticated`, and a Supabase session — admin
  included — is deliberately not sufficient.
- `UserRetentionJob.runCycle()` is registered as the first job by the application
  (`zen.demo.jobs.UserRetentionZenJob`). `zen-identity` gained **no** dependency on `zen-jobs`; its
  `@Scheduled` binding and `quarkus-scheduler` dependency were **removed**, and the
  `zen.identity.retention.cron` property deleted.
- **The GDPR correctness hole ADR-007 accepted is closed:** the retention cycle now finds due
  accounts, fires `AccountDeletionWarning` **synchronously**, and stamps the timestamp only when an
  observer confirms the warning's `DeliveryReceipt` — so no account is anonymised on the strength of
  a warning that failed to send, and the modules stay decoupled.
- `%dev` keeps an in-process cron that drives **the same** `JobScheduler.tick()`; `%prod` relies on
  Cloud Scheduler. `deploy:cloudrun` documents the one-time secret + scheduler-entry setup and wires
  `ZEN_JOBS_TRIGGER_TOKEN` into the deploy.
- **Migration ownership settled** (STANDARDS "Database migrations"): each framework library owns a
  reserved Flyway version band (`zen-identity` 1-99, `zen-jobs` 100-199, apps 1000+).

**Verified.** `task build:server` / `build:client` (`dart analyze` clean) / `build:apps` green.
Backend suite **50 tests, 0 failures** (was 34) plus **10 new `zen-jobs` framework unit tests** —
the first tests `task test:server` has ever run. Over a driven clock: `JobScheduleTest` (6) and
`JobSchedulerTest` (7) prove due-ness, that nine ticks missed while scaled to zero are caught up by
**exactly one** run, that a disabled job never runs however overdue, that a failure is recorded
without aborting the tick and does not spin, and that an overlapping tick is refused (by re-entering
the scheduler from inside a job — no threads, no sleeps). `JobTriggerResourceTest` (5) proves a
valid secret runs retention end to end while an absent secret, a wrong secret, and an authenticated
admin session are each rejected with a `ZenError`. `RetentionDeliveryGateTest` (3) proves an account
whose warning could not be sent is never stamped and never anonymised however many cycles run, while
one warned before the outage still is. `UserRetentionTest` adds the idempotency the contract
requires. `task test:client` green (309), `task test:admin` green, `task sync:contracts` regenerates
`jobs.proto` into stable Dart + TS with no schema garbage. `task test:e2e` is **10/10** against live
Supabase + Quarkus (was 8/8), the two new cases asserting the trigger is refused without the secret
and runs a real tick with it. Manually against live dev: an unauthenticated and a wrong-secret
`POST /jobs/trigger` return `401` + `ZenError`; the authenticated call returns the `JobTickResult`
and moves `last_run_at`/`last_status`/`run_count`; a 9-day-stale row is caught up by a single run
(`run_count` 1 → 2, not 1 → 10); a second immediate call finds nothing due.

**The GDPR obligation is now discharged in production:** retention runs on a schedule that is
provably not best-effort — a tick missed while scaled to zero is caught up, every run is visible
after the fact in `zen_jobs`, and no account is ever anonymised without a delivered warning.

### 7b — Typed, generated client i18n ✅

> **Shaped during delivery (see [`DECISIONS.md`](./DECISIONS.md) ADR-009.)** The client now makes
> the same choice the server made in ADR-002: the platform's own typed, generated message
> mechanism. `@MessageBundle` (Quarkus) ↔ `flutter gen-l10n` (Flutter). The two stacks agree.

**Delivered.**

- **`flutter gen-l10n` (intl + ARB), not `slang`** — the tie-breaker being ADR-002's own reasoning:
  the server picked the *platform's* typed mechanism, so the client picks Flutter's. No third-party
  dependency in a framework package, and a runtime locale switch re-renders through
  `MaterialApp.locale` / `Localizations` rather than a global mutable setting.
- **`zen_localization` is retired** — out of `client/pubspec.yaml`'s workspace, out of all four
  consuming pubspecs, deleted with its 12 test files (they asserted a string key reached a lookup
  table; there is no lookup table). The runtime JSON load, the dev/prod merged-bundle split, the
  cache, and the conditional-import loader are gone. The loader existed so a Dart-only *server*
  package could load translations, and jZen's server is Java, so it never had a consumer.
- **Per-package generation.** `zen_ui_identity` → `IdentityLocalizations`, `zen_ui_navigation` →
  `NavigationLocalizations`, `zen_demo_client` → `DemoLocalizations`, the navigation example →
  `ExampleLocalizations`; the app composes delegates in `MaterialApp` and supplies **no wording**.
  Screens call `IdentityLocalizations.of(context)` instead of taking a `messages:` argument, which
  deleted the threading layer in `app.dart` / `HomeShell` / `AuthFlow` / both examples. This also
  removed the ~28 identity and navigation keys `zen_demo` had **hand-duplicated** into its merged
  bundles.
- **`{en, uk}` parity is real.** `zen_ui_identity` and `zen_ui_navigation` shipped English only,
  while their Ukrainian wording sat copied inside `zen_demo`'s `uk.json`; both now ship both, from
  those strings verbatim, and so does the navigation example (which gained a language toggle).
  **`ZenLocales` in `zen_core`** mirrors the server's `zen.core.i18n.ZenLocales`, and each package
  asserts its generated `supportedLocales` against it.
- **The output is built, not committed** (STANDARDS "Code generation"): `flutter gen-l10n` is in the
  Flutter SDK every consumer already has, so there is no toolchain boundary. `task generate:l10n`
  produces it, `build:client` / `build:apps:client` / `test:client` / `test:apps:client` run it
  first, `**/l10n/generated/` is gitignored, and `sync:contracts` gained the **mirror-image
  check** — it fails if any of that output is *tracked*.
- **The ambient locale (ADR-007) is preserved and simplified.** One `Locale` provider is both
  `MaterialApp.locale` and the value `ZenClient` reads per request for `Accept-Language`, so a
  mid-session language switch re-renders the UI *and* reaches `POST /auth/register`. This
  **reinforces the compile-time-config rule**: strings are now constants that tree-shake, the runtime asset
  path is gone, and `zen_demo` lost its localization boot spinner because there is nothing to fetch.

**Verified.** `task doctor` clean. `task build:client` / `build:apps:client` analyze clean;
`task build:apps:server` and `task test:apps:server` green (**50 tests, 0 failures**, unchanged —
the server side was not touched). `task test:client` **262 tests, 0 failures** (`zen_core` 88,
`zen_identity` 45, `zen_transport` 47, `zen_ui_identity` 39, `zen_ui_navigation` 41, navigation
example 2) and `task test:apps:client` **11**. The typed behaviour is proven where the string-key
tests used to be: `identity_localizations_test.dart` pumps a real `LoginScreen` in English, pumps
the same tree at `uk`, and asserts every string re-rendered and none of the English survived;
`navigation_mobile_test.dart` does the same for the overflow label; `demo_localizations_test.dart`
proves one `Locale` change re-renders **all three packages at once** *and* that the same provider
read is what `ZenClient` sends as `Accept-Language`. `task test:admin` green.
`task sync:contracts` green including the new tracked-localizations check, and that check was
proven to reject a generated localization file added to the index. `task test:e2e` is **10/10**
against live Supabase + Quarkus with the **"the surface is localized (en vs uk)" case passing
unchanged** — the picked locale still reaches the server. `grep` for `ZenLocalizationService` returns nothing;
`zen_localization` survives only as prose recording its retirement.

Manually verified against live Supabase + Quarkus (`task run:demo`, the reference app in Chrome):
the app boots straight to the login screen with **no localization spinner**; registering seeds
`users.language = en`; picking Ukrainian from the language menu re-renders the whole surface in one
frame with no reload - `zen_demo`'s own strings (`Демо jZen`, `Пінг сервера (обидва режими
транспорту)`, the interpolated `Статус: …`), `zen_ui_navigation`'s tab labels via the app
(`Головна / Умови / Профіль`), and `zen_ui_identity`'s own screens (`Профіль`, `Ролі:`, `Вийти`,
and the whole auth flow after logout). Pinging again returns `json: Сервер працює` - the *server's*
Ukrainian wording, and `GET /demo/ping` localizes purely from `Accept-Language`, so that response is
itself proof the switched locale left the client. The ambient path closes the loop: registering a
second account **after** the mid-session switch produced `users.language = uk`, and the server
logged `Sent 'welcome' mail to … in locale 'uk'`. A `flutter build web --release` succeeds with
**zero l10n assets in the bundle**, the used Ukrainian strings of all three packages compiled into
`main.dart.js`, and unused accessors tree-shaken out - something the JSON-bundle approach could
never do.

**Client and server i18n are now consistent: typed and generated on both stacks**, which is the
point of the step. Adding a locale is symmetric and needs no code edit on either side.

### 7c — Candidate capabilities: settled, and nothing added ✅

> **Decided in full (see [`DECISIONS.md`](./DECISIONS.md) ADR-010).** The open-ended "build it when
> a consumer needs it" list is closed. Every candidate capability has a disposition, the verdict on
> all six remaining ones is **no**, and each surviving capability has a trigger written as a testable
> condition. **Nothing was added.**

**Delivered.**

- **The list is complete and closed**, which the old one was not: it was open-ended, and an
  open-ended list is indistinguishable from an undecided one. ADR-010 holds the full census and the
  argument for each verdict; it is the permanent record.
- **The verdicts**, each argued on ADR-001's framework/application axis, and each replaced by a
  trigger rather than a deferral:

  | Capability | Verdict | Reason, and what jZen does instead |
  |---|---|---|
  | telemetry library | **no** | Job runs already live in the `zen_jobs` row (ADR-008); *which* events matter is application content, and per-user event rows would land on the `users.analytics_consent` GDPR obligation. A framework-owned table no framework code writes to is not a mechanism. |
  | work-routing library | **no** | Routing light/medium/heavy work is a single-threaded-runtime concern. A JAX-RS resource already runs on a worker pool, `@Blocking`/`@NonBlocking`/`ManagedExecutor` are platform primitives, and `zen-jobs` owns deferred work. |
  | cache library | **no** | In-process state is *valid by construction* at `--max-instances=1` (STANDARDS "Deployment model"), so the distributed half solves a problem jZen does not have; `quarkus-cache` is the in-memory half, one annotation. |
  | object-storage library | **no** | jZen runs Supabase Storage, reachable with a short `@RegisterRestClient`. A library fronting one implementation would be a passthrough - MANIFESTO: real dependencies are first-class, "not smuggled behind a portability layer that no second implementation will ever justify". |
  | payments library | **no** | A provider, its currencies, its tax treatment, and its webhook contract are product policy, not mechanism. The framework share would be `quarkus-rest-client` plus a table. |
  | AI/model library | **no** | Vendor-specific model clients are the fastest-ageing code there is, and maintained Quarkus extensions already exist. jZen does not write its own. |

- **Every trigger is a testable condition, not a sentiment**: an application defines its own event table in the application migration band and
  promotes it to `server/zen-telemetry` only when a **second** application needs it; an application
  declares its own Supabase Storage / S3 client and promotes to `server/zen-storage` on the same
  second-consumer bar; an application that sells something implements checkout in its own server; an
  application that needs a model uses a maintained Quarkus extension; and raising `--max-instances`
  above 1 is the already-documented trigger to externalize state, answered by
  `quarkus-redis-client`.
- **Micrometer stays in the application.** `quarkus-micrometer-registry-prometheus` remains in
  `apps/zen_demo/zen_demo_server/pom.xml`: a registry binding is a deployment choice, and promoting
  it would force every app to expose Prometheus metrics whether or not its host scrapes them.
- **Two stale promises corrected.** BLUEPRINT "Persistence" and the `User` javadoc both said
  `is_premium` behaviour was "wired in ... payments in step 7". Payments is not coming as framework
  work, so both are reworded; the **column stays and is already load-bearing** (the retention
  premium exemption reads it, `AdminUserResource` exposes it).
- **No structural change:** no framework module created, **no Flyway band claimed** (200-299 stays
  free), no Taskfile target, no new dependency anywhere. Lockstep stays `0.1.0`.

**Verified.** No behaviour changed - the diff is three architecture documents plus one javadoc in
`User.java` - so the verification is that the baseline holds, measured first and re-run after, not
assumed. `task build` exits 0 and `task test` exits 0
at their existing numbers: backend **50 tests, 0 failures**; `task test:client` **262** (`zen_core`
88, `zen_identity` 45, `zen_transport` 47, `zen_ui_identity` 39, `zen_ui_navigation` 41, navigation
example 2); `task test:apps:client` **11**; `task test:e2e` **10/10** against live Supabase +
Quarkus. `task sync:contracts` reports contracts in sync, including the ADR-009 check that generated
localizations stay untracked. Every figure matches what 7b recorded, which is the point.

**Step 8 is unblocked**: no open item points at anything Step 8 would have to delete.

### Framework improvements — remaining, deferred but committed to a plan

None outstanding. Typed, generated client i18n was the item recorded here; it shipped as 7b above.

## Step 8 — Standalone: jZen on its own terms ✅

> **Shaped during delivery (see [`DECISIONS.md`](./DECISIONS.md) ADR-011).** The strip runs over
> everything a reader or a future contributor sees, and stops at the decision log, which is sealed
> as a historical archive rather than rewritten. The gate is scoped to match, and the wording below
> states what is actually enforced.

**Delivered.**

- **Every source-level citation is gone**, across `client/`, `server/`, `apps/`, `proto/`, and
  `supabase/`, and each one's *reason* was rewritten rather than deleted with it: why
  `quarkus-rest-jackson` must be absent, why each auth token gets its own cookie, why the Flyway
  bands exist, why the compliance columns are on `users`, why the codec selector is a conditional
  import. A comment whose only content was provenance was removed; a comment that explained a
  constraint now explains it on jZen's own terms.
- **The three generated `.pb.dart` files were fixed at the source, not by hand.** `protoc` copies
  `.proto` comments verbatim into generated doc comments, so seven references sat inside tracked
  generated files that STANDARDS forbids editing. The fix was to edit `common.proto`, `demo.proto`,
  and `identity.proto` and regenerate. Editing the `.pb.dart` would have been a defect, and
  `sync:contracts` is the gate that catches exactly that.
- **The four docs stand alone.** `MANIFESTO` states jZen's philosophy directly and its
  "Provenance, and its expiry" note is gone, having expired as designed; `BLUEPRINT` describes the
  architecture as built; `ROADMAP` records what each step delivered rather than what it came from.
- **The Technical Assessments section is deleted, and no rule went with it.** It only ever
  documented migration gaps, but three of its seven carried live rules that `STANDARDS` did not yet
  state. Those were folded in as plain rules: the `Response` + `@Schema(ref=…)` + static
  `META-INF/openapi.yaml` merge (now STANDARDS "OpenAPI and the REST surface"); per-endpoint typed
  messages with no generic payload and no envelope (now under "Source of truth"); and the client's
  no-swallowed-failure contract (now "Failures surface; nothing is swallowed"). The rest were
  already carried, already closed, or were migration gaps with nothing to preserve. **The ~45 files
  that referenced a `TA-N` by number were repointed to the rule that now carries it**, so deleting
  the section left no dangling pointer.
- **STANDARDS "Fidelity to the source" is retired**, which is what this step was always for. Its
  one surviving rule generalizes without naming anything external: all work happens inside this
  repository.
- **`CLAUDE.md` was brought into scope**, though it is not one of the four docs. It is the first
  file every future contributor and agent reads, and its "cite the source" rule would have
  instructed them to reintroduce the citations this step removes.
- **`DECISIONS.md` is sealed, not rewritten** (ADR-011). An accepted ADR is not edited after the
  fact; that is the property the log exists to have. The names it carries are historical
  justification, and ADR-011 is the index that keeps its `TA-1`..`TA-7` references resolvable now
  that the section is gone.
- **Vocabulary residue cleared.** The spent build-define and transport-header rename notes are
  deleted: a rename note that has outlived its rename is exactly what this step removes. The
  `zen_localization` retirement prose is gone from `client/pubspec.yaml` too, ADR-009 being its
  permanent record. And the navigation example no longer greets the user, in two languages, with a
  product name that is not jZen's.
- **No behaviour changed.** The diff is comments, prose, and regenerated generated-comments.

**Verification.** A case-insensitive search of every tracked file for the names of the two systems
jZen was built from, and for the superseded transport-header prefix, returns nothing outside
`docs/architecture/DECISIONS.md`. That one exclusion is the subject of ADR-011: the decision log is
a sealed archive whose entries are never retroactively edited, because in several of them the
system named *is* the justification being recorded. Searching tracked files rather than the working
tree is deliberate, so an untracked local file cannot report a failure that no clone would see.

This was run as a check, not installed as a standing gate. Step 8 is terminal: nothing in the
project now produces such references, so a permanent target would guard a failure mode that has
stopped occurring, and it would have to exempt its own definition to avoid matching the pattern it
searches for. The rule it enforced lives in STANDARDS and `CLAUDE.md` instead, where it belongs -
anything a reader needs is explained on jZen's own terms.

## Step 9 — Documentation: READMEs ✅ (final step — closes the ROADMAP)

> **Shaped during delivery (see [`DECISIONS.md`](./DECISIONS.md) ADR-012).** This step's own brief
> was written at Step 0, and three later ADRs (001, 008) moved the tree underneath it — it asked for
> `client/zen_demo/README.md`, listed a `server/` module map naming a deleted `zen-app` and omitting
> `zen-jobs`, and left `apps/` out of the repository map. Those were corrected against the built
> tree, the same way Step 8 fixed its own stale verification line. The wording below states what was
> delivered.

**Delivered.** Written last, in jZen's own voice, so they describe the framework as built. The
`docs/architecture/` set stays the deep reference; these READMEs are the front door.

- **Fifteen tracked READMEs, by a stated rule.** A directory gets a README when it is a *front door*
  — the repo root; each top-level surface a contributor treats as a unit (`server/`, `client/`,
  `admin/`, `proto/`, `supabase/`, `scripts/`); the reference app as a unit (`apps/zen_demo/`) and
  its client (`zen_demo_client`); and **every publishable library**, since each is bound for a
  registry and needs a landing page of its own (all five `client/zen_*` packages, plus
  `@jzen/admin-core`). A directory reached only *through* a front door gets none, so
  `zen_demo_server` and `zen_demo_admin` do not — their story lives in the surface README above
  them. Each publishable package carries a **"part of the jZen monorepo"** note; the Java tier
  carries the same statement as inherited Maven metadata, because Maven reads metadata, not
  READMEs. The rule, not the list, is what answers the next package.
- **The root `README.md`** leads with the thing that demonstrates the product (`task run:demo`),
  then a repository map naming all eight top-level directories (the `apps/` framework-vs-application
  split included), a users' quick start (`task doctor` → `task run:all`, and where each surface
  comes up — noting `run:all` brings up Supabase and the backend only, the panel separately), a
  developers' quick start (clone → `task deps` → `task build` → `task test`, the contract-first loop,
  the golden rules), deploy, and the Apache-2.0 licence.
- **Five pre-existing READMEs, dispositioned individually.** The `zen_demo_client` **stock Flutter
  template stub** was rewritten wholesale; the two `zen_ui_*` READMEs and the navigation `example/`
  README were already accurate and kept; `scripts/README.md`, which this step never named, was kept
  because `scripts/` is a front door.
- **The licence is propagated.** The root Apache-2.0 `LICENSE` was copied byte-identically (proven by
  `diff`) into every Dart package and Java module directory — sixteen copies in all — and, because
  Maven and npm read metadata rather than the file, a `<licenses>` block was added to `server/pom.xml`
  (inherited by every module) and a `"license"` field to both `package.json` files.
- **A documentation drift gate ships: `task verify:docs`.** It asserts that every `task <name>` a
  README mentions resolves in `task --list`, and that every module `LICENSE` is byte-identical to
  root. Unlike Step 8's terminal one-shot check (reverted once its failure mode stopped occurring),
  README and LICENSE drift begin the moment those files exist and recur, so a standing gate is
  justified; wire it into CI beside `sync:contracts`. Both arms were shown to fail on injected drift.
- **Review corrections, folded in before commit** (ADR-012 pt.7). A read-through corrected five
  things the first draft got wrong: every publishable library now carries its own README and a
  monorepo provenance note; the deploy section no longer claims web/admin are excluded "by design"
  (they are simply not built yet); "build your app by copying the shape" became **depend on the
  libraries and upgrade by version**, which is the architecture's actual claim; the server tier is
  labelled **Java/Quarkus** so it cannot be misread as hand-rolled; and the reference app now tells a
  first-time user **on screen** that it has no seeded account. That last one is **the step's single
  behaviour change** — `LoginScreen` gained an optional, wording-free `banner` slot (null by default)
  that `zen_demo` fills with a localized hint. Test counts are unchanged.

- **Verification (as enforced):** a new contributor can go from clone to a running stack using only
  the root README; each sub-project README stands on its own; every command shown was **run on the
  delivery machine**; `task verify:docs` mechanically holds the task-reference and licence-copy
  invariants; and `task build` / `task test` / `task sync:contracts` stay green with every test count
  identical to the pre-Step-9 baseline (ADR-012).

**This closes the ROADMAP's planned steps.** There is no Step 10, and no numbered step is
outstanding. Three different things follow from here, and they are deliberately kept apart:

- **Optional directions**, gated on evidence rather than scheduled: a second application under
  `apps/` (which is what actually exercises the framework claim of ADR-001), and the capability
  triggers in [`DECISIONS.md`](./DECISIONS.md) ADR-010 — none of whose conditions is met today.
- **Committed framework improvements**, decided and planned but not yet built:
  - **RBAC — two gaps** ([`DECISIONS.md`](./DECISIONS.md) ADR-017). The RBAC *mechanism* is shipped
    and complete — `UserRole`, DB-sourced roles via `RoleAugmentor`, Jakarta `@RolesAllowed` — so
    these are hardenings, not new capability, and both are awkward to retrofit later: (1) adopt and
    document the `@Authenticated` convention, since roles are single and have no hierarchy so
    `@RolesAllowed(UserRole.Names.USER)` would 403 an admin — a rule plus a pinning test, not a
    change to existing endpoints; (2) multi-role support — a `user_roles` join table (its own Flyway
    version in the `zen-identity` band) and an augmentor loop, since the single `users.role` column
    is the one limit hard to add after applications depend on the shape. Fine-grained permissions,
    ownership checks, and tenant scoping (the `B2B_ADMIN` hint) stay **application** policy under the
    ADR-010 second-consumer bar.
- **Required work before anything ships**, in the appendix below. Completing the roadmap is not
  the same as being production-ready, and the appendix is where that difference is written down.

## Appendix — beyond the roadmap: what is not yet production-ready

The nine steps built a framework that composes end to end, proved it with a reference app, and
gated it. **None of that makes a product shippable on it yet.** The items below were never
numbered steps that slipped — they are the boundary between "the framework is built" and "a
product runs on it in production", and they surfaced while Step 9 documented the system. They are
recorded here rather than left to be rediscovered. See [`DECISIONS.md`](./DECISIONS.md) ADR-013.

| Gap | Where it stands today | What "done" means |
|---|---|---|
| **The packages are unpublished** | **POSTPONED (deliberately).** Everything is `0.1.0`; the Dart packages are `publish_to: none`, the npm packages `private`, the Java modules install to a local repository. An application consumes the framework by **local path** only. Now *unblocked* by CI, but deprioritized behind fixing the defects the real deployment surfaced. | `zen_*` on pub.dev, the Java modules in a Maven registry, `@jzen/*` on npm — so an app depends on a **version** and upgrades by bumping it. |
| **The web app has no deploy path** | **✅ DONE.** Shipped as WebAssembly, served same-origin from the backend container (ROADMAP delivery step 4; ADR-015/016). Deployed and verified rendering live. | Achieved: the bundle is baked into the native image and served at `/`. |
| **The admin panel has no deploy path** | **✅ DONE.** react-admin served same-origin at `/admin/` from the same container; login → users list verified live. | Achieved. |
| **Native app pipelines do not exist** | No store or notarization automation for mobile/desktop. | Per-application release pipelines. This is the one item genuinely left to each app rather than the framework. |
| **The backend deploy path is unproven** | **✅ DONE.** `task deploy:cloudrun` ran end to end to a real Cloud Run service; secrets and the hourly Cloud Scheduler entry are in place, and retention now actually runs. | Achieved: one successful deploy, verified in both transport modes. |

**The two frontend rows are constrained by an existing rule, and this appendix first stated them as
though they were open.** Its original wording offered "its own container on Cloud Run, or static
hosting" plus "a documented origin/CORS story", which reads as a free choice. It is not, and the
correction is recorded here rather than left to be discovered during the deploy — two independent
constraints converge on **same-origin**:

- **An edge that proxies the API is forbidden.** [`STANDARDS.md`](./STANDARDS.md) "Deployment model"
  — *"Nothing sits between the client and Cloud Run"* — and `deploy:cloudrun`'s own summary rules out
  `firebase deploy` by name. Firebase Hosting forwards only a cookie named `__session` and strips the
  rest, and jZen sets **three** cookies (`zen_access_token`, `zen_refresh_token`, and the JS-readable
  `XSRF-TOKEN`). Accepting such an edge means accepting all three costs STANDARDS enumerates: pack
  the tokens into the one surviving cookie, add a filter to unpack them, and disable proactive auth.
- **A separate origin that does *not* proxy the API avoids that rule and hits the other one.**
  `SessionService` sets all three cookies `SameSite=LAX`, and `run.app` is on the Public Suffix List,
  so two default Cloud Run URLs are *cross-site* and the browser never attaches the cookie. Login
  would return 200 and every subsequent request would arrive anonymous. The CORS configuration
  already present (`access-control-allow-credentials=true`) does not help: CORS admits the request,
  `SameSite` decides whether the cookie rides along, and both must pass.

Serving the bundles from the backend container satisfies both, needs no second service, no domain
mapping, and no cookie change — and it makes the "origin/CORS story" the original wording asked for
moot rather than documented. A custom domain across two services also works (same registrable
domain, so `Lax` holds); it is simply more moving parts for no gain. What is **not** available is
any option that puts a cookie-stripping edge in front of the API.

**Publishing is the largest of these**, because it is the framework's whole distribution claim:
until the packages are in registries, "build your app on jZen" means "check out this repository",
and the lockstep-versioning contract in [`STANDARDS.md`](./STANDARDS.md) has nothing to bite on.
STANDARDS "Code generation" already names publishing as the exit condition for tracking generated
code, so this is a promise the documents have made and the project has not yet kept. It is the
largest **gap**; it is not the most urgent **task**, for the reason the delivery order below gives.

**Nothing here is a hidden defect.** Each is a known, stated boundary; the only thing that was
wrong was a set of documents that read as finished. That is what this appendix fixes.

### Defects surfaced by the first real deployment — the bug-fix plan

The gaps above were *known* boundaries. Executing the deploy also surfaced genuine *defects* — the
kind only a real artifact on real infrastructure reveals, exactly what ADR-013 warned the unproven
deploy path was hiding. They are recorded here so the plan reflects reality, not just intentions.
Fixing these is now prioritized **ahead of publishing**.

| Defect | How it surfaced | Status |
|---|---|---|
| **The deployed web app shipped a bundle calling `http://localhost:18080`** — Flutter's web build cache does not invalidate on a `--dart-define` change, so every deploy after `test:native` reused a bundle built for its smoke container. The page loaded perfectly and its first API call was refused by the CSP for naming a foreign origin. | Trying to log in on the deployed app. Nothing else could see it: `build:web` printed the right URL because it prints what it *requested*, `flutter` succeeded, the deploy succeeded, and `verify:deploy` passed — every check it makes is unauthenticated. Revision `00016` shipped it too. | **Fixed (ADR-037).** `build:web` clears the build output before compiling and then reads the staged bundle for the host it was told to use, failing if absent. Byte search, not `strings`, which finds nothing in a dart2wasm bundle and would pass vacuously. Verified on the **served** bundle and by the page calling `/api/v1/auth/identity` same-origin (`204`). |
| **Three tables were published to the internet by the Supabase Data API** — `zen_jobs`, `zen_rate_limit_counters` and `flyway_schema_history` had no row-level security, and PostgREST serves the `public` schema to anyone holding the anon key. Not a leak of secrets: a leak of *control*, since one `UPDATE` switches off the retention job that discharges the GDPR obligation and a `DELETE` clears the durable rate-limit windows, both silently. | Reviewing the ROADMAP to decide whether the environment could be torn down. The Supabase dashboard advisor flagged the tables; a `curl` against the deployed project with the anon key then returned **200 with every row**, and write probes returned **204**. `users` answered `200 []` — its policy working, which is what made the other three legible. | **Fixed (ADR-036).** Two independent layers: RLS plus a `zen_runtime` application policy on each table, shipped by the module that owns it, and a schema-wide revoke of `anon`/`authenticated` that also covers tables a later migration creates. STANDARDS "Database migrations" gains the rule whose absence caused it — a new table ships RLS and a policy in the same change. The gap was not carelessness: it was two modules each adding a table the ordinary way, with no rule connecting them to ADR-031. |
| **JSON transport 500'd in the native image** — protobuf's `JsonFormat` reflects over accessors that native-image had not registered. | `curl` the deployed service: protobuf 200, JSON 500. JVM tests all passed. | **Fixed** — `zen.transport.ZenProtoReflection` (`@RegisterForReflection`); `test:native` now asserts both modes in Docker. |
| **WebAssembly app rendered a blank page** — the compile-time platform selectors guarded the web branch on `dart.library.html`, which dart2wasm does not define, so they fell through to a stub that threw at startup. | Loading the deployed page in a browser; console showed `Unsupported operation: Platform not supported`. Every curl check and `dart analyze` passed. | **Fixed** — guards moved to `dart.library.js_interop` (STANDARDS "Client config is compile-time"). |
| **In-app registration is broken against a confirm-required Supabase** — signup returns a user with no session when email confirmation is on, and the register flow expected an immediate session (true only under the local autoconfirm stack). | Registering via the deployed web app returned 401 "Supabase rejected"; a direct GoTrue signup returned 200. | **Fixed (code, tests green; confirmation hardened by ADR-066).** The backend parses both signup shapes and returns `202` + an unverified identity when confirmation is pending; the client shows a dedicated "check your email" screen and does not sign in. New templates land on `/auth/confirm` with a one-time hash; the person continues, the client posts it to the server, and signup signs them in. Already-sent fragment links retain the ADR-018 exchange until they expire. The operator installs the templates and configures the hosted Supabase Site URL and Redirect URLs; hosted projects do not load this repository's `supabase/config.toml`. |
| **Every deploy is stale for returning users up to 24h** — Flutter's fixed-named entry files (`main.dart.wasm`, `flutter_bootstrap.js`, `index.html`) are served `cache-control: immutable, max-age=86400`, so a browser will not revalidate them after a new deploy. | Verifying a redeploy kept loading the old bundle until each entry file was force-refreshed; it also masked a client fix (the deployed bundle hash matched, but the browser ran the old code). | **Fixed.** `zen.transport.StaticCacheHeaders` serves the fixed-name entry/index files `no-cache` (ETag → cheap 304s); hashed assets (Vite `/admin/assets`, Flutter `canvaskit`) stay immutable. `verify:endpoints` fails if an entry file is immutable. Verified live. |
| **Image tags can collide** — `deploy:cloudrun` tags the image with the short commit SHA, so deploying twice from the same commit (e.g. an uncommitted fix) overwrites the tag, and rollback to a specific build is impossible. | A broken and a fixed build both tagged `a4796ed`; the second silently overwrote the first. | **Fixed.** `deploy:cloudrun` evaluates the SHA and the dirty flag once, before any build, and refuses outright on a dirty tree (untracked files included; ignored files, so the staged web bundle and `target/`, excluded). The check is the task's first command, so it costs a second rather than a native compile. `ALLOW_DIRTY=1` overrides deliberately and tags `<sha>-dirty`, so the image never impersonates the commit — two dirty builds still collide with each other, which is the point of it being an escape hatch. |
| **Auth errors leaked internals and weren't business language** — a rejected login rendered "Supabase rejected the request" (names the provider — an information leak — and is meaningless to a user), and every failure flattened to one message. | Live login on the deployed app with wrong credentials. | **Fixed.** The backend classifies the upstream 4xx into a stable, safe `code` + a generic fallback message that never names the provider or echoes raw upstream text; the client maps the code to localized wording (`invalid_credentials`, `email_not_confirmed`). **User enumeration is closed on registration:** an already-registered email returns the *same* neutral `202` "check your email" as a new one (no "email already exists" oracle), belt-and-braces on top of Supabase's own enumeration protection. Tests assert no `supabase`/upstream text leaks and that an existing email does not enumerate. |
| **The confirmation/greeting flow is web-only** — it chains browser URLs (`redirect_to` → `/auth/callback` → `/?auth=email-confirmed`, read via `Uri.base`) and an httpOnly cookie session. On a native (mobile/desktop) client the *functional* path still works (register → confirm in the system browser → return and log in), but the niceties don't: no post-confirmation greeting, no auto-login, no in-app recovery landing. | Reasoning about running the same flow in a Flutter native build. | **Open (future, native only).** Needs per-platform deep linking (Android App Links / iOS Universal Links / a custom scheme). The token exchange it would feed now exists and is platform-neutral (`ZenAuthLink` + `POST /api/v1/auth/session`, ADR-018); on native, `Uri.base` is a file path, so the parser simply finds no link and the flow degrades to "confirm in a browser, then sign in". Web is unaffected. |

### The delivery order, and where it comes from

The table above is a census, and a census has no order. This section adds one, because an objective
is now named: **get a demonstrable POC deployed** — a running stack a person can be shown, rather
than a framework that composes on a laptop. See [`DECISIONS.md`](./DECISIONS.md) ADR-015.

**The order is a property of that goal, not of the items.** They remain independently triggered, and
none of them becomes a numbered step; if the objective changes, this sequence is rewritten and
nothing above it moves. That distinction is what keeps this an appendix rather than Steps 10-11-12.

| | Item | Why here |
|---|---|---|
| 1 | **Fix `format:`'s `\|\| true`** | A live violation of STANDARDS "Orchestration", in the tasks CI will later automate. Wire the pipeline first and it inherits the blind spot. Minutes of work. |
| 2 | **Pin the toolchain** | `task doctor` checks tool *presence*, not version, and no `.tool-versions` / `mise.toml` / devcontainer exists — so "JDK 25" is documentation, not enforcement. Native-image builds are sensitive to JDK/GraalVM drift, which makes this direct risk reduction for the next item. |
| 3 | **Deploy the backend to Cloud Run** | The hard prerequisite — every visible surface needs a live API. Also the item that makes GDPR retention actually run: the cycle is proven (7a), but it fires only when a Cloud Scheduler entry calls `POST /api/v1/jobs/trigger`, and no such entry exists because nothing has been deployed. **Until this is done, ROADMAP 7a's "the GDPR obligation is now discharged in production" describes the mechanism, not the deployment.** |
| 4 | **Deploy the Flutter web app, as WebAssembly** | Same-origin, per the constraint above. The POC's user-facing surface. Built with `--wasm` (dart2wasm + skwasm) from the outset — **not** dart2js first and Wasm later: proving one compilation and shipping another is the native-vs-JVM trap that put a reflection 500 in production (see the native-JSON entry). `test:native` asserts the real Wasm bundle (`main.dart.wasm` served as `application/wasm`) in Docker before deploy. [`DECISIONS.md`](./DECISIONS.md) ADR-016 has the decision and the WasmGC browser floor it accepts. Blocked by 3. |
| 5 | **Deploy the admin panel** | Same container, same origin. Part of the POC, not after it — see below. |
| — | *POC complete* | Backend, web app (as Wasm), and admin panel, all deployed same-origin: all three language bindings of the contract-first claim demonstrated on live infrastructure. |
| 6 | **CI** | Sustains quality; it does not produce the first deploy. **Done, and kept current:** `.github/workflows/ci.yml` runs the same `task` targets a developer runs — `verify:boundaries`, `verify:contracts`, `verify:docs`, `test:client`, `test:admin`, `build:web`, `build:apps:runners` (Android + Linux desktop on `ubuntu-latest`, the Windows app on `windows-latest`; Apple targets need a macOS runner and are skipped *audibly*, being the ones a developer's own machine can still verify — ADR-045), `test:apps:server`, `test:e2e`. A gate that is written but not wired runs only when someone remembers, which is how a broken web bundle reached a deploy once. **Maven is cached and its download retried once** (#334, ADR-093): `~/.m2/wrapper` in `ci.yml` and `audit.yml`, `~/.m2/repository` in `ci.yml` only, and every `mvnw` call behind `mvnw:warm`. The warm run was seen on the pull request's own runs (`cache hit: true` in `gates`, `backend` and `e2e`); a run on `main` with a warm cache had not been seen when this was written. |
| 7 | **Publish the packages** | Serves *other developers adopting the framework* — a different audience from the one a POC is for. Also gated on 6: a published version is not retractable the way a branch is. |

#### The order after the POC — the POC is done, the MVP is not

The delivery order above ends at "POC complete", and it got there (deployed, same-origin, all three
language bindings live). What follows is a *different* goal — an **MVP**: the product actually
usable, with a mobile and desktop client beside the web one. The order below supersedes the tail of
the table above, and ADR-020 records why each item sits where it does.

| # | Item | Why here |
|---|---|---|
| 1 | **MVP scope, written down** | Done — see "What the MVP is" below. |
| 2 | **Native deep-linking — backlog item 4's per-platform half** | **Done and verified** on macOS, the iOS Simulator and the Android emulator: runners generated, a `zendemo://` scheme registered per platform, and links consumed cold *and* warm. No paid account was needed, and no email — links were replayed from the terminal. |
| 3 | **MVP live and tested on the real stack** | **Done** — the MVP is complete; see "What the MVP is" below for the evidence per target. The environment stays up for this; it is what teardown waits for. The release gate `test:e2e` now runs green (10/10, real Supabase + Quarkus) for the first time across the native work. Testing the *deployed* stack immediately found what a local run structurally cannot: the service refuses `zendemo://auth-callback` with 400, because `deploy:cloudrun` never provisioned `AUTH_REDIRECT_URIS` — every native client locked out while the web app looks perfect. Fixed in the deployment contract and now asserted by `verify:deploy` (ADR-022); native session persistence landed alongside it (ADR-023), verified on device rather than only in tests. **The live environment is now fixed**: the `AUTH_REDIRECT_URIS` secret exists, the scheme is registered in Supabase, and `task verify:deploy` passes end to end, including the native return address. (No revision name, image tag or URL is recorded here on purpose — they are true for one deploy, `verify:deploy` answers the question at any time, and teardown removes the environment but cannot edit this file.) Verified against production from an iOS Simulator build: the native client reaches Cloud Run over HTTPS (`Dart/3.12 (dart:io)`, no CORS involvement — a native client sends no `Origin`), restores its keystore token across a reinstall, and on a token prod rightly refuses, clears it and degrades to anonymous without retrying. Closed by a real run on the deployed stack across all four targets. |
| 4 | **Start the second product on the framework** | The first *honest* test of the framework/application boundary. `zen_demo` cannot be that test: it was written by the same hands at the same time, so when the framework is awkward both sides change in one commit and nobody feels it. |
| 5 | **Publish the packages** | After 4, deliberately — see the backlog row. |
| 6 | **Native release pipelines** | Only if a product is ever *distributed*. Off the critical path entirely, and may never be reached. |
| 7 | **`destroy:cloudrun`** | Last. Not "after the POC" — see the backlog row. |

#### What the MVP is

**`zen_demo`, running everywhere.** The same reference app on the web (deployed, done), on the iOS
Simulator, on the Android emulator, and locally on macOS. Not a new product — jZen's headline claim
is one domain model across every surface, and the honest demonstration of that claim is the *same*
app compiled for all of them, not a second app written to suit.

In scope:

- Native runner projects for `zen_demo_client`, and the app running on each target.
- The auth flow complete on native: deep-linked confirmation and recovery (backlog item 4) —
  against the **deployed** stack, not only a hand-configured local one. The deployment contract
  has to carry the native return address or the server refuses every native link (ADR-022).
- Whatever the native targets break that the web never exercised. The session is httpOnly cookies
  set by the server, and a native HTTP client is not a browser — cookie persistence, `CORS_ORIGINS`
  and `SameSite` are assumptions the web flow never had to test (ADR-020).
  - **Cookie persistence: done** (ADR-023). The refresh token now lives in the platform keystore
    and the session survives a restart on the **iOS Simulator and the Android emulator**, verified
    by launching the app twice and watching `POST /api/v1/auth/refresh` in the server's access log.
    **macOS is the exception**: the Keychain needs an entitlement that only signs with a
    development certificate, and no-signing is this MVP's stated boundary — so it signs in again
    each launch, exactly as before, and nothing else is affected.
  - **`SameSite` is a non-issue on native**, and worth writing down so it is not re-investigated:
    it is a browser policy. A `dart:io` client sends no `Origin`, triggers no preflight, and
    applies no same-site rule; it sends the cookies its jar holds. `CORS_ORIGINS` likewise governs
    browsers only — a native client is unaffected by it, and a CORS preflight from a custom-scheme
    origin returning 403 is correct rather than a fault.

Out of scope, and deliberately:

- **Distribution of any kind** — no TestFlight, no stores, no notarized downloads. Simulator,
  emulator and local runs need no paid account and no signing identity, and that is the boundary.
  Crossing it is backlog item 6, which the MVP does not touch.
- A second product. That comes after the MVP and is what finally tests the framework/application
  boundary (ADR-020).
- Publishing the packages, for the same reason.

**Done when:** one commit builds and runs `zen_demo` on web, iOS Simulator, Android emulator and
macOS, and on each of them a confirmation link signs the user in and a recovery link lands on the
set-a-new-password screen.

**Met, against the deployed stack** (2026-08-01). Every row below is a real request to the live
Cloud Run service, from `Dart/3.12 (dart:io)` or a browser, read back out of Cloud Run's logs —
not a local stand-in and not a passing test:

| Target | Evidence |
|---|---|
| Web | Deployed and served same-origin as WebAssembly; `verify:deploy` green. |
| macOS | The whole chain by hand on a real inbox: `register 202` → confirmation link `session 200` → authenticated `demo/terms 200` → `restore-password 204` → recovery link `session 200` → `password 204` → `login 200` with the new password. An unconfirmed account is refused (`login 401`), so the confirmation gate is real. |
| iOS Simulator | Link consumed (`session 200`), and the session survives a restart (`refresh 200`). |
| Android emulator | Same: `session 200`, then `refresh 200` after a force-stop and relaunch. |

Two things this exercise established that no suite could. The email genuinely arrives and its link
returns to `zendemo://auth-callback` rather than falling back to the Site URL — the failure mode
GoTrue produces *silently* when a redirect target is unlisted. And the split of labour is the one
the design predicted: macOS proves the link's construction and delivery, the two mobile targets
prove the per-platform consumption and the keystore, and no single platform could have shown both.

**macOS is the one gap, by choice.** It does not keep a session across a restart, because the
Keychain needs an entitlement Xcode signs only with a development certificate, and no-signing is
this MVP's stated boundary (ADR-023). Everything else on macOS works; only persistence does not.

**Why the admin panel is inside the POC.** It is the only surface that exercises the *third* language
binding: the contract-first claim is proto → Java **and** Dart **and** TypeScript, the Flutter client
demonstrates the first two, and only the panel drives `schema.generated.ts`, the `Content-Range`
pagination convention, and the JSON transport mode against generated types. A POC without it
demonstrates two thirds of the headline claim, and leaves `@jzen/admin-core` — framework code, per
ADR-005 — unexercised. It is also the *cheaper* of the two frontends here: its dev setup already
proxies `/api` same-origin so the session cookie flows, so deploying it same-origin makes production
match dev, whereas the web app currently runs cross-origin locally.

**Two items are declarations, not queue.** *Native release pipelines* are per-application: signing
identities, store accounts and notarization credentials belong to whoever ships a product, not to
the libraries it is built on — filed against an app when an app ships, blocking nothing. And
*`task`'s `sources:`/`generates:` fingerprinting is refused rather than merely unused*, because it
would defeat `verify:contracts`; that is now a STANDARDS "Orchestration" rule, since the hazard is
invisible from the feature's description.

### Open backlog — the census of what is left

One index of everything still open, so the plan does not live only in a session's task list. The
detail is in the rows above; this is the census. Nothing here is a numbered step — each is
independently triggered (the appendix rule). The numbers are stable identifiers, not an order:
a row keeps its number and stays in the table once it closes, so a reference to "item 2" does not
come to mean something else later.

| # | Item | Status | Detail lives in |
|---|---|---|---|
| 1 | **Publish the packages** to real registries (pub.dev, a Maven registry, npm) | **Postponed, and now with a trigger: after the second product exists** (ADR-020). Not idleness — while the framework has one consumer written by its own authors, an awkward API is fixed in a single commit and never felt, so `zen_demo` cannot falsify the framework/application boundary. A second, different product can. Publishing before that freezes an API which is about to be bent, and it is the one irreversible step here: a published version is retractable, never removable. **Trigger sharpened by ADR-026, which found this half wrong:** path dependencies *do* reach across repositories in Dart, and TypeScript needs no dependency edge at all. Only **Java** cannot — and even Java is satisfied locally by a root Maven aggregator over both checkouts. So what forces publishing is not a separate repository but **the second product's first CI run**: a lone clone has no sibling `jzen/` and no aggregator, so the Java half must then resolve from a registry. | ADR-020; ADR-026; "what is not yet production-ready" gap table |
| 2 | **Refuse to deploy from a dirty tree** — `deploy:cloudrun` tags the image with the short SHA, so two builds from one commit collide and rollback is impossible. `ALLOW_DIRTY` labels the image `-dirty`. | **Fixed.** The guard is `deploy:cloudrun`'s first command, before any build; `ALLOW_DIRTY=1` is the deliberate override. | "Defects surfaced" table, image-tags row |
| 3 | **Auto-login after confirmation + password-recovery landing** — verify the one-time hash from the app-owned Continue page and issue a cookie session. Recovery uses that session to set a new password. | **Fixed.** New messages use `/auth/confirm` and `POST /api/v1/auth/confirm` (ADR-066); the client submits once, the backend verifies with GoTrue, and signup signs in. Recovery lands behind the set-a-new-password gate until `POST /api/v1/auth/password` succeeds. The previous fragment exchange remains for already-sent email links. | ADR-066; ADR-018; `AuthConfirmResource` |
| 4 | **Native (mobile/desktop) deep-linking for the auth flow** — per-platform App Links / Universal Links / custom scheme + one-time hash hand-off, so the confirmation/recovery link re-enters a Flutter native build. | **Server-side hand-off and exact-match target checks are implemented (ADR-019, ADR-066). Per-platform app half open: generate runners, register a link, and deliver the URL.** Verified on a **simulator, emulator, or local macOS run** — free, no developer account, no signing (ADR-020). Not POC scope; it is step 2 of the post-POC order. Web is unaffected either way. | **"Item 4 in full" below** — the inventory of what exists and the step-by-step plan |
| 5 | **Run `destroy:cloudrun`** — tear down the GCP project + Supabase + Docker artifacts, leaving no orphans (even at $0). | **Open, and its trigger has moved (ADR-020): not "after the POC" but "when this environment is genuinely superseded".** The MVP is built on the same stack, so tearing down after the POC would demolish the thing the next milestone runs on. Two conditions before it fires: nothing is being tested on it, and no data on it still matters — once real users exist, teardown carries deletion obligations a POC teardown never did. It is safe to run at that point *because* the environment is reproducible from this repo (Flyway owns the schema, the `deploy:cloudrun` summary documents the one-time setup and every secret); what is not reproducible is data and the Supabase project ref. **Teardown is never a prerequisite to testing** — testing needs the environment that teardown removes. **Nor is it a remedy for a finding on the environment**: the Data API exposure ADR-036 closed was a property of the *repository's migrations*, so any redeploy of any environment would have recreated it — tearing this one down would have destroyed the evidence and kept the defect. | ADR-020; `Taskfile.yml` `destroy:cloudrun` |
| 6 | **Native release pipelines** (signing, store accounts, notarization) | **Declaration, not queue — and off the critical path** (ADR-020). Running on a simulator, an emulator, or locally on macOS needs no paid account and no signing identity, so a mobile/desktop MVP does not touch this item at all. It begins only if a product is *distributed* to someone else's machine (TestFlight, a store, a notarized download), which may never happen. | "Two items are declarations" above; ADR-020 |
| 7 | **`task` `sources:`/`generates:` fingerprinting** | **Refused, not open** — it would defeat `verify:contracts`; now a STANDARDS "Orchestration" rule. Listed for completeness. | STANDARDS "Orchestration"; ADR-014 |
| 8 | **Custom-scheme hijacking: move the email link to App Links / Universal Links** | **Android: done (ADR-025). iOS: server ready, app half needs a paid Apple membership.** It remains a real vulnerability. New messages carry a single-use verification hash through the permitted native scheme (ADR-066); an app that captures it first can try to spend it and claim the session. Previously sent fragment links can still carry a live access **and** refresh token until they expire. The server's exact-match allowlist (ADR-019) does not stop a malicious app registered for the same *permitted* scheme. The Android half was never actually blocked on signing: an App Link verifies against the SHA-256 of whatever key signed the build, and a debug keystore is a fine key to list — treating the item as indivisible is what kept it closed. iOS still needs the Associated Domains capability, which only a paid membership can sign — and **this project's Apple account is a free personal team, so iOS cannot adopt App Links at all today**. That is an account-tier fact, not an amount of work: iOS stays on the custom scheme and therefore stays exposed to scheme hijacking until a paid membership exists. | **"Item 8 in full" below**; ADR-025; ADR-066; RFC 8252 §8.6 |
| 9 | **jZen Local applications** (named *light* until ADR-073) — client only, data encrypted in `zen_store`, sync transport by platform (CloudKit on iOS/macOS, a person-chosen synced folder on Android/Windows/Linux, no web), optional PIN (ADR-065, ADR-073) | **Built and tested on a host; partly verified on a simulator and an emulator (2026-11-17); real-device verification open.** In `client/`: `zen_store` (AES-256-GCM files, field-level merge, conflicts for the person, `ZenFolderCloud`, `ZenPairing`), `zen_store_key` (store key on every platform, ADR-075), `zen_store_cloudkit` (`CKSyncEngine`, Data Protection; SwiftPM), `zen_store_shared_folder` (ADR-076), `zen_store_folder` (folder picker and the Android SAF adapter, ADR-080), `zen_store_sync` (`ZenSync.start`, ADR-079), `zen_ui_store` (conflict screens, sync status banner, pairing screens, ADR-077) and `zen_ui_lock` (ADR-078); `Taskfile.app.yml` refuses the web target for an application with no server. The reference app is `apps/zen_demo_local` (ADR-080), the end-to-end test stand: two real sessions through `ZenFolderCloud` and through the shared-folder transport on a Mac (merge, conflict, delete against edit, erase and re-sync), screens, accessibility suite, a macOS debug build. Windows has no owner check because the published `local_auth_windows` no longer links with Visual Studio 18, so `zen_ui_lock` does not depend on it (ADR-081, ADR-086). **Run on 2026-11-17 on a simulator and an emulator, not a device** (details: `apps/zen_demo_local/README.md` "Verification matrix"): macOS ↔ iOS Simulator through `ZenFolderCloud` — merge, conflict and chooser, erase and re-sync **passed**; Android emulator (`Pixel_9`, API 36) — Storage Access Framework folder with the grant surviving a restart, the store key (spike 0.4), PIN, "Forgot PIN?" and an emulated fingerprint **passed**; an Android release build has the CloudKit transport absent and the folder transport present **(checked)**. It found and fixed four defects no host test could see (empty HKDF salt refused by the native Android HMAC; `MainActivity` not a `FragmentActivity`, so the owner check never prompted; the Cupertino icon font not bundled; a space in `ZEN_SYNC_FOLDER`), and left one open, now answered for dev builds: **an unsigned sandboxed macOS build could not read its store key** (Keychain `-34018`); a macOS non-release dev build (`ZEN_ENV=dev`, not `--release`) now uses the login keychain (ADR-087), and a **signed** non-dev build was then run on a real Mac (2026-11-17, macOS 27.0, free personal team, debug mode): data-protection Keychain, key created and reused, chore kept across a restart; the dev build's PIN, a wrong PIN and "Forgot PIN?" also passed on that Mac; a `--release` macOS build was not run; **on a real iPhone** (iOS 27.2.1, free personal team, USB, observed through QuickTime with the person doing the taps) the store key was created and reused, a chore added, a wrong PIN refused, "Forgot PIN?" reset the PIN with the device passcode (**Face ID was not exercised**), the app-switcher card was a cover, and erase emptied the list (user-reported) (ADR-087). **Still not verified, each for its reason:** **real CloudKit** — the CloudKit capability can only be signed by a paid Apple Developer Program membership and this account is a free personal team; two-device sync is developed through `ZenFolderCloud` (`ZEN_SYNC=folder`). **Windows ↔ Linux ↔ Android through Syncthing and Dropbox/OneDrive** — needs the devices and accounts. **SAF against a real sync app's folder**, and every row above on **real hardware**. **Camera QR scanning** — the reference app wires `mobile_scanner` behind `ZenQrScannerBuilder` on Android, iOS and macOS, tested against a stand-in camera only; no real camera has read a code. Its join screen exists only where sync is a shared folder, so of these a person reaches the scanner on Android; the typed code works. **Windows and Linux runs, the store key there, and the `inactive` lifecycle on hardware** — not run on hardware; **tree-shaking in a Windows or Linux binary**. **Scale** is not measured for the sharded, encrypted store; the one-log-per-device numbers in ADR-065 describe the design it replaced. The first Local product (Prudent Local) starts from here. | ADR-065, ADR-073 – ADR-081, ADR-086, ADR-087; [`JZEN-LOCAL-PLAN.md`](../plans/implemented/JZEN-LOCAL-PLAN.md); `apps/zen_demo_local/README.md` |

### Item 8 in full — why a custom scheme is not safe to keep, and what replaces it

**The problem.** `zendemo://auth-callback` is a *private-use URI scheme*. Nothing owns it. On
Android any app may declare the same intent filter; on macOS LaunchServices picks among
registrants; on iOS since iOS 11 the first installed app wins, which is better and still not a
guarantee. RFC 8252 §8.6 permits such schemes for native OAuth and says plainly that they cannot
be claimed exclusively.

New email links now carry a **single-use verification hash** through the allowed native scheme
(ADR-066). A hostile app that captures the hand-off first can submit the hash to the backend and
claim the resulting session. Emails sent before the template change may still carry a live
`access_token` **and** `refresh_token` — a seven-day credential — until those links expire. In both
cases, **every visible signal tells the victim they are safe**: they asked for the email, it came
from the right sender, they clicked their own link.

Three things that look like mitigations and are not:

- **The server allowlist (ADR-019)** checks that the *requested return address* is one this
  deployment permits. The attacker asks for nothing; they receive what the real app asked for.
- **Exact matching** is about which addresses are permitted, not about who is listening.
- **A one-time hash** limits replay, but it does not identify which app receives a custom-scheme
  URL. The first app to claim it can still race the intended app to the backend.

**What actually fixes it: bind the link to a domain.** App Links (Android) and Universal Links
(iOS) are `https://` links that only open in an app the *operating system has cryptographically
verified* belongs to that domain. A hostile app cannot register them, because it cannot serve
files from the domain. jZen already has the origin to serve them from — the Cloud Run service the
web app and admin panel are on.

**How to implement**, once signing identities exist (item 6):

1. **Serve two association files** from the deployed origin, same-origin like everything else:
   - `/.well-known/assetlinks.json` — Android. Lists the package name and the **SHA-256
     fingerprint of the signing certificate**. Must be `application/json` over HTTPS with no
     redirect.
   - `/.well-known/apple-app-site-association` — iOS. JSON, **no file extension**, served as
     `application/json`, no redirect. Lists `appID` as `<TeamID>.<bundleID>`.
   Both must be reachable unauthenticated — add them beside the static web bundle, and assert
   them in `verify:deploy`, which is the gate that already catches config-only faults (ADR-022).
2. **Declare the association in each app**: Android an `<intent-filter>` with
   `android:autoVerify="true"` for `https://<host>/auth/callback`; iOS the **Associated Domains**
   entitlement `applinks:<host>`.
3. **Point the email at the HTTPS URL**: add it to `AUTH_REDIRECT_URIS` and to the Supabase
   dashboard's Redirect URLs — both gates, per ADR-022 — and pass it as `ZEN_AUTH_REDIRECT_URI`.
4. **Keep a fallback path**: a verified link that opens in a browser (association not yet
   verified, or a desktop) must still land somewhere sensible. `/auth/callback` already serves the
   web app, so this costs nothing — which is also what makes the migration safe to do gradually.
5. **Then retire `zendemo://`** from `AUTH_REDIRECT_URIS` in deployed environments. Keeping it
   for local development is fine; leaving it in production would leave the hijack path open beside
   the fixed one, which is no fix at all.

**Why it is not MVP work.** Both halves need a signing identity — Android needs the certificate
fingerprint, iOS needs a Team ID — and the MVP's boundary is explicitly a simulator, emulator, or
local run with no paid account and no signing. The custom scheme is the correct choice *for that
boundary*, on machines the developer controls. It stops being correct the moment a build reaches
someone else's device, which is precisely when item 6 begins.

### Item 4 in full — native deep-linking: what exists, and the plan for the rest

Item 4 is the one open item with work already banked, so it is written out here rather than
compressed into a table cell: half of it is built and tested, and the half that is left cannot be
verified on this machine. Whoever picks it up should not have to rediscover either fact.

**Scope note.** This is not part of the POC. The delivery order above still ends at "backend, web
app (as Wasm), and admin panel, all deployed same-origin", and that is deliberate — native builds
pull in item 6 (signing, provisioning, store accounts), which is a declaration filed against an
application when one ships, not queued work.

#### Already built, tested, and platform-neutral — do not rebuild it

Every piece below takes or produces ordinary values (a `Uri`, a token string) and names no
platform. It was built for the web flow and is reusable as-is.

| Piece | Where | What it does |
|---|---|---|
| `ZenAuthLink.parse(Uri)` | `client/zen_identity` | Parses any landing URL into one of five outcomes: nothing, a session, a recovery session, a confirmation with no token, or a link the provider rejected. Takes a `Uri`, so it does not care how the URL arrived. |
| `ZenAuthLink.current()` / `clearFromUrl()` | same | The web entry point (`Uri.base`) and the address-bar cleanup. Off the web both are inert: `Uri.base` is a file path, so `current()` finds no link and `clearFromUrl()` is a no-op stub. |
| `POST /api/v1/auth/session` | `zen-identity` `AuthResource` | Exchanges link tokens for the httpOnly cookie session. `@PermitAll` by necessity, guarded by presenting the token to Supabase (`GET /auth/v1/user`) before any cookie is issued. |
| `POST /api/v1/auth/password` | same | Sets a new password for the current session, using the session's own bearer. No user id is passed, so one session cannot change another's password. |
| `PUT /api/v1/auth/language` / `IdentityRepository.setLanguage` | `zen-identity` `AuthResource`, `client/zen_identity` | A signed-in person changes their own `users.language`, the sole locale source for e-mail sent outside a request. Matched on the primary subtag against `zen.i18n.supported` (`pl-PL` is stored as `pl`); a tag outside it is a 400 (`invalid_language`) that does not echo the value, and the stored language is left as it was. Login, refresh and the link exchange still never write the column. CSRF-protected like every cookie-session mutation. |
| `IdentitySessionStore.consumeAuthLink(Uri)` | `client/zen_ui_identity` | **The native entry point.** Signs in from a link that arrives while the app is running, raises the recovery gate, and leaves the current session alone if the link is spent. |
| `passwordResetRequiredProvider`, `SetPasswordScreen` | same | The recovery gate and its screen. The gate derives from the startup link and can also be raised by hand, which is what `consumeAuthLink` does. |
| `RedirectTargets` + `auth.redirect-uris` | `zen-identity` | Exact-match allowlist for client-named return addresses. Empty by default. |
| `RegisterRequest.redirect_uri`, `RestorePasswordRequest.redirect_uri` | `proto/zen/v1/identity.proto` | How a client asks for a return address. Empty means the server's default, which is what web sends. |
| `zenAuthRedirectUri` (`ZEN_AUTH_REDIRECT_URI`) | `client/zen_identity` | The compile-time define a native build sets to name its scheme. |

Covered by tests today: the parser's five outcomes; auto-login at startup; a spent link falling
back to the login screen; the recovery gate raised at startup **and** by `consumeAuthLink`; a spent
runtime link not signing the current user out; the exact-match allowlist against the shapes a
prefix or host check would admit; a refused address sending no signup and no recovery email.

#### What is left, in order

1. **Generate the runners.** `cd apps/zen_demo/zen_demo_client && flutter create --platforms=android,ios,macos .`
   There is no `android/`, `ios/`, or `macos/` directory today — only `web/` — which is why there is
   currently no manifest to register anything in. Check what `flutter create` writes: it also
   touches `pubspec.yaml` and may add files that belong in `.gitignore`.
2. **Choose the link style, and prefer a custom scheme** (`zendemo://auth-callback`) for the first
   pass. Universal Links / App Links need a verification file (`apple-app-site-association`,
   `assetlinks.json`) served from the deployed domain, which means a backend route and a domain
   commitment; a custom scheme needs neither and proves the whole path. Register it per platform:
   an Android `intent-filter`, an iOS `CFBundleURLTypes` entry, a macOS URL type.
3. **Deliver the URL to `consumeAuthLink`.** A deep-link plugin (declared as a normal dependency —
   nothing reaches outside the repo) or a platform channel; the framework takes a `Uri` and does not
   care which. **Handle both arrival shapes**, because they are genuinely different:
   - *warm* — the app is running and the OS hands it a URL. This is what `consumeAuthLink` is for.
     Its **outcome has to be shown**, and that is easy to miss: a refused warm link deliberately
     changes no state (it must not sign out whoever is using the app now), so no screen has
     anything to react to and the tap looks ignored. `ZenAuthLinkListener`, placed inside
     `MaterialApp`, is the framework's answer — the receiver sits *above* `MaterialApp` to outlive
     every screen, the reporter *below* it to reach the `ScaffoldMessenger`.
   - *cold* — the tap **starts** the app. `IdentitySessionStore.build()` will not see it:
     `ZenAuthLink.current()` reads `Uri.base`, which off the web is a file path. The initial link
     must be fetched from the plugin and passed to `consumeAuthLink` too. Forgetting this is the
     likely first bug, and it will look like "deep links only work when the app is already open".
4. **Pair the two halves of the return address**, or nothing works and the failure is silent:
   - the build define `--dart-define=ZEN_AUTH_REDIRECT_URI=zendemo://auth-callback`,
   - the same string in the server's `AUTH_REDIRECT_URIS` (exact match; it is refused otherwise),
   - and the same string in the Supabase project's Redirect URLs, or GoTrue drops it.
5. **Verify on a simulator, an emulator, or a local macOS run**, and cover all four paths, not just
   the happy one: confirmation link, recovery link (must land on `SetPasswordScreen`, not the
   dashboard), an expired link (must land on the login screen saying so), and cold start versus
   warm. **None of this needs a paid account or a signing identity** — that is item 6, and it
   begins only if something is distributed to someone else's machine.

   No email is needed either. Take one real token from a confirmation mail, then replay every case
   from the terminal:

   ```bash
   xcrun simctl openurl booted "zendemo://auth-callback#access_token=…&type=recovery"  # iOS sim
   adb shell am start -a android.intent.action.VIEW -d "zendemo://auth-callback#…"     # Android
   open "zendemo://auth-callback#access_token=…&type=signup"                           # macOS
   ```

   This is also why step 2 prefers a custom scheme: it makes the whole flow provable in seconds,
   with no domain, no verification file, and no inbox rate limit in the way.

**What running it actually cost, recorded because none of it was in the plan.** The code was the
easy half; four defects only a real run could show:

- **A sandboxed macOS app cannot reach the network.** `flutter create` grants
  `com.apple.security.network.server` but not `network.client`, so every request failed *silently*
  and the app merely looked logged out. Added to both entitlement files.
- **One link, three sign-ins.** iOS delivers a launch URL as the initial link *and* replays it on
  the stream, so a cold start spent the same token three times; macOS delivered it once. The
  framework now treats the token as the identity of the attempt (`consumeAuthLink`).
- **Android cannot build on GraalVM, at any version.** AGP's jdkImage transform shells out to
  `jlink`, which fails on GraalVM 17, 21 and 25 alike. The *distribution* is the cause, not the
  version — a standard Java 25 builds cleanly, so the product keeps one Java version everywhere
  (ADR-021). Flutter's machine-wide `jdk-dir` outranks `JAVA_HOME`, `GRADLE_OPTS` and
  `org.gradle.java.home`, all three of which were tried, so `run:demo:native` checks it and fails
  early rather than letting Gradle produce a stack trace that names nothing.
- **The toolchain itself was broken in two places:** Xcode had no eligible simulator destination
  (the iOS 26.5 runtime was missing), and the `android-36` system image was truncated — no
  `system.img` — which no emulator version would have fixed.

**Acceptance:** tapping a confirmation link on a native build opens the app already signed in;
tapping a recovery link opens it on the set-a-new-password screen; both work whether or not the app
was already running; and the web flow is unchanged. Until that has been seen running, item 4 is not
done — no amount of green unit tests substitutes, because the part that is left is precisely the
part unit tests cannot reach.

## Explicitly out of scope

Not part of jZen, and not becoming part of it without a decision that supersedes this line:

- **Firebase and Firestore.** PostgreSQL is the database; Supabase owns authentication.
- **A Flutter admin panel.** Administration is `react-admin` (ADR-005).
- **Server-rendered HTML.** jZen serves a REST API; Qute is a mail-templating engine only.
- **The six candidate framework capabilities settled in 7c** - telemetry, work routing, caching,
  object storage, payments, and model clients. Each has a trigger in
  [`DECISIONS.md`](./DECISIONS.md) ADR-010 stating the condition under which it would be
  reconsidered; none of those conditions is met today, and "we might want it" is not one of them.
