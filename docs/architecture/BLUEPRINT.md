# jZen Blueprint

The concrete architecture, as built. Philosophy is in [`MANIFESTO.md`](./MANIFESTO.md);
sequencing in
[`ROADMAP.md`](./ROADMAP.md). Decisions that change earlier docs are logged, with
justification, in [`DECISIONS.md`](./DECISIONS.md).

## Repository layout

jZen is a **framework**: `server/` and `client/` are the Java and Dart framework
**libraries**; `apps/` holds **applications** that assemble them (see
[`DECISIONS.md`](./DECISIONS.md) ADR-001) — full-stack, or *light*: the client alone, its data in
`zen_store` and synced through iCloud, with no server and no sign-in (ADR-065).

```
jZen/
├── Taskfile.yml              # the single orchestrator
├── proto/zen/v1/             # CANONICAL models - *.proto (health, common, ...)
├── server/                   # Java FRAMEWORK libraries (multi-module Maven)
│   ├── pom.xml               # zen-parent: parent (BOM/plugin mgmt) AND aggregator, packaging pom
│   ├── zen-proto/            # generated protobuf DTOs; leaf (only protobuf-java)
│   ├── zen-core/             # ZenResult/ZenError, ZenStatus, AcceptLanguage; no Quarkus deps
│   ├── zen-transport/        # dual-mode seam (consumes zen-proto)
│   ├── zen-identity/         # Supabase auth beans, User, RoleAugmentor, + the AuthResource surface
│   ├── zen-email/            # EmailService (new) over quarkus-mailer/Brevo
│   └── zen-jobs/             # guaranteed scheduled work: external trigger + persisted job state
├── client/                   # Dart/Flutter FRAMEWORK libraries (pub workspace)
│   ├── pubspec.yaml          # workspace root
│   └── zen_core/  zen_transport/  zen_identity/  zen_ui_*/   # zen_ui_navigation, zen_ui_identity, zen_ui_widgets
│       zen_store/  zen_store_key/  zen_store_cloudkit/  zen_store_shared_folder/  zen_store_folder/
│       zen_store_sync/  zen_ui_store/  zen_ui_lock/   # Local apps (ADR-065, ADR-073)
├── apps/                     # APPLICATIONS built on the framework
│   ├── pubspec.yaml          # pub workspace root for the app clients
│   └── zen_demo/             # the reference app (showcase + living e2e test stand)
│       ├── zen_demo_client/  # Flutter client (pub workspace member; deps ../../client/zen_*)
│       ├── zen_demo_server/  # Quarkus reference backend (inherits zen-parent via relativePath)
│       └── zen_demo_admin/   # react-admin panel (assembles @jzen/admin-core)
├── admin/                    # @jzen/admin-core: reusable react-admin scaffold (framework)
├── supabase/                 # config.toml, migrations
└── docs/architecture/        # these documents (+ DECISIONS.md)
```

Folder names are industry-standard by role. Framework libraries sit flat within `server/`
and `client/`; applications live under `apps/<app>/{<app>_client, <app>_server}`. The
repository **root stays language-neutral** — only `Taskfile.yml` lives there; there is no
root `pom.xml` or root `pubspec.yaml` (each stack roots its build inside its own folder).
The backend is a single Maven reactor of libraries whose app modules inherit `zen-parent`
across directories; the two pub workspaces (`client/` libs, `apps/` clients) resolve
independently, app clients path-depending into `client/`. `proto/zen/v1/` mirrors the proto
package `zen.v1` (the same reason Java lives under `zen/…`); `v1` is the API version.

## Backend: why multi-module

A single-module backend cannot express jZen's package boundaries, so the aggregator is
`<packaging>pom</packaging>`, every module is a plain-jar **framework library**, and the
runnable Quarkus app is a *separate* module under `apps/` that assembles them.
`server/pom.xml` (`zen-parent`) is both
the parent (BOM, Java version, plugin/dependency management) and the aggregator that builds
and `install`s the libraries; an app server (e.g. `apps/zen_demo/zen_demo_server`, the only
`quarkus`-packaged module) inherits `zen-parent` across directories via `<relativePath>` and
resolves the libraries from the local repository. See [`DECISIONS.md`](./DECISIONS.md)
ADR-001 for the framework/apps split and its Maven mechanics.

The baseline is **Quarkus 3.38.2 on Java 25**. The Maven wrapper is committed so the build
is reproducible without a system Maven.

