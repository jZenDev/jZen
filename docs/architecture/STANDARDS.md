# jZen Standards

The rules that keep the monorepo honest. Philosophy is in
[`MANIFESTO.md`](./MANIFESTO.md); the structure they apply to is in
[`BLUEPRINT.md`](./BLUEPRINT.md).

The reference demo enforces its native backend origin at socket creation and launches without
wireless device discovery or debugger Bonjour advertising (ADR-070). This is an application
policy, not a restriction on Local apps using CloudKit. See the
[network audit](../security/zen-demo-network.md) for checked capabilities, commands and limits.

## Orchestration

- **`Taskfile.yml` is the only orchestrator.** It triggers native tools; it never
  replaces them. `mvnw` owns Java resolution, `dart pub` owns Dart, `pnpm` owns
  TypeScript. A task that reimplements what a package manager already does is a bug.
- **One orchestrator, and only one.** Do not introduce Melos, Gradle-as-orchestrator, or any
  second build driver beside the Taskfile. The general test behind that list, and the argument
  for `task` over `make`, Bazel, and Nx, is [`DECISIONS.md`](./DECISIONS.md) ADR-014: the
  orchestrator is a **task runner** and is deliberately too weak to become a build system,
  because incrementality belongs to `mvnw` / `dart pub` / `pnpm`.
- **`make` is closed, not deferred** ([`DECISIONS.md`](./DECISIONS.md) ADR-032). ADR-014 left a
  trigger under which moving recipe bodies into `scripts/` would let `make`'s ubiquity win; ADR-032
  **retires** it, because two of ADR-014's four objections — `task --list` discovery, which
  `verify:docs` asserts across 57 documented references, and the `.PHONY` tax on all 51 targets —
  are independent of body length, and two more it never weighed are decisive on their own: the 18
  `summary:` blocks (605 lines, 31% of the file) that `make` cannot express at any body length, and
  the 44 of 51 task names containing `:`, which is `make`'s rule separator. `go-task` is the
  orchestrator for the life of this repository. **One** reopening condition survives, and it is
  about scale rather than syntax: if a second application under `apps/` makes full-fanout CI
  wall-time unacceptable, the answer is `sources:`/`generates:` fingerprinting, then
  affected-detection, then Moon (ADR-014 point 7, second trigger). Bazel does not become correct at
  that point.
- **No task ever swallows a failure.** A task that runs a test suite propagates its exit code;
  `|| true`, a discarded status, or a loop that keeps going after a red suite turns the gate
  into decoration. `task test:client` iterating workspace members is the case to watch, because
  a per-member loop is exactly where a lost exit code hides.