| Module | Holds | Notes |
|---|---|---|
| `zen-proto` | generated Java DTOs | Compiles `proto/zen/v1/*.proto`. Leaf module, only `protobuf-java`. Dependency-free so the protobuf plugin never resolves an unbuilt internal jar at generate-sources time. |
| `zen-core` | `ZenResult`/`ZenError`, `ZenStatus`, `AcceptLanguage`, `ZenLocales` | No JAX-RS, no Panache, no Quarkus. That isolation is the module's most valuable property. |
| `zen-transport` | the negotiation seam (below) | Consumes `zen-proto`. Carries a Jandex index so its providers are discovered. |
| `zen-identity` | Supabase JWT, `User` entity, role augmentor, `AuthResource`, `AdminUserResource` | Auth is framework-side, so every app inherits the surface. |
| `zen-email` | `EmailService` over `quarkus-mailer` | The mechanism only; applications own every word. |
| `zen-jobs` | the master tick and persisted job state | Guaranteed scheduled work. See "Scheduled work" below. |

## The dual-mode transport seam

The core mechanism. The design goal: **a developer defines a domain model and nothing
else** — the framework negotiates the wire format.

The negotiation header is **`X-Zen-Transport`**, with two values, `json` and `protobuf`,
parsed case-insensitively. Negotiation order is **header → content-type sniff → default
JSON**, and an unparseable header value falls through rather than failing, so a client that
sends nonsense gets JSON rather than an error.

There is **no request/response envelope**. HTTP status carries the status, the `X-Request-ID`
header carries the request id, and a shared `ZenError` proto (`proto/zen/v1/common.proto`)
carries the error; endpoints return typed proto messages directly. An envelope would be a
second, redundant status channel that has to be kept agreeing with the first.

### Quarkus implementation

1. **`ZenTransportFilter`** — a `@PreMatching ContainerRequestFilter` in `zen-transport`.
   Reads `X-Zen-Transport`, and rewrites only `Accept` to `application/x-protobuf` or
   `application/json` — this selects the **response** writer. Scoped to `api/` paths so
   it never rewrites `Accept` on `/openapi`, `/q/health`, or static assets. The
   **request** body's reader is selected independently, by the client's own
   `Content-Type` via `@Consumes`; `X-Zen-Transport` does not steer request parsing.
2. Standard JAX-RS content negotiation then dispatches to one of two body writers
   registered for `com.google.protobuf.Message`:
   - **`ProtobufMessageBodyWriter/Reader`** — `message.writeTo(out)` / `parseFrom(in)`.
   - **`ProtoJsonMessageBodyWriter/Reader`** — `JsonFormat` from `protobuf-java-util`.
     This is required: stock Jackson serializes protobuf-generated classes into their
     builder internals. Canonical proto3 JSON is a spec that Dart's `protoc_plugin` and
     `openapi-typescript` also emit, so all three languages agree on the JSON shape.
3. Resources return proto messages; **MapStruct** maps Panache entity ⇄ proto message.
4. The response echoes `X-Zen-Transport`, so a caller can confirm which format it got.

### The WebSocket surface (a first-class product feature)

Alongside the request/response HTTP surface, jZen serves a **WebSocket** endpoint as a
first-class part of the product, not a test fixture. The client side is `zen_transport`'s
`ZenWebSocket`, which sends and receives typed proto messages via `ZenProtoCodec`; the server
side is a Quarkus `quarkus-websockets-next` endpoint (landed with `zen_demo` in ROADMAP step 4
as `/api/v1/demo/ws`). Unlike the HTTP surface, the socket is **single-format**: frames are
binary Protobuf on every platform (the demo constructs `ZenWebSocket` with
`ZenTransportFormat.protobuf`), so the server handler stays simple. The dual JSON/Protobuf
negotiation is an HTTP concern; the socket carries one wire format. `zen_demo` demonstrates it
and `task test:e2e` asserts it end to end.

## Contract lineage (source of truth)

```
proto/zen/v1/*.proto
  ├─ protoc ─────────────▶ Java DTOs      (protobuf-maven-plugin, in zen-proto)
  ├─ protoc ─────────────▶ Dart messages  (protoc_plugin, via Taskfile)
  └─ protoc ─────────────▶ model schemas ─┐
                                          ├─▶ merged openapi.json ─▶ openapi-typescript
  Quarkus resources + SmallRye ── paths ──┘                          ─▶ admin types
```

Proto is upstream for **models**; SmallRye OpenAPI is authoritative for the **REST
surface** (paths, verbs, status) that proto cannot express. Nothing downstream is
hand-edited. `task verify:contracts` regenerates everything and fails the build if a
committed generated file changed — the gate that blocks out-of-sync bugs (`task generate` is the
same regeneration without the gate — ADR-049).

## Authentication

Supabase owns authentication. Landed in ROADMAP step 3.

**Supabase is reached only from here — the server.** No client ever calls it, and no client holds
its URL or key; a client's single destination is the jZen backend at `zenApiUrl`. That is a
non-negotiable rule rather than an accident of how it was built, because breaking it fails
silently: the app would still authenticate and every suite would still pass, while sessions,
roles and rate limiting quietly stopped being the backend's to decide. It is enforced by
`task verify:boundaries` and spelled out in [`STANDARDS.md`](./STANDARDS.md) "The client talks to
one server".

- `SupabaseAuthClient` — a `@RegisterRestClient` interface with `@CircuitBreaker`/
  `@Retry`/`@Timeout` per call, against Supabase Auth (GoTrue) REST: `POST /token` (login
  and refresh, by `grant_type`), `/signup`, `/recover`, `/verify`, `PUT /user`. A Supabase 4xx skips the
  breaker and aborts retries (a real client error is not a transient fault); timeouts and 5xx
  trip it. `/verify` has no retry because GoTrue consumes its one-time hash on success.
- JWT verified against Supabase JWKS with ES256.
- **Role loaded from the `users` table by a `SecurityIdentityAugmentor`, not from the JWT.**
  Roles are application data, so revoking one must not wait for a token to expire. This is jZen's
  RBAC: the `UserRole` enum + `RoleAugmentor` + Jakarta `@RolesAllowed` — the platform's mechanism,
  with role/permission/tenancy *policy* left to applications ([`DECISIONS.md`](./DECISIONS.md)
  ADR-017).
- The `User` entity is the application profile only (see **Persistence** for the
  cross-cutting columns it carries).

**REST surface.** `AuthResource` lives in `zen-identity` — a reusable **framework** resource, so
every jZen app inherits the auth surface just by depending on the module (see
[`DECISIONS.md`](./DECISIONS.md) ADR-001; this reverses the earlier "auth lives in the app"
decision). zen-identity is a Jandex-indexed library of the auth beans, the `User` entity, the
MapStruct `User` → `Identity` mapper, **and** the `AuthResource`/`AuthExceptionMapper`; Quarkus
discovers the JAX-RS resource from the jar via the Jandex index. The app module still runs SmallRye
OpenAPI and supplies the referenced component schemas through its static `META-INF/openapi.yaml`
(paths from the library, schemas from the app). The endpoints back the client's
`IdentityRepository` contract: `POST /api/v1/auth/{login,register,restore-password,confirm,logout,refresh}` and
`GET /api/v1/auth/identity`. Confirmation and recovery templates link to `/auth/confirm`, whose GET
only renders a Continue action; the app posts the one-time hash to `/api/v1/auth/confirm` after the
person continues. The application names, styles and translates that page (ADR-101). The old fragment exchange remains for already-sent messages. Operator setup is
documented in [`../EMAIL_AUTH.md`](../EMAIL_AUTH.md). Each API returns a typed proto (`Response` + `@Schema(ref=...)`);
errors return the shared `ZenError` proto via an exception mapper.

**Session cookies and refresh.** Login/register/refresh set `zen_access_token` (httpOnly,
1 h) and `zen_refresh_token` (httpOnly, 7 d), plus a JS-readable `XSRF-TOKEN`. SmallRye JWT
reads the access cookie directly (`mp.jwt.token.cookie`, `proactive=true`), so an
authenticated request is a plain cookie request; `POST /auth/refresh` exchanges the refresh
cookie via Supabase (`grant_type=refresh_token`) and re-issues the cookies.

**An expired cookie means anonymous, not an error** (ADR-030). A cookie is *ambient* — the browser
attaches it with nobody deciding to — so `SessionCookieAuthenticationMechanism` (zen-identity) wraps
Quarkus's JWT mechanism and turns a cookie that does not verify into **no identity** rather than a
401 raised before routing. It fails closed: `@Authenticated` and `@RolesAllowed` still answer 401
through the delegated challenge. Without it, sign-out and `refresh` were both impossible from a
stale session, and any request carrying a junk cookie bypassed the rate limiter entirely.