- **Every `mvnw` call goes through the shared warm-up step, and CI caches Maven without weakening
  it.** The Maven wrapper downloads Maven from `repo.maven.apache.org` on its *first* call,
  whichever task makes it, and a network failure there says nothing about the change under test.
  `scripts/mvnw-warm.sh` (task `mvnw:warm`, run once per `task` invocation, in `Taskfile.app.yml`
  so an application that includes it inherits it) makes that call on its own with `mvnw --version`
  and retries it **once**. The retry is logged, the first failure's output stays in the log, and a
  second failure exits non-zero: this is "no task swallows a failure" applied to a flaky
  download, never `|| true`. A task that adds a `mvnw` call depends on `mvnw:warm` (or calls the
  script after its own pom check); `scripts/lib.sh` and `scripts/run-dev.sh` do the same, and
  `scripts/tests/test_app_taskfile_tiers.py` fails when one does not. Only the download is
  retried; a build that fails after a good download is reported once. `ZEN_MVN_RETRY_DELAY`
  (seconds, default 5) is the pause. In CI, `ci.yml` restores `~/.m2/wrapper` from a cache keyed on
  `server/.mvn/wrapper/maven-wrapper.properties`, which holds the version, the URL and
  `distributionSha256Sum`, so a new pin is a new key; the wrapper still verifies that checksum on
  every download and the cache never weakens it. `ci.yml` also caches `~/.m2/repository`, one key
  per job (`github.job`) and on `**/pom.xml`, exact key with no `restore-keys`, **excluding**
  `~/.m2/repository/zen` (the jZen libraries are rebuilt from the checkout and never answered from
  a cache) and `*.lastUpdated` (Maven's failed-download markers, which would replay a failure).
  `audit.yml` caches the wrapper only: the audit asks what Central resolves today, so its
  repository stays uncached. Each job logs `cache hit: true|false` in a `Report Maven cache`
  step. [`DECISIONS.md`](./DECISIONS.md) ADR-093.
- **Never fingerprint a task that a gate composes.** `task` can skip work whose inputs are
  unchanged (`sources:` / `generates:`), and that is forbidden on any task a gate runs — today
  `generate:proto`, `generate:api`, and `generate:l10n`, which `generate` and `verify:contracts`
  compose. *Why:* `verify:contracts` detects drift by regenerating and then diffing the working tree, so a
  skipped regeneration produces a clean tree and the gate reports success **without having
  checked anything**. The defect it exists to catch — a hand-edited tracked generated file — does
  not touch a `.proto`, so the fingerprint would match and the task would skip precisely when it
  matters. This is the "turns the gate into decoration" failure above, arriving through a
  performance feature rather than a discarded exit code. Skipping is only ever safe for a task
  no gate depends on, and the native tools already do that better for their own languages
  ([`DECISIONS.md`](./DECISIONS.md) ADR-014).
- **A gate that asks the outside world a question stays out of `task test`.** `task audit` checks
  every shipped Java and TypeScript dependency against published advisories, and its answer changes
  when nothing in this repository changed. Folding that into the release gate would make the suite
  go red overnight because someone else published something — which is how a gate stops being read.
  It stands alone, says in its own description that it needs a network, and belongs in CI on a
  schedule and before a release. This does **not** loosen "no task swallows a failure": `task audit`
  fails on a finding *and* fails when it cannot reach the advisory database, because "we did not
  look" and "we looked and it was clean" must never share an exit code. See
  [`DECISIONS.md`](./DECISIONS.md) ADR-034, including the two tools that were rejected for reporting
  success after checking nothing.
- Run `task doctor` after cloning. It distinguishes tools the Java build needs from the
  extra tools (`protoc`, `protoc-gen-dart`) that only Dart proto codegen needs — the
  Java build resolves `protoc` from Maven Central and needs no system install.

## Scripting: sh and Python, one rule to pick

`scripts/` holds both, and **neither is the default**. Which one a script is written in is decided
by four ordered tests — first match wins. The reasoning is
[`DECISIONS.md`](./DECISIONS.md) ADR-032.

| # | Test | Language |
|---|---|---|
| 0 | Must it run *before* the toolchain is verified? | **sh** |
| 1 | Does it start, background, signal, wait on, or kill a process — or export environment into its caller? | **sh** |
| 2 | Does it only run commands and branch on exit codes or scalars a tool hands it? | **sh** |
| 3 | Must it understand *content* — parse structure out of text, or construct structure safely into it? | **Python** |

**Tiebreak:** Rule 3 work of ≲3 lines inside a Rule 1/2 script stays sh; if Rule 3 work *is the
point* of the script, it is Python. In one sentence: **sh runs things; Python understands things.**

- **Rule 0 has exactly one member, `doctor`, permanently.** The tool that verifies the toolchain
  cannot depend on the toolchain — the same reason `task` itself is unpinnable (ADR-014).
- **Rule 1 is structural, not stylistic.** `lib.sh`'s `ensure_supabase` exports into *its caller*
  and `start_backend` relies on `java` inheriting that. A Python child cannot export into its
  parent, so the launchers are sh by necessity rather than preference.
- **Python is floored, not pinned: `>= 3.9`**, and **stdlib only** — no `pip`, no virtualenv, no
  `requirements.txt`. A version is pinned here when it shapes a build artifact (`java`, `flutter`,
  `node`, `pnpm`); Python returns verdicts and seeds a dev database, so `doctor` checks it in the
  presence-only group. There is deliberately no `.python-version`: nothing but `pyenv` reads one,
  so it would make a pin-shaped claim about a tool that is not pinned. The 3.9 floor is what lets
  the scripts run on a Mac carrying only Xcode Command Line Tools. The one exception is
  `verify-modules.py`, which needs 3.11 because it parses contributed `pom.xml` files (ADR-069).
- **A `summary:` stays in the Taskfile when a body moves to `scripts/`.** It is the operator-facing
  contract and is reachable as `task <name> --summary`; the script carries a module docstring about
  implementation. Two audiences, no duplicated text.
- **Moving a body into `scripts/` is bounded by this rule, not a habit.** Rules 0–2 do not merely
  permit a body to stay in the Taskfile, they **require** it: bootstrap, process supervision and
  tool invocation are sh, in place. Only Rule 3 work leaves. This is what makes the retired
  `task`-vs-`make` trigger unreachable rather than just unmet (ADR-032) — the wholesale collapse it
  anticipated cannot happen while this rule holds.

## Code generation

- **No custom magic.** Only industry-standard, inspectable generators:
  protoc / MapStruct / Panache (Java); Freezed / json_serializable / protoc_plugin
  (Dart); openapi-typescript / react-admin (TS). No bespoke DSLs or frameworks.
- **Generated output is committed across a toolchain boundary, regenerated within one.**
  An artifact is tracked in git exactly when the toolchain that consumes it cannot produce
  it, so no consumer needs a tool it would not otherwise install:
  - **Tracked** — the Dart messages (`client/zen_transport/lib/generated/**`) and the
    admin TypeScript (`apps/*/*_admin/src/api/schema.generated.ts`). Regenerating the first
    needs a *system* `protoc` plus `protoc-gen-dart` (which is why `task doctor` lists them
    apart, as tools the Java build does not need); the second needs a full Quarkus build.
    Neither is something a Flutter or frontend developer should have to install before the
    package will compile.
  - **Not tracked** — the Java DTOs (`server/zen-proto/target/generated-sources/`), the
    merged `openapi.json` (`target/openapi/`), and the **typed client localizations**
    (`**/l10n/generated/`). `protobuf-maven-plugin` resolves the `protoc` binary from Maven
    Central, so `./mvnw` alone regenerates the DTOs hermetically; `openapi.json` is an
    intermediate whose only consumer is the TypeScript generator; and `flutter gen-l10n` ships
    inside the Flutter SDK that every consumer of a localized package already runs, so there is
    no boundary to carry its output across. The `.arb` files beside it *are* the tracked source.

  The exit condition is publishing: once a package ships to pub.dev or npm, its archive
  carries its own generated code and the repository can stop tracking it. Until then the
  path dependency *is* the distribution mechanism.
- **An application resolves `zen/v1`; it never regenerates it** (ADR-047). jZen's Dart messages
  live at the *public* path `client/zen_transport/lib/generated/**` rather than under `lib/src`,
  because `protoc-gen-dart` writes imports as filesystem-relative paths and an application proto
  that imports `zen/v1/common.proto` produces generated code that must name those files one by
  one — and `package:zen_transport/src/…` is an implementation import. `zen:generate:proto:dart`
  (`Taskfile.app.yml`) gives protoc both contract roots with `-I` but only the *application's*
  protos as arguments, so `zen/v1` is resolved for typing and never emitted, then rewrites the
  relative imports to `package:zen_transport/generated/zen/v1/…`. The task **fails** if a
  `zen/v1` file lands in the application's tree: a second copy of a proto type is a second,
  incompatible Dart type, and the framework's own API would silently stop type-checking against
  the messages the application built.
- **An empty contract directory fails the build.** `generate:proto:dart` used to print
  "No .proto files yet, skipping" and exit 0 — correct for a week in 2025 when `proto/` was an
  empty skeleton, wrong ever since, and wrong for every application. A contract root with no
  contract in it is a broken checkout; see "Failures surface; nothing is swallowed".
- **A tracked generated file is never hand-edited.** Fix the source (`.proto` or an
  annotation) and regenerate. Its diff is reviewed like any other code — and is the one
  place a wire change surfaces *as* a change: a new header parameter on a resource is three
  lines in `schema.generated.ts` and easy to miss in the Java diff that caused it. They are
  marked `linguist-generated` in `.gitattributes`, which collapses them by default in review
  without hiding them from `git diff` or from the gate below.
- **Client i18n is generated, and its gate is inverted.** Localized strings are typed accessors
  generated by `flutter gen-l10n` from per-package `.arb` files (`task generate:l10n`, wired into
  `build:client` / `build:apps:client` / `test:client` / `test:apps:client`) — never a runtime
  string-key lookup, on either stack. See [`DECISIONS.md`](./DECISIONS.md) ADR-009 and BLUEPRINT
  "Client localization". Because that output is *not* tracked, the gate cannot ask "did it
  change?"; it asks the mirror question, **"is any of it tracked?"**, and fails if so — a
  generated file that is not in git cannot be hand-edited into the build. Drift between an `.arb`
  and its call sites needs no gate: it is a compile error, which is the reason to be typed.
- **A package declares the locales it ships; an application declares the ones it supports**
  (ADR-044). `ZenLocales.shipped` is jZen's own inventory (`{en, uk}`) and is what each package's
  `supportedLocales` is tested against. The supported set is the app's — `zen.i18n.supported` on
  the server, a compile-time `const` list on the client — and may include locales jZen has no
  strings for. Never widen a framework set to give one application a language: framework delegates
  degrade to `fallback` for an unshipped locale, and an app that wants framework strings in that
  language subclasses the exported `abstract XLocalizations` and composes its delegate first.
- **`task verify:contracts` is the gate** (`task generate` is the same regeneration without the
  gate, so "regenerate my code" never fails because it worked — ADR-049). It regenerates every
  cross-language artifact and fails if a committed generated file changed. Wire it into CI as a
  required check. A red `verify:contracts` means the contract and its generated clients have
  drifted — the exact bug class the gate exists to stop. Note this is *why* the boundary artifacts
  are tracked: the gate is `git status` over those paths, and git cannot report a file it is not
  tracking.

## Backend (Quarkus) multi-module rules

Three rules the walking skeleton established, all mandatory for every backend module:

- **Every library module that contributes CDI beans or JAX-RS providers must run the
  `jandex-maven-plugin`.** Quarkus discovers `@Provider`/bean classes from a dependency
  jar only if it carries `META-INF/jandex.idx`. Omit it and the module's filters,
  `MessageBodyWriter`s, exception mappers, and augmentors silently do nothing — no error,
  no negotiation. `zen-transport` is the reference (`server/zen-transport/pom.xml`).
- **No server-side `quarkus-rest-jackson`.** jZen is proto-first: every response body is
  a proto message, and its JSON is canonical proto3 JSON from `JsonFormat` via
  `ProtoJsonMessageBodyWriter`. The server Jackson writer greedily claims
  `application/json` through a build-time path that ignores writer priority, so it must
  be absent, not merely out-prioritized. (Client-side `quarkus-rest-client-jackson` in
  `zen-identity` is fine — it serializes outbound Supabase calls, which are not proto.)
- **A post-matching `ContainerRequestFilter` registered from a different module than another
  one must pin its relative order with an explicit `@Priority`.** JAX-RS leaves the order
  between two such filters implementation-defined when neither carries one. `zen-ratelimit`'s
  `RateLimitFilter` and `zen-identity`'s `CsrfFilter` are the reference: rate limiting must
  charge a request's bucket before CSRF can abort it with 403, or a caller cycling bad CSRF
  tokens escapes the durable tier entirely — so `RateLimitFilter` pins
  `Priorities.AUTHENTICATION - 100` and `CsrfFilter` pins `Priorities.AUTHORIZATION`.

## Database migrations — one authority, one location, a version band per module

- **Flyway is the single migration authority.** `supabase/migrations/` stays empty; there is never
  a second migration system on one database.
- **Migration is an act of the deploy, not of a boot** ([`DECISIONS.md`](./DECISIONS.md) ADR-038).
  In `%prod` the application neither migrates nor validates at start; `deploy:cloudrun` runs the
  image it has just pushed as a one-shot Cloud Run Job with `zen.migrate-only=true`, on the DDL
  credentials, and deploys the service only if that job exits 0. `%dev` and `%test` still migrate at
  boot, because Dev Services provisions a throwaway database per run and nothing is saved by a
  sibling container 0.1 ms away.

  Three properties hold this together, and each one is a rule rather than an implementation detail:

  1. **The same binary, the same Flyway, the same migrations.** The migrate-only mode is a bean in
     `zen-identity` (`MigrateOnlyRunner`), not a Flyway CLI container — a second runner would be a
     second authority and a version-drift risk against the rule above.
  2. **The job's exit code is read and acted on.** A migration that fails must abort the deploy; a
     zero returned over a failed migration would let a revision serve a schema that was never
     created, which is the swallowed failure this document forbids elsewhere.
  3. **The deploy refuses an image whose migrations are behind the database.** This is what boot
     validation used to catch and nothing at boot catches now: a rollback onto a newer schema. The
     job compares its own migration set against `flyway_schema_history` before migrating and exits
     2 if the database is ahead. `ALLOW_SCHEMA_ROLLBACK=1` overrides it deliberately and says what
     it gives up — after it, nothing checks that the running binary and its schema agree.

  **What is given up, stated plainly rather than implied:** the guarantee that a running process and
  its schema agree is no longer checked at process start. It is checked once, at the deploy. A
  database changed by anything other than a deploy is not noticed until a query fails.
- **Every module ships its migrations to the same classpath location** (`db/migration`, the value
  of `quarkus.flyway.locations`), so an application inherits a library's schema simply by depending
  on it. Splitting locations per module does **not** avoid collisions and is not the answer: Flyway
  versions must be unique across every location that shares a schema-history table, so a per-module
  location would still need the rule below, plus per-application configuration.
- **A new versioned migration is named with a UTC timestamp**, `V<YYYYMMDDHHMMSS>__<module>_<what>.sql`
  — e.g. `V20260804113000__identity_email_unique.sql`. The owning module lives in the description,
  the way it already does for repeatables. See [`DECISIONS.md`](./DECISIONS.md) ADR-033.

  *Why not a per-module number.* A version has to satisfy two things at once: no two libraries may
  collide, and every new migration must sort **above every version already applied anywhere**. A
  reserved band does the first and cannot do the second, because "above everything applied" is a
  fact about the repository over time and a band is an allocation to one module. A hand-picked next
  integer does the second and re-opens the first on any parallel branch. A timestamp does both,
  needs no lookup before writing a file, and cannot be got wrong by omission.

- **A band allocates ownership; it does not stay reachable — which is why bands are historical.**
  Once a higher version has migrated a database, a *new* lower version is out-of-order and **Flyway
  refuses to start the application** — "Detected resolved migration not applied to database: N".
  zen-identity cannot add a `V3` to any database that has run `V100` or `V200`, and that is not a
  defect to be fixed with `out-of-order=true` or `ignoreMigrationPatterns`, both of which work by
  making Flyway stop checking. See [`DECISIONS.md`](./DECISIONS.md) ADR-031, which found this by
  failing to boot, and ADR-033, which replaced the scheme.

- **The band table below is the record of what is applied, not an instruction for new work.**

  | Owner | Band | Applied |
  |---|---|---|
  | `zen-identity` | 1-99 *(historical)* | `V1__init_identity.sql`, `V2__row_level_security.sql` |
  | `zen-jobs` | 100-199 *(historical)* | `V100__init_jobs.sql` |
  | `zen-ratelimit` | 200-299 *(historical)* | `V200__init_rate_limit.sql` |
  | any module, from ADR-033 on | UTC timestamp | `V20260804113000__identity_email_unique.sql` |
  | applications (`apps/*/*_server`) | 1000+, now advisory | — |

  The application floor survives as a statement rather than a discipline: a timestamp is above 1000
  by several orders of magnitude, so no library can grow into an application's numbering by
  construction. The original band reasoning is [`DECISIONS.md`](./DECISIONS.md) ADR-008.
- **A table created in `public` is exposed to the Supabase Data API until something says
  otherwise, so every new table ships row-level security and an application policy in the same
  change.** PostgREST serves the `public` schema to anyone holding the project's anon key — a key
  Supabase publishes on purpose — and Supabase's default privileges grant `anon` and
  `authenticated` everything on tables created there. A migration that adds a table and stops is
  therefore a migration that publishes it, and nothing in the build, the suite or the application
  will say so. Ship three things together or none:

  1. `ALTER TABLE <t> ENABLE ROW LEVEL SECURITY`;
  2. a `CREATE POLICY <t>_application ON <t> FOR ALL TO zen_runtime USING (true) WITH CHECK (true)`
     — **not optional.** RLS with no policy for the application role does not raise; it returns
     **zero rows**, and a subsystem reading an empty table reports success while doing nothing;
  3. no `FORCE ROW LEVEL SECURITY` — the owner must keep bypassing (ADR-031).

  The schema-wide revoke in `R__identity_data_api_lockdown.sql` is a second, independent layer, not
  a reason to skip this one: it covers tables this repository's migrations create, and a single
  `GRANT` typed into the dashboard undoes it while RLS still holds. Neither layer is the other's
  backstop. See [`DECISIONS.md`](./DECISIONS.md) ADR-036, which found three tables published this
  way, live, on the deployed project.

- **Repeatable migrations (`R__`) are keyed by description, not version**, so their name carries
  the owning module the way a band otherwise would: `R__identity_application_role.sql`. They run
  after every versioned migration, they re-run whenever their checksum changes — so unlike a
  versioned migration a repeatable **may** be edited — and in exchange every statement in one must
  be idempotent. Use them for grants, privileges and policies; never for a schema step.
  They also run when a Flyway `target` stops the versioned migrations, so a repeatable never names a
  table that a timestamped migration creates: that table's policy goes in a versioned migration
  ([`DECISIONS.md`](./DECISIONS.md) ADR-100).
- **An applied migration is immutable — including its comments.** Flyway checksums the whole file,
  so correcting a typo in a comment block is indistinguishable from rewriting the DDL: every
  database that already ran it fails validation at startup and will not boot until it is repaired.
  Once a migration has run anywhere but a disposable local database, it is frozen; a change to the
  schema is a new version, and a comment that has become wrong is left wrong or corrected in the
  code the migration supports. jZen deliberately does not set `validate-on-migrate=false`, which is
  what would hide this.

## Scheduled work

Anything that must happen on a clock goes through `zen-jobs`, for the reason in "Deployment model"
below: in-process *time* is invalid under scale-to-zero. Three rules, all enforced by tests:

- **Due-ness is computed from the persisted `last_run_at`, never from a timer having fired.** This
  is what makes a schedule a guarantee: a tick missed while scaled to zero is caught up, not lost.
- **Missed ticks coalesce.** A job overdue by N intervals runs **once**, and `last_run_at` is
  stamped with that run's start. jZen jobs reconcile current state; they do not replay periods.
- **Every job is idempotent, because delivery is at-least-once.** An external scheduler retries and
  jZen never suppresses a retry, so running twice must be harmless — and that must be *asserted by a
  test*, not assumed. A job body stays a plain callable with no scheduling annotation on it, so the
  trigger remains a deployment choice.

## Source of truth

- `.proto` files under `proto/zen/v1/` are canonical for **models**.
- SmallRye-annotated Quarkus resources are canonical for the **REST surface** (paths,
  verbs, status codes).
- Everything else — Java DTOs, Dart messages, `openapi.json`, TS types — is **derived**.
  Editing a derived artifact by hand is a defect, and `verify:contracts` will catch it.
- **Every endpoint declares its own request and response messages. There is no generic
  payload type and no envelope.** Per-endpoint messages in `proto/zen/v1/<domain>.proto`;
  cross-cutting shapes once in `common.proto` (`ZenError`, `PageRequest`); **MapStruct** maps
  the Panache entity ⇄ the proto message so a resource method only ever names the domain
  model. This is a bounded cost paid once per endpoint, and it is what buys the contract-first
  guarantee: an untyped `data` field would put the payload shape back outside the contract,
  where nothing can generate a client from it. Correspondingly there is nowhere for an
  envelope to live, and none is needed — HTTP status carries the status, `X-Request-ID`
  carries the request id, and `ZenError` carries the error.

## OpenAPI and the REST surface

**SmallRye cannot cleanly introspect a protobuf-generated class.** Those classes expose
builder internals, and the introspector documents them as schema fields: a resource returning
a bare proto message produces upwards of 130 garbage schemas (`UnknownFieldSet`,
`descriptorForType`, …) instead of the one real one. This is a property of the two libraries,
not a bug to wait out, so jZen works around it structurally and every resource follows the
same shape:

- **A resource method returns `jakarta.ws.rs.core.Response`, never a bare proto message.**
  `Response` is opaque to the introspector, so nothing gets scanned.
- **The response schema is declared by reference**, `@APIResponse(… @Schema(ref = "…"))`.
- **The clean component schema is supplied by the application's static
  `META-INF/openapi.yaml`**, over which SmallRye merges its annotation-scanned *paths*. Paths
  come from the resource, schemas come from the app - including for framework resources like
  `AuthResource`, whose paths ship in the library and whose schemas the app supplies.

The result is an `openapi.json` carrying exactly the declared schemas, which
`openapi-typescript` turns into usable TS types. A bare-proto return type also fails at
runtime, not just in the docs: it triggers Quarkus's build-time Jackson writer and 500s.

**OpenAPI is build tooling, and the dependency split says so.** A library that annotates a resource
depends on `microprofile-openapi-api` — the annotation classes, and nothing else. The extension that
*reads* them, `quarkus-smallrye-openapi`, is the application's dependency and lives in the app's
`openapi` Maven profile, which is active unless `-Dnative` is passed. So the default build, every
test run and `task verify:contracts` all have it, and the native image prod ships does not: `/openapi`
publishes a complete, always-current map of every route, verb, parameter and status code the service
accepts, and nothing needs that at runtime (`SECURITY-REMEDIATION` F15). `quarkus-swagger-ui` rides
along with the extension and goes with it.

Two ways to get this wrong, both quiet:

- **A library depending on the extension instead of the API** hands the scanner and the published
  endpoint to every application that depends on it, transitively. The app can then exclude it and
  nothing changes, which is exactly what happened the first time this was tried.
- **Inverting the profile** — excluding OpenAPI from the default build — breaks `verify:contracts`
  without failing it. `generate:api:schema` would package cleanly and write no `openapi.json`;
  `generate:api:ts` is guarded by `status: test ! -f …/openapi.json`, so it would **skip** rather
  than fail; and the gate would then diff a `schema.generated.ts` nobody regenerated and report the
  contracts in sync. The symptom arrives later as a TypeScript error about a field that does exist.

Both directions are asserted: `OpenApiProfileTest` proves the default build serves `/openapi` with
the real surface in it, and `task verify:endpoints` proves the image does not. Asserting one
direction would pass on a build that lost it everywhere.

## Package modularity (hybrid, not monolith)

jZen is a monorepo of **first-class versioned packages**, not one deployable blob. It is a
**framework**: `server/` + `client/` are the reusable libraries; `apps/<app>/{<app>_client,
<app>_server}` are applications that assemble them (see [`DECISIONS.md`](./DECISIONS.md)
ADR-001). The repository root is language-neutral (only `Taskfile.yml`).

- **Dart:** relative-path deps in `pubspec.yaml` with `resolution: workspace`. `client/` and
  `apps/` are two workspaces; app clients path-depend into `client/` libraries. Each package
  shares the product version — see Versioning. A package that renders text owns its own strings
  (its `.arb` files and generated delegate), so an application composes delegates rather than
  supplying wording — see "Client i18n" above.
- **Java:** multi-module Maven. `server/pom.xml` (`zen-parent`) is the parent (GAV managed in
  its `dependencyManagement`) and the aggregator that `install`s the framework libraries; an
  app server inherits `zen-parent` across directories via `<relativePath>` and resolves the
  libraries from the local repository — never by relative source paths.
- A new project or external consumer must be able to depend on a package by local path or
  private registry without pulling the whole monorepo — which is exactly how `apps/*` consume
  the framework.

## Versioning — fixed/lockstep, one product version

jZen is a **product**, not a loose bag of libraries, so it uses **unified (lockstep)
versioning**: every package and module — Java, Dart, TypeScript — carries the same version,
which *is* the product version. jZen 2.3.1 means `zen_core`, `zen_transport`, `zen-transport`,
`@jzen/admin-core` are all 2.3.1. This is the industry norm for a coherent product (Angular, Nx,
Spring Boot's BOM) and the reason is exactly the confusion to avoid: users and external
developers must never have to reconcile "jZen v2" with "zen_core 1.2.1, zen_transport 2.0.0".

- **The product version is the SemVer contract, not each package.** A major bump means a
  breaking change exists *somewhere in the product*; `feat:` → minor, `fix:` → patch across
  the whole repo. A package may ride a major it did not itself break — that is expected and
  fine; its `CHANGELOG.md` records whether it actually changed. The SemVer guarantee is at
  the product level.
- **This is what the backend already does.** Every Maven module inherits `zen-parent`'s
  version (`server/pom.xml`); lockstep simply extends that to the Dart and TS sides. One
  release command bumps everything together.
- **Product version ≠ API/wire version.** They are independent axes. The wire contract is
  versioned in the proto package path (`proto/zen/v1/` → `zen.v1`) and evolves on its own
  schedule: the product can go 1.x → 2.0 while the API stays `zen.v1` (still
  backward-compatible), or a breaking API change introduces `zen.v2` protos *alongside*
  `v1` without forcing a product major. Never conflate "jZen 2.0" with "API v2".
- **Atomic upgrades still hold.** A change to a shared package must be testable in
  isolation — `task test:server`, `task test:client`, `task test:admin` each run one
  language's suite. Never the "clone-and-modify" anti-pattern: fix the shared package,
  release the product, let consumers pick up the new version.

## Failures surface; nothing is swallowed

A silent failure is worse than a loud one, because it removes the signal that something needs
fixing. Three places this is a stated rule rather than a habit:

- **The client never swallows a decode failure.** `ZenClient` returns a `ZenError`
  (`common.proto`) through `ZenResult.err` when a response body cannot be decoded — never a
  `null` payload that a caller reads as an empty-but-valid result. A caller must be able to
  tell "the server said nothing" from "I could not understand what the server said".
- **The client's default wire format is computed, never hardcoded.** It comes from
  `selectDefaultCodec()`, the compile-time platform selector. A literal default silently
  disables the negotiation seam on whichever platform it is wrong for.
- **No task swallows a failure** — see "Orchestration" above.

## Work happens inside this repository

All work happens inside `jZen/`. Nothing in a build, a task, or a tool run reaches outside the
repository root to modify, move, or reformat a file. Anything jZen depends on comes in as a
declared dependency, never as an edit somewhere else on the machine.

## The client talks to one server (non-negotiable)

- **Every request a jZen client makes goes to the jZen backend.** No client package — Dart,
  Flutter, or the admin panel — may call the identity provider, the database, or any third-party
  service directly. There is exactly one base URL, the compile-time `zenApiUrl`, and exactly one
  outbound destination behind it.
- **Supabase is reached only by the server**, through `SupabaseAuthClient`
  (`@RegisterRestClient(configKey = "supabase-auth")`). The provider is an implementation detail
  of `zen-identity`, not a party the client knows about. `SUPABASE_URL` and `SUPABASE_KEY` are
  server-side runtime config and are never shipped to a client.

**Why this is a rule and not a preference.** Three properties depend on it, and all three fail
quietly rather than loudly if it is broken:

1. **The server is the only place a session is minted.** It validates provider tokens before
   issuing the `zen_access_token` cookie, so there is one definition of "signed in" and one place
   that can refuse. A client holding a provider session directly has a session the backend never
   agreed to.
2. **Roles are read from the `users` table by `RoleAugmentor`, not from the JWT** (see
   "Authorization (RBAC)"). A client that authenticates straight against the provider gets a token
   whose claims no one has augmented — so it is authenticated but its authority is unresolved, and
   whatever it presents that token to has to guess.
3. **One audit and enforcement point.** Rate limiting, lifecycle state, retention and logging all
   live on the path through the backend. A second path is not a second implementation of those
   rules; it is their absence.

**Why it needs a gate.** Adding `supabase_flutter` to a Flutter app is the most natural move a
developer can make here — every tutorial does it, the anon key is published on purpose, and it
*works*. The app authenticates, the screens render, and **every existing suite still passes**,
because nothing in a unit test can observe that the request went somewhere else. The naming makes
it likelier still: `SupabaseIdentityRepository` is named for the provider standing behind the
backend and reads like a class that ought to call it (it does not; it calls `/api/v1/auth/*`).

So the rule is enforced by **`task verify:boundaries`**, which runs first in `task test`. It
fails on a provider SDK in any client package, on a provider host or credential named in client
library code, and on any absolute URL literal outside the one configured base URL. Comments,
generated code and tests are exempt.

The gate covers **both client languages**: Dart (`client/*/lib`, `apps/*/*/lib`, base URL in
`zen_identity_config.dart`) and TypeScript (`admin/src`, `apps/*/*_admin/src`, base URL in
`config.ts`). The admin panel is a client by this rule's definition and not an exception to it —
`@supabase/supabase-js` is one `pnpm add` away and better documented than the Dart SDK, and a
panel that used it would lose all three properties above in the same silent way.

**A Local application has no server of its own** (ADR-065, ADR-073). Its only outbound traffic is CloudKit,
made by Apple's framework on the user's own account and carrying ciphertext — there is no session,
role or backend for the rule to protect — and the gate still scans `zen_store`,
`zen_store_cloudkit`, `zen_ui_store` and `zen_ui_lock` like every other package: the Dart side of
none names a provider, an SDK or a URL.

**The one thing that legitimately crosses.** New signup and recovery links carry a one-time
verification hash through the app-owned confirmation page (ADR-066); the client posts it to
`POST /api/v1/auth/confirm`, and the **server** verifies it with GoTrue before issuing a session.
Already-sent legacy links can still return live tokens in the URL fragment (ADR-018); the client
posts those to `POST /api/v1/auth/session`, where the server validates them before a session exists.
In both cases, the client does not decode, validate or trust provider credentials itself.

## A refused request is sent again only for its sender

- **Every `ZenClient` on one session client takes its `recoverSession` from the same
  `ZenSessionRecovery`**, the identity repository's own client included. With the framework's
  sign-in that is `SupabaseIdentityRepository`; an application that signs people in some other way
  supplies its own implementation (ADR-105).

**Why.** The cookies belong to the device, not to the request. A renewal can succeed for somebody
who signed in while the request was waiting, and replaying then writes one person's data into
another's with nothing on screen for either. Only whatever signs people in sees each change of
session, so it is the one that can say a replay is still the sender's.

## Client config is compile-time (non-negotiable)

- The Dart/Flutter client **keeps compile-time config** (`String.fromEnvironment`) and the
  `if (dart.library.io)` / `if (dart.library.js_interop)` conditional-import selectors. This is
  what lets the toolchain tree-shake native-only code (e.g. the Protobuf binary path) out
  of the Wasm web bundle and web-only code out of the AOT-native binary. No native code
  in a web bundle, and vice versa. Runtime config on the client is forbidden — it defeats
  tree-shaking. This is the one client/server asymmetry the architecture mandates on purpose.
- **The web branch keys on `dart.library.js_interop`, never `dart.library.html`.** `html` is
  defined only by dart2js; under dart2wasm it is absent, so a web branch guarded on it silently
  falls through to the stub and throws `Unsupported operation: Platform not supported` at
  startup — a blank page that compiles and serves cleanly and only fails when the Wasm actually
  runs. `js_interop` is defined by every web compiler (dart2js and dart2wasm) and by no native
  one, so it is the portable "this is a web build" signal. (The Flutter-only logger seam may use
  `dart.library.ui`, which is likewise defined on Flutter web under both compilers.)
- **The web target is built as WebAssembly** (`flutter build web --wasm`, dart2wasm + skwasm),
  so the delivered app is `main.dart.wasm`, not `main.dart.js`. `--wasm` is one more compile-time
  selector, so this follows from the rule above rather than qualifying it. The accepted browser
  floor (WasmGC) and Flutter's automatic dart2js fallback are in [`DECISIONS.md`](./DECISIONS.md)
  ADR-016. A web-serving check keys on `flutter_bootstrap.js`, which both compilations emit, not
  on `main.dart.js`, which the Wasm view does not use.
- **A Flutter plugin added to any client or app package must be Wasm-clean** — its web
  implementation may not import `dart:html`, `dart:js_util` or `package:js` (`package:web` and
  `dart:js_interop` are the compatible equivalents). This does *not* follow from the rules above,
  and that is the trap: a Flutter web build compiles a generated `web_plugin_registrant.dart` that
  imports **every** web plugin in the dependency graph, so neither a conditional import nor a
  `zenIsWeb` guard can keep one out. A pubspec dependency is unconditional. The failure is total —
  `flutter build web --wasm` does not compile — and invisible to every suite, since `task test`
  never builds the web bundle. **Run `task build:web` after adding a Flutter dependency.**
  See [`DECISIONS.md`](./DECISIONS.md) ADR-024; `flutter_secure_storage`'s `^10.3.1` floor is an
  instance of this rule, not a routine version bump.
- **A Flutter dependency change is not verified until every delivery target compiles.** A
  dependency does not enter one platform, it enters all of them, and each build system can reject
  it on its own terms. No test compiles a runner — unit and widget tests run on the Dart VM and the
  flutter tester, which never invoke Xcode or Gradle — so a change can leave every suite green and
  every shippable artifact broken. `task build:apps:runners` (macOS, iOS simulator, Android, Linux,
  Windows; part of `task build`) and `task build:web` are what actually answer the question.
  **Desktop targets are host-only** — Flutter refuses `build linux` off Linux and `build windows`
  off Windows — so no one machine verifies all five, and Linux and Windows are gated in CI on
  their own runners (ADR-045). Every target a host cannot build is skipped *audibly*, because
  "not run here" and "passed" must never look alike.
- The **server** uses runtime config (MicroProfile / `application.properties`): one binary
  serves both native and web clients, and it has no bundle to shrink.

## Deployment model

- **Single instance by design, for cost.** Prod runs at `--max-instances=1`,
  `--min-instances=0`, `--concurrency=200`. This is a deliberate cost floor, not a
  scaling limit: the native-image server is fast and small enough to serve the target
  load (~2K MAU) on one instance, and `min=0` means there is no always-warm instance to
  pay for — cold starts are accepted as the cost/latency trade. A warm request is **~26ms**
  to first byte.

  **The cold start, as most recently measured.** ADR-027's figures (2.9–4.8s end to end, a
  2.6–3.3s boot, from twelve hourly wake-ups on 2026-08-03) were superseded by the
  performance audit of 2026-08-08, which decomposed 173 cold starts out of seven days of
  logs: a cold request was **≈4.51s** end to end, of which the platform (image pull, sandbox,
  17 secret injections) is 726ms and the rest is the process. Three of its phases were
  charges nobody had priced, and each was removed:

  | Phase | Was | Now |
  |---|---|---|
  | Flyway migrate + validate, 41 round trips over 2 connections | 1,434 ms | **0** — migration runs at deploy (ADR-038) |
  | Datasource pool opening 2 eager connections | ~664 ms | ~332 ms — `jdbc.min-size=1` |
  | Platform, native init, Hibernate/JAX-RS/CDI, `zen_jobs` read | ~2,416 ms | unchanged |

  A production connection to the Supabase pooler costs ~332ms and a round trip on an
  established one ~35ms, which is why counts, not local timings, were the audit's measurement:
  the local database is 0.1ms away and makes the whole difference invisible. **The change was
  then verified against the live, deployed revision** (2026-08-10/11, `docs/plans/implemented/
  PERFORMANCE-REMEDIATION.md` §8.1–8.8), not left as arithmetic: `startup_latencies` mean fell
  to **≈1.49s** (n=3), and `started in` (the Quarkus boot itself) to a median of **≈1.08s**
  (n=3, range 1.02–1.59s). The sample is thin — one deploy's worth of hourly ticks — so treat
  the direction as settled and the exact figure as due for a fuller re-read, not as final.
  Whether the remaining first-request latency is an acceptable trade is a product decision, not
  a property of the image.
- **One instance makes in-process state valid — but only for as long as the process
  lives.** Because at most one instance ever runs, in-process state (in-memory caches, a
  burst rate-limit counter) is correct by construction as far as *sharing* goes, and
  `--max-instances > 1` is the trigger to externalize it: N instances keep N independent
  copies (ADR-028). That is one of **two** constraints, and this bullet used to state only
  the first. The second is `--min-instances=0`: the container exists only while it is
  serving, and the live service's process is **measurably replaced about every hour**
  (ADR-027, twelve consecutive samples). So state whose window outlives a process cannot
  be held in memory *whatever* `--max-instances` says — an hour-scale login counter kept
  in memory resets itself roughly as fast as an attacker fills it, which looks like
  protection and is not.
  **The rule, therefore: how long the state must live decides where it goes.** Second- to
  minute-scale is in-process and correct; hour-scale and longer goes to Postgres. jZen's
  own rate limiter is split on exactly that line — `zen-ratelimit`'s burst tier is in
  memory, its durable tier is a Flyway-migrated table (**ADR-029**). Redis was rejected:
  Postgres is already provisioned, already migrated, and costs nothing incrementally.
- **Scale-to-zero makes in-process *scheduling* invalid — the mirror image of the rule
  above.** `--min-instances=0` means the container exists only while it is serving a
  request, so an in-process `@Scheduled` cron has no thread alive at the hour it names: it
  usually does not fire, and when it does, that is an accident of traffic, not a schedule.
  In-process state is sound here; in-process *time* is not. Anything that must happen on a
  clock is driven from outside — Cloud Scheduler calling an authenticated endpoint, which
  also wakes the instance — and the job itself stays a plain callable method so the trigger
  is a deployment choice rather than a code one (`UserRetentionJob.runCycle()` is the
  reference). **This is now implemented, not merely stated:** `zen-jobs` provides the
  external trigger (`POST /api/v1/jobs/trigger`, one Cloud Scheduler entry, one container
  start, N jobs) and the persisted job state it decides from — see "Scheduled work" above and
  [`DECISIONS.md`](./DECISIONS.md) ADR-008. A framework `@Scheduled` binding survives only as
  the `%dev` convenience that drives the same tick locally; it defaults to `off` and is pinned
  off in `%prod`, where it provably cannot fire.
- **Nothing sits between the client and Cloud Run.** jZen is served directly, and that is
  load-bearing rather than incidental: it is why each token can live in its own
  normally-named cookie that SmallRye JWT parses on its own (`mp.jwt.token.cookie`) with
  `quarkus.http.auth.proactive=true`. An edge that strips or renames cookies breaks the whole
  auth path, and the only way back is to pack the tokens into whatever single cookie survives,
  add a filter to unpack them, and turn proactive auth off so login and register are not 401'd
  before that filter runs. Do not introduce such an edge without accepting all three.
  **An edge also breaks the rate limiter, silently and completely.** `%prod` sets
  `zen.ratelimit.forwarded-hops=1` because Cloud Run's frontend is the only proxy that appends to
  `X-Forwarded-For`. An edge changes that count, and raising it is only safe if the origin's
  ingress is closed to everything but the edge; otherwise a caller who goes around it picks their
  own rate-limit identity with one header. `RateLimitAddressGuard` cannot see this — it checks two
  settings against each other, not against the network. The change that adds an edge re-decides
  both (ADR-053).
- **Native prod builds.** Prod ships a native image (`task build:server:native` →
  `Dockerfile.native-micro`). Container builds are pinned to `linux/amd64` so the image
  matches Cloud Run regardless of the developer's machine. The native image is also what
  makes the single-instance / scale-to-zero cost model work: fast cold start, small
  memory footprint (`--memory=256Mi`, `--cpu=1`).
- **No deployed environment fact is written into the repository.** Not a service URL, not a
  revision name, not an image tag — not in a task default, not in a doc. They are resolved when
  needed (`gcloud run services describe`, the pattern `build:web` and `run:demo:native` share) or
  passed explicitly (`ZEN_API_URL`, `WEB_API_URL`), and their absence is a **loud failure** naming
  what to set, never a silent fallback.
- **A WebSocket upgrade leaves CSRF and rate-limiting behind.** Both `CsrfRules` and
  `RateLimitFilter` are JAX-RS `@Provider`s, and neither runs again once an upgrade completes —
  the socket is a different protocol from then on. The upgrade request itself is an ordinary
  `/api/`-shaped request and is charged and CSRF-checked like one, but a cookie-authenticated
  socket still needs its own explicit `Origin` allowlist check at `@OnOpen` (see
  `DemoWebSocket`): `SameSite=Lax` permits a top-level, cookie-bearing cross-site request, and
  CORS itself has no jurisdiction over a WebSocket handshake at all. An application opening a
  socket inherits none of the HTTP-surface defences for free and must add this check itself.

  The reason is teardown. `destroy:cloudrun` deletes the GCP project, the Supabase project and the
  local images, and it cannot edit this repository — so any environment fact committed here
  outlives the environment it names. A stale doc line is merely wrong; a stale *task default* is
  worse, because the task keeps working and points every build at a host that no longer exists,
  which presents as a bug in the application. This is the repo-side half of "teardown leaves no
  orphans": the cloud resources go, and nothing here is left pointing at their ghosts.

  It follows that a question like "is the deployment healthy?" is answered by running
  `task verify:deploy`, not by reading a status recorded in a document — a recorded status is true
  for exactly one deploy.

## Frontend split

- **Product UI:** the `zen_ui_*` Flutter packages, for mobile / desktop / web. The web build is
  WebAssembly (ADR-016), served same-origin with the API (ADR-015).
- **Admin UI:** a `react-admin` framework scaffold (`@jzen/admin-core` in `admin/`:
  data provider, auth provider, login page) that each app assembles into its own panel
  under `apps/<app>/<app>_admin` (ADR-005), consuming the same OpenAPI-documented REST
  API via generated `openapi-typescript` types.
- Admin always speaks `X-Zen-Transport: json`; Protobuf binary is for native apps only.
- **A compile-time define that reaches a deployed artifact is asserted in that artifact, not
  trusted to the build tool.** Client config is compile-time by rule, which means a wrong value is
  baked in and cannot be corrected at runtime — and the build tool is not reliable here: Flutter's
  web build cache does **not** invalidate on a `--dart-define` change, so a build differing only in
  `ZEN_API_URL` is answered from cache and keeps the previous URL while reporting success. That
  shipped a bundle calling `http://localhost:18080` to Cloud Run. `build:web` therefore clears the
  build output first and then reads the staged bundle for the host it was told to use, failing if it
  is absent: printing the requested value is not evidence, reading the produced artifact is. Note
  the check must understand the file — `strings | grep` finds nothing in a dart2wasm bundle and
  would pass vacuously. See [`DECISIONS.md`](./DECISIONS.md) ADR-037.

## Client UI: the framework's controls first

An application's Flutter screens are **assembled from the framework's UI packages**, not from stock
Material. The framework owns the shape of every generic control — how it looks on each platform, how
it is announced, where focus shows, that it meets the accessibility bar below — and the application
supplies content and callbacks. That is the same contract `zen_ui_navigation` and `zen_ui_identity`
already keep for the shell and the sign-in screens, extended to the small controls beneath them.

The reason is the one the whole framework rests on: a control written per screen drifts. Prudent had
four copies of the dialog-versus-sheet split and nine hand-rolled dropdowns, no two with the same
focus treatment, and none with the invariant a paired date or amount range implies. Fixing the
accessibility of a control in the framework fixes every application; fixing it in an application
fixes one screen.

**Use the framework control whenever one exists; reach for the raw widget only when none does.**

The raw widget comes from `package:material_ui` / `package:cupertino_ui`; `package:flutter/material.dart` and `cupertino.dart` are deprecated since Flutter 3.50 and are not imported (ADR-082). This is checked, not remembered: `task verify:design-imports` (`scripts/verify-design-imports.py`) fails on an `import` or `export` of either library, in any spelling, across `lib/`, `test/` and `example/` of every package; it runs in `task test`, in CI and as a step of `zen:test:client`, and has no exemption list. The analyzer reports the same import only as an info, which fails nothing.

| You need | Use (`zen_ui_widgets`) | Not |
|---|---|---|
| A dialog or sheet for a form or detail | `showAdaptivePresentation`; the sheet keeps its content clear of the notch and the home indicator, so the content adds no safe-area padding of its own | `showDialog`, `showModalBottomSheet`; a `SafeArea` inside the builder |
| The detail of a list item (a goal, an occurrence) | `showZenDetail` inside a `ZenDetailHost`: beside the list when wide (a pane on Apple, a side sheet elsewhere), a push when narrow (ADR-061) | `Navigator.push(MaterialPageRoute(...))` |
| A pushed full-screen page | `ZenPageRoute` (and `ThemeData(pageTransitionsTheme: ZenPageTransitions.theme)` for the rest): the iOS slide on iOS, a fade on macOS | a bare `MaterialPageRoute`, whose macOS default is the iOS slide |
| Actions on a list item | `ZenListItemActions` with labeled `ZenListItemAction`s; the application owns callbacks and confirmation | per-platform row action gestures or buttons |
| An action button | `ZenButton` (`primary` / `secondary` / `text`) | `ElevatedButton`, `FilledButton`, `OutlinedButton`, `TextButton` |
| An icon-only button (back, close, log out), with an optional count badge | `ZenIconButton` (a required `label` is its name; `badge:` is read with it) | `IconButton`, `CupertinoButton` around an `Icon` |
| A page: a top bar (title, back, actions) over a body | `ZenPageScaffold` | `Scaffold` + `AppBar`, `CupertinoPageScaffold` + `CupertinoNavigationBar` |
| A transient message (a confirmation, a failure), with an optional action such as Undo | `showZenMessage` (`actionLabel` + `onAction`); `dismissZenMessage` when its subject is gone | `ScaffoldMessenger…showSnackBar` |
| One choice from a list | `ZenSelect<T>` | `DropdownButton`, `DropdownButtonFormField` |
| One of a few exclusive options | `ZenSegmentedControl<T>` | `SegmentedButton`, `CupertinoSlidingSegmentedControl` |
| A boolean setting | `ZenSwitchRow` | `SwitchListTile`, `Switch` |
| An independent choice, a consent, one item of a multiple selection (`null` is the mixed state) | `ZenCheckboxRow` | `CheckboxListTile`, `Checkbox`, `CupertinoCheckbox` |
| One choice from a longer list in the page (`null` is nothing chosen yet) | `ZenRadioGroup<T>` with `ZenRadioOption`s | `RadioListTile`, `Radio`, `CupertinoRadio` |
| A compact filter or tag that is on or off | `ZenFilterChip` | `FilterChip`, `ChoiceChip`, a hand-built capsule |
| A number within bounds | `ZenSlider` (`valueFormatter` owns units and rounding; `divisions` makes it stepped) | `Slider`, `CupertinoSlider` |
| A lower and an upper bound within bounds | `ZenRangeSlider` (`start <= end` enforced; each thumb named) | `RangeSlider`, two `ZenSlider`s |
| A search input with a clear button | `ZenSearchField` (the search stays the app's) | `SearchBar`, `CupertinoSearchTextField`, a `ZenTextField` with a hand-made clear button |
| A menu of actions opened from an icon button | `ZenActionMenu` with `ZenMenuAction`s | `PopupMenuButton`, `MenuAnchor`, `CupertinoMenuAnchor`, `showMenu` |
| A header that shows or hides content | `ZenExpandableSection` (caller-owned `expanded`; `maintainState` keeps the content) | `ExpansionTile`, `ExpansionPanelList` |
| A date | `ZenDateField` | `showDatePicker` |
| A from/to period | `ZenDateRangeField` | two `ZenDateField`s, `showDateRangePicker` |
| A text input (name, email, password, a multiline note, a length-limited field) | `ZenTextField` (`maxLines`/`minLines`, `maxLength` with a counter, `textCapitalization`) | `TextField`, `TextFormField`, `CupertinoTextField` |
| A loading spinner | `ZenProgressIndicator` | `CircularProgressIndicator`, `CupertinoActivityIndicator` |
| A progress bar (a goal reached, a budget spent) | `ZenProgressBar` (a required `label` is its name; the value is read as a percentage) | `LinearProgressIndicator` |
| A decimal number | `ZenAmountField` (+ `normalizeAmount`) | `TextField` with a numeric keyboard |
| A min/max pair | `ZenAmountRangeField` | two `ZenAmountField`s |
| A focus indicator on a custom control | `FocusRing` | a bespoke `border` on `hasFocus` |
| Sign-in, register, profile | `zen_ui_identity` screens | hand-built forms |
| The navigation shell | `ZenNavigation` (a sidebar on macOS, a Material `NavigationRail` on Linux and Windows, ADR-057); a page pushed from a destination stays beside the shell, and `Navigator.of(context, rootNavigator: true)` covers it (ADR-063) | `NavigationBar` / `NavigationRail` per screen |

Rules that follow:

- **A range is one widget.** A pair of coupled inputs whose order matters is `ZenDateRangeField` /
  `ZenAmountRangeField`, never two independent fields with the invariant checked (or not) at the call
  site.
- **The framework decides the idiom.** An application never branches on the platform to pick
  Cupertino or Material for these controls; the choice is a compile-time constant inside the package
  (`zenIsApplePlatform`), so the unused idiom is tree-shaken. Do not re-implement that branch.
- **What the number means is the application's.** `ZenAmountField` is the field and validation
  shape; `normalizeAmount` returns canonical text. Minor units, currency and rounding stay in the
  app, which reads that text.
- **A missing control is a framework gap, not a licence to hand-roll.** If a screen needs a generic
  control `zen_ui_widgets` lacks — a chip, a stepper, a search field — add it there, built to the
  accessibility bar with its suite (below), and use it from the app. A control that is specific to one
  screen's domain (a chart, a transaction row) is the application's own and stays there, but it still
  meets the accessibility bar and uses `FocusRing` for its focus.
- **Wording comes from the package.** The controls' own strings (validation errors, "Select a date")
  are `ZenWidgetsLocalizations`; register `zenWidgetsLocaleDelegate` beside the other packages'
  delegates. The application supplies only its own labels.
- **A page is one widget, and so is a message (ADR-059).** `ZenPageScaffold` is the page — a
  `CupertinoNavigationBar` over a `CupertinoPageScaffold` on Apple, a `Scaffold` with an `AppBar`
  elsewhere — and it takes the bar's title, back and actions as parameters, so a screen cannot mix
  idioms. Its back button and its actions are `ZenIconButton`s. A transient message is
  `showZenMessage`: a snack bar on Material and a toast on Apple, which has no snack bar, and it
  needs no `Scaffold` to show on. Nothing in the framework's UI packages is a recorded Material gap
  on Apple any more (ADR-056's list: the navigation shell, ADR-057; the icon button, ADR-058; this).
- **Genuinely different things are not "replacements".** `PopupMenuButton`, `ListTile`, `Card`,
  `Text`, layout and theming widgets have no framework counterpart and are used directly.
  A `ListTile` with an `onTap` works in a `ZenPageScaffold` on every platform, with its ink (ADR-060).
- **Left to the application, on purpose (ADR-060).** Pull-to-refresh (`RefreshIndicator` /
  `CupertinoSliverRefreshControl`) is a property of the scroll view, not a control: the Apple form
  is a sliver inside the list, so a wrapper cannot add it to a list it did not build. A text
  field's `initialValue` and `onSaved` are not offered: `controller:` is the one way to seed and
  read a `ZenTextField`.

A new control's home is decided by concern, as `zen_ui_navigation` and `zen_ui_identity` already
divide it: navigation-specific pieces in `zen_ui_navigation`, identity-specific in `zen_ui_identity`,
everything generic in `zen_ui_widgets`. The reference app `zen_demo` follows this table, so it is
the worked example. See ADR-055.

## Group related UI files

In `client/zen_ui_widgets/lib/src`, put a family of two or more related files in a
named directory (for example `amount/`, `date/` or `message/`). A standalone file stays
at the root. Group by the control family, including a field and its range variant or
progress bar and indicator; shared helpers used by different families stay at the root.
Keep the package's public exports stable when files move. This complements the one-widget
per-file rule; grouping files never combines widget classes.

## One widget per file

Every Flutter widget class lives in **its own file, named for the class in snake_case** —
`ZenAmountField` in `zen_amount_field.dart`, `DemoSplash` in `demo_splash.dart` — the way Java holds a
class to a file. A widget is a class that extends a widget base: `StatelessWidget`, `StatefulWidget`,
`ConsumerWidget`, `ConsumerStatefulWidget`, `HookWidget`, and the rest of that family.

- **A helper widget is a public class in its own file**, not a file-private `_Foo` left in another
  widget's file. A widget tucked into its screen's file cannot be found by name, cannot be tested or
  reused on its own, and grows unreviewed there; the privacy that made it cheap to add is the thing
  that hides it.
- **Exception, by construction: a `StatefulWidget` and its own private `State` stay together.**
  Flutter needs `State` private to, and beside, its widget, so the pair is one unit and counts as one
  widget. A `State`, `ConsumerState` or other `State<...>` subclass is never counted. Two stateful
  widgets in one file are still two widgets, each with its `State`.
- **Non-widget classes are outside the rule as stated** — notifiers, painters, formatters, param
  objects. Extending it to them is a separate decision, not an implication of this one.
- **It is checked, not remembered.** `task verify:widget-files` (`scripts/verify-widget-files.py`)
  scans `lib/` of every Dart package, skipping `generated/`, and fails when a file defines more than
  one widget or when a scan could not be made — a missing path, a package-less root, an unreadable
  file — because "we did not look" must never share an exit code with "clean" (see "Failures
  surface"). It runs in `task test`, in CI, and as the first step of `zen:test:client`, so an
  application that includes `Taskfile.app.yml` inherits it with no copy of its own.
- **An exemption is argued, never taken for convenience.** The only mechanism is one file of
  `<path>  <reason>` lines (`WIDGET_FILES_SUPPRESSIONS`; jZen's is
  `scripts/widget-files-suppressions.txt`, and it is empty). The reason must say what the excluded
  file *carries* that splitting would lose; an entry whose file no longer holds two widgets fails the
  gate. "It is awkward to split" carries nothing, so the answer is to split it.

What the check recognises: a base class whose name ends in `Widget`, plus `FormField` and the
`Inherited*` family, followed through every scanned package. A widget extending a base declared
*outside* the scanned packages whose name does not end in `Widget` is not seen; give such a base a
`...Widget` name, or scan the package that declares it.

## Test support shared between packages

A package's test helpers for the packages that depend on it live in its own `lib/testing.dart`
(`package:zen_store/testing.dart`, `ZenOfflineTransport`), never in an application's
`test/support` and never copied per package. No library source depends on test support: no `lib/`
imports a `testing.dart` or any file one exports, so nothing in a release build refers to it, and
`task verify:boundaries` checks that (ADR-096, worded as ADR-097 corrects it).

## Accessibility — WCAG 2.2 AA, on desktop and web

Every interactive surface jZen ships — the `zen_ui_*` packages on desktop and web, and the admin
scaffold with the panels built on it — meets **WCAG 2.2 level AA**. The bar is a gate, not a
review item: each rule below has a test that fails when it is broken (ADR-054).

- **One control, one announcement.** A control's label, role and state belong to the node a
  screen reader lands on and activates, once. Stock Material/Cupertino controls (`NavigationRail`,
  `BottomNavigationBar`, `ListTile`, buttons, text fields) already announce themselves, so do
  **not** wrap them in `Semantics(label:, button:, selected:)` — that is what made every navigation
  destination read two or three times, with a nested "button" that could not be activated. Add
  only what the control cannot know (a badge count as a `value`; a `selected` state on a
  `TextButton`, merged into its node with `MergeSemantics`). A form field's label goes on the
  focusable field, not on a sibling node beside it. Checked by walking the *merged* semantics tree
  (`zen_ui_navigation/test/widgets/semantics_test.dart`), never by finding a `Semantics` widget.
- **Everything reachable and operable by keyboard, in reading order** (2.1.1, 2.4.3). Tab and
  Shift+Tab reach every control; Enter and Space activate; arrow keys move between navigation
  destinations on web as on desktop (a web build maps arrows to scrolling unless told otherwise).
  A mouse-only affordance needs a keyboard twin — react-admin's `Datagrid rowClick` is an
  `onClick` on a `<tr>` with no tab stop, so a list pairs it with `ShowButton` / `EditButton`.
- **Focus is always visible, at 3:1** (2.4.7, 1.4.11). Material 3's focus overlay is ~10% opacity,
  about 1.2:1 on a light surface, so framework navigation draws `FocusRing` (a 2 px ring in
  `colorScheme.primary`). It follows the CSS `:focus-visible` rule: shown after a key press and
  whenever assistive technology is attached (which moves focus through the semantics tree without
  key events), hidden after any pointer press — mouse, touch or pen. Flutter's own highlight mode
  cannot be used for this: it counts a mouse as keyboard-style input and hides only for touch.
- **Focus follows navigation.** In the admin, a route change moves focus to `#main-content`
  (the scaffold's `Layout`); otherwise the control that navigated unmounts and focus falls to
  `<body>`.
- **Landmarks.** Framework navigation is a `navigation` landmark and the page it selects is `main`
  (`<nav>` / `<main>` on web).
- **Text contrast 4.5:1, non-text 3:1** (1.4.3, 1.4.11), in **every theme that ships** — light and
  dark. A framework widget never makes text legibility depend on a colour it cannot check: status
  colours are the application's, so `IdentityStatusChip` draws its label in `onSurface` and uses
  the status colour for the border and tint only; the label, not the colour, carries the meaning
  (1.4.1). Framework fallbacks (`IdentityThemeExtension.fallback()`) and the admin scaffold's
  `lightTheme` / `darkTheme` are themselves audited to AA. Flutter checks rendered text with
  `meetsGuideline(textContrastGuideline)`; the admin audits its palettes, because jsdom has no
  layout and axe cannot measure contrast there.
  A control drawn by a design package's own painter (the unchecked Cupertino checkbox and radio)
  cannot be audited from the widget tree, so `zen_ui_widgets` outlines it in the theme's `outline`
  colour and measures the painted pixels (`strongestContrast`, `zen_apple_outline_contrast_test`).
  The radio's ring borrows `cupertino_ui`'s private disc size, so a `cupertino_ui` upgrade re-runs
  that test.
- **Text reflows at 200%** (1.4.4, 1.4.10). A row sized for 100% text scrolls rather than
  clipping a destination off-screen.
- **Automated in `task test`.** Flutter: semantics, keyboard, focus-ring and contrast suites in
  `zen_ui_navigation`, `zen_ui_identity` and `zen_ui_widgets`, green on the VM and under
  `--platform chrome`. A control added to `zen_ui_widgets` ships with its suite (both idioms are
  built directly, since one run reaches only the host's branch) and uses `FocusRing` (ADR-055).
  Admin: `task test:admin` runs axe-core (tags `wcag2a` … `wcag22aa`; best-practice rules are
  deliberately excluded) over the login page and every resource view, a keyboard-only walkthrough,
  and the palette audit. A new view or widget is added to these suites in the same change.
- **A control the API cannot honour is not rendered.** react-admin's defaults offer bulk and
  single delete; where the backend has no `DELETE`, the panel removes them (`bulkActionButtons=
  {false}`, a Save-only toolbar). This is also why the list has no row checkboxes: react-admin
  5.15 puts their "Select this row" label on a role-less wrapper and leaves each input unnamed
  (4.1.2), so an app that *does* enable bulk actions must fix that before the axe gate passes.

Out of scope here: native mobile touch-target sizing, handled separately; and per-view
`document.title` in the admin (2.4.2 is met by the app-level title today).

## Authorization (RBAC)

The mechanism is the platform's (Jakarta Security), not a bespoke one — see
[`DECISIONS.md`](./DECISIONS.md) ADR-017. Roles are the `UserRole` enum, stored in the `users.role`
column and **never in the JWT**, loaded per request by `RoleAugmentor` so a role change takes effect
on the next request. Enforce with standard `@RolesAllowed(UserRole.Names.…)` / `@PermitAll` /
`@Authenticated`; Quarkus proactive auth applies them. Two rules keep it honest:

- **"Any logged-in user" is `@Authenticated`, never `@RolesAllowed(UserRole.Names.USER)`.** Roles are
  single and `@RolesAllowed` has no hierarchy, so an `ADMIN` is not also a `USER` — gating on `USER`
  would 403 an admin.
- **RLS is not the app's authorization.** The `V2` owner policy guards direct Supabase-side access;
  the Quarkus app connects as `postgres` and bypasses it, so `@RolesAllowed` is the only authz layer
  for backend queries. Multi-role, fine-grained permissions, and tenant scoping are application
  policy until a second app needs them (ADR-017, ADR-010). What RLS *is* for is the Supabase Data
  API, and there it is load-bearing on **every** table rather than on `users` alone — see "Database
  migrations" above and ADR-036.