**`XSRF-TOKEN` is checked, and `logout` revokes.** `CsrfFilter` (zen-identity) requires the token
echoed in `X-CSRF-Token` on a mutating `/api/` request **from an authenticated caller** — forgery
rides on an ambient credential the server *accepts*, and a request it does not accept has nothing to
forge with. `CsrfRules` holds the exemptions (the endpoints that run before a session exists,
`refresh`, and the machine-called job trigger) with the reason for each. This is defence in depth,
not an open hole being closed: all four cookies are `SameSite=Lax`, so a cross-site POST carries no
session in the first place. `POST /auth/confirm` creates a session from a credential the caller
supplies, so it also requires a browser request to be same-origin; under `quarkus:dev` only, an
origin listed in `zen.csrf.dev-confirm-origins` is accepted too (ADR-099). On the client, `ZenClient.recoverSession` turns a 401 into one renewal
and one replay, so the hour-long access token is renewed from the seven-day refresh token instead of
ending the session. The replay happens only while the session the request was sent in is still the
current one: the cookies belong to the device, so after somebody else has signed in, a replay would
write the first person's request into the second's data. The identity repository supplies that
answer as a `ZenSessionRecovery` (ADR-105). Separately, `POST /auth/logout` now calls
GoTrue `POST /logout?scope=local` with the caller's access token, so the refresh token behind the
cleared cookie stops working upstream instead of staying valid for its remaining seven days. A
failed revocation is logged and does **not** block the cookie clearing — a user who presses sign
out ends up signed out locally even when the provider is unreachable.

**Setting a new password requires the old one, and revokes every other session** (ADR-050).
`POST /auth/password` calls GoTrue `POST /logout?scope=global` after the change, not `local` —
signing out one device is not the point here, containing a possibly-compromised credential is.
The caller's own device is not signed out by its own action: `IdentityService.setPassword`
re-authenticates with the new password and returns fresh cookies. An ordinary signed-in caller
must supply `current_password`, verified with Supabase's own password grant; a session that came
from verifying a recovery link cannot supply it and is not asked to. The provider does not mark
such a session (GoTrue says `otp` for a signup confirmation too), so `POST /auth/confirm` records
it in `zen_recovery_grants`, keyed by the token's `session_id`, for 15 minutes and one password
change (ADR-098); nothing the client sends can create the record. The legacy fragment exchange
records nothing.

**Why each token gets its own cookie.** jZen serves Cloud Run directly, so nothing strips or
renames cookies in transit, and the standard SmallRye-JWT path works as designed: normally-named
cookies, `mp.jwt.token.cookie`, and `proactive=true`, with no session filter and nothing to
unpack. That simplicity is a dependency, not a given — see [`STANDARDS.md`](./STANDARDS.md)
"Deployment model" for what putting a cookie-stripping edge in front would cost.

## Email

`EmailService` (`zen-email`) sits over `quarkus-mailer`. Brevo is used purely as an SMTP
relay, so nothing in the Java is provider-specific and moving providers means changing
`SMTP_HOST`, nothing more. `send(...)` **never throws**: mail is a side effect of a business
action and must never be able to fail it, so a missing template, a render error, or an
unreachable relay returns `false` and logs.

**Localized templates (ROADMAP step 6).** Email is user-facing, so it is localized from
the start — an English-only template is a limitation the framework exists to make impossible.
`EmailService.send(...)` resolves the recipient's locale from the `users.language` column (email
has no request to read `Accept-Language` from) against the application's runtime
`zen.i18n.supported` set, defaulting to the locales jZen ships. It then renders a per-locale Qute
template — `@Localized` template variants (e.g. `templates/mail/welcome_en.html`,
`welcome_uk.html`) with subject lines from a Qute `@MessageBundle` (as built: `MailMessages` +
`MailMessagesUk`, owned by the application — see [`DECISIONS.md`](./DECISIONS.md) ADR-007). An
application uses `EmailService.resolveLocale(...)` to select its subject bundle with the same
configured locale policy as the body.

**Supabase auth emails are separate.** GoTrue owns signup-confirmation and password-recovery
delivery, so those templates are installed in the hosted Supabase project rather than rendered by
`zen-email`. The repository ships neutral reference templates that use the app's Site URL and a
one-time token hash; hosted-project setup is in [`EMAIL_AUTH.md`](../EMAIL_AUTH.md) (ADR-066).

## Client UI

An app's screens are assembled from three framework UI packages, each owning a concern so an app
writes content and callbacks rather than chrome: `zen_ui_navigation` (the adaptive shell),
`zen_ui_identity` (sign-in, register, profile) and `zen_ui_widgets` (the generic controls —
`showAdaptivePresentation`, `ZenListItemActions`, `ZenButton`, `ZenSelect`, `ZenSegmentedControl`, `ZenSwitchRow`, `ZenCheckboxRow`,
`ZenRadioGroup`, `ZenFilterChip`, `ZenSlider`, `ZenRangeSlider`, `ZenSearchField`, `ZenActionMenu`,
`ZenExpandableSection`, the date
and amount fields with their range pairs — and the shared `FocusRing`). Each renders Cupertino on Apple
platforms and Material elsewhere, chosen on compile-time constants so a build keeps only the idiom it
takes, and each meets WCAG 2.2 AA from its first commit. **Applications use these controls rather than
raw Material equivalents** — the rule and the widget-for-widget table are in
[`STANDARDS.md`](./STANDARDS.md) "Client UI: the framework's controls first" (ADR-055).

List item actions stay visible on desktop, reveal on web hover or focus, and reveal on a native
mobile swipe. Web and mobile also offer a labeled toggle. The application supplies actions,
localized labels, and any destructive-action confirmation; the [widgets README](../../client/zen_ui_widgets/README.md#list-item-actions)
shows how to integrate them.

## Client localization

Typed and generated, mirroring the server's `@MessageBundle` (ADR-002) — the two stacks make the
same choice, which is the whole point of ROADMAP step 7b. See
[`DECISIONS.md`](./DECISIONS.md) ADR-009.

```
lib/src/l10n/identity_{en,uk}.arb  ──flutter gen-l10n──▶  IdentityLocalizations (+ delegate)
lib/src/l10n/navigation_{en,uk}.arb                    ▶  NavigationLocalizations
lib/src/l10n/demo_{en,uk}.arb                          ▶  DemoLocalizations
```

- **The ARB files are the source and are tracked; the generated classes are not.** `flutter
  gen-l10n` ships inside the Flutter SDK, so unlike the `.pb.dart` messages there is no toolchain
  boundary to carry output across — see STANDARDS "Code generation". `task generate:l10n` produces
  them, `build:client` / `test:client` run it first, and `verify:contracts` fails if any generated
  localization is ever *committed*.
- **Every localized package owns its own strings**, generates its own accessors, and ships a
  delegate; an application composes the delegates in `MaterialApp.localizationsDelegates` and
  supplies **no wording**. A framework screen calls `IdentityLocalizations.of(context)` rather than
  taking a messages argument, so a locale change is one rebuild.
- **`ZenLocales` (in `zen_core`) declares what jZen *ships*, not what an application supports**
  (ADR-044), mirroring the server's `zen.core.i18n.ZenLocales`: `shipped = {en, uk}`, fallback
  `en`. Each package tests its generated `supportedLocales` against `shipped`, so an ARB set cannot
  drift from the strings the package claims to have. **The supported set is the application's** — a
  compile-time `const` list it hands to the delegates it composes (the server's half of the same
  decision is the runtime property `zen.i18n.supported`). A locale jZen ships no strings for is a
  supported choice: each framework delegate degrades to `fallback` for it rather than refusing, so
  the app's own screens render in that language while framework chrome stays English. An app that
  would rather translate the framework's strings itself subclasses the exported `abstract
  XLocalizations` and composes its delegate ahead of jZen's; that override is deleted if jZen later
  ships the locale.
- **The locale is app state, not config.** A single `Locale` provider is both `MaterialApp.locale`
  (so `Localizations` re-renders the typed strings) and the value `ZenClient` reads per request for
  `Accept-Language` (ADR-007) — so the language a user picks reaches `POST /auth/register`, seeds
  `users.language`, and every later localized email follows from it. This *strengthens* the
  compile-time-config rule rather than bending it: the strings are Dart constants that
  tree-shake, and there is no runtime asset path at all. The locale is app *state*, not config,
  which is exactly why it stays runtime-selectable while config does not.

## Persistence

PostgreSQL via Hibernate Panache, **active-record: entities extend `PanacheEntityBase` and
there are no repository classes.** Flyway is the single migration authority —
`supabase/migrations/` stays empty so there is never a second migration system on one database.
It runs **at the deploy, not at boot** (ADR-038): `%dev` and `%test` still migrate at start
against their throwaway databases, while `%prod` neither migrates nor validates and
`deploy:cloudrun` runs the image it just pushed as a one-shot migration job first. `zen-identity` ships `V1__init_identity.sql` (the `users` table) and
`V2__row_level_security.sql`; each framework library owns a reserved version band
(STANDARDS "Database migrations").
The local database is the Supabase stack on port 54322 (`supabase/config.toml`).

**Reconciling with Supabase `auth.users`.** Supabase owns authentication (`auth.users`);
the jZen `users` table is the application profile, keyed by the same id (the JWT `sub`),
upserted on first login. It carries **no** foreign key to `auth.users`: the `@QuarkusTest`
Dev Services database is plain PostgreSQL with no `auth` schema, and Supabase owns that
table's lifecycle. For the same reason the RLS migration (`auth.uid()` and the `auth` schema
exist only on Supabase) is guarded on `to_regprocedure('auth.uid()')` — it enables RLS and
the owner policy on Supabase, and is a no-op on plain PostgreSQL so tests still migrate.

**Row-level security covers the whole schema, not just `users`, and it is one of two layers.**
Supabase serves the `public` schema over PostgREST to anyone holding the project's anon key, so a
table without a policy is a table published to the internet. `zen_jobs` and
`zen_rate_limit_counters` therefore carry RLS and a `zen_runtime` application policy of their own,
shipped by the module that owns each; separately, `R__identity_data_api_lockdown.sql` strips the
`anon` and `authenticated` roles of every privilege in `public`, including on tables a later
migration creates. Three tables were reachable this way on the deployed project before ADR-036,
which has the measurements; STANDARDS "Database migrations" carries the rule that keeps the next
table from joining them.

**Compliance columns are first-class.** The `users` table has zero learning-domain columns,
but it deliberately keeps two cross-cutting product concerns: **payment**
(`is_premium`) and **GDPR / data retention** (`analytics_consent`, `deletion_warning_sent_at`,
`final_warning_sent_at`). The retention columns are written by `UserRetentionService` as of step 6.
`is_premium` is **already load-bearing** - it exempts an account from the retention cycle and is
administered through `AdminUserResource` - but a **payment flow is application work, not framework
work** (see [`DECISIONS.md`](./DECISIONS.md) ADR-010): an application that sells something
implements checkout in its own server, so no step of this roadmap delivers one. The column stays
because the exemption needs it, and keeping it from the start avoided a schema migration.

## Local applications

A Local application (ADR-065, renamed from *light* by ADR-073) is the client tier alone: no
server, no admin panel, no `zen_transport` or `zen_identity`, no sign-in. It builds for iOS, macOS,
Android, Windows and Linux, never the web, and its sync transport follows `ZEN_PLATFORM`: CloudKit
on iOS 17 and macOS 14; on the other three a folder the person's own sync service keeps in step,
each device writing only its own files, the sync key moved between devices by pairing
(`zen_store_shared_folder`). An application starts sync with one call, `ZenSync.start`
(`zen_store_sync`, ADR-079), which resolves the transport from constants so the compiler can drop
the others, and refuses the web. Every failure of the start carries a `ZenSyncStartCode` in
`internalData['code']` (ADR-094), which an application words itself:

| `ZEN_PLATFORM` | `ZEN_SYNC` unset | `folder` | `cloudkit` |
|---|---|---|---|
| `ios`, `macos` | CloudKit | `ZenFolderCloud` | CloudKit |
| `android`, `windows`, `linux` | shared folder | `ZenFolderCloud` | refused |
| `web`, unset, unknown | refused | refused | refused |

The reference app is `apps/zen_demo_local` (ADR-080): a chore list, built from `zen_ui_*` controls
only, whose model sits in its own `proto/` rather than `proto/zen/v1/`. These packages carry the mode:

- **`zen_store`** — persistence, with no database. Proto messages by collection and id, in a
  directory the app chooses, as encrypted files: `device.id`, `meta.zen` (unsent records, the
  transport's change token) and the records sharded into `records/00.zen` … `records/3f.zen`, each
  file AES-256-GCM with its own name bound in, a write rewriting only its shard atomically, and `writeAll` saving many records as one through a journal (ADR-084). A file
  that fails to decrypt stops the open. Fully offline; sync is a `ZenSyncTransport` plugged in
  (`ZenFolderCloud`, in this package, emulates CloudKit in a folder for development). A record is
  versioned per proto field (split at the wire level, so the store needs no knowledge of the
  message type), each version tagged with a version vector. Merging two devices' logs keeps every
  version not replaced by another: different fields and equal values combine, and two surviving
  versions of one field — or a delete against an edit that never saw it — are a conflict. A field
  with a merge policy keeps both versions too, and the policy chooses which one is shown when the
  record is read, never when it is merged (ADR-103). A form's save is written against the version
  the form showed (`ZenCollection.snapshot`, then `edit`), so a value that arrived while it was
  open is a conflict, not overwritten; a delete from the form (`deleteShown`) leaves a delete
  conflict rather than taking that value with it (ADR-104). A field
  left unset when a record is created carries no version, so a value another device gave it on its
  own is taken unasked; where "empty" is itself a fact, the write names the field in `stated:`
  (`ZenCollection.put`, `ZenBatch.put`), which versions it as empty, so that the two conflict
  unless the field's merge policy settles them. A record written again after a delete versions
  every field of the message it leaves unset and holds no version of (and does not state) with the
  delete's own version vector, so a value the delete had seen cannot merge back, and a value set
  without seeing the delete conflicts unless a merge policy settles it (ADR-102). A
  conflicted record is still readable, refuses `put`/`edit`/`update`/`delete`/`deleteShown`, and is
  settled only by `resolve`. Its sides hold every version in dispute, so one device can have several
  (ADR-089), except that a field with a merge policy counts only the policy's choice among the edits
  a delete had not seen (ADR-103). `ZenCollection.update` is how some fields of a stored record are
  changed: the change is applied to the record as it stands inside the write's turn, not to a copy
  read before it.
- **`zen_store_key`** — the store's key on every platform (`ZenDeviceStoreKey`): Keychain, Android
  Keystore, Windows Credential Manager or libsecret, this device only; it refuses to make a key
  beside existing files (ADR-075).
- **`zen_store_cloudkit`** — the sync. `CKSyncEngine` against the user's private
  database, one record per store record in a custom zone, its state in an `encryptedValues` field
  (end to end, keys in iCloud Keychain); a save refused because another device saved first is
  merged by the store and sent again. The record-name key lives in the Keychain; when it cannot be
  read (a device not unlocked since it started) sync stays stopped and the status says
  `keychainUnreadable`, not `other` (ADR-095). The engine's state, with CloudKit's change token, is saved
  only after everything delivered before it: a change the store cannot write waits, and one it
  cannot write or read before the app stops is left for CloudKit to deliver again from the old
  state, which has not been run against real CloudKit (ADR-088). Before it creates any CloudKit object
  it reads the app's own entitlements and fails to start, rather than trap, in an app not signed for
  the container (ADR-090). Also iOS Data Protection `complete` on the
  store's directory (`ZenDataProtection`).
  Swift, SwiftPM only.
- **`zen_store_shared_folder`** — the sync on Android, Windows and Linux (ADR-076). A folder the
  person chooses and a sync service of their own keeps in step: `<key id>/<device id>/<hmac>.zen` (ADR-085), one
  writer per file, each file AES-256-GCM under a key derived from the shared sync key with its path
  as associated data, bad files skipped and reported, folder access behind `ZenFolderAccess`.
  Pure Dart; pairing (`ZenPairing`, in `zen_store`, ADR-077) moves the sync key between devices as
  a 77-character code, or a QR code beside it, valid five minutes.
- **`zen_store_folder`** — choosing and reaching that folder (ADR-080): the system folder dialog on
  Windows and Linux; on Android `ZenSafFolderAccess` over the Storage Access Framework
  (`saf_util` + `saf_stream`), kept behind a port so its rules are tested against a fake tree.
- **`zen_store_sync`** — `ZenSync.start` and `ZenSyncPlan`, the only package that names both
  transports, so neither depends on the other (ADR-079). The closed set of start-failure codes,
  `ZenSyncStartCode`, lives in `zen_store` for the same reason (ADR-094).
- **No `local_auth_windows`** (ADR-081, ADR-086) — the published plugin does not link with the
  current Visual Studio, and an override cannot protect a consumer, so `zen_ui_lock` depends on
  `local_auth`'s Android and Darwin packages instead of the umbrella. Windows answers "no owner
  check" and "Forgot PIN?" offers to erase this device's copy and re-sync, as on Linux (ADR-078).

**Verified on a simulator, an emulator, a real Mac and a real iPhone** (2026-11-17, ROADMAP item 9). On a real Mac (macOS 27.0, free personal team): a dev build opens, keeps a chore across a restart and keeps its key in the login keychain; a signed non-dev debug build uses the data-protection Keychain (`keychain-access-groups`), creates and reuses its key; the dev build's PIN, a wrong PIN and "Forgot PIN?" with the system prompt. On a real iPhone (iOS 27.2.1, free personal team, observed through QuickTime with the person doing the taps): the store key is created and reused, a chore is added, a wrong PIN is refused, "Forgot PIN?" resets it with the device passcode, the app-switcher card is a cover, and "Erase this device's copy" empties the list (user-reported). Not run: a `--release` macOS build, and Face ID. On simulators and emulators: macOS ↔
iOS Simulator through `ZenFolderCloud` (merge, conflict and its chooser, erase and re-sync); on the
Android emulator the Storage Access Framework picker and a grant surviving a restart, the store key
through `flutter_secure_storage`, the PIN, "Forgot PIN?" and an emulated fingerprint; and in an
Android release build the CloudKit transport is absent and the folder transport present. **Not
verified:** real CloudKit (needs the paid Apple Developer Program), a real sync app's folder through
SAF, camera QR scanning, Windows and Linux hardware, and the unreached transports in a Windows or
Linux binary. **Known open:** the macOS data-protection Keychain answers `-34018` in an unsigned (ad-hoc)
sandboxed build, so a macOS **non-release dev** build (`ZEN_ENV=dev`, not `--release`; the Taskfile defaults `ZEN_ENV` to `dev`) keeps the store key and PIN hash in the
login keychain (ADR-087), while a release build keeps the data-protection Keychain, which the free team does provision for a debug build (a `--release` build was not run).
- **`zen_ui_store`** — the choice. A banner while conflicts wait, the list of them, and every
  version side by side, plus `ZenSyncStatusBanner`, which says why sync stopped; a record is named by the app's `title`, a field by its proto name
  and value unless the app formats it.
- **`zen_ui_lock`** — the door. An optional PIN: a PBKDF2 hash in the Keychain, shut-out after
  repeated misses, a gate in `MaterialApp.builder` that covers every route while locked or in the
  app switcher, and recovery through the device owner check, or, where there is none (Linux, Windows), by erasing
  this device's copy and re-syncing it (ADR-078).

## Scheduled work

Exists for one constraint: on a scale-to-zero runtime there is no thread alive at the hour a
schedule names. Landed in ROADMAP step 7a; see [`DECISIONS.md`](./DECISIONS.md) ADR-008 for the decisions.

```
Cloud Scheduler ──POST /api/v1/jobs/trigger (X-Zen-Job-Token)──▶ JobTriggerResource
                                                                      │
                        overlap guard ──▶ enabled rows in zen_jobs ───┤
                                                                      ▼
                       due? = last_run_at + interval <= now   ──▶ run sequentially
                                                                      │
                                          record last_run_at / last_status / duration / error
```

- **Due-ness comes from `last_run_at`, not from a timer having fired**, so a tick missed while
  scaled to zero is caught up rather than lost. A job overdue by N intervals runs **once**.
- **Job state is persisted** (`zen_jobs`, Flyway `V100` + Panache), so a schedule change or an
  emergency stop is an `UPDATE`, not a redeploy. A job carries an interval, an enabled flag,
  and its run outcome, and nothing more: retries come from the scheduler's at-least-once
  delivery plus the next tick.
- **One trigger, one container start, N jobs.** N scheduler entries would mean N cold starts,
  which fights the single-instance cost model.
- **An application implements `ZenJob` and registers nothing else.** `zen-identity` does *not*
  depend on `zen-jobs`: it offers `UserRetentionJob.runCycle()` as a plain callable, and the app
  joins the two (`zen.demo.jobs.UserRetentionZenJob`), the same split ADR-007 drew for email.
- **The trigger's credential is a shared-secret header**, not the Supabase session and not Google
  OIDC, and it **fails closed** when unconfigured. The service is served
  `--allow-unauthenticated`, so this endpoint is internet-reachable.
- **GDPR retention is gated on delivery.** The cycle finds due accounts, fires
  `AccountDeletionWarning` synchronously, and stamps the timestamp only when an observer confirms
  the message went out — so no account is anonymised on the strength of a warning that failed to
  send, and `zen-identity` still names nothing in `zen-email`.

## Deployment

Cloud Run, native image, via `task deploy:cloudrun` and `Dockerfile.native-micro`. Runs a
**single instance by design** (`--max-instances=1`, `--min-instances=0`,
`--concurrency=200`): a cost floor, not a scaling ceiling — the native server serves the
target load on one instance, and scale-to-zero means no warm instance to pay for. See
[`STANDARDS.md`](./STANDARDS.md) → "Deployment model" for why one instance also makes
in-process state valid.

The **web app is delivered as WebAssembly** and served by the same container, same-origin with
the API: `task build:web` compiles the Flutter target with `--wasm` (dart2wasm + skwasm) and
stages the bundle under the app server's `META-INF/resources`, so the native build bakes it in and
Quarkus serves it at `/`. Same-origin is load-bearing, not cosmetic — it is what lets the session
cookie flow ("Deployment model", and ADR-015); the compiled form being Wasm is ADR-016.
