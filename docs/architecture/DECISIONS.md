# jZen Architecture Decisions

A running log of architectural decisions and, crucially, where they **change earlier docs** and
why. Plans are intentions; the product evolves, and every drift from a prior decision is recorded
here with its justification so the reasoning is never lost. Newest first.

Each entry: **what changed**, the **docs it supersedes**, and the **justification**.

> **This log is a sealed archive (ADR-011).** An accepted entry is never retroactively edited: it
> is the record of what was decided, on the evidence available then. Later thinking arrives as a
> *new* entry that supersedes it, which is why the supersession chains below are readable at all.
> One consequence is deliberate and worth stating: entries written during the project's first phase
> name the systems jZen was originally derived from, because in several cases those systems *were*
> the evidence. Step 8's verification search excludes this file for exactly that reason.

---

## ADR-105 — A refused request is replayed only in the session it was sent in

**Date:** 2027-01-02. **Status:** proposed. **Refines:** ADR-030.

### Decision

- **`ZenClient.recoverSession` takes a `ZenSessionRecovery`**, through a late-bound
  `ZenSessionRecovery Function()?`. The interface has two members: `currentSession`, a value
  standing for the signed-in session, and `renewSession()`, true only when that session is usable
  again. Whatever signs people in implements it, because nothing else sees every change of session.
  `SupabaseIdentityRepository` is the framework's implementation.
- **The client compares `currentSession` three times**: when the request leaves, when its 401
  arrives (so an ended session does not spend the next person's renewal) and after the renewal.
  Nothing is awaited between the last comparison and the replay.
- **Null means never replayed.** It is null while nobody is known to be signed in, and while a
  sign-in or sign-out is unfinished, because the cookies change before the caller learns the
  outcome. A sign-in or sign-out request is therefore never replayed itself.
- **The value is a session object, not a user id.** It is kept through renewals and replaced when
  the session ends or somebody else signs in. A user id repeats when the same person signs in again
  after somebody else, and a request left from the earlier session is not theirs to repeat.
- **A renewal that succeeds for another person is a failure**, and the repository then treats
  nobody as known.
- **Concurrent 401s join one renewal only within one session.**
- **The native cookie jar picks a request's cookies and CSRF token when the request is made**, not
  after its connection has opened.
- **This breaks the API.** `Future<bool> Function()?` is gone.

### What was rejected, and why

- **Keeping `Future<bool>`, with each application comparing the person itself.** Easy to forget,
  and the reference wiring that applications copy did not do it.
- **One `ZenClient` per signed-in person.** Also left to each application, and it leaves the
  identity repository's own requests, `setLanguage` and `setPassword`, on the shared client and
  still replayable as somebody else.

### What this supersedes, and why

- **"on a 401 it runs once, and on success the request is replayed once. Safe because a 401 is
  decided before the resource runs, so the original had no effect to repeat."** (ADR-030,
  Decision, "The client renews and replays") → **refined.** *Why:* having had no effect makes a
  request safe to repeat only for the same person. The cookies belong to the device, so after
  somebody else signed in, the renewed session was theirs and the first person's write was made in
  their name (#382).

### Consequence

- Every client on one session client takes its recovery from the same implementation (STANDARDS
  "A refused request is sent again only for its sender").
- Some requests that were replayed before now return their 401: one sent before the identity was
  known, or one refused while a sign-in or sign-out was unfinished.
- On the web another tab can change the cookies unnoticed. Once a renewal shows it, nothing is
  replayed until the application asks who is signed in.
- **Not covered:** on native, a renewal answered late can still overwrite the next person's cookies.
  This predates the change and is #397.
- **Verification**, as reported with the change: unit tests over a mocked HTTP client, the codec
  matrix, and a reviewer's loopback HTTP probes. `task test:e2e` was not run, and nothing ran
  against a real backend, a browser with several tabs, or a device.

---

## ADR-104 — A person's edit is written against the version they were shown

**Date:** 2026-12-31. **Status:** accepted. **Refines:** ADR-065.

### Decision

- **`ZenCollection.snapshot(id)` keeps the record as it was read**, values and versions.
  `ZenCollection.edit(opened, value)` writes what a person changed from it: each field where
  `value` differs from the snapshot.
- **Each such field is versioned as having seen what the snapshot had seen, not what the record
  holds when the write runs.** A field that another device wrote after the snapshot, to another
  value, is then a `ZenConflict` on every device, settled like any other. An equal value, or a
  field the field's merge policy chooses for, merges as it would between devices.
- **This device's own writes made since the snapshot count as seen, up to the first one made after
  another device's write to the record had arrived.** Such a write had seen that one, so a
  version that has not seen it cannot cover it: it stands beside the edit, as a conflict between
  two sides of one device where the values differ. It asks more than needed and loses nothing.
- **Fields the person left alone are not written**, so what arrived for them stays.
- **`ZenCollection.deleteShown(opened)` deletes on the same terms.** A change that arrived since
  the snapshot was not seen by the delete, so the record is left in delete conflict.
- A record deleted since the snapshot fails with `ZenNotFoundError`, and one already in conflict
  with `ZenConflictError`, as `update` does.
- **No format change.** It is an ordinary concurrent version.

### What this supersedes, and why

- **"a write by this device has seen all it holds"** (ADR-065, `zen_store` as built: `put`,
  `update` and `delete` write over everything stored at write time) → **refined for a person's
  edit or delete.**
  *Why:* a form open while a sync arrives shows the old value, so the write replaced a value nobody
  had been shown, with no conflict. The result also depended on whether the sync landed just before
  or just after the save button.
- **Rejected: refusing the write and showing both values in the form.** Each application would
  repeat the comparison and word its own screen, and the person's value would exist only in the
  form, so closing it would lose it. A `ZenConflict` is already stored, synced and has screens.

### Consequence

- `put`, `update` and `delete` are unchanged: they are for what the program works out from what is
  stored. An application that saves or deletes from a form with them can still drop another
  device's edit unasked.
- A save or a delete can succeed and leave the record in conflict, which then refuses writes until
  resolved.

---

## ADR-103 — A merge policy chooses when a record is read, never when it is merged

**Date:** 2026-12-30. **Status:** accepted. **Refines:** ADR-065, ADR-089.

### Decision

- A merge keeps every version of a field not replaced by another, whatever the field's `ZenMergePolicy`. The policy picks the value the record shows each time it is read, and such a field is not a conflict.
- A later write that replaces one of the versions takes it out of the choice. Writing the value the policy already shows is not an edit of that field, so the versions stay.
- Two different values under one version vector, which the earlier behaviour could leave on two devices, are settled by the policy, so records whose values had already diverged converge.
- In a delete conflict, a field the policy chooses for contributes one edit, its choice among those the delete had not seen.
- The log format does not change: a field could already hold several versions.

### What this supersedes, and why

- **Folding at merge time** (`zen_store` as built: concurrent values merged into one version under their joined vector, holding the policy's choice) → **reversed.** *Why:* the fold discards the values it chose between. If one of them is later replaced, a device that had folded keeps the replaced value and a device that had not does not, both under the same vector, so they stay different and keep sending the record to each other. The store promises that devices which read the same writes hold the same result.
- **"Between them the sides hold … every edit a delete had not seen"** (ADR-089) → **narrowed** for a field with a merge policy: only the policy's choice among those edits counts, so another of them may get no side. A side shows that field as the record reads it. *Why:* the others show no value of their own, so a side for each would offer the same record twice. The rest of ADR-089 stands.

### Not chosen

Keeping the fold and letting the policy settle two values under one vector. It is far smaller and devices converge, but they can converge on a value a person had already replaced, depending on who synced first, with no conflict shown.

### Consequence

- A shown value can go back after a sync brings a write that replaced one of the values behind it: `true` to `false` under `or`.
- With ADR-102, a field left empty by writing a deleted record again is one of the values a policy chooses among. `or` takes a `true` set without seeing the delete; `earliest` and `latest` cannot read an empty side, so there it is a conflict. In a delete conflict, what is part of a write is left out before the policy chooses, so it cannot stand in for an edit that was made.
- Policies are declared right after the store is opened. Until then a field with several values reads as a conflict, on every launch rather than once.
- Two devices that wrote the same value can still be held as one version (the store's rule for equal values), and that version stays until a write has seen it, even if each of the two writes was replaced on its own. So two devices that received the same writes in a different order can show different values until they exchange records; then they converge.
- An application on an earlier version still folds what it merges. Updated devices accept what it folded, so until it is updated a replaced value can still win.
- It takes a record it receives for the first time as it arrives, so a field with two values shows there as a conflict and refuses writes until the application restarts or receives the record again (the recovery is read from the code, not tested). A format bump would replace this with refusing every newer record, which is worse.
- Verified: `zen_store`'s suite, including `zen_store_merge_convergence_test.dart`, which fails on the earlier code. Random merge histories run outside the repository diverged 105 times in 300,000 on the earlier logic and never on this one, with or without one device still on the earlier logic.

---

## ADR-102 — A record written again after a delete holds its empty fields under the delete's version

**Date:** 2026-12-30. **Status:** accepted. **Refines:** ADR-065, ADR-089.

### Decision

- **A write that brings a deleted record back versions the fields it leaves empty.** This is a
  `put` or `ZenBatch.put` over a delete, or a `resolve` that keeps the record in a delete conflict.
  It applies to each field the message declares that the write leaves absent, does not name in
  `stated:`, and holds no version of.
- **That version is the delete's, not the write's**: the delete's version vector, author and time,
  with no value. It replaces what the delete had seen and nothing else. A value set without having
  seen the delete is a conflict with it, unless the field's merge policy settles the two.
- **It gets no side of its own for being an edit a delete had not seen.** Where two deletes were
  made apart, one delete has not seen the other's empty fields. A conflict's sides leave out an
  empty version that the writes saying the record exists had seen between them. Where its field is
  itself in dispute, it is a side like any other version, under the deleter's name.
- **No format change.** It is an ordinary empty version, as clearing a field leaves.

### What this supersedes, and why

- **"an edit that *replaces* another — its author had seen it — from one made *alongside* it"**
  (ADR-065) → **refined: the replacement outlasts a delete and a second write.** *Why:* a delete
  drops the record's field versions. A field the new write left unset then had no version, so a
  value the delete had seen, still held by another device, merged back in without asking.
- **"every delete, and every edit a delete had not seen (clearing a field is such an edit)"**
  (ADR-089) → **changed for one case: the empty version above, when its field is not in dispute.**
  *Why:* it records what a delete removed, not something a person did apart from that delete.
  Counting it would give a device that only deleted a value side as well.
- **Rejected: versioning the empty fields with the new write's vector.** Two devices writing the
  record again after one delete would each claim to have emptied the field, so a value one of them
  set would conflict with the other's silence, unlike a record two devices create. It would also
  make a person choose between an empty field and a value the other device wrote knowing of the
  delete, on the strength of a field its author never touched. With the delete's version, every
  such write produces the same one.

### Consequence

- A field the message does not declare, set by a newer version of the application, is not
  covered: its old value can still merge back.
- A record written again before this change holds no such versions and is not repaired, and, read
  from the code, a device on an earlier build still writes none.
- `test/zen_store_recreate_test.dart` in `zen_store` covers `put`, `ZenBatch.put` and a `resolve`
  that keeps the record, through `ZenFolderCloud` and `receive`. **Not verified:** anything through
  CloudKit or a shared folder on devices.

---

## ADR-101 — The application names, styles and translates the `/auth/confirm` page

**Date:** 2026-12-08. **Status:** accepted. **Refines:** ADR-066, ADR-044.

### Decision

- `zen.identity.confirm-page.application-name`, `.logo` and `.accent-color` brand the page. The logo is a path on this server, the colour is `#rrggbb`, and a wrong value stops startup. The link text is black or white, whichever contrasts more with the colour.
- The wording is a typed Qute `@MessageBundle`, `zenAuthConfirm`, shipped in `en` and `uk`. An application adds a language with `messages/zenAuthConfirm_<tag>.properties` and `zen.i18n.supported`.
- The language follows `Accept-Language` over the supported languages that have wording, English otherwise. `lang` always names the language the text is in.
- With no configuration the page has the same English text, now styled for a phone and for light and dark.
- It still has no script and nothing from another origin, keeps `no-store` and `no-referrer`, and `GET` does not send the token to GoTrue.
- `zen-identity` now depends on `quarkus-qute`.

### What this supersedes, and why

- **"then renders an explicit Continue link"** (ADR-066) → **refined.** *Why:* the page was unnamed, unstyled and English only, so a person arriving from an application's own mail could not tell whose page it was (issue #356).

### Consequence

The mechanism is the framework's, the name and any further language are the application's, with no Java to write.

---

## ADR-100 — A repeatable migration does not name a table that a timestamped migration creates

**Date:** 2026-12-08. **Status:** accepted. **Refines:** ADR-036 (where a table's policy lives).

### Decision

- The `zen_runtime` policy for `zen_recovery_grants` moves to `V20261208091932__identity_recovery_grants_policy.sql`, which also creates the role if no repeatable has run yet.
- `R__identity_recovery_grants_row_level_security.sql` stays and does nothing.
- For a table a timestamped migration creates, the row-level security and the policy go in versioned migrations.

### What this supersedes, and why

- **"Use them for grants, privileges and policies"** (STANDARDS "Database migrations", repeatables) → **narrowed.** *Why:* Flyway runs repeatables even when a `target` stops the versioned migrations. The recovery-grant repeatable then failed on a table that did not exist yet, so an application could not migrate to the version before its own migration (issue #362).
- **Returning early when the table is missing** → **rejected.** *Why:* Flyway records the repeatable as applied and does not run it again, so a database migrated in two steps would keep row-level security with no policy, and every recovery would be refused without an error.
- **The same guard with `${flyway:timestamp}` in a comment** → **rejected.** *Why:* the script then runs on every migrate, so the migrate job never reports an up-to-date schema and the history grows a row each time.
- **Deleting the repeatable** → **rejected.** *Why:* databases have recorded it, and the migrate job refuses an image that lacks an applied migration (ADR-038).

### Consequence

The repeatables for `zen_jobs` and `zen_rate_limit_counters` keep their shape: their tables come from versions 100 and 200, below any version an application migration has. `FlywayTargetTest` migrates an empty database to `20260804113000` and then to latest.

---

## ADR-099 — In Quarkus dev mode, a listed web origin may confirm an email link

**Date:** 2026-12-07. **Status:** accepted. **Refines:** ADR-066.

### Decision

- `POST /api/v1/auth/confirm` also accepts a browser request whose `Origin` is listed in `zen.csrf.dev-confirm-origins`, **only when Quarkus runs in dev mode** (`quarkus:dev`), and not when the browser reports the request as cross-site.
- The gate is the launch mode, not the profile. A packaged jar or a native image is never in dev mode, so setting the property in a deployment does nothing; the refusal is logged and names the property.
- `zen_demo` lists its `flutter run` web client in `%dev`. The local stack mails jZen's own templates (`supabase/config.toml`).

### What this supersedes, and why

- **"browser requests must be same-origin"** (ADR-066, Decision, third bullet) → **narrowed to everything but dev mode.** *Why:* `task run:demo` serves the web client and the API on different ports, so a mailed link opened the app and was then refused, and password recovery could not be finished locally.
- **A property honoured in every mode, left unset in production** → **rejected.** *Why:* the filter is the framework's, so any application could set it in production and open the rule.
- **Flutter's dev-server proxy** → **rejected.** *Why:* it rewrites `Host` to the backend's while the browser's `Origin` stays the dev server's, so the request is still cross-origin to the filter.

### Consequence

A backend started from its packaged jar with the dev profile (`scripts/demo.sh`) still refuses the web client's confirmation. Native clients send no `Origin` and were never affected.

---

## ADR-098 — The server records which sessions a recovery link opened, because the provider does not say

**Date:** 2026-12-07. **Status:** accepted. **Corrects:** ADR-050 (how the two callers are told apart).

### Decision

- `POST /api/v1/auth/confirm`, after GoTrue accepts a hash with `type=recovery`, writes a row in `zen_recovery_grants`: the access token's `session_id` and an expiry 15 minutes ahead.
- `POST /api/v1/auth/password` skips `current_password` only for a session holding such a row. It deletes the row before it asks GoTrue to change the password, and puts it back if GoTrue does not accept the new one, so one link makes one change and no database write stands between the change and ADR-050's global revocation.
- The `amr` check and its parser are removed. `amr` no longer decides anything.
- The table has row-level security and a policy for `zen_runtime` only: a row waives a password check, so the Data API must not be able to write one.

### What this supersedes, and why

- **"a recovery session (`amr` carrying `{"method": "recovery"}`) skips the check"** (ADR-050, Decision, item 2) → **replaced.** *Why:* GoTrue's `/verify` does not issue that value. Measured against a local stack, a recovery and a signup-confirmation session both carry `amr` `otp`, so every recovery was refused with `current_password_required`.
- **Accepting `otp` instead** → **rejected.** *Why:* it would let any session from an emailed hash, a signup confirmation included, change the password without the old one for as long as it is renewed.
- **A server-signed cookie as the marker** → **rejected.** *Why:* it needs a signing secret every deployment must provision, and it cannot be spent by one use. In-process memory was rejected too: with `--min-instances=0` the process can be replaced between the link and the new password.

### Consequence

- `type` is still the caller's word. GoTrue refuses a signup hash presented as `recovery` (`otp_expired`), but it keeps magic-link and recovery tokens in one place and **accepts a magic-link hash as `recovery`** (both observed locally). jZen sends no magic links, but the provider will send one on request to anyone holding the project's anon key. It goes to the account's own address, which is the same proof recovery itself rests on, so it grants nothing a recovery mail would not. An application that starts offering magic-link sign-in must revisit this.
- A recovery link in the legacy fragment form (`{{ .ConfirmationURL }}`, ADR-066) records nothing, so it signs in and cannot reset the password. The server cannot learn its type from anything but the client.
- A person who waits more than 15 minutes on the new-password screen needs a new link.
- `task test:e2e` now starts the local mailbox and drives recovery from the mailed link in both transports.

---

## ADR-097 — The `testing.dart` gate guarantees that no library source depends on test support, and nothing more

**Date:** 2026-12-06. **Status:** accepted. **Corrects:** ADR-096 (wording, and the reach of check D).

### Decision

- ADR-096 said `task verify:boundaries` makes "a release build carries none of it" a gate. **What the gate guarantees is that no `lib/` depends on test support**, so nothing in a release build refers to it. That Dart's compilers drop a class nothing uses is a separate fact; no gate checks it and the rule does not rely on it.
- Check D reads "depends on test support" as: importing or exporting a package's `testing.dart`, **or any file a `lib/testing.dart` exports**, each spelled as a `package:` URI or a relative path, in any URI of a directive's line. The set of files is derived from the `testing.dart` files, not named in the script. A package's own `lib/testing.dart` is the one file that may export its helpers. A directive split over several lines is not recognised.
- A failure of check D closes with its own message about test support, not the one about the identity provider.

### What this supersedes, and why

- **"No `lib/` imports a `testing.dart`"** (ADR-096, Decision, third bullet) → **widened.** *Why:* `export 'src/zen_offline_transport.dart';` added to `zen_store`'s main library put the helper in its public API and passed the gate, because the line names no `testing.dart`.
- **"so 'a release build carries none of it' is a gate, not a promise"** (ADR-096, Decision, third bullet) → **reworded as above.** *Why:* the gate checks dependence, not what a compiler emits.

### Consequence

`scripts/tests/test_verify_boundaries.py` plants each leak, among them that export, and asserts the gate catches it; the same export added to the real `client/zen_store/lib/zen_store.dart` failed `verify:boundaries` naming the file and line.

---

## ADR-096 — Test helpers for dependents live in `package:zen_store/testing.dart`, and no `lib/` may import one

**Date:** 2026-12-06. **Status:** accepted. **Refines:** ADR-065 (the Local application's store and its transports).

### Decision

- `ZenOfflineTransport` (a transport that opens the real one only inside an explicit `syncNow` or `eraseEverywhere` and stops it again, so a device is offline between syncs) is a public class of `zen_store`, exported by a library of its own, `package:zen_store/testing.dart`. It is not exported by `zen_store.dart`.
- The rule is general: **a package's test helpers for the packages that depend on it live in its `lib/testing.dart`.** They do not live in an application's `test/support`, and they are not copied into each package's `test/support`.
- **No file under `client/*/lib` or `apps/*/*/lib` imports or exports `package:<package>/testing.dart`.** `task verify:boundaries` checks it (check D, with fixture tests that plant each violation), so "a release build carries none of it" is a gate, not a promise.

### What this supersedes, and why

- **`OfflineTransport` in `apps/zen_demo_local/zen_demo_local_client/test/support/`** (#333) → **moved.** *Why:* the six test files that still called a device "offline" on `pollEvery: null` (#339) are in framework packages, and a framework package must never depend on an app.
- **A `test/support` copy per package** (considered, not adopted). *Why:* the class has real semantics (stretches that never overlap, a transport that cannot start reported as an error, erase through the real transport), and four copies of it are four sources of truth that drift. The three packages that needed it already depend on `zen_store`.
- **A new workspace package for test support** (considered, not adopted). *Why:* one class does not earn a package in the workspace, the task graph and the version lockstep; `package:http/testing.dart` is the same shape in the Dart ecosystem.

### Consequence

`zen_store`, `zen_ui_store`, `zen_store_shared_folder` and `zen_demo_local` tests use the one class, and each helper built on it has a proof that an edit made between syncs reaches no other device until its own sync. The class is public API of `zen_store`, listed in its changelog; it needs only `zen_core`, so `zen_store` stays pure Dart. `lib/testing.dart` carries no `package:test` dependency.

---

## ADR-095 — A CloudKit Keychain key that cannot be read is `ZenSyncIssue.keychainUnreadable`, not `other`, and not `keychainUnavailable`

**Date:** 2026-12-05. **Status:** accepted. **Refines:** ADR-083 (hashed record names), ADR-094 (a code for every `ZenSync.start` failure).

### Decision

- When `zen_store_cloudkit` cannot load the record-name key from the Keychain, sync stays stopped (no record can be named, and a plain name is never the fallback) and the status says `ZenSyncIssue.keychainUnreadable`. `ZenRecordNamesError.syncIssue` (Swift, `ZenRecordNames` target) names it, and the bridge reports it; the failing OSStatus stays in `ZenSyncStatus.message` for a support request.
- `keychainUnreadable` is a **new value, not `keychainUnavailable`.** `keychainUnavailable` says iCloud Keychain is off or was reset, and `zen_ui_store` tells the person to turn it on in Settings. The statuses `loadKey` can fail with are not that: `errSecInteractionNotAllowed` (the device has not been unlocked since it started), `errSecNotAvailable`. The cure for those is unlocking the device and opening the app again. `zen_ui_store` words it so, in `en` and `uk` (`syncKeychainUnreadable`).
- **`errSecMissingEntitlement` stays `other`.** It is a defect of the build, which the person cannot mend and no wording could help; the status is in the message.
- Any error the bridge does not foresee also stays `other`. The other `issue: "other"` sites in the bridge (`accountStatus()` throwing, a per-record send failure that is not a full quota, a delivery the store did not take) stay too: none has a cause the person can act on.
- The Dart side looks a status's issue up by the enum's name and falls back to `other`, so a misspelt name would not fail anywhere. A Dart test reads the Swift sources and fails if an issue string the bridge or `ZenRecordNamesError` can send is not a `ZenSyncIssue`, or if the bridge stops using `syncIssue`.

### What this supersedes, and why

- **"a CloudKit key that cannot be loaded from the Keychain is status `other` with no code, outside this decision"** (ADR-094, Consequence) → **changed.** *Why:* the person saw an English platform message under `other` and an application could not word the cause (#341). It is a status, not a start failure, so it carries a `ZenSyncIssue`, not a `ZenSyncStartCode`.
- **`ZenSyncIssue.keychainUnavailable` as the name for this failure** (considered, not adopted) → **a separate value.** *Why:* it was declared with no producer, and its wording ("iCloud Keychain is off … turn it on") would have been wrong advice for the causes above, the very harm ADR-094 exists to stop. With iCloud Keychain off a synchronizable item is, to the best of our reading of Security.framework, still stored locally, so that is not what a failure here means.

### Consequence

`ZenRecordNamesTests` (Swift) assert the mapping per status; the Dart sync test asserts that the status reaches the app as `keychainUnreadable`; the banner and `zen_demo_local`'s status test cover the wording in every `ZenLocales` locale. **Not verified:** which OSStatus `loadKey` returns on a real device with iCloud Keychain off, locked or reset (it needs a device and the paid Apple Developer Program), and the bridge at run time: it links Flutter, so no test drives `start()`.

---

## ADR-094 — Every `ZenSync.start` failure carries a code from a closed set in `zen_store`; no iCloud account is a status

**Date:** 2026-12-05. **Status:** accepted. **Refines:** ADR-079 (`ZenSync.start`), ADR-090 (CloudKit entitlement check).

### Decision

- Every failure of `ZenSync.start`, and of the transports behind it, carries `ZenError.internalData['code']`, one string of the closed set `ZenSyncStartCode`: `sync.refused_by_build` (this build can never sync), `sync.needs_folder` (shared folder without a way to reach it), `sync.key_invalid` (stored sync key not 32 bytes), `sync.cloudkit_not_entitled` (ADR-090) and `sync.unavailable` (the transport cannot run here and nothing above says why). A new cause is a new constant, in `all` and in the table on `ZenSync.start`.
- The set lives in `zen_store`, which every transport already depends on and none depends on another, so no new dependency edge appears. `ZenSyncStartCode.of(error)` reads the code.
- **Error classes are unchanged**: a caller that matches on class keeps working. The code, not the class, says why.
- An application words each code in its own languages and never shows `error.message` (English text for a developer).
- **No iCloud account is a status, not a start failure.** The plugin starts sync and `ZenSyncTransport.status` says `ZenSyncIssue.noAccount`, so there is no `sync.cloudkit_not_signed_in` code.

### What this supersedes, and why

- ADR-079's `ZenSync.start` described a refusal only as a `ZenValidationError`. *Why:* the class said nothing about the cause, so an application could not tell "this build cannot sync" from "the stored key is damaged", and gave wrong advice for one of them (#337).

### Consequence

A test per transport asserts the code of each failure it can return. **Not verified:** the Swift plugin's `not_entitled` code is spelled separately from the Dart side and only a Dart mock ties them; a CloudKit key that cannot be loaded from the Keychain is status `other` with no code, outside this decision.

---

## ADR-093 — Maven is cached in CI, and every `mvnw` call retries its download once

**Date:** 2026-12-05. **Status:** accepted. **Refines:** STANDARDS "Orchestration" (no task swallows a failure).

### Decision

- `ci.yml` (`gates`, `backend`, `e2e`) and `audit.yml` restore `~/.m2/wrapper` from a cache keyed on
  `server/.mvn/wrapper/maven-wrapper.properties`. The file holds the version, the URL and
  `distributionSha256Sum`, so a new pin is a new key, and the wrapper still verifies the checksum
  before it unpacks anything; the cache cannot weaken it.
- `ci.yml` also caches `~/.m2/repository`, one key per job and on `**/pom.xml`, exact key with no
  `restore-keys`. It leaves out `~/.m2/repository/zen` (rebuilt from the checkout on every run) and
  `*.lastUpdated` (failed-download markers). `audit.yml` does not cache it: the audit asks what
  Central resolves today.
- `scripts/mvnw-warm.sh`, behind the run-once `mvnw:warm` task, makes the wrapper's download call
  (`mvnw --version`) and retries it once. The retry is logged, the first failure's output is kept,
  a second failure exits non-zero. Every task that calls `mvnw` in `Taskfile.yml` and
  `Taskfile.app.yml`, plus `scripts/lib.sh` and `scripts/run-dev.sh`, goes through it, so an
  application that includes `Taskfile.app.yml` inherits it. `ZEN_MVN_RETRY_DELAY` (default 5 s).
- A `Report Maven cache` step prints `cache hit: true|false` in each job.

### What this supersedes, and why

- **"No task ever swallows a failure"** (STANDARDS "Orchestration") → **refined, not loosened.**
  *Why:* a retry of a network download is the one place a failure is attempted twice; it stays
  honest because the first failure is logged, the retry is announced and the second failure fails.
  Only the download is retried, never a build.

### Consequence

Three `gates` failures on 2026-12-05 (#323, #325, #332) came from that one download. `task
test:scripts` covers the retry with a stub `mvnw` and no network, and fails when a new `mvnw` call
skips the step. **Observed:** the pull request's own later runs showed `cache hit: true` for both
caches in `gates`, `backend` and `e2e`. **Not yet observed:** the same on a run on `main` (the
first run on `main` after the merge is cold), and whether the two exclusions behave as intended
beyond that. `actionlint` was not run.

---

## ADR-092 — Devices that share a name are numbered on every conflict screen; "version n of m" counts one device's own versions

**Date:** 2026-12-05. **Status:** proposed, until the user accepts it. **Refines:** ADR-089.

### Context

A person can give two devices the same name, and a device the app names itself after its host
can collide with another (a simulator and a Mac on one host). ADR-089 told same-named sides apart
by numbering versions under a *device name*, which is wrong for two reasons. Settling many records
at once offered two buttons that read alike and kept different data (#310). And on the record
screen "version 1" meant whichever of the two devices wrote last, so the same label could mean
different devices on two records.

### Decision

- **Devices that share a name are shown as "Name #n"** on the conflict list, on the settle-many
  screen (its list row, intro and both buttons) and on the record screen. A name only one device
  has is shown as it is.
- **The number is the device's place among those that share its name, by sorted device id,
  counted across one list of conflicts** (`ZenDeviceLabels`, built once from every conflict the
  list holds). The list passes the same labels to each record screen it opens, so a device keeps
  one number on every screen that list opens, and two settle-many choices over different
  same-named pairs never read alike. A record screen opened without them, or meeting a device
  they do not know (a sync brought it), names the devices from that record alone, never mixing the
  two numberings.
- **"Version n of m" counts only one device's own versions.** It appears when one device has
  several sides, and no longer groups sides under a name, so same-named devices do not share it.
- **Numbers can change when the list does:** a new device with the same name, or one pair's
  conflicts being settled, renumbers the others. A choice made from a screen drawn before such a
  change is not caught by the label; it is caught by the check that refuses a choice on changed
  data (ADR-089, `ZenCollection.resolve`'s `expect`), which compares the sides, not what they
  were called.
- **No format change.** Labels are derived from what is stored, on the device that draws them;
  nothing on disk or in a synced payload differs. Two devices may number the same device
  differently when their lists differ.

### What this supersedes, and why

- **"Sides under one device name are numbered ('version 1 of 2'), which also separates two
  devices a person named alike"** (ADR-089, "The screens") → **changed: numbered per device, and
  same-named devices are told apart by "Name #n".** *Why:* a version number cannot name a device,
  so it could not be the thing that separates two of them.
- **Rejected: showing the device id.** It is not something a person recognises or can match to a
  device.
- **Rejected: numbering within one sweep or one record.** The same device would be "#1" in one
  place and "#2" in another, and two sweeps over different pairs would read alike.
- **Rejected: storing a number with the device.** It would need a format change and an agreement
  among devices that cannot talk to each other while offline.

### Consequence

- An application using `ZenConflictResolveScreen` on its own gets per-record names; the list
  screen supplies the shared labels.
- A person who renames one of two same-named devices on the device itself removes the number.
- Verified by `test/same_name_bulk_conflict_test.dart` in `zen_ui_store`: same-named pairs in
  one list read differently on the row, the intro, both buttons and the record screen.

---

## ADR-091 — An application keeps its secrets in one Secret Manager secret, a properties file

**Date:** 2026-12-04. **Status:** proposed, until the user accepts it. **Refines:** ADR-031,
ADR-038, issue #90's per-key secret list.

### Context

Secret Manager is billed per active secret *version*, at about PLN 0.205 per version per month, and
it was 88% of the shared billing account's November 2026 cost (PLN 9.02 of 10.22). `deploy:cloudrun`
bound one secret per environment variable, so `jzen-prod` held nine.

### Decision

- **One secret per application, `ZEN_SECRETS` by default (`ZEN_SECRETS_NAME`)**, holding a Java
  properties file: `SUPABASE_KEY`, `DB_URL`, `DB_USERNAME`, `DB_PASSWORD`, `SMTP_USERNAME`,
  `SMTP_PASSWORD`, `ZEN_JOBS_TRIGGER_TOKEN`, and optionally `APP_DB_USERNAME`/`APP_DB_PASSWORD`.
- **It is mounted at `/work/config/application.properties`** (the native image's `WORKDIR`) on the
  migration job and the service, in one `--set-secrets` flag. Quarkus loads
  `$PWD/config/application.properties` at runtime by itself, at ordinal 260: above the jar's
  `application.properties` (250), below environment variables (300). The `${DB_PASSWORD}`-style
  references in `application.properties` resolve against it, so nothing in the application changes
  and the public literals passed with `--set-env-vars` still win.
- **The mechanism is shared tasks**, `zen:secrets:bundle|set|check|get` in `Taskfile.app.yml`, over
  `scripts/zen-secrets.py` (stdlib only, ADR-032), so an application with its own deploy reuses it.
  Only `get` prints a value; every other path names keys.
- **Fail closed before anything runs.** `deploy:cloudrun` runs `check` first, before the build, and
  stops naming the missing required keys. A per-key `--set-secrets` used to refuse a missing secret;
  a missing key in a file would surface only at boot, or silently where a default exists.
  `APP_DB_USERNAME` and `APP_DB_PASSWORD` are present together or not at all. "Database privilege
  split ON/OFF" is decided by whether both are in the bundle (`has`, which exits 2 when the bundle
  cannot be read, so that is never taken for OFF).
- **The migration job must not serve as `APP_DB_*`, and it is given references, not empty values.**
  With one shared file the job could read `APP_DB_*`, and the datasource
  (`${APP_DB_USERNAME:${DB_USERNAME}}`) would pick the role that cannot do DDL. Today the job
  migrates on Flyway's own datasource (`quarkus.flyway.*` = `DB_*`; `MigrateOnlyRunner` never opens
  the application datasource), so this is defence-in-depth, not a fix for a live fault. The job
  sets `APP_DB_USERNAME=${DB_USERNAME}` and `APP_DB_PASSWORD=${DB_PASSWORD}` as `--set-env-vars`
  literals. They are not secrets: each is the name of a key in the file, expanded by Quarkus.
  Flyway's own username and password are `DB_*` regardless.
- **Rotation destroys.** Changing one value adds a new version of the whole bundle, and every older
  enabled version keeps billing. `set` adds the new version first, then destroys the older ones; a
  failed destroy exits non-zero naming the versions still alive. Properties escaping: `\` is
  doubled; a value with a newline or another control character, or containing `${` (which Quarkus
  would expand), is refused rather than stored in a format only the script can read back.
- **Moving an existing deployment is one deploy**, because `--set-secrets` replaces the whole list.
  The migration job runs first and is the canary: if it cannot boot on the file nothing is deployed
  and the previous revision keeps serving on the per-key secrets. The per-key secrets are deleted by
  hand afterwards (the summary's "1-move"); a rollback onto a pre-switch revision then fails at
  boot, so the move rolls forward.
- **`destroy:cloudrun`** takes `ZEN_SECRETS` away with the project delete, and takes the Supabase
  project ref from the operator's `SUPABASE_URL` (or `SUPABASE_REF`), refusing before it deletes
  anything if neither is set. It used to read `SUPABASE_URL` from a secret that has not existed since
  issue #90.

### What this supersedes, and why

- **"`--set-secrets` ... fails the deploy if any is absent"** (`deploy:cloudrun`'s one-time setup,
  step 1, and the nine-secret list in issue #90) → **replaced.** *Why:* nine bindings were nine
  billed versions. The absence check moves into `check`, which is stricter: it covers keys, and runs
  before the build.
- **"The APP_DB_* pair is appended ... for the service only; the migration job deliberately runs
  without it"** (`deploy:cloudrun`, ADR-031's cutover) → **changed.** *Why:* the job can no longer
  *lack* the keys, since it shares the file; it is made to resolve them to `DB_*` instead.
- **Issue #317, trap 1: "the job gets `APP_DB_USERNAME=` and `APP_DB_PASSWORD=` (empty) ... SmallRye
  treats an empty value as missing, so the fallback to `DB_*` applies"** → **reversed.** *Why:*
  measured against the real `application.properties` with SmallRye 3.17.2. An empty value is missing
  when a property is *read* (`getValue` throws, an `Optional` is empty), but not inside
  `${A:default}`: an empty `A` wins, the default is never consulted, and
  `quarkus.datasource.username` resolves to `""`: no role at all. Self-references resolve to `DB_*`.
  The issue's other three traps stand.

### Consequence

`jzen-prod` goes from nine versions to one (about PLN 1.6 a month), and an application that has
its own deploy gets the same mechanism by including `Taskfile.app.yml`.

The migration job, which runs before the service is deployed, proves the file mount and `DB_*`
resolution: a job that cannot read the file or finds no `DB_*` fails and nothing ships. It does
**not** prove the `APP_DB_*` references survive Cloud Run, because it never opens the application
datasource. `SecretBundleConfigTest` is the evidence that they resolve to `DB_*`.

Verified: `task test:scripts` (the new `test_zen_secrets.py` runs against a stub `gcloud` with state:
escaping round-trip, missing keys named without values, `set` leaving exactly one enabled version,
no value in any output or argument list); `SecretBundleConfigTest`, a plain JUnit test over the real
`application.properties` with profile `prod`, pins the ordinal-260 file supplying `DB_*` and
`APP_DB_*`, the service resolving to `APP_DB_*`, an empty override *not* falling back, the job's
self-reference falling back, Flyway always on `DB_*`, and an environment value beating the file;
the full `task test:apps:server`. **Not verified:** anything against real Secret Manager or Cloud Run
(no GCP command was run), that Cloud Run passes `${DB_USERNAME}` through unchanged (nothing
exercises it) and mounts a single secret as a file at that path, and the operator's live move, after which
`gcloud secrets list --project=jzen-prod` should return one secret.

---

## ADR-090 — CloudKit is created only after the app's own signature says it may be

**Date:** 2026-11-28. **Status:** proposed, until the user accepts it. **Refines:** ADR-065, ADR-079.

### Decision

- **`ZenCloudKitAccess` is asked before any CloudKit object exists.** `CKContainer` ends the process
  of an app that is not signed for it, and nothing can catch that (#285). When the check refuses,
  `ZenCloudKitSync.start`, and so `ZenSync.start`, fails with the cause and the app runs on with its
  local store.
- **Refused:** no `com.apple.developer.icloud-services`, or one that is not a list naming `CloudKit`
  or `CloudKit-Anonymous`; a container id that is in neither
  `com.apple.developer.icloud-container-identifiers` nor its `development` form; no container listed
  at all; and, for the default container, no application identifier with its ten-character prefix.
- **Only public calls.** macOS: `SecTaskCopyValueForEntitlement` on the running task. iOS, whose
  SDK has no `SecTask`: the app reads its own executable and parses it, the code signature's XML
  entitlements on a device, and on the simulator the `__TEXT,__entitlements` section as well.
  `embedded.mobileprovision` is not read: an App Store build has none, and it says what the app may
  claim, not what it was signed with.
- **A refusal needs evidence.** The check passes whatever it cannot read: a system call that fails,
  an executable that does not parse to the end, entitlements in the binary (DER) form only, a device
  build in which none are found, a container list of an unknown shape.

### What this supersedes, and why

- **"Building, running on a simulator or a Mac, two-device sync through `ZenFolderCloud`, and every
  suite need no Apple account."** (ADR-065, Consequence) → **refined.** *Why:* it held for a build
  that chose `ZEN_SYNC=folder`. One that kept the default transport, CloudKit (ADR-079's table),
  was killed at start. Until the paid Apple Developer Program is in hand, that is every iOS and
  macOS build that omits the define. Such a build now runs, and `start` fails with a
  `ZenUnknownError` carrying the cause; an application can show a sync problem and go on, which it
  cannot do after a trap.
- **The two errors are not weighed equally.** Refusing an entitled app would take sync from every
  TestFlight and App Store user of it with no way round; passing an unentitled one leaves the crash
  there was before. Hence fail open.

### Consequence

The executable's format becomes something the plugin depends on. If Apple stops writing the XML
form on a device, or moves it, the check passes everything there and this protection is silently
gone; it does not start refusing. The simulator is the exception: a build whose entitlements moved
to a third place would be read as having none and refused, which reaches development builds only.
A container that is not listed does not trap when it is created (seen on the simulator). It is
refused because Apple requires it to be listed; what CloudKit does with one later was not seen here,
for want of an account. An application whose container CloudKit would grant without listing it would
be refused, and none is known outside Apple's own apps, which use private entitlements.

Verified: the XCTest suite of `ZenCloudKitAccess` under `swift test` (hand-built Mach-O files,
every truncation of them, and executables signed by `codesign` and linked by `clang`); on the iOS
27.0 Simulator, probe apps showing which entitlements make `CKContainer` trap or raise, and the
reference Local app, which trapped before and runs after with the cause on screen, and which passes
the check when built with the entitlements; on macOS, that an unentitled binary traps and that the
check refuses one; on this Mac, the parser's reading of the installed
App Store apps' signatures matching `codesign`'s. **Not verified:** a real iOS device, a TestFlight
or App Store iOS build, the reference app on macOS (built, not run), a build with a provisioned
CloudKit entitlement on any platform, and real CloudKit.

---

## ADR-089 — A conflict's sides hold every version in dispute, so one device can have several

**Date:** 2026-11-28. **Status:** proposed, until the user accepts it. **Refines:** ADR-065.

### Decision

- **`ZenConflict.sides` is complete.** Between them the sides hold every surviving value of every
  conflicting field, every delete, and every edit a delete had not seen (clearing a field is such
  an edit). Nothing the store still holds in dispute is reachable only from inside it.
- **A side is a version attributed to a device, not a device.** A device has one side, unless two
  versions in dispute carry its name; then it has one side per distinct value, and a delete is
  always a side of its own. The number of sides is therefore not the number of devices, and
  `ZenConflictSide.device` can repeat. So a device that edited a field, then deleted the record
  without having seen another device's edit of that field, can have both its delete and its edit
  as sides, where its version of the field is still held.
- **How a device comes to own two values.** Two devices set a field to the same value; a merge
  stores that once, attributed to the later writer, with the joined version vector; that writer
  changes the field again before receiving the merge. The same happens with two deletes followed
  by writing the record again.
- **Several fields.** Each side is a whole record, so `resolve(id, side.value)` still takes it as
  it is. A device's n-th side holds its n-th latest value of each disputed field; a field with
  fewer values repeats its oldest, and a disputed field the device did not write comes from the
  latest version, as before. Every value appears in some side; not every combination of values
  does, and a combination may be one no device ever displayed.
- **Determinism.** The sides depend only on the versions held, never on the order a merge listed
  them in. Versions are totally ordered by time, then device id, then bytes; the last step also
  makes the value `get` shows for two writes of one millisecond the same on every device.
- **Dates and order.** A device with one side is dated by its last write to the record, as
  before. With several, each side is dated by the write that sets it apart. Sides are ordered
  newest first by the disputed write each stands for, which is not always the order of the dates.
- **The screens (`zen_ui_store`).** Sides under one device name are numbered ("version 1 of 2"),
  which also separates two devices a person named alike; the list names a device once, with its
  number of versions; "has this conflict changed" matches sides one for one; and settling many
  records at once takes only a conflict with exactly one side from each of two devices, naming
  any other as left.
- **A choice replaces only what was shown.** A resolution rewrites every version, and with more
  sides to choose between, a screen drawn before a sync is more likely to be out of date.
  `ZenCollection.resolve` takes an `expect` precondition, run inside the write's turn, and the
  screens refuse a choice there when the sides are no longer the ones they showed: the screen
  says so and redraws, and settling many counts the record as changed. A check made before the
  call would miss a sync already queued. Sides are compared by their encoded bytes, since a
  message holding a NaN does not equal itself, and the reason a choice was not saved is read from
  its error: a write that fails is reported as a failure, never as settled or changed.
- **No format change.** Nothing on disk or in a synced payload differs. The fix reads what is
  already stored, so conflicts created before it show their hidden values too.

### What this supersedes, and why

- **"each device's version side by side with Keep this version"** (ADR-065, `client/zen_ui_store`)
  and the public wording that a side is "one device's side" of a conflict (`ZenConflictSide`) →
  **changed: a side per version.** *Why:* with one side per device, a second value under the same
  name could not be listed, counted or chosen, and which of the two was shown depended on the
  order that device had merged them in, so devices holding the same state answered differently.
  ADR-065 promises that "Every side is kept on every device"; keeping a value nobody can be shown
  does not honour it. An application asking whether a disputed amount agrees across the sides got
  "yes" while it was disputed.
- **Rejected: several values per field inside one side.** `value` would stop being a record a
  person can keep as it is, and every consumer would have to change to compile against it.
- **Rejected: a separate accessor for the hidden values.** Code already reading `sides` — the
  screens, and an application's own rules — would go on missing them without any sign.
- **Rejected: keeping both authors' versions instead of collapsing equal edits.** It changes what
  is stored and synced, and cannot recover the attribution in records already collapsed.
- **Not an option: showing the later write only.** That is last-writer-wins, which ADR-065 forbids.

### Consequence

- An application must not index `sides` by device or read its length as a number of devices. To
  ask whether the sides agree about something, it compares the values of all of them.
- A collapsed version still carries one device's name, so the other device that wrote the same
  value does not appear for it.
- A device running a build from before this change still shows one side per device, and its
  resolution replaces every version, shown or not. Updating every device closes that.
- Verified: `zen_store` tests reproduce the two- and three-device cases through `ZenFolderCloud`
  and failed before the change; `zen_ui_store` tests choose each of one device's two values, and
  show that a version arriving before a choice is saved is not replaced.

---

## ADR-088 — The CloudKit engine's state is saved only after everything it delivered

**Date:** 2026-11-28. **Status:** proposed, until the user accepts it. **Refines:** ADR-065.
**Relates to:** ADR-083, ADR-085.

### Decision

- **`ZenCloudKitSync` writes the engine's changes in the order they arrive, the engine's state among
  them.** A change the store cannot write (`fetched`, `refused`, `saved`, `resetCloud`, `erased`)
  waits in memory with everything delivered after it, so the state, which holds CloudKit's change
  token, is written only after it. It is tried again every `retryEvery` (5 seconds by default), at
  `syncNow`, at a local write and with the next delivery. An app that stops first starts from the
  old state. An erase does not wait behind them. One the engine reports discards what is waiting
  before it is written, which it would erase anyway, and stays ahead of every later state;
  otherwise only an erase that is on disk discards anything.
- **What waits is bounded.** Only the newest engine state is kept, and a change whose records would
  take what waits past 16 MiB, after one more attempt to write it, is not taken.
- **A record that cannot be read holds the state back too**, until that record has been read: a
  record from a newer version of the app is read after the app is updated.
- **The reply is the contract between the two halves.** Dart answers `true` for a change it has
  taken, written or waiting. On any other answer — `false` past the bound, a `FlutterError`,
  `FlutterMethodNotImplemented` — and for a fetched record in its zone that it cannot translate,
  the Swift side saves no further state until the next launch (`ZenDeliveryLedger`, a Swift target
  with no Flutter dependency). A confirmed save or a server's copy of a refused one that it cannot
  translate is still dropped without a word. A bridge the app has stopped calls Dart no more, so a
  late state of its engine cannot reach a sync started after it.
- **The failure outlasts progress reports.** While a change is unwritten, unread or lost, neither
  `syncing` nor `upToDate` replaces the status that says so.
- **A refused record is handed to the engine again** once the server's copy of it is merged and it
  still holds something the server does not. One whose server copy cannot be read is not.
- **A reset of the cloud copy reaches Dart before the engine exists**, and a record is saved with
  kept system fields only when they name that record in that zone.

### What this supersedes, and why

- **"keeps the transport's own state (a change token) in its encrypted metadata"** (ADR-065) →
  **refined: kept there only once everything it covers is.** *Why:* the delegate has no way to
  refuse a change. Once it returns, the next state may cover that change. Saving that state after a
  failed write — a full disk, or a store under Data Protection `complete` while the phone is locked —
  left no reason for CloudKit to send the record again unless it changed on the server, and the
  status that said so was replaced by `upToDate` at the end of the same fetch.
- **A record from a newer app version was skipped and the state saved past it** (ADR-065, "Failures
  are loud", which asked only for the status) → **changed.** *Why:* it is the same loss. The update
  that can read the record would not receive it.
- **"A save refused because the server's record changed is merged by the store and sent again"**
  (ADR-065) → **unchanged, and now done.** *Why:* the record was already marked unsent, so nothing
  told the engine, which Apple's own sample tells again.

### Consequence

The state `ZenCloudKitSync` saves does not pass a change it was handed and has not written or read;
a change it did not take is the Swift side's to hold the state behind. The cost is repeated
downloading: until a stuck change is written, or an unreadable record read, each launch starts again
from the last saved state, and merging a change twice alters nothing. A record that no version of
the app can read, such as one for a collection the app has made device-only, holds the state for as
long as CloudKit delivers it, with `unreadableRecords` shown. `ZenCloudKitSync.start` gains the
optional `retryEvery`; the store's format and `ZenSyncTransport` are unchanged. Verified: the
package's Flutter suite, with a real `ZenStore` on an unwritable directory and the method channel
standing in for Swift; the `ZenDeliveryLedger` and `ZenRecordNames` tests under `swift test` in a
scratch package; the reference Local app builds for the iOS Simulator and macOS. **Not verified:**
anything against a real `CKSyncEngine`, which needs the paid Apple Developer Program: that CloudKit
delivers again what a saved state does not cover, the order in which it delivers changes and the
state covering them, that it drops a refused save, and the bridge's own behaviour, which no test
runs.

---

## ADR-087 — On macOS a dev build keeps the store key and PIN hash in the login keychain; a release build keeps the data-protection Keychain

**Date:** 2026-11-17. **Status:** proposed, until the user accepts it. **Refines:** ADR-075, ADR-065.
**Relates to:** ADR-023, ADR-026.

### Decision

- **The macOS keychain is chosen at compile time, from `zenIsDevBuild` in `zen_core`:
  `ZEN_ENV=dev` and not a release build (`dart.vm.product`, the signal ADR-085's release guard
  reads).** `ZEN_ENV` alone is not enough: `Taskfile.app.yml` defaults it to `dev` and the `--release`
  task passes it on, so a release build made without `ZEN_ENV=prd` would otherwise ship the weaker
  storage. In a non-release dev build `ZenDeviceStoreKey.platformStorage` and `ZenSecureLockStorage`
  pass `MacOsOptions(usesDataProtectionKeychain: false)`: the user's login (file) keychain. Every
  other build (prd, or a release build made with `ZEN_ENV=dev`) keeps the data-protection Keychain, `unlocked_this_device` for the store key and
  `first_unlock_this_device` for the PIN, as before. iOS is unchanged. No runtime switch exists. A release build with no signing identity fails loudly with -34018, which
  is intended, not a quiet weakening.
- **Why a dev build.** The data-protection keychain needs the `keychain-access-groups` entitlement,
  which only a signed build carries. An ad-hoc-signed build (a developer with no signing identity,
  a plain `task zenlocal:run:client`) fails every read and write with
  `PlatformException(Unexpected security result code, Code: -34018, A required entitlement is not
  present)` and Local cannot open its data. Adding the entitlement to the entitlements files is no
  fix: an unsigned build then refuses to run (ADR-023, ADR-026).
- **"Local needs no account" is about the end user**, not about the developer's Apple account. A
  shipped macOS app is signed and keeps the data-protection Keychain, so the weaker storage never
  reaches a person. A signed build with the data-protection Keychain was **tried and could not be
  made here** (below); whether `keychain-access-groups` works for a Developer ID (outside the App
  Store) build is **unverified**: no such identity exists on this machine.
- **The attempt with the free personal team.** This Mac has one `Apple Development` identity (team
  `2U57J8B5D5`). `xcodebuild` with `DEVELOPMENT_TEAM=2U57J8B5D5`, `-allowProvisioningUpdates` and
  `keychain-access-groups` in `DebugProfile.entitlements` failed: `error: No Accounts: Add a new
  account in Accounts settings`, `No signing certificate "Mac Development" found ... matching team
  ID "2U57J8B5D5"`, `No profiles for 'dev.jzen.zenDemoLocalClient' were found`. Signing the built
  app by hand with that identity and the entitlement succeeded, but `open` answered `Launch failed`
  (`Launchd job spawn failed`, POSIX 163): a restricted entitlement without a provisioning profile.
  So the identity exists, but without an Xcode account and a Mac Development certificate it cannot
  carry `keychain-access-groups`. Adding the account in Xcode, which the user must do, would let the
  signed path be tried; it is the open item.
- **The failure rules are unchanged.** `load` never makes a key beside existing files, and a
  keychain error is still an exception and a failed load. Nothing falls back from one keychain to
  the other at run time.
- **The two keychains do not see each other's items.** A Mac that runs a dev build and then a
  release build (or the reverse) finds the key missing beside existing files, so `load` refuses to
  open the data instead of making a new key. That is the intended behaviour; the way out is "Erase
  this device's copy" and a sync from the other devices.
- **What the dev guarantee is.** The file keychain ignores `kSecAttrAccessible`: the key is
  readable while the login keychain is unlocked, by this app's code identity (another program is
  asked for), and it **can be in a backup**. It is not synced.
- **The PIN.** The PIN hash and the failure counter (`_failuresKey`) sit in the same keychain, so a
  dev build's backup can be guessed against offline (a 4-digit PIN is 10,000 guesses; PBKDF2 slows
  that, it does not stop it) and restoring one resets the lockout. A dev build accepts this only
  because whoever holds that backup holds the store key and the encrypted files with it: the PIN
  there is a lock on the screen, not on the data. A release build, where the PIN is meant to hold
  up, keeps `first_unlock_this_device`.

### What this supersedes, and why

- **"iOS and macOS keep `unlocked_this_device`"** (ADR-075, decision) → **refined for a macOS dev
  build.** *Why:* that guarantee exists only in the data-protection keychain, which an unsigned
  build cannot use; the alternative was a Local app that does not open for a developer with no
  paid account.
- **"The key lives in the Keychain, this device only, readable only while the device is unlocked"**
  (ADR-065) → **refined likewise** (see ADR-075).

### Consequence

- A developer with no paid account can run `apps/zen_demo_local` on macOS in a dev build. The
  suites of `zen_store_key` and `zen_ui_lock` pin both choices for each storage and that the
  default storage follows `zenIsDevBuild`; `zen_core`'s test ties `zenIsDevBuild` to its two inputs. A
  host test cannot set `dart.vm.product`, so the release cases are pinned through the pure
  `macOsOptions(dev: false)`; the native keychain is not reachable from a host test.
- **Not verified:** a signed macOS build with the data-protection Keychain (provisioning refused here, above), and Developer ID.
- **Not changed:** `zen_secure_store` (the server-mode session token, ADR-023) still uses the
  data-protection keychain.
- An ad-hoc build's code identity changes with each rebuild, which the file keychain may answer with
  an access prompt for an item an earlier build made; a denied prompt is a failed `load`.

---

## ADR-086 — `zen_ui_lock` names `local_auth`'s Android and Darwin packages, not the umbrella, so no consumer resolves `local_auth_windows`

**Date:** 2026-11-17. **Status:** accepted; Windows CI run not yet seen. **Refines:** ADR-081.
**Issue:** #257.

### Decision

- **`zen_ui_lock` depends on `local_auth_platform_interface`, `local_auth_android` and
  `local_auth_darwin` directly**, not on `local_auth`. The umbrella endorses `local_auth_windows`
  for Windows, so depending on it pulled the plugin whose native code Visual Studio 18 cannot
  compile (error STL1011) into every application, and a `dependency_overrides` entry does not
  propagate from a package to its consumers: ADR-081's stand-in protected jZen's own workspaces
  and nobody else. An application now builds for Windows with no override and no silencing define.
- **`ZenDeviceOwnerCheck` talks to `LocalAuthPlatform.instance` itself** (what `LocalAuthentication`
  forwards to, with `useErrorDialogs: false`), and answers "no owner check" on Windows and Linux
  without asking. Windows therefore behaves as ADR-081 already decided: "Forgot PIN?" offers
  erasing this device's copy. The check is a platform test in Dart, not a registered plugin, so
  there is no Windows package to own, and none of ADR-081's override machinery is left.
- **The stand-in package `client/overrides/local_auth_windows` and both `dependency_overrides`
  entries are deleted** (ADR-081's "delete the override" step, taken for a different reason than
  it named: the override no longer has anything to override).
- **CI builds the Local reference app in `--release` on Windows too.** `windows-runner` already
  built it in `--debug`; the new step runs `zenlocal:build:runners:release`.

### Consequence

Windows Hello support, when a buildable `local_auth_windows` exists, now needs a deliberate change
in `zen_ui_lock` (add the dependency and drop the Windows branch), not just deleting an override.
Verified: `zen_ui_lock` analyze and suite; `dart pub deps` of a scratch consumer outside both
workspaces lists no `local_auth_windows`. **Not verified:** the `windows-runner` job on current MSVC.

---

## ADR-085 — A Local store can replace its sync key, erase itself everywhere, refuse an unencrypted sync in a release, and hide from screen capture

**Date:** 2026-11-16. **Status:** accepted. **Refines:** ADR-073, ADR-076, ADR-077, ADR-078,
ADR-079. **Issues:** #237, #238, #239, #240.

### Decision

- **The shared folder is laid out by key** (#237): `<folder>/<key id>/<device id>/<64 hex>.zen`.
  The key id is 32 hex characters derived from the sync key (HKDF, its own label), so it is the
  same on every device that holds the key and says nothing about it. A device with another key
  works in another directory, which nobody else reads: its files are not decrypted, not reported
  as problems, not looked at.
- **`ZenSharedFolderSync.rekey(persist:)` replaces the key.** It makes 32 random bytes and hands
  them to `persist` — the application stores them as durably as the old key — *before* anything in
  the folder changes. Then it marks every record unsent (so each is written whole under the new key
  id), deletes the old key's directory, and leaves one sealed `rekeyed.zen` there. A remaining
  device still on the old key finds that file and stops with `ZenSyncIssue.keyReplaced` instead of
  writing under a key a removed device holds; pairing it again with the new key (ADR-077) ends it.
  If `persist` fails nothing changed. If the app dies after it, the next start has the new key and
  an empty own directory under it, which the transport already treats as "send everything"
  (ADR-076), so no step needs a journal.
- **`ZenStore.eraseEverywhere()`** (#239) removes every record and unsent change and sets a durable
  `erased` flag in `meta.zen`; the store then refuses writes, batches and merges. It does not
  replace `ZenStore.erase(directory)`, which stays "this device's copy" (ADR-078) and is how the
  application finishes afterwards.
- **`ZenSyncTransport.eraseEverywhere()`** does the shared place's part. *Folder:* the device
  deletes its own files and leaves `erased.zen` in its directory; every other device that finds
  one erases its store and does the same at its next sync, so a device that was off erases
  whenever it returns. *CloudKit:* a marker record in a zone of its own, then the data zone is
  deleted; the marker zone exists because a device that was off must tell an erase from a deletion
  in iCloud Settings (which still only stops sync, ADR-065). *`ZenFolderCloud`:* an `erased` file.
  Each transport reports `ZenSyncIssue.erasedEverywhere` afterwards and never starts again on its
  own: an erased key is not reused, the application makes a new store and a new sync key.
- **`ZenSync.plan` refuses any `ZEN_SYNC` in a release build** (#238) with a `ZenValidationError`
  naming the define, inside `ZenSyncPlan`, the one place that reads it. `ZenFolderCloud` stores
  payloads unencrypted.
- **`ZenLockGate(secureScreen: true)`** (#240) sets Android's `FLAG_SECURE` on the app's window
  while the gate is mounted (`ZenScreenSecurity`, a small Android plugin in `zen_ui_lock`). Off by
  default: a screenshot is how a person shares a screen on purpose. iOS and the desktops give an
  app no equivalent, so there it answers "not applicable" and the cover stays the protection.

### What this supersedes, and why

- **ADR-076's layout `<folder>/<device id>/…`** → the key id level above. *Why:* without it a
  removed device's files are indistinguishable from damage, so replacing the key would leave every
  remaining device reporting `unreadableRecords` forever.
- **ADR-077's "a lost or photographed device is a rekey question, out of scope"** → answered for
  the folder transport. The code still carries the key (ADR-077): replacing it is how a leak ends.
- **ADR-078's "erase is this device's copy only"** → still the default; `eraseEverywhere` is the
  deliberate, separate, irreversible call.

### Consequences — what is not claimed

- **Rekey does not take back what a removed device already read**, and it cannot stop that device
  reading the folder's ciphertext while the folder is shared with it; the person stops sharing the
  folder with it as well. Until a remaining device is paired again it writes nothing.
- **CloudKit has no rekey.** Its records are encrypted with keys in the person's iCloud Keychain,
  so removing a lost device means removing it from the Apple ID (Settings → Apple ID → Devices),
  after which it no longer receives the account's keys. That is documented, not provided.
- **Erasing leaves markers, not data:** one empty-of-data file per folder device and one record
  in the CloudKit marker zone, which is what tells a device that was off. The person may delete the
  folder once every device has erased. A device that is off keeps its own files in the folder until
  it syncs, because only a device writes its own directory (ADR-076). Acceptance asked for "no
  file of the store"; this is the part of it that cannot hold while a device is away.
- **Not verified on a device:** the Android plugin (the lock suite stands in a channel; recents
  is #231), CloudKit's marker zone and zone deletion (the Swift parses; nothing ran against
  iCloud), the Android folder deletion (a fake port).

---

## ADR-084 — `ZenStore.writeAll` saves a batch through a journal, so a crash leaves all of it or none

**Date:** 2026-11-16. **Status:** accepted. **Refines:** ADR-065, ADR-073. **Issue:** #232.

### Decision

- `ZenStore.writeAll(ZenBatch)` takes puts and deletes across collections and answers one
  `ZenResult`. `ZenBatch` is a plain list built with `put(collection, id, value)` and
  `delete(collection, id)`; nothing is checked until `writeAll` runs it.
- Every operation is checked first, with the meaning it has alone (a missing delete, a record in
  conflict, an id that cannot travel), plus two that only a batch has: the same record twice, and a
  collection of another store. One refusal writes nothing.
- **A rename replaces one file, and a batch spans shards**, so the files it will rewrite (`meta.zen`
  and each shard) are first saved whole, still sealed under their own names, inside
  `journal.zen` — itself AES-256-GCM, written by the same temporary-file-and-rename. Then the files
  are replaced one by one, then the journal is deleted. `ZenStore.open` finishes a journal it finds
  before reading anything. Replaying is idempotent: it writes the same bytes again.
- So a crash before the journal exists leaves every file as it was, and a crash after it leaves
  all of the batch once reopened. There is no state in between.
- If the files cannot be replaced after the journal is saved (a full disk), the store closes and
  the error says so: its memory and its files disagree until the journal is finished, and a later
  write would otherwise overwrite half a batch with its own journal.
- To a `ZenSyncTransport` a batch is ordinary per-record changes (`unsent` names, one per record).
  On another device the records arrive one at a time, so a screen there can briefly show part of
  a batch. The atomicity is on the device that wrote it; it is documented, not hidden.

### What this supersedes, and why

- **"a write rewrites one shard atomically"** (ADR-065) → **still true for `put`/`delete`, which
  touch one shard, and no longer the only kind of write.** *Why:* a ledger deletes an account with
  all of its records and commits a statement import of N rows, which the server runs as one
  transaction; locally a crash in the middle left a partly deleted account that then synced to the
  other devices.
- Single writes and `receive` do not use the journal: one shard needs none, and a half-applied
  `receive` is re-delivered by the transport.

### Consequence

A batch writes its files twice (journal, then the files), so it is for operations that are many
records by nature, not a replacement for `put`. **Not verified:** a real power loss or a full disk;
the tests stop a batch between renames with a hook and by blocking a rename, and reopen.

---

## ADR-083 — CloudKit record names are an HMAC, so Apple sees no collection or id

**Date:** 2026-11-16. **Status:** accepted. **Refines:** ADR-065, ADR-073, ADR-076. **Issue:** #236.

### Decision

- A CloudKit record is named by `HMAC-SHA256(key, "zen_store_cloudkit.record:<collection>:<id>")` in
  hex, not by `<collection>:<id>`. The plain name is a second field in `encryptedValues`, beside the
  state, and the device reads it from there when it fetches.
- The key is 32 random bytes in a **synchronizable** Keychain item (`kSecAttrSynchronizable`), so
  iCloud Keychain carries it end to end encrypted across the person's devices. Without the key the
  bridge reports `unavailable` and starts nothing; a plain name is never the fallback.
- The naming is `ZenRecordNames`, a Swift target with no Flutter dependency, so its test can build
  a `CKRecord.ID` and assert that no collection or id appears in it.
- **Migration is a new zone**: `<zone>_v2`. A device whose saved engine state predates this (no
  version marker) marks every record unsent, uploads under hashed names, and deletes the old zone,
  so Apple stops holding the plain names. The store on the device was always the source of truth, so
  nothing is lost. A device still on the old version sees its zone deleted and stops with
  `cloudDataDeleted` until it updates.

### What this supersedes, and why

- **"each store record is one CloudKit record named `<collection>:<id>`"** (ADR-065, the CloudKit
  transport) → **changed.** *Why:* the name is not inside `encryptedValues`, so Apple could read
  collections, record counts and any id an application derives from data (a month, a date), while
  the shared-folder transport (ADR-076) already hid all of it. One app then had two privacy levels.

### Consequence

Apple still sees how many records exist, their sizes and times; only names are hidden. Two devices
that start before the Keychain item has synced each create a key; iCloud Keychain keeps one, and
records written under the other stay in the zone with the same plain name, which the store merges as
one record. Verified: the three `ZenRecordNames` tests pass under `swift test` in a scratch package.
**Not verified:** the bridge compiled inside the plugin (it needs the Flutter framework) and real
CloudKit (needs the paid Apple Developer Program).

---

## ADR-082 — Flutter 3.50 / Dart 3.14, and the design libraries come from `material_ui` / `cupertino_ui`

**Date:** 2026-11-15. **Status:** accepted. **Refines:** ADR-009 (client i18n), the "Client UI"
section of STANDARDS. **Issue:** #212. Analysis and plan: `docs/plans/FLUTTER-3-50-MIGRATION.md`.

### Decision

- **The toolchain floor is Flutter 3.50.0 / Dart 3.14.0.** `.fvmrc`, every CI `flutter-action`,
  every `environment.sdk` (`>=3.14.0 <4.0.0`) and `zen_ui_widgets`' `flutter: >=3.50.0` say so.
- **jZen code imports `package:material_ui/material_ui.dart` and `package:cupertino_ui/cupertino_ui.dart`,
  never `package:flutter/material.dart` or `cupertino.dart`.** Flutter 3.50 formally deprecates the
  in-SDK libraries; the standalone packages are the same code, released independently of the SDK.
  Staying on the SDK libraries would leave `deprecated_member_use` on 193 files and a removal
  deadline the framework does not control.
- **Localization delegates are composed with `...GlobalMaterialLocalizations.delegates`** (Material,
  Cupertino and Widgets together) instead of three separate `.delegate` entries. `flutter_localizations`
  stays a dependency: `flutter gen-l10n` and the `intl` pin still come through it.
- The Java server is not affected by this decision and is unchanged.

### Consequence

Each package importing either library declares `material_ui` / `cupertino_ui` itself; applications
inherit the same rule. The packages release weekly, so the lockfiles are what pins the tested
version. **Verified:** see the PR's acceptance list. **Not verified:** native runners the dev
machine cannot build (CI is the check).

---

## ADR-081 — Windows has no owner check until `local_auth_windows` builds: a Dart-only stand-in replaces it

**Date:** 2026-11-15. **Status:** accepted; Windows hardware not verified. **Refines:** ADR-078
("Forgot PIN?" on a device with no owner check), ADR-073. **Issue:** #210.

### Decision

- **`local_auth_windows` is overridden by a first-party, Dart-only package of the same name**
  (`client/overrides/local_auth_windows`), declared as a `dependency_overrides` entry in both
  workspace roots. It registers as the Windows `local_auth`, and answers `isDeviceSupported() ==
  false` and no biometrics; `authenticate` throws `noBiometricHardware`.
- **Why.** The published `local_auth_windows` 2.0.2, the latest, compiles with `/await`. The
  MSVC that Visual Studio 18 ships (14.51) refuses it — `error STL1011: The /await compiler option,
  <experimental/coroutine> ... are deprecated ... and will be REMOVED SOON` — in its plugin target,
  so **no Windows build that depends on `local_auth` links**, including `zen_demo_local` (CI
  `windows-runner`). No fixed release exists. The options were: a newer release (none), defining
  `_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS` for a plugin we do not own (a deprecation
  that is announced to become removal, hidden), vendoring a fork of its C++ (a native port we would
  then maintain), or dropping the one feature it serves on Windows. The last is the smallest and
  honest, because the recovery it served already has a defined fallback.
- **What Windows loses and what it does instead.** "Forgot PIN?" no longer confirms the owner with
  Windows Hello; `zen_ui_lock` sees "no owner check" and offers *erase this device's copy and
  re-sync from the other devices*, the path ADR-078 built for Linux. The PIN, the privacy cover and
  the lifecycle lock are unchanged. A person with a PIN and no other device loses the data on a
  forgotten PIN on Windows — the cost, stated.
- **Revisit when** a `local_auth_windows` release builds with Visual Studio 18; delete the override
  and the package then. Windows Hello support returns with no change to `zen_ui_lock`.

### Consequence

New non-member package `client/overrides/local_auth_windows` (own suite, picked up by
`test:client`); two override entries. **Verified:** the package's suite, resolution of both
workspaces. **Not verified:** a Windows build and run (CI's `windows-runner` is the check).

---

## ADR-080 — The Local reference app keeps its model beside itself; the Android folder adapter and picker are a new `zen_store_folder`

**Date:** 2026-11-15. **Status:** accepted; nothing here is verified on a device. **Refines:**
ADR-073 (plan unit 7), ADR-076 ("the Android adapter is not in this package"). **Issue:** #210.

### Decision

- **`zen_demo_local`'s model lives in `apps/zen_demo_local/proto/zen_demo_local/v1/chore.proto`,
  not in `proto/zen/v1/`.** Its generated Dart is committed under the app's own `lib/generated`,
  made by the existing application task (`zenlocal:generate:proto:dart`, with `PROTO_DIR` and
  `PROTO_DART_OUT` set on the include) and covered by `verify:contracts`. *Why:* everything under
  `proto/zen/v1/` is jZen's own contract — it is generated into `zen_transport` and into the
  server's `zen-proto` — and a Local application has neither. Putting its model there would make
  the app depend on a server transport it must not have (ADR-065, ADR-073) and add a demo
  message to the server's DTOs.
- **A record repeats its own id as a field** (`Chore.id`), written once at creation. `ZenCollection`
  lists values, not keys, so a list screen cannot otherwise open or delete the chore it shows. The
  field is never edited, so it can never conflict.
- **`zen_store_folder`, a new Flutter package, supplies `ZenFolderAccess` where `dart:io` is not
  enough and the folder picker everywhere.** `ZenFolderPicker.pick` / `restore` give a
  `ZenFolderChoice` (a reference to keep, a label, an access): the system folder dialog
  (`file_picker`) on Windows and Linux, and on Android `ZenSafFolderAccess` over `saf_util` +
  `saf_stream`, exactly the plugins spike 0.1 chose, behind a small `ZenSafPort` so the adapter's
  rules (write by temporary document then delete-and-rename, no rename over an existing document, a
  withdrawn grant reported as `accessRevoked`) are tested with a fake tree. `zen_store_shared_folder`
  stays pure Dart. One consequence of the SAF rule is a crash window: a crash between deleting the
  old document and renaming the temporary one leaves no file at the target until that device's next
  write (the other devices' copies and the device's own store are untouched); the transport reads
  that as "not delivered yet", never as a deletion.
- **A form saves only what the person changed.** `ChoreRepository.edit` applies the differences
  between what the form opened with and what it left onto the record as stored *now*, because
  `ZenCollection.put` counts every field that differs from the stored record as this device's edit,
  and saving a stale snapshot whole would silently send back another device's newer value.
- **The sync key and the chosen folder are kept in the application's secret storage**
  (`ZenLockStorage`, the Keychain / Keystore / Credential Manager / libsecret item `zen_ui_lock`
  already uses), under the app's own names. The store key stays `zen_store_key`'s alone.

### Consequence

New package `zen_store_folder`, workspace member, lockstep 0.1.0; new app `zen_demo_local` in the
`apps/` workspace. **Verified:** two real app sessions through `ZenFolderCloud` and through the
shared-folder transport on a Mac (merge of different fields, conflict on the same field, delete
against edit, erase and re-sync), the screens, the accessibility suite, the SAF adapter against a
fake, and a macOS debug build. **Not verified:** the two SAF plugins on an Android device with a
real sync app and a grant surviving a restart; Windows and Linux runs; QR scanning (the typed code
works, no scanner plugin is wired); real CloudKit.

---

## ADR-079 — One call starts sync, from a new `zen_store_sync` package that names both transports

**Date:** 2026-11-15. **Status:** accepted; the CloudKit branch and the Android folder adapter are
**not verified on a device**. **Refines:** ADR-073 ("transport selection from `ZEN_PLATFORM` in
code"), ADR-072 (`ZEN_SYNC`). **Issue:** #210.

### Decision

- **`ZenSync.start(store, ...)` is the call.** An application passes what each transport needs
  (`cloudKitContainerId`, `sharedFolder`, `syncKey`) and gets a `ZenResult<ZenSyncTransport>`. It
  reads no `ZEN_SYNC` and no `ZEN_PLATFORM` itself. The build decides:

  | `ZEN_PLATFORM` | `ZEN_SYNC` unset | `folder` | `cloudkit` |
  |---|---|---|---|
  | `ios`, `macos` | CloudKit | `ZenFolderCloud` | CloudKit |
  | `android`, `windows`, `linux` | shared folder | `ZenFolderCloud` | **refused** |
  | `web`, unset, unknown | **refused** | **refused** | **refused** |

  A refusal is a `ZenValidationError` naming the define and, for the web, ADR-073. An unknown
  `ZEN_SYNC` value is refused too. `ZEN_SYNC=folder` also needs `ZEN_SYNC_FOLDER`, and the shared
  folder needs a `ZenFolderAccess`; leaving either out is a `ZenError`, not a transport that
  syncs nothing.
- **It lives in a new package, `zen_store_sync`**, the only one that depends on both
  `zen_store_cloudkit` and `zen_store_shared_folder`. Putting it in either would make an Apple
  plugin depend on the pure-Dart folder transport or the reverse; putting it in `zen_store` would
  give a package that `dart test` loads a Flutter plugin dependency. A new leaf keeps every
  existing edge as it was and is the one thing an application imports for sync.
- **The choice is a constant.** `ZenSyncPlan` is a `const` constructor over the two defines, so
  `kind` is a compile-time constant, which lets the compiler drop the transports a platform
  never reaches (constant folding, not a language guarantee; not yet checked in a built binary). The suite calls the same constructor over every platform × `ZEN_SYNC` combination, so
  there is no second copy of the table to drift. Android, Windows and Linux builds still *link*
  `zen_store_cloudkit`'s Dart (its plugin registers only for `ios` and `macos`); that code is
  unreachable there.

### What this supersedes, and why

- **"applications still read `ZEN_SYNC` themselves, as ADR-072 left them"** (ADR-073,
  Consequence) → **changed: `ZenSync.start` reads it; applications do not.** *Why:* a define each
  application must interpret is a rule each will get slightly wrong, and a refusal (the web,
  CloudKit off Apple) belongs in one place.

### Consequence

New package, workspace member, lockstep version 0.1.0. The `zen_store` and `zen_store_cloudkit`
READMEs' "Use" snippets now call `ZenSync.start`. Verified: the plan table (every platform ×
`ZEN_SYNC`, refused rows included) and each branch's start on a host. **Not verified:** that the
unreached transports are absent from a built Android/Windows/Linux binary (nothing here built
one), CloudKit on a device, and the Android folder adapter.
## ADR-078 — "Forgot PIN?" on a device with no owner check erases this device's copy

**Date:** 2026-11-14. **Status:** accepted. **Refines:** ADR-065 ("Forgot PIN" through the device's
own owner check), ADR-073 (Local applications on five platforms). **Plan:** spike 0.3 and Unit 5
of `docs/plans/JZEN-LOCAL-PLAN.md`; issue #210.

### Decision

- **Where `local_auth` cannot check the owner, "Forgot PIN?" offers to erase this device's copy of
  the app's data and re-sync it from the other devices — never a bare reset. (Only an app that
  supplies no eraser gets no button; see the next bullet.)** "Cannot check" is `ZenOwnerCheck.isAvailable()` false: always on Linux (`local_auth`
  has no implementation there), and on any device with no passcode or Windows Hello set up (or where
  asking fails). Elsewhere the owner check stays as ADR-065 decided.
- **The erase is the application's, passed to `ZenPinLock.load(eraseDeviceCopy:)`.** `zen_ui_lock`
  does not depend on `zen_store`; the app wires the callback to delete the store's files and its
  key, locally and idempotently — not through the sync engine, whose deletion records would erase
  the data on the other devices too (Unit 7's job). `ZenPinLock.recoveryOption()` says which of `ownerCheck`, `eraseDeviceCopy` or `none` applies,
  and the unlock screen shows "Forgot PIN?" only for the first two. Without a callback a device
  with no owner check has no recovery: that is the honest default for an app that has not said how
  to erase.
- **Confirm first, erase before unlocking.** The unlock screen swaps to a confirmation naming what
  is lost (anything not yet synced); only its button runs the erase. The PIN is removed only after
  the erase succeeds, so a failed erase leaves the app locked.
- **The lifecycle lock is checked on every platform.** `ZenLockGate` starts its background clock on
  `inactive` on Windows, Linux and macOS, because a desktop window that loses focus is `inactive`
  and becomes `hidden` only when minimised; without it a window left behind another one would
  never relock. On Android and iOS only `hidden` counts, so a notification shade or system dialog
  (also `inactive`) does not lock. The cover over the app is drawn on `inactive` everywhere.

### What this supersedes, and why

- **"Forgot PIN" is answered by the device's own owner check … whoever can unlock the device already
  holds everything the PIN protects.** (ADR-065; `zen_ui_lock` README) → **refined.** *Why:* the
  premise needs an owner check to exist. On Linux there is none, so resetting without proof would
  open the data to anyone at the keyboard. Erasing is safe without proof of ownership precisely
  because it leaves nothing to read, and a synced person loses nothing but unsynced edits.
- **Hiding recovery on Linux** was the alternative, rejected as the default: a forgotten PIN would
  strand the person with the app unusable, and the only way out — deleting the app's data by hand —
  is the same erase, unguided and without the warning. It remains the behaviour when the app
  supplies no eraser.

### Consequence

`zen_ui_lock`'s suite names the Linux path (no eraser → no button; confirm → erase → PIN off;
failed erase → still locked; cancel erases nothing) and the lifecycle rules per platform. Not
verified on hardware: that Linux, Windows and Android deliver `inactive` as described, and that
Android's recents snapshot is taken after the cover is painted (Flutter does not set
`FLAG_SECURE`); the tests drive the lifecycle states by hand.

---

## ADR-077 — A new device joins by a code that carries the sync key: 77 characters, a QR code beside them

**Date:** 2026-11-14. **Status:** accepted; camera scanning **not yet verified on a device** (see
"Verification"). **Refines:** ADR-073's "the sync key moved by pairing a device with a code".
**Closes:** spike 0.2 of `docs/plans/JZEN-LOCAL-PLAN.md`. **Issue:** #210.

### Decision

- **The code carries the key itself; it does not wrap it.** Two devices with no server, no network
  of their own and a person between them have exactly one channel: a screen and a pair of eyes or a
  camera. A short code that only *unlocked* a blob stored elsewhere (the shared folder, CloudKit)
  would hand that blob's holder an offline guessing game against a few dozen bits; a code long
  enough to resist guessing is as long as the key. So the code is the key, plus its framing.
- **Format** (`ZenPairing` in `zen_store`): 41 bytes — `version` (1) · `expires` (4, minutes
  since the Unix epoch) · `key` (32) · `crc32` over those 37 (4) — written in **Crockford base32**
  (`0-9 A-Z` without `I L O U`, 5 bits a character): 66 characters in 11 groups of six, **each
  group followed by a check character** (Luhn mod 32), joined by dashes: `XXXXXXX-XXXXXXX-…`,
  **77 characters**, about a minute to type. Input ignores case, spaces and dashes and reads
  `O`/`I`/`L` as `0`/`1`/`1`. The QR code carries the same text behind `zenpair1:`, so a scanner
  that reads some other QR code is told so.
- **Typing is checked in three layers**: the per-group check character catches any single wrong
  character and names the group (the person re-reads seven characters, not seventy-seven) and,
  nearly every swap of two neighbours (Luhn mod 32 misses a few; every one in the tested sample code is caught); the CRC catches groups typed out of order;
  the length and alphabet checks catch the rest. A failure never echoes the code.
- **Expiry is five minutes** (`ZenPairing.lifetime`), refused by the joining device with one minute
  of clock tolerance. The showing device counts down, withdraws the code at expiry and when the app
  leaves the foreground, and shows nothing until the person presses "Show Code".
- **Threat model — a screen photographed.** A photograph of the code taken while it is on screen
  *is* the key, whatever the expiry: expiry is honoured by an honest joining device, so it refuses
  a stale screenshot, but it does not bind an attacker who reads the bytes. We accept this because
  the alternative (a second secret shown elsewhere) needs a second channel that does not exist, and
  we reduce the window instead: the code is shown only on request, for five minutes, never in a log,
  a URL or the clipboard (it is a plain, non-selectable `Text`, and the typed field is hidden by
  default, which also keeps a keyboard from learning it), and it is hidden when the app is
  backgrounded, where task switchers snapshot. Whoever can see the screen long enough to copy 77
  characters could equally read the data on it; pairing is done with the screen to oneself.
  A device that is lost or photographed after pairing is a *rekey* question, not a pairing one, and
  is out of scope here.
- **QR where a camera exists, a typed code always.** `ZenAddDeviceScreen` draws the QR beside the
  groups on every platform (a phone can scan a desktop); `ZenJoinScreen` takes a
  `ZenQrScannerBuilder` and offers "Scan with Camera" only when the application supplies one. The
  typed field is always there. **Scanner plugin: `mobile_scanner`** (ML Kit on Android, Vision on
  iOS and macOS) — supplied by the application, not by `zen_ui_store`, because its camera permission
  strings belong in the application's own manifest and `Info.plist`, and a Windows or Linux build
  must not link a camera plugin it cannot use. QR drawing uses `qr_flutter` (pure Dart, every platform).
- **The screens never touch storage.** `ZenJoinScreen` hands the decoded key to the application's
  `onKey`, which keeps it in the store key's secure storage and opens the store; a failure there is
  shown on the screen, and the screen keeps nothing.

### What this supersedes, and why

- **"the sync key moved by pairing a device with a code"** (ROADMAP item 9, ADR-073) → **refined.**
  *Why:* the format, its length and what it does and does not defend against were open (plan 0.2).

### Consequence

- `zen_store` exports `ZenPairing`, `ZenPairingOffer`, `ZenPairingError` and `ZenPairingProblem`;
  `zen_ui_store` exports `ZenAddDeviceScreen`, `ZenJoinScreen`, `ZenQrScannerBuilder` and
  `ZenPairingCodeView`, in English and Ukrainian, with a widget and accessibility suite.
- Changing the layout means a new `version` byte; a device reads only the versions it knows and says
  "newer app" for the rest.

### Verification

- Verified: the round trip, wrong length and alphabet, every single-character typo (named group),
  adjacent swaps, scrambled groups, expiry and clock tolerance (`zen_store` suite); the screens'
  flows, lifecycle hiding, no clipboard write, contrast, target size and 200% text.
- **Not verified:** scanning with a real camera on iOS, Android or macOS (the scanner is a seam; no
  `mobile_scanner` build exists yet), a QR code read from a real screen at various brightnesses,
  and the platform keyboards' behaviour with the hidden field on Windows and Linux.

---

## ADR-076 — The shared-folder transport: one directory per device, every file encrypted, Android through the Storage Access Framework

**Date:** 2026-11-14. **Status:** accepted; the Android folder access is **chosen on a desk study and
not yet verified on a device** (see "Verification"). **Refines:** ADR-073 (the shared-folder
transport "decided now and built later"). **Issues:** #210, plan `docs/plans/JZEN-LOCAL-PLAN.md`
unit 2 and spike 0.1.

### Decision

- **A new package, `zen_store_shared_folder`**, pure Dart (so `dart test` runs it), holding
  `ZenSharedFolderSync`, a `ZenSyncTransport` over a folder a sync service of the person's own keeps
  in step. It has no network code and signs in to nothing.
- **Layout.** `<folder>/<device id>/<64 hex>.zen`: one subdirectory per device, named by the store's
  random 128-bit device id, one file per record, named by the hex HMAC-SHA-256 of the record's name
  under a key derived for the purpose. A device **writes only inside its own directory** and reads
  every other; no file ever has two writers, which is the only discipline a file sync service can
  honour (it has no conditional write and no cross-machine lock).
- **A file is a record's whole state**, exactly what `ZenStore.outgoing` produces, so the transport
  moves opaque bytes and the merge stays the store's. Delivery late, twice, out of order, as an
  older version after a newer one, or in part is therefore harmless by construction: a stale state
  merges to nothing, a partial file does not decrypt. **No path in this package picks a winner**;
  the "newest file" is never consulted, only the store's version vectors.
- **Each directory is a whole copy of what its device knows.** A device also writes, into its own
  directory, every record it merged from another, in the state it now holds it (nothing is written
  once the file already holds that state). Without it a record that only its author's directory
  carried would vanish from the folder when that device was removed, and a new device could not
  learn it from the folder. The price is that the folder holds every record once per device. A
  device whose directory is missing from a folder that it had written to (the folder was changed,
  or the directory deleted) sends everything again; if the directory still does not appear after
  that, sync says so (`ZenSyncIssue.other`) instead of refilling it on every pass.
- **Encryption.** `ZSF`, a format byte, a fresh 12-byte nonce, AES-256-GCM ciphertext, the 16-byte
  tag. Plaintext is `<name length: 2 bytes><record name><payload>`, so the collection and the id
  are inside the ciphertext. The key and the file-name key are derived from the 32-byte shared sync
  key with HKDF-SHA-256 under distinct labels. **The file's path (`<device id>/<file name>`) is the
  associated data**, so a file copied under another device, another name or a "conflicted copy" name
  fails to open rather than merging as something it is not. A format byte newer than this version's
  is recognised before decryption and reported as `ZenSyncIssue.newerAppVersion`.
- **What the folder exposes** to whoever stores it: the number of devices (directories), how many
  records each holds (files), their sizes and modification times (so roughly when and how much is
  edited, and by which device). Not a record, a collection name, an id, a field, or a device's name.
  Sizes follow payload sizes, so a very large or very small record is distinguishable from the
  rest; padding is not done.
- **Bad files are skipped, never merged, never fatal.** An unreadable file is named in
  `ZenSyncReport.problems` (kept on `lastReport`, emitted on `reports`), the rest are merged, and
  the file is read again on the next pass because it is only fingerprinted (size and modification
  time) after it merged. A name that is not exactly 64 hex characters and `.zen` is ignored — a
  temp file, Dropbox's `(conflicted copy ...)`, Syncthing's `.sync-conflict-...`, OneDrive's
  `-HOSTNAME`, Google Drive's `(1)`, a copied directory — and silently, since a service writing
  these is behaving normally. A copy that keeps an exact-looking name cannot be newer than its
  writer's own file and fails the path-bound decryption anyway.
- **Writes** are temp-file-then-rename (`.<name>.<random>.tmp`, ignored by readers). Change detection
  is polling (default 15 s) plus the folder's watcher where the platform has one (debounced); the
  watcher only brings a poll forward, because it misses what happened while the app was not running.
- **Status.** The statuses a person can act on are named in `ZenSyncIssue` (new: `noFolder`,
  `folderUnreachable`, `accessRevoked`, `notPaired`, `newerAppVersion`), each with an en and uk
  message in `ZenSyncStatusBanner`. A device with no sync key reports `notPaired` and touches
  nothing.
- **Folder access is an interface, `ZenFolderAccess`**, with a `dart:io` implementation
  (`ZenDirectoryAccess`) for the desktop and a seam for Android, where a folder chosen through the
  Storage Access Framework is a `content://` tree `dart:io` cannot open.
- **Spike 0.1 (desk study), Android: use `saf_util` (listing, `mkdirp`, `rename`, `delete`,
  `hasPersistedPermission`, the picker) with `saf_stream` (`readFileBytes`, `writeFileBytes` with
  `overwrite`), behind `ZenFolderAccess`, rather than our own Kotlin.** Both are by one
  organisation, BSD-3, maintained (releases 2026-09 and 2026-10), Android-only plugins with no
  further dependencies, and between them cover every operation the transport needs. The other
  candidates were `docman` (maintained but last released 2025-01), `saf` (broader, one maintainer,
  releases 2026-08) and `shared_storage` (discontinued). Our own Kotlin stays the fallback if the
  verification below finds a missing guarantee. Two Android facts shape the adapter: SAF cannot
  rename over an existing document, so `write` there writes a temp document, deletes the target,
  and renames (a reader may briefly see no file, which the transport already treats as "not
  delivered yet", never as a deletion); and a listing's modification times come from the provider,
  which is why the fingerprint pairs it with the size.
- **The Android adapter is not in this package.** It needs Flutter and the two plugins, which
  would take this package off the Dart VM; it is a small package or part of the application that
  implements `ZenFolderAccess` (and the folder picker and `accessRevoked` detection through
  `hasPersistedPermission`), added when a device is available to verify it.

### What this supersedes, and why

- **"`zen_store_shared_folder`, planned"** and **"On Android the folder is reached through the
  Storage Access Framework"** (ADR-073, Decision) → **built, and refined:** the choice of plugin is
  now made (`saf_util` + `saf_stream`) and the adapter sits behind an interface. *Why:* the
  transport's logic is the part that can lose a person's edit, so it must be testable on a laptop
  with a fake sync service; only reaching the folder differs per platform.
- **"A device writes only its own files and reads everyone else's"** (ADR-073) → **kept, with one
  addition:** a device also copies, into its own directory, what it merged from others. *Why:* the
  alternative loses data that exists in no other file the moment a device is removed, which the plan
  names a case to survive. One writer per file still holds.

### Consequence

New: `client/zen_store_shared_folder` (workspace member), five `ZenSyncIssue` values and their
strings in `zen_ui_store`. Not decided here: pairing and how the sync key reaches a device (unit 3),
choosing the transport from `ZEN_PLATFORM` (unit 4), the Android adapter. **Verification:** the
package's suite runs on the host, including a lazy sync-service fake that delays, reorders,
duplicates, truncates and hands back older versions of files and writes conflicted copies, with three
devices converging under all of it, a delete against an unseen edit surfacing as a conflict, and no
plaintext on disk. **Not verified:** any real sync service (Syncthing, Dropbox, OneDrive); anything
on an Android device (spike 0.1's "done when" needs a real device and a real sync app and is open,
as is whether a SAF grant survives a restart); the `Directory.watch` behaviour on Windows and Linux
(tests ran on macOS); scale (every file is re-listed each poll and only changed ones are read, but a
folder with many thousands of records was not measured).
## ADR-075 — The store key is `zen_store_key`'s `ZenDeviceStoreKey`, on every platform, and is never made over existing files

**Date:** 2026-11-14. **Status:** accepted.

### Decision

- **A new package, `zen_store_key`**, holds `ZenDeviceStoreKey`: the 256-bit key `zen_store` encrypts
  its files with, made once, kept by `flutter_secure_storage` ^10.3.1 (Keychain on iOS/macOS,
  Keystore-wrapped on Android, Credential Manager on Windows, libsecret on Linux). Every Local
  application depends on it. It replaces `ZenKeychainStoreKey` (the name said Keychain, and three of
  the five platforms have none), which is removed from `zen_store_cloudkit`.
- **`load` takes the store's data directory.** A missing key beside a directory that already holds
  files is an error, never a new key. Every other failure is an error too: unreadable secret
  storage, a stored value that is not 32 bytes, a key that cannot be written, no secret service.
- **`protectDirectory` stays Apple-only**, now `ZenDataProtection.protectDirectory` in
  `zen_store_cloudkit`, same channel and behaviour (false on macOS and where the plugin is absent).
- **Android is configured `resetOnError: false`.** iOS and macOS keep `unlocked_this_device`.

### What this supersedes, and why

- **"`ZenKeychainStoreKey` ... in `zen_store_cloudkit`"** (ADR-065, ADR-073 table) → **moved and
  renamed.** *Why:* ADR-073 gives Android, Windows and Linux the same Local mode, so the key cannot
  live in an Apple-only plugin package.
- **"The key lives in the Keychain, this device only, readable only while the device is unlocked"**
  (ADR-065) → **refined per platform** (spike 0.4 below): the guarantee is the strongest each
  platform offers, not one sentence for all.

### Spike 0.4 — what the plugin sources show

Read from `flutter_secure_storage` 10.3.4 and its Linux 3.0.3 and Windows 4.2.2 implementations;
**nothing here was run on a device.**

| | Where the value lives | "This device only" | When it fails |
|---|---|---|---|
| iOS, macOS | Keychain, `unlocked_this_device` | yes, and readable only while unlocked; not backed up | unchanged |
| Android | AES-GCM value in the app's private storage, wrapped by a non-exportable Keystore key | the wrapping key never leaves the device, so a restored backup cannot unwrap it; **not** bound to the screen lock (readable after first unlock) | **default `resetOnError: true` answers a Keystore failure by deleting every stored value and returning success**, so the key vanishes and a new one would be made. Set to `false`; the failure then reaches `load` as an exception |
| Windows | a `.secure` file under `%APPDATA%` (Roaming), AES-GCM, its 16-byte key in Credential Manager (`CRED_PERSIST_LOCAL_MACHINE`) | the file is useless on another machine; per user, not per unlock | **`read` returns `null` for any failure** (credential unreadable, file damaged, decrypt fails), indistinguishable from "never written"; and a credential of the wrong size is deleted and replaced, orphaning the file. Hence the directory check above |
| Linux | one JSON entry in the default libsecret collection (GNOME Keyring, KWallet, or the portal in a sandbox) | as strong as the unlocked login keyring; per user | no secret service or a failed call throws a `Libsecret error`; a locked keyring throws `KeyringLocked`; both surface as exceptions and `load` fails. No file fallback exists in the plugin |

Consequences for applications: Android must not let the app's preferences into Auto Backup
(`android:allowBackup="false"` or an exclusion), or a restored install fails loudly with data it
can no longer open; a Linux build needs `libsecret-1` and a keyring service, and an install
without one cannot open the store at all, which is a message to show, not a key to make elsewhere.
Recovery from a lost key is to erase this device's copy and sync again from the others.

### Consequence

- iOS and macOS behave as before on every success path. One failure path is new: a device whose
  store files exist but whose Keychain item does not (a restore, a Keychain reset) now fails to open
  instead of silently making a key that can never decrypt them.
- Unverified: real Android, Windows and Linux devices (Keystore failure, Credential Manager
  removal, no secret service); the table is from source reading. `zen_store_key`'s suite pins this
  class's answer to each outcome a plugin can give, with a fake storage.
- Applications adopt it with `ZenDeviceStoreKey.load(dataDirectory: directory)`.

---

## ADR-074 — The cleanup deletes registry versions itself; no Artifact Registry cleanup policy

**Date:** 2026-11-13. **Status:** accepted, **not yet verified in a real environment** (see
"Verification"). **Supersedes:** the registry-policy half of ADR-064 and the policy mechanics of
ADR-068; the revision and local-Docker parts of ADR-064 and ADR-068's pins stand. **Issues:** #177,
#173.

### Decision

- **`deploy-cleanup.py` deletes the versions it selects, in the same run, and arms no cleanup
  policy.** The selection is the one the policy expressed — keep the newest `CLEANUP_KEEP_VERSIONS`
  per package, keep every version tagged `zen-pin-` or `zen-hold-`, expire versions tagged with a
  `CLEANUP_TAG_PREFIXES` prefix and untagged versions older than `CLEANUP_IMAGE_DAYS` — computed
  from a fresh listing on every run. What `simulate` used to *predict* is now the *plan* the run
  carries out. Each deletion is `gcloud artifacts docker images delete <package>@<digest>
  --delete-tags --quiet`, one version per call, so a failure names its version.
- **Pins first, then the plan, then the hazard check, then deletion, then the listing again.** The
  pin step of ADR-068 runs unchanged before anything is selected. A plan that contains a digest a
  revision or job needs deletes nothing at all (fail closed), as does a consumer whose image is
  already gone or a consumer list that cannot be read. The run prints the versions before, the plan,
  each deletion, and the versions after: the before/after listing is the evidence, in the run's own
  output.
- **Parent before child, and only when every parent goes.** Every version's manifest is read
  (`docker buildx imagetools inspect --raw`), not only the tagged ones, because an index whose tag
  has moved is untagged and still lists its children. A child is planned only when every parent
  that lists it is planned too, and is deleted after them; a failed parent deletion skips its
  children in that run. **A manifest that cannot be read deletes nothing in that run**: the
  simulation's "upper bound" was the safe direction for a report and is the unsafe one for an
  action.
- **An attachment leaves only with its target.** A version whose manifest has a `subject` (an OCI
  referrer: cosign v3's `application/vnd.dev.sigstore.bundle.v0.3+json` signatures and SBOM
  attestations, buildx attestation manifests) is never planned on its own; the registry deletes
  an attachment when it deletes the target. A version tagged `sha256-<hex>.sig|.att|.sbom` (the
  tag scheme of cosign before v3) is treated the same way, as attached to `sha256:<hex>`, deleted
  after its target in the same run and never before. `sha256-` is removed from the default
  `CLEANUP_TAG_PREFIXES`, and a supplied prefix that would match it is refused. A kept image keeps
  its signature, so `cosign verify` of a running or rollback image keeps working.
- **Transition: the policies this script created are removed.** On a repository whose cleanup
  policies are all jZen's own (rule names beginning `zen-`), the run deletes them
  (`gcloud artifacts repositories delete-cleanup-policies`) before it deletes any version, so two
  deleters with different models never act on one repository. A policy with any other name is the
  operator's: the registry step reports it and deletes nothing, and the operator either removes it
  or opts out with `CLEANUP_REGISTRY=off`. There is no staging run: nothing long-lived is armed, so
  there is nothing for a first run to stage. `CLEANUP_DRY_RUN=1` prints the same plan and the pins it
  would add and release, and changes nothing anywhere.
- **Failure stays loud** (ADR-064): a failed deletion is reported per version, the remaining
  independent ones proceed, and the step exits non-zero with "the deploy itself succeeded";
  `CLEANUP_ON_FAILURE=warn` reports the same and exits 0. A failed revision step still skips the
  registry step.

### What this supersedes, and why

- **"then the Artifact Registry cleanup policy, armed idempotently"**, **"The registry policy is a
  Keep rule plus two Delete rules"** and **"Arming takes two runs, and the registry is the memory"**
  (ADR-064, Decision) → **reversed: the script deletes; nothing is armed.** *Why:* the registry's
  evaluator never acted on `jzen`. With the policy in real mode from 2026-10-23, in dry run from
  2026-11-06 and under diagnostic thresholds from 2026-11-11, not one `BatchDeleteVersions` entry by
  the Artifact Registry service agent exists for `jzen`, while a probe repository in the same project
  and region was evaluated and cleaned exactly per an identical policy. The one difference between
  the two that the investigation did not rule out is content: `jzen` and its digest-for-digest copy
  (also never evaluated) carry cosign v3 sigstore-bundle attachments, the probe carries none. Whatever
  the evaluator's reason, it is Google's, undocumented and asynchronous, and cleanup that may never
  happen is not a bound. A plan executed in the run is deterministic, testable against stubs, and
  shows its own before/after listing.
- **"Select untagged versions by hand → a date cutoff with a Keep rule, applied by the registry
  itself. *Why:* parent and child versions are ordered by the registry, not by a script piping
  deletes to `sh`"** (ADR-064, What this supersedes) → **reversed, with the reason answered.** The
  hand prune that half-failed did not know which index listed which image. This plan reads every
  manifest, deletes parents before children and stops when it cannot read one; nothing is piped to a
  shell, and every deletion is one argument list.
- **"Tagged versions are matched by tag prefix (commit-SHA hex digits and cosign's `sha256-`)"**
  (ADR-064) and the matching comment on `DEFAULT_TAG_PREFIXES` → **reversed.** *Why:* cosign v3
  (the version `task doctor` accepts) writes signatures and attestations as OCI referrers, not as
  `sha256-*` tags, so the prefix matched nothing; and where it did match (cosign before v3) it
  expired a signature on its own clock, independently of the image it signs, which breaks
  verification of a kept image.
- **"the policy gains a Keep rule on tag prefixes `zen-pin-` and `zen-hold-` … a pin holds however
  old the image is and whenever the registry next evaluates"**, **"Transition from an active
  policy"** and **"Parent and child … Nothing safety-critical rests on the parent rule"** (ADR-068,
  Decision) → **changed.** Pins and holds still protect, now as an exclusion in the plan rather than
  a Keep rule the registry applies; the transition is the removal above; and the parent rule is now
  safety-critical, which is why an unreadable manifest deletes nothing. Everything else in ADR-068 —
  consumers are every revision and job in the project and region, add before release after, a new
  consumer is pinned before it exists, the release grace — stands unchanged.

### Consequence

`task test:scripts` covers it against stub `gcloud` and `docker` that keep state: the plan deletes
what the old model would have expired and nothing else; a pinned, held or newest version is never
deleted; a parent is deleted before its children and a child of a surviving parent is not deleted;
an untagged index shields its children; an attachment is never deleted on its own; an unreadable
manifest, a hazard, a missing consumer image or an unreadable consumer list delete nothing; a
foreign cleanup policy blocks deletion and jZen's own are removed first; a failed parent deletion
skips its children and makes the step fail; `--dry-run` changes nothing; a rerun deletes nothing
more.

### Verification, and what is not claimed

Not established until run on `jzen-prod` / `europe-central2` / `jzen`: that `gcloud artifacts docker
images delete --delete-tags` deletes an image index without its children and refuses or cascades as
modelled; that deleting a target removes its sigstore and attestation attachments; and the
before/after listing of a real run. The operator runs `CLEANUP_DRY_RUN=1` first and then the real
cleanup (the `deploy` skill: commands are prepared, not run). The throwaway repositories
`zen-cleanup-probe` and `zen-cleanup-copy` are deleted afterwards. Remaining limitations: a consumer
nobody lists and nobody holds; an operator pointing a consumer at an image between a run's listing
and its deletions without pinning it first.

---

## ADR-073 — A serverless jZen application is a *Local* application, and its sync transport follows the platform

**Date:** 2026-11-06. **Status:** accepted. **Refines:** ADR-065 (light applications), ADR-072
(the application taskfile and `ZEN_SYNC`).

### Decision

- **The mode is called jZen Local; an application in it is a Local application.** It is what
  ADR-065 called *light*: the client tier alone, its data in `zen_store` on the person's own
  devices, no server and no sign-in. Package names do not change (`zen_store`, `zen_store_cloudkit`,
  `zen_ui_store`, `zen_ui_lock` never carried the word); the documents do.
- **A Local application runs on every native target.** Its core — `zen_store` (storage, encryption,
  per-field merge, conflicts), `zen_ui_store` and `zen_ui_lock` — is pure Dart or plain Flutter and
  was never Apple's. What was Apple's is one transport and one key store, and those are now per
  platform:

  | `ZEN_PLATFORM` | Release sync transport | Store key kept in |
  |---|---|---|
  | `ios`, `macos` | CloudKit (`zen_store_cloudkit`, iOS 17 / macOS 14) | Keychain (`ZenKeychainStoreKey`) |
  | `android`, `windows`, `linux` | a folder the person chooses (`zen_store_shared_folder`, planned) | the platform's secure storage |
  | `web` | — a Local application does not build for the web | — |

- **The transport is chosen at compile time from `ZEN_PLATFORM`**, which every build already
  carries (STANDARDS "Client config is compile-time"). A release build names no transport of its
  own; the platform decides it. `ZEN_SYNC` stays only as the development override from ADR-072:
  `folder` is the `ZenFolderCloud` emulator, and `cloudkit` is accepted and means what an Apple
  build does anyway.
- **No web build.** The web has no durable place for an encrypted store that the browser will not
  empty, no secure key storage, and a persistent folder only in Chromium browsers. A Local
  application exists to work offline on the person's own device; a web build that cannot is not
  one.
- **The shared-folder transport, decided now and built later, in this order after CloudKit:**
  - **The person chooses a folder that a sync service of their own keeps in step** — Dropbox,
    OneDrive, Google Drive, Nextcloud, Syncthing, iCloud Drive on Windows. The application signs in
    to nothing; the service the person already runs moves the files. There is no OAuth client, no
    provider SDK and no provider review.
  - **Each device writes only its own files** and reads everyone else's. A file sync service has
    no conditional write and no lock that holds across machines, so two devices writing one file
    produce a "conflicted copy" or a silent overwrite. With one writer per file neither can happen;
    combining devices is the per-field merge `zen_store` already does, and real conflicts still go
    to the person. This is why `ZenFolderCloud`, which relies on a file lock on one machine, is not
    this transport and stays development-only.
  - **Everything in the folder is encrypted by `zen_store`** with a sync key the devices share:
    the service storing the folder sees ciphertext. The sync key reaches a new device by **pairing**
    — a code shown on a device that already has it, scanned on the new one — not by an account. A
    person who loses every paired device loses the key, as with iCloud Keychain under CloudKit.
  - On Android the folder is reached through the Storage Access Framework, on desktop through the
    system folder picker, and the grant is kept across launches.
- **Prudent Local is the first Local application**, built for every row of the table in turn:
  iOS and macOS on CloudKit first, then the shared-folder platforms once the transport exists.

### What this supersedes, and why

- **"A jZen application may be *light*"** and every use of *light application* (ADR-065; README,
  ARCHITECTURE, MANIFESTO, BLUEPRINT, STANDARDS, ROADMAP, the package READMEs) → **renamed: a
  Local application.** *Why:* "light" promised a smaller jZen everywhere, while what shipped was
  serverless only on Apple's platforms. "Local" names what the mode is — the data lives on the
  person's devices and the application works without a network — and holds whichever transport
  a platform uses.
- **"Its targets are iOS 17 and macOS 14 and later"** (ADR-065, Decision) → **changed: those are
  the CloudKit transport's targets, not the mode's.** *Why:* the requirement comes from
  `CKSyncEngine`; nothing else in the mode needs an Apple platform, and stating it as the mode's
  target turned one transport's limit into the framework's.
- **"`ZEN_SYNC` is `folder`, `cloudkit` or unset"** as the way an application picks its transport
  (ADR-072, Decision) → **refined: the release transport follows `ZEN_PLATFORM`; `ZEN_SYNC` is a
  development override.** *Why:* a define every release build must remember to set is a define
  some release build will forget, and the platform already determines the only correct answer.

### Consequence

Documents only: every *light* in the README, ARCHITECTURE, MANIFESTO, BLUEPRINT, STANDARDS,
ROADMAP, CLAUDE.md/AGENTS.md, `Taskfile.app.yml` comments and the four packages' READMEs, pubspecs
and doc comments now reads *Local*; accepted ADRs and released changelogs keep the word. **Not
built yet**, and listed in ROADMAP item 9: `zen_store_shared_folder` with its pairing; a key store
for Android, Windows and Linux; transport selection from `ZEN_PLATFORM` in code (applications
still read `ZEN_SYNC` themselves, as ADR-072 left them); and a refusal of `ZEN_PLATFORM=web` for an
application with no server in `Taskfile.app.yml`.

---

## ADR-072 — The application taskfile runs and builds a light application, with its sync transport baked in

**Date:** 2026-11-06. **Status:** accepted. **Refines:** ADR-065 (light applications), ADR-046
(the tasks an application includes).

### Decision

- **`run:client` runs an application with no server.** Whether there is one is a fact of the
  tree — a server pom at `APP_SERVER_MODULE`, the test `deps:server` and `generate:api` already
  use — not a flag. With none, the `/api/v1/health` check and the CORS check do not run and no
  `ZEN_API_URL` is baked in. An application with a server behaves exactly as before.
- **`ZEN_SYNC` and `ZEN_SYNC_FOLDER`** reach `run:client`, `build:runners` and
  `build:runners:release` as compile-time defines (STANDARDS "Client config is compile-time").
  `ZEN_SYNC` is `folder`, `cloudkit` or unset; any other value fails the task, and `folder`
  without a folder fails it too — an app that read an unknown value would fall back to whatever
  its own code defaults to, and nobody would see which transport it ran.
- **`DART_DEFINES`** passes an application's own `KEY=VALUE` pairs to the same three tasks; an
  entry that is not `KEY=VALUE` fails the task.

### What this supersedes, and why

- **"Run the Flutter application, pointed at a local backend"** (`run:client`, ADR-046) →
  **refined: pointed at a local backend if the application has one.** *Why:* the task refused to
  start an application with no backend at all ("No backend answering"), so the first light
  application could not be launched through the framework's own task.
- **"a macOS build and a simulator build pointed at one folder sync as two devices"** (ADR-065,
  the `ZenFolderCloud` bullet) → **refined: through a folder the sandboxed macOS app can reach.**
  *Why:* a sandboxed macOS app — Flutter's default — reaches only its own container. The folder
  is one inside it (`~/Library/Containers/<bundle id>/Data/...`), which the simulator app, a plain
  process on the Mac, reaches too; or the macOS Debug entitlements carry a read-write exception
  for it. ADR-065 stated the shared folder without that condition.

### Consequence

Verified against a throwaway application with no server, including this file, with a stub
`flutter` that prints its arguments: `run:client` passes `ZEN_PLATFORM`, `ZEN_SYNC`,
`ZEN_SYNC_FOLDER` and the application's defines and no `ZEN_API_URL`; an unknown `ZEN_SYNC`,
`folder` without a folder, and a malformed `DART_DEFINES` entry each fail; with a server pom
present and no server running the task still stops at the health check; `build:runners` passes
the defines to the macOS and iOS-simulator builds. **Not verified here:** two real builds syncing
through a folder inside a macOS app container — the first light application is that test.

---

## ADR-071 — An applied Flyway migration is append-only, comments included

**Date:** 2026-11-01. **Status:** accepted.

### Decision

- A versioned migration (`V<n>__*.sql`) that has reached `main` is never edited: not its SQL, not a
  comment, not its whitespace or line endings. A correction, or a note about a later change, goes in
  a new migration, in Java code, or in documentation.
- `task verify:migrations` (`scripts/verify-migrations.py`) fails when a `V*` file present on
  `origin/main` differs from its base copy or is deleted. It runs in `task test` and in CI, which
  checks out full history so the base ref exists. `R__*` repeatable migrations are exempt. The one allowed edit is restoring text the file had
  earlier in the base history, which is how a bad edit already on `main` is undone.
- `V200__init_rate_limit.sql` is restored byte for byte to its text before #155 (Flyway checksum
  1259129914). The `'auth_confirm'` bucket is documented on `RateLimitRule`, not in the migration.

### What this supersedes, and why

- Nothing earlier forbade it; BLUEPRINT "Persistence" ("Flyway is the single migration authority") said
  who applies migrations, not that applied files are frozen. *Why:* Flyway stores a CRC32 of each applied file's
  text and refuses to start on a mismatch. #155 added one word to a comment in V200; the schema was
  identical, yet a consumer database that had applied the old text failed its migration with
  "Migration checksum mismatch for migration version 200" and its deploy stopped. A comment looks
  free to change and is not; the only reliable defence is a gate, since review does not see a
  checksum.

### Consequence

Rewording a comment in an applied migration now fails CI. Repairing a database that already applied
an edited file (`flyway repair`) stays the consumer's decision and is not made by the framework.

---

## ADR-070 — The demo restricts native backend sockets and launches without device discovery

**Date:** 2026-10-30. **Status:** accepted.

### Decision

- `zen_demo_client` installs an application-owned native HTTP connection policy before
  constructing clients. Only the compile-time backend origin is allowed, with checked public
  addresses or explicitly configured loopback. DNS answers, redirects, proxies and WebSocket
  upgrades cannot introduce another destination. TLS keeps hostname and certificate validation.
- Native launch selects built-in/USB devices only, bypasses enumeration for an explicit desktop
  target, and disables debugger Bonjour advertising. Wireless debugging is outside this demo's
  launch path. `ZEN_MODE` selects debug, profile or release through the same task.
- Debug retains JIT and a loopback debugger listener; AOT Profile retains its profiler listener
  without JIT; Release has neither listener entitlement nor debugger-attachment entitlement.
  Ordinary Android INTERNET access is declared in the main manifest for every build mode.
- Source and signed-artifact checks guard capabilities and reviewed Apple plugin versions. The
  runtime connection policy belongs to this demo, not every framework consumer: a light app's
  CloudKit sync is a separate product capability and must not inherit this restriction.

### What this supersedes, and why

- **"The client talks to one server, and it is ours"** (STANDARDS, "The client talks to one
  server") → **refined for the demo:** the origin and resolved destination are now checked at
  socket creation. *Why:* static dependency/URL checks alone cannot stop a redirect or a public
  hostname resolving to a local device. A configurable private LAN destination is no longer an
  acceptable demo backend; local development uses same-machine loopback instead.
- **"one attached device is used without asking; several produce a numbered menu"** (scripts
  README, "pick-device.py") → **refined:** attached means built-in/USB, with no wireless search.
  *Why:* the prior Flutter enumeration enabled a confirmed discovery path before the application
  even launched. It is not evidence that this path caused the macOS dialog in issue 199.

### Consequence

Backend access remains compile-time configured. Local development and local debugger/profiler
attachment remain supported; denying unnecessary Local Network access does not gate backend
requests. Socket, TLS and configuration regression tests accompany the change. The investigation
and its explicit limits are in [the network audit](../security/zen-demo-network.md): the historical
macOS dialog has not been attributed, a clean-state permission test remains outstanding, and
`HttpOverrides` does not constitute an OS firewall or intercept native plugin/engine sockets.

---

## ADR-069 — `verify-modules.py` requires Python 3.11, the one script above the 3.9 floor

**Date:** 2026-10-30. **Status:** accepted.

### Decision

- `scripts/verify-modules.py` refuses to run on Python older than 3.11 (`MIN_PYTHON`, checked in
  `main`). On an older interpreter it prints why and how to fix it and exits non-zero.
- Every other script keeps the 3.9 floor. `task doctor`, `scripts/README.md` and the CI Python
  version are unchanged; the Taskfile summary of `verify:modules`, `scripts/README.md` and STANDARDS
  "Scripting" name the exception.
- `_parse_pom` also refuses any `pom.xml` that declares a DOCTYPE before an entity is expanded, so
  the protection does not depend on the interpreter alone. The fixture tests lower `MIN_PYTHON` so
  that refusal is still exercised on 3.9.

### What this supersedes, and why

- **"Python is floored, not pinned: `>= 3.9`"** (STANDARDS "Scripting", ADR-032) → **refined:** one
  script is above the floor. *Why:* it parses `pom.xml` files from a branch nobody has reviewed yet,
  and the XML parser bundled with Python 3.10 and older expands nested entities without a limit
  (a few hundred bytes can exhaust memory) and is the version range a static scan flags. The 3.9
  floor exists so the dev-loop scripts run on a Mac with only Xcode's tools; a gate that cannot
  trust its input is not worth that, and it fails loudly rather than skipping.

### Consequence

- `task test` (which runs `verify:modules` first) fails on a machine whose `python3` is the Xcode
  one, with a message naming the fix. CI does not run this gate today, so it is unaffected.
- `task test:scripts` passes on 3.9 through 3.14; the gate itself ran green on 3.14 and was
  confirmed to refuse on 3.10.

## ADR-068 — An image a revision or job needs is protected by a pin tag the registry policy keeps

**Date:** 2026-10-29. **Status:** accepted, **not yet verified in a real environment** (see
"Verification"). **Supersedes:** the count-and-age protection in ADR-064's registry policy; the rest
of ADR-064 stands. **Issue:** #177 (blocks #173).

### Decision

- **Protection lives on the image, not in a count.** A Cloud Run revision is not a reference
  Artifact Registry respects, and "the newest N versions" only moves when something is pushed, so a
  quiet service ages out of its own window while still serving. Every digest that a consumer needs
  is tagged `zen-pin-<digest>`; the policy gains a Keep rule on tag prefixes `zen-pin-` and
  `zen-hold-` (rule `zen-v2-keep-pinned`, `POLICY_REVISION` v2). A Keep rule outranks every Delete
  rule, and a tagged version is outside the untagged Delete rule, so a pin holds however old the
  image is and whenever the registry next evaluates. Neither prefix can match a Delete prefix, and
  a user tag prefix that would match one is refused.
- **Consumers are every Cloud Run revision and job in the project and region** that names an image
  in this repository, not only the service being cleaned: a job (`zen-demo-migrate`) and other
  services pull from it too. A job names a tag or a digest; a tag is resolved to the digest in the
  registry. A consumer that cannot be listed fails the step (fail closed); a consumer whose image is
  already gone is named and blocks arming.
- **Add before, release after.** Pins are added before the policy is staged, armed or left armed;
  a failed pin fails the run, arms nothing, and puts an enforcing policy into dry run. A pin is
  released only when no consumer needs the digest, its version is older than a day (a cleanup
  beside a deploy cannot undo that deploy's pin), and nothing else failed to resolve. A shared
  digest is released only when the last consumer is gone.
- **A new consumer is pinned before it exists.** `deploy:cloudrun` runs `deploy-cleanup.py pin`
  right after `docker push`, before the migration job or the service is pointed at the image;
  `task zen:deploy:pin PIN_IMAGE=…` is the same step for an application's deploy and for an
  operator pointing a consumer at an image by hand. A consumer the cleanup cannot see (another
  project or region, GKE, a puller) is protected by `PIN_HOLD=<name>` → `zen-hold-<name>`, which
  the cleanup never removes.
- **Parent and child.** The image Cloud Run runs is untagged, a child of the tagged index, and the
  registry does not delete an image a surviving parent lists. The simulation reads each tagged
  manifest (`docker buildx imagetools inspect --raw`) and reports what would expire over the
  registry's *successive* runs: a child is reported only when every parent it has would go too, and
  a pinned child outlives an expired parent. If a manifest cannot be read the list is an upper
  bound and says so. Nothing safety-critical rests on the parent rule: a needed digest is pinned
  itself.
- **Transition from an active policy.** A policy of an older shape that is enforcing is replaced by
  the new one *in dry run*, after the pins exist; the next run arms it. Enforcement pauses for one
  run and never continues without protection. A pin also protects under the old policy, since a
  pinned version is tagged and its tag matches no old Delete rule.

### Consequence

`task test:scripts` covers it against stub `gcloud` and `docker` and against an independent model of
the registry's evaluation (Keep outranks Delete, newest-N per package, parent shielding, repeated
asynchronous runs): a retained revision's image survives 160 days and thirty newer pushes; the same
scenario without the pin rule loses it; a manual rollback, an old serving revision, a job naming a
tag or a digest and another service's revision are protected; a shared digest is released only after
its last consumer; a failed pin, an unreadable job list, an image already gone and a failed release
do not arm or advance; reruns change nothing.

### Verification, and what is not claimed

The stub's JSON shapes and the model's semantics are not Artifact Registry. **Not established until
run on a real repository** (`jzen-prod` / `europe-central2` / `jzen`): that `gcloud artifacts docker
tags add` accepts an untagged child digest; that a Keep rule with `tagPrefixes` and `tagState`
behaves as modelled; the shape of `gcloud run jobs list` and of revision `imageDigest`; that
`docker buildx imagetools inspect --raw` reads the registry's manifests; and the registry's actual
dry-run result after its documented delay. `scripts/README.md` carries the procedure. Remaining
limitations: a consumer nobody lists and nobody holds; a pin is a tag per digest until released;
registry evaluation is Google's and asynchronous; cosign signatures and Binary Authorization
attestations are not consumers of a running image and are not pinned.

---

## ADR-067 — Pause action message expiry during interaction

**Date:** 2026-10-29. **Status:** accepted.

### Decision

Action messages expire after four seconds on both platform styles. Pointer hover, a held
pointer and keyboard focus pause the countdown, which resumes with the remaining time.
When accessible navigation is enabled, action messages remain until dismissed, acted on,
or replaced, giving assistive technology users time to reach the action.

### What this supersedes, and why

- **"A message with an action does not time out"** (ADR-060, `showZenMessage`) →
  **changed.** *Why:* an action message can otherwise remain visible indefinitely after
  navigation; pausing interaction and preserving the accessible-navigation behavior keep
  the action usable.

### Consequence

Messages still offer the action and manual dismissal; navigation does not reset their timer.

---

## ADR-066 — Auth email links carry a one-time hash through an app-owned confirmation page

**Date:** 2026-10-27. **Status:** accepted. **Refines:** ADR-018, ADR-019.

### Decision

- Signup-confirmation and password-recovery emails link first to the application's
  `/auth/confirm` route using Supabase's `.SiteURL` and `.TokenHash`. The app owns the visible host;
  a provider-hosted confirmation URL is not included in the message.
- `GET /auth/confirm` validates the one-time hash's type and the exact-match-allowlisted `next`
  target, then renders an explicit Continue link. It does not call GoTrue, so email scanners and
  link previews cannot spend the hash. Responses use `no-store` and `no-referrer`.
- The client submits the hash once to `POST /api/v1/auth/confirm`. The server permits only
  `signup` and `recovery`, verifies with GoTrue `/verify`, and issues the ordinary jZen session.
  Verification is never retried because the hash is single-use. A dedicated rate-limit bucket
  protects this unauthenticated endpoint; browser requests must be same-origin and the endpoint is
  not CSRF-exempt.
- The allowlisted `next` target is checked before an email is sent and again before the Continue
  link is rendered. A refused target is neither reflected nor used. Native apps use the same
  exact-match `auth.redirect-uri` / `auth.redirect-uris` policy.
- Supabase email templates are installed in each hosted project by its operator. The repository
  ships neutral reference templates and a setup checklist; the hosted project does not load
  `supabase/config.toml`. Each confirmation type has one template and signup/recovery requests do
  not select a language, so localized variants belong inside that template.
- The legacy fragment exchange remains available until links already sent with
  `{{ .ConfirmationURL }}` expire. It is compatibility behavior, not the template flow for new
  messages.

### What this supersedes, and why

- **ADR-018's implicit fragment flow as the primary confirmation/recovery flow** → **replaced for
  newly issued email links, retained for existing messages.** *Why:* the fragment carried live
  access and refresh tokens through email clients and native custom schemes. A one-time hash can be
  consumed by the app's backend only after an explicit Continue action and produces a normal
  server-owned cookie session.
- **ADR-019's exact-match redirect policy** → **kept and applied at both email creation and
  confirmation hand-off.** *Why:* the app-owned confirmation page adds a hop but does not make a
  client-selected destination trustworthy.
- **The deployment checklist's assumption that the email's provider redirect directly opens the
  app** → **replaced by a dashboard-installed Supabase template and `/auth/confirm`.** *Why:*
  hosted Supabase projects do not consume the repository's local configuration, and provider
  defaults can otherwise send a production email to localhost.

---

## ADR-065 — A jZen application may be *light*: client only, data encrypted in `zen_store`, synced through CloudKit, conflicts settled by a person

**Date:** 2026-10-24. **Status:** accepted. **Refines:** ADR-001 (framework libraries, applications
under `apps/`), STANDARDS "The client talks to one server".

### Decision

- **A light application is the client tier alone.** It has no `<app>_server`, no `<app>_admin`, no
  `zen_transport`, no `zen_identity` and no sign-in. It assembles the client packages that never
  needed a server (`zen_core`, `zen_ui_widgets`, `zen_ui_navigation`) and keeps its models in
  `.proto`, as every jZen application does. Its targets are **iOS 17 and macOS 14** and later: the
  sync below is Apple's, and `CKSyncEngine` starts there.
- **`client/zen_store`** (pure Dart) is the persistence a light application has instead of a
  backend. It stores proto messages by collection and id, answers every call with a `ZenResult`
  (the shape `ZenClient` returns, so a repository written against one can be pointed at the
  other), and works entirely offline; sync is a transport plugged into it.
- **Protection is the framework's, on by default, for every light application** — not a choice an
  application makes because its data happens to be financial.
  - **On the device, AES-256-GCM.** No database: the store is a set of encrypted files in the
    directory the app gives it (Application Support) — `device.id`, `meta.zen` and the records
    sharded by a hash of their name into `records/00.zen` … `records/3f.zen`. Each file is
    encrypted whole with a 256-bit key and a fresh nonce, the file's own name bound in as
    associated data so files cannot be swapped; a write rewrites only its shard, atomically
    (temporary file, flush, rename). A file that fails to decrypt — wrong key, damage, tampering —
    stops the open, and nothing is written over it.
  - **The key lives in the Keychain**, this device only, readable only while the device is
    unlocked (`zen_store_cloudkit`'s `ZenKeychainStoreKey`). `zen_store` itself takes the key as
    bytes, so it stays pure Dart; it never stores it.
  - **On iOS the directory is also given Data Protection `complete`**, Apple's strictest class (the
    default for app files is the weaker "until first unlock"): unreadable while the phone is
    locked. macOS has no such class for app files, which is why the encryption above is the
    package's and not the operating system's.
  - **In iCloud, CloudKit `encryptedValues`.** Each record's state is one encrypted field,
    encrypted on the device with keys in the user's iCloud Keychain, which is end-to-end encrypted
    whether or not the user has turned on Advanced Data Protection. Apple holds the ciphertext, not
    the keys. Plain iCloud Drive files would be end-to-end encrypted only with Advanced Data
    Protection on, which is why sync is not files in iCloud Drive.
- **Sync is a transport behind one interface, `ZenSyncTransport`.** The store tracks which records
  this device has changed and not yet had acknowledged, hands each out as an opaque payload (the
  record's whole state), merges each payload it receives, and keeps the transport's own state (a
  change token) in its encrypted metadata. Two transports implement it:
  - **`zen_store_cloudkit`** (a Flutter plugin, Swift, SwiftPM only) drives `CKSyncEngine` against
    the app's private database, one CloudKit record per store record in a custom zone. A save
    refused because the server's record changed is merged by the store and sent again; only the
    records that changed travel, and other devices' changes arrive by push.
  - **`ZenFolderCloud`** (pure Dart, in `zen_store`) emulates that server — change tags, a refused
    save that returns the server's record, change tokens — in a folder on disk, under a file lock.
    It is how a light application is developed and tested **without a paid Apple Developer
    Program membership**: an iOS Simulator app runs as a process on the Mac and sees the Mac's
    files, so the macOS build and a simulator build pointed at one folder sync as two devices.
    Which transport an app uses is chosen at compile time (`--dart-define=ZEN_SYNC=folder`), per
    STANDARDS "Client config is compile-time"; the folder emulator stores payloads as they are and
    is never what a release build syncs through.
- **Nothing is lost without a person's say.** A record is versioned **per proto field**, each
  version carrying a version vector (per device, how many of its writes it has seen). That tells an
  edit that *replaces* another — its author had seen it — from one made *alongside* it. Edits to
  different fields merge on their own; the same value set on two devices merges on its own. What
  remains is a **conflict**: one field set to different values on two devices, or a delete on one
  device against an edit on another that never saw the delete. Every side is kept on every device;
  the record refuses `put` and `delete` with a `ZenConflictError` until `resolve` writes the
  person's choice. Wall-clock time is shown to the person and never used to decide.
- **Failures are loud.** The transport publishes a `ZenSyncStatus` — syncing, up to date, or
  unavailable with a reason (no iCloud account, iCloud Keychain off so encrypted data cannot be
  read, the account switched, the cloud data deleted or reset) — and `zen_ui_store`'s
  `ZenSyncStatusBanner` shows it. An account switch stops sync rather than uploading one person's
  data into another's account; deleted cloud data stops sync rather than deleting the device's.
- **`client/zen_ui_store`** is where the person settles a conflict and sees why sync stopped: the
  conflict banner, the list of records in conflict, each device's version side by side with **Keep
  this version** (or **Keep it deleted**), and the sync status banner.
- **`client/zen_ui_lock`** is the optional PIN a light application offers in place of a sign-in:
  off by default; a salted PBKDF2-HMAC-SHA256 hash in the Keychain; wrong-attempt shut-out that
  survives a restart; a cover over the app while it is locked and in the app switcher; and "Forgot
  PIN?" answered by the device's own owner check (`local_auth`). The PIN is a door, not a key: a
  PIN of 4–8 digits is guessed in seconds offline, so the data's protection is the Keychain key
  above, not the PIN.
- **What a light application gives up, said plainly.** Every rule a server would enforce — a
  balance, a budget, an invariant across records — is the client's to enforce, the same way on
  every device; per-field merging cannot see a rule that spans records. Tombstones are kept for
  ever. If the user loses every device and their iCloud Keychain, the data cannot be recovered —
  the other face of nobody else being able to read it. Apple still sees metadata: how many records,
  their sizes, when they change.

### What this supersedes, and why

- **"`apps/` holds full-stack applications that assemble them"** (BLUEPRINT "Repository layout";
  ADR-001) → **refined: an application assembles the tiers it needs, and a light one needs only the
  client.** *Why:* the framework's UI packages, models and result types are worth having in an
  application that keeps its data on the user's own devices, and requiring a server, a database and
  a sign-in to use them would make jZen the wrong tool for the small, private apps where a server is
  pure cost.
- **"Every request a jZen client makes goes to the jZen backend"** (STANDARDS "The client talks to
  one server") → **unchanged for an application with a server; a light application talks to no
  server of its own.** *Why:* the properties that rule protects — one place a session is minted,
  roles resolved by the backend, one audit point — exist only where there is a session, roles and a
  backend. A light application's only outbound traffic is CloudKit, made by Apple's framework on
  the user's own account and carrying ciphertext; `zen_store` and the Dart side of every package
  still name no provider, SDK or URL, and `verify:boundaries` scans them without exception.
- **Three earlier shapes of this design, proposed in the same change and never released**, each
  reversed: *last-writer-wins* (a merge that silently keeps one of two edits is data loss the user
  never sees — STANDARDS "Failures surface; nothing is swallowed"); *one plaintext JSON log per
  device, in an iCloud Drive folder* (unencrypted on the device, readable by Apple without Advanced
  Data Protection, and measured at ~96 ms a write and an ~8 MB upload per sync at 10,000 records);
  and *a hand-written iCloud Drive plugin* (replaced by `CKSyncEngine`, Apple's own sync loop).
- **"Not a Firebase/Firestore stack"** (MANIFESTO "Boundaries") → **unchanged.** *Why:* CloudKit
  here holds opaque ciphertext in the user's own private database; it is a transport, not a data
  model the application queries, and nothing about the data's shape depends on it.

### Why these dependencies, and no podspec

`CKSyncEngine` is Apple's, and it owns change tracking, batching, retries and push, which a
hand-written sync loop would own badly. `cryptography` (dint.dev, verified publisher) does AES-GCM
through CryptoKit on Apple platforms and in pure Dart in the VM, so `zen_store`'s suite runs the
real cipher. `local_auth` and `flutter_secure_storage` are the Flutter team's and the established
choice respectively. Swift Package Manager is Flutter's default for iOS and macOS since 3.44, and
the CocoaPods registry goes read-only on 2026-12-02, so `zen_store_cloudkit` ships a Swift package
and no podspec.

### Consequence

A light application is `zen_store` + `zen_store_cloudkit` + `zen_ui_store` + `zen_ui_lock` + the
UI packages, with the CloudKit capability and one container in its entitlements, and
`NSFaceIDUsageDescription` in its iOS `Info.plist`. It places `ZenConflictBanner` and
`ZenSyncStatusBanner` where the person sees them on every launch.

**Developed without a paid membership.** Building, running on a simulator or a Mac, two-device
sync through `ZenFolderCloud`, and every suite need no Apple account. Only syncing through real
CloudKit does: the CloudKit capability and container need a paid Apple Developer Program
membership, which this project's account (a free personal team, ROADMAP item 8) does not have.

---

## ADR-064 — A deploy bounds what it leaves behind: `zen:deploy:cleanup` runs after the service is accepted

**Date:** 2026-10-23. **Status:** accepted. **Refines:** ADR-028 (the framework ships defaults, the
application chooses). **Closes:** the "documented, not automated" outcome of #90; issue #137.

### Decision

- **`deploy:cleanup` in `Taskfile.app.yml`** (implementation `scripts/deploy-cleanup.py`) removes
  what a deploy leaves behind, in three parts and in this order: **Cloud Run revisions** (older than
  `CLEANUP_REVISION_DAYS`, beyond the newest `CLEANUP_KEEP_REVISIONS`, never one that receives
  traffic or is the latest ready); then the **Artifact Registry cleanup policy**, armed
  idempotently; then **local Docker** (dangling layers, aged build cache, this project's tagged
  images beyond the newest two per repository, never `latest`, never another registry path).
  `deploy:cloudrun` calls it last, after `gcloud run deploy` has exited 0; an application's deploy
  calls it the same way. Every number and switch is a var with a framework default.
- **The registry policy is a Keep rule plus two Delete rules**, and the Delete of *untagged*
  versions exists only beside the Keep: the image Cloud Run runs is untagged (the tag is on the
  index above it), so the policy builder refuses any shape without the Keep. Tagged versions are
  matched by tag prefix (commit-SHA hex digits and cosign's `sha256-`), so `latest` is never
  matched. Rule names carry the numbers and a revision, so a changed number re-arms an existing
  repository and "already current" is a comparison of names.
- **Arming takes two runs, and the registry is the memory.** The first run stages the policy in the
  repository's own dry-run state and stops; the next run arms it. Each run simulates the policy
  against the registry's versions and the revisions that remain, and a policy that would expire an
  image a revision still runs is not armed (an armed one that has become such is put back into dry
  run). `CLEANUP_DRY_RUN=1` deletes nothing anywhere.
- **Failure is loud by default.** Cleanup runs after the service is live, so a failure says the
  deploy itself succeeded and exits non-zero; `CLEANUP_ON_FAILURE=warn` reports the same and exits 0.
  A failed revision step skips the registry step rather than arming past revisions it could not
  finish with. `CLEANUP=off` and one switch per part opt out.

### What this supersedes, and why

- **"Prune old revisions first … then stage the policy in dry run and verify it" as a manual
  procedure** (`deploy:cloudrun` summary, one-time setup 0a; #90) → **automated, the procedure kept
  as the description of what the task does.** *Why:* a step recorded only in a document is not a
  step (ADR-037), and every application built on jZen inherits the leak, so the cleanup belongs in
  the file applications include.
- **"Select untagged versions by hand"** (the hand-run prune that half-failed) → **a date cutoff
  with a Keep rule, applied by the registry itself.** *Why:* parent and child versions are ordered
  by the registry, not by a script piping deletes to `sh`.

### Consequence

`task test:scripts` covers it against stub `gcloud` and `docker` that keep state: the policy
contains the Keep rule and no untagged Delete without it; a serving revision and the newest few are
never selected; revisions are deleted before the policy is armed; a re-run changes nothing; a
failure surfaces. **Not verified here:** the stub's JSON shapes against a real repository. The
first run on a real repository is a `--dry-run`, and its before/after listing of versions and
revisions is that evidence. Deletions are not in Cloud Logging unless Data Access audit logs are
enabled for `artifactregistry.googleapis.com`, and the repository's reported size lags deletion, so
no saving is claimed until it is re-measured later.

---

## ADR-063 — Each `ZenNavigation` destination has a `Navigator` of its own, so a pushed page stays in the content area

**Date:** 2026-10-09. **Status:** accepted. **Refines:** ADR-057 (the shell), ADR-061 (`showZenDetail`).

### Decision

- **`ZenNavigation` hosts the selected destination in a `Navigator`** (`NavigationContent`), in the
  layouts that have a persistent shell: the macOS sidebar, the Windows/Linux rail, and the web top
  menu and drawer layout. `Navigator.of(context)` inside a destination is therefore the content
  area's navigator, and a page pushed from it fills the content area with the shell still visible.
  *Why:* without one, `Navigator.of` inside a destination was the application's root navigator, and
  any push (a plain `Navigator.push`, or `showZenDetail`'s narrow fallback in a host under
  `zenDetailMinWidth`) covered the whole window including the sidebar. #133 found it on a Mac window
  of about 820 pt, where the host is narrower than the pane threshold.
- **`showZenDetail` needs no change.** Its narrow fallback and its demotion of an open pane push on
  `Navigator.of(context)`; that is now the content navigator. Option 3 of #133 is satisfied by
  option 1, with no second API for screens to learn.
- **A page that must cover the shell asks for the root navigator**:
  `Navigator.of(context, rootNavigator: true)`. Dialogs, sheets and `showAdaptivePresentation`
  already do, so a modal still covers the window.
- **The stack is not kept across destinations.** Only the selected destination is built (as before),
  so choosing another one discards the stack of the one left, along with the rest of its state; coming
  back shows the destination's first page. *Why:* keeping a stack alive per destination means
  building every destination up front (an `IndexedStack`) or holding offstage navigators, a change in
  cost and in lifecycle for every app that this ADR was not asked to make. If an app needs it, that is
  a separate decision.
- **The mobile layout is unchanged.** On a phone the shell is a bottom bar and a pushed page covering
  it is the platform's idiom.
- **Focus.** A `Navigator` autofocuses its own node when it is built, which put the first Tab inside
  the content and, for a page with nothing focusable, left Tab stuck there with the menu unreachable.
  `NavigationContent` hands focus back after the first frame and the destination's first page does
  not request it (`ZenPageRoute.requestFocus`); the menu and the page are ordered menu-first in an
  `OrderedTraversalPolicy` group in the sidebar and rail (the web menu sits above the page, so reading
  order already puts it first). A page pushed later takes focus like any pushed page.

### What this supersedes, and why

- **ADR-061's "a full-screen push" for a narrow host** → **a push in the content area where a shell
  exists**, and a full-window push only where there is none (a phone, or no `ZenNavigation`).

### Consequence

`navigation_content_test.dart` builds both shells directly (the sidebar is the Apple branch, the rail
the non-Apple one; a run reaches only its host's branch otherwise) and covers: a push stays beside the
menu, Back, the root navigator still covers the menu, `showZenDetail` in a narrow host stays inside,
the first Tab lands on the menu and then the page, and a destination switch discards the stack. The
existing keyboard and semantics suites pass unchanged under `ZEN_PLATFORM=macos` and `linux`.

---
---

## ADR-062 — The macOS fade follows the build, and a macOS page's navigation bar does not slide

**Date:** 2026-10-08. **Status:** accepted. **Refines:** ADR-061 (it stands; two of its mechanisms were wrong).

### Decision

- **The fade is chosen by the build's `ZEN_PLATFORM`, not by the runtime `TargetPlatform`.**
  `ZenPageTransitions.theme` overrides `TargetPlatform.macOS` only when `zenIsMacOS`. *Why:* Flutter web
  reports `TargetPlatform.macOS` for a browser on a Mac, so ADR-061's map faded a Chrome tab, a
  Material build that is not a Mac window and should show Flutter's own push. Every other idiom
  decision in the framework already reads the compile-time constants for exactly this reason; the
  transition was the one that did not. A web build on a Mac now keeps Flutter's default for
  `TargetPlatform.macOS`.
- **A macOS build's `ZenPageScaffold` bar does not take part in the iOS navigation-bar hero.**
  `CupertinoNavigationBar.transitionBetweenRoutes` is off when `zenIsMacOS`; on iOS it stays on.
  *Why:* the hero (the new title flying in from the right, the old one becoming the back label) is
  driven by the route's animation but belongs to the bar, independent of `PageTransitionsTheme` and
  `ZenPageRoute`. ADR-061 replaced the page's transition and left the bar's slide in place, so a Mac
  still showed a page that "slid in" by its title and back button. iOS keeps the hero: ADR-061 keeps
  "the Cupertino slide", and the bar hero is part of it.

| Build | Pushed page | Navigation bar |
|---|---|---|
| native macOS | fade | still, fades with the page |
| iOS | Cupertino slide | iOS hero |
| web (any browser, including on a Mac), Android, Windows, Linux | Flutter's default | Material bar, or unchanged |

### What this supersedes, and why

- **ADR-061's "macOS: a short fade", read as a `TargetPlatform` rule** → **a `ZEN_PLATFORM` rule.**
  The table and the macOS-only effect stand; the key changed.
- **ADR-061's claim that the fade removes the slide on a Mac** → **true of the page body only**; the
  bar's hero is switched off here.

### Consequence

The transition test pushes `ZenPageScaffold` pages (not a bare `Scaffold`, which has no bar to slide)
and reads the title's x over time: constant on a macOS build, travelling on iOS and on a web build
reporting `TargetPlatform.macOS`. With the bar hero left on, the macOS case fails with the title
moving 725 → 668 → 477 → 374 px. `ZenPageTransitions.themeFor` and `buildCupertinoPageScaffold`'s
`macOS` parameter exist so a single run reaches both values of a compile-time constant.

---

## ADR-061 — A pushed page on macOS fades, and a detail opens beside its list when the window is wide

**Date:** 2026-10-08. **Status:** accepted. **Refines:** ADR-055 (the package owns what differs per platform).

### Decision

- **A pushed page has a framework-decided transition per platform** (`ZenPageTransitions.theme`):

| Platform | Pushed page |
|---|---|
| iOS | the Cupertino slide with its edge-swipe back (the platform's own) |
| macOS | a short fade (`ZenFadePageTransitionsBuilder`, 200 ms in, 150 ms out), no slide |
| Android, Windows, Linux | Flutter's own default for each, unchanged |

  - *Why:* Flutter gives `TargetPlatform.macOS` the iOS slide because it treats macOS as Cupertino. In
    jZen's macOS shell (ADR-057) the sidebar switches content without a slide, so a pushed screen
    sliding in from the right matched neither the shell nor a Mac window; nobody had decided it.
  - *Set once, where the framework builds pages:* `ZenPageRoute` is a `MaterialPageRoute` that applies
    that theme whatever the application's own `pageTransitionsTheme` says; the framework's pushes
    (below) use it. An application passes `ZenPageTransitions.theme` to `ThemeData` so the
    `MaterialPageRoute`s it still writes follow the same rule (`zen_demo` does). Neither needs a
    platform branch in the application.
- **A detail is `showZenDetail`, hosted by `ZenDetailHost`** (the comments on #129 widened the question
  from the transition to the layout, because the slide is the phone idiom: the new screen replaces
  the old one for want of room). Wrap the list in a `ZenDetailHost`; a detail opened from inside it:

| Host width | iOS, macOS | Android, Windows, Linux, web |
|---|---|---|
| at least 720 | an **in-layout pane**: the list narrows to make room (a split view / inspector) | a **side sheet** over the list's trailing edge; the list stays operable |
| narrower, or no host | a full-screen push (`ZenPageRoute`) | a full-screen push (`ZenPageRoute`) |

  - *The idiom is a compile-time constant* (`zenIsApplePlatform`), like every control here. *The
    width is a run-time decision*, which departs from ADR-041's "never `MediaQuery`" for
    `showAdaptivePresentation` and is deliberate: that choice (dialog or sheet) follows the device, which
    cannot change; this one follows the room, which a resized desktop or browser window changes. The
    width is the **host's own** (a `LayoutBuilder`), so a list inside the navigation sidebar is
    measured after the sidebar has taken its share. `ZenNavigation` already switches on width the
    same way (`zenNarrowWidth`).
  - *Pane width* is two fifths of the host, between 320 and 420. That number is ours: neither Apple's
    split-view / inspector guidance nor Material's side-sheet page prescribes a fraction (the pages
    are script-rendered and could not be read when this was decided, so what is said of them here
    rests on #129's second comment and general knowledge, not on a fresh reading; check before
    leaning on it).
  - *The page is an ordinary page.* The pane is a small `Navigator` of its own, so
    `Navigator.pop(result)` completes the future `showZenDetail` returned, `Navigator.push` stacks a
    page in the pane, and a dialog still opens over the window. The first page's implied back control
    becomes **Close** (`ZenPageScaffold` reads `ZenDetailScope`); pages stacked after it get Back.
  - *Keyboard and focus:* focus moves into the pane when it opens and returns to the opener when it
    closes; Escape closes it; Android's back closes it before popping the page beneath.
  - *Lifecycle:* a second detail replaces the first (which ends with null); the list keeps its
    scroll position and state throughout; narrowing the window under an open detail carries it over
    to a push with the same future; widening leaves a pushed page where it is; removing the host ends
    the future with null. Material's sheet slides in unless the user asked for reduced motion; Apple's
    pane appears at once, as a Mac window changes its content.
- **Left to the application, on purpose:** a *destination of its own* (Reminders, Chart, Accounts,
  Categories, Profile in Prudent) is a navigation item or an in-place section of the shell, not a
  detail; it is a `ZenNavigation` destination and the framework has nothing to add. Which screens are
  details is the application's call.

### What this supersedes, and why

- **ADR-041's rule that the presentation choice is never a `MediaQuery` decision** → **not applied to
  details** (it stands for `showAdaptivePresentation`). *Why:* see above; a dialog-versus-sheet choice
  is about the device, a list-versus-detail layout is about the room.
- **Flutter's default macOS page transition**, which the framework had inherited rather than chosen
  → **replaced** by the fade above.

### Consequence

Tested directly: on macOS the pushed page has no slide mid-transition while iOS keeps it and
Flutter's own default is shown to slide (so the test fails without the change); the detail suite covers
both idioms' layout (built directly, because a run reaches only its host's branch), narrow and wide,
Close, Escape, `pop(result)`, replacement, stacking, focus in and out, list state, narrowing, host
removal and 200% text. The package suite passes under `ZEN_PLATFORM=macos` and `linux`.

---

## ADR-060 — A tappable `ListTile` works in `ZenPageScaffold` on Apple; the controls gain what Prudent's screens lacked

**Date:** 2026-10-07. **Status:** accepted.

### Decision

- **`ZenPageScaffold`'s Cupertino body sits in its own transparent `Material`**, below the page's
  coloured box. ADR-059 hosted the bar and body in one `Material` *above* `CupertinoPageScaffold`,
  which puts a coloured `DecoratedBox` between that `Material` and the body. A `ListTile` with an
  `onTap` asserts against exactly that (its ink and colour would paint beneath the box), so every
  tappable row threw in a debug build and was unstyled in release. The outer `Material` stays for the
  bar, so a `PopupMenuButton` among the actions still works. The old test pumped a `ListTile` with no
  `onTap`, which never reaches the check; the new one taps a row on both idioms.
- **Each capability a consuming application named is decided, row by row:**

| Control | Capability | Decision |
|---|---|---|
| `ZenTextField` | multiline (`maxLines`, `minLines`) | **added**; the label starts at the top of a tall box on Material |
| `ZenTextField` | `maxLength` with a counter | **added**; the Cupertino field draws the counter Material draws, counted in characters (graphemes), read "n / max" |
| `ZenTextField` | `textCapitalization` | **added**; a keyboard hint, so forcing upper case stays an `inputFormatters` entry |
| `ZenTextField` | `initialValue`, `onSaved` | **left to the application.** `controller:` already seeds and reads the field; a second way to do each would give the field two sources of truth for its text |
| `showZenMessage` | an action (Undo) | **added**, `actionLabel` + `onAction` given together. On Apple it is a `ZenButton` in the toast, in the toast's own contrast-chosen colour; the message stays the live region and the button is its own stop. A message with an action **does not time out** on either idiom (WCAG 2.2.1) and has a way to be closed (Material's close icon, a tap on the toast) |
| `ZenIconButton` | a badge | **added** as `badge:` (a count; none at 0, "99+" above 99). It is part of the button's name ("Reminders, 3"), not a node beside it |
| determinate progress | a progress bar | **added** as `ZenProgressBar(value, label)`; the value is read as a percentage in the app's locale. A separate control from `ZenProgressIndicator`, whose point is that it says nothing |
| pull-to-refresh | n/a | **left to the application.** On Apple it is a sliver inside the scroll view, so a wrapper cannot add it to a list it did not build; there is no honest one-widget form |

### What this supersedes, and why

- **ADR-059: "The bar and body sit in a transparent `Material`, so stock widgets that need one
  (`ListTile` ...) still work."** → **corrected.** *Why:* true for a `ListTile` with no `onTap`; false
  for the tappable one that is the common case. The bar keeps one `Material`, the body gets its own.
- **ADR-059: `showZenMessage(context, text, {backgroundColor})`** → gains `actionLabel` / `onAction`.
  A caller's `backgroundColor` now also colours a Material snack bar's action, which the default
  action colour did not keep readable against an app's red.

### Consequence

`ZenPageScaffold` is tested with a tappable `ListTile` in both idioms. The new capabilities are tested
in both idioms directly, with the existing bar: one named node, keyboard, 200% text and AA contrast
across the four audit themes. The package suite is green under `ZEN_PLATFORM=macos` and `linux`.

---

## ADR-059 — The page is a framework control, `ZenPageScaffold`, and a transient message is `showZenMessage`

**Date:** 2026-10-07. **Status:** accepted.

### Decision

- **`zen_ui_widgets` gains `ZenPageScaffold`**: a page is one widget with a `title`, an optional
  `leading` / `onBack` back control, `actions` and a `body`. On Apple platforms it is a
  `CupertinoPageScaffold` with a `CupertinoNavigationBar`; elsewhere a `Scaffold` with an `AppBar`;
  chosen on `zenIsApplePlatform`.
  - *One widget, not a pair:* the bar's contents are parameters of the page. A bar widget separate
    from a scaffold widget would let a screen mix idioms, which is the defect being closed.
  - *Composition with `ZenNavigation`:* none needed. The shell (tabs, rail, sidebar) owns the
    frame; a page sits in its body and brings its own bar, as a pushed Cupertino page does inside a
    tab bar.
  - *The title is a heading* and names the page. Both stock bars already mark their title as a
    header, so the widget does not wrap it again (a second wrapper was read twice, found by the suite).
  - *Back is a `ZenIconButton`* with the platform's arrow and Material's own localised "Back" as its
    name, so it has the framework's ring and 48 px target. It is shown for `onBack` (an app that routes
    on state, as the identity screens do) or implied on a route that can pop. The stock bars' own
    implied back button is turned off because it has no focus ring.
  - *The Cupertino bar is opaque* (the page's colour at full alpha), so the body is laid out below
    it: a translucent bar hands the body a top padding that a plain `Center` ignores. The bar and
    body sit in a transparent `Material`, so stock widgets that need one (`ListTile`, a
    `PopupMenuButton` among the actions) still work.
  - *Colour* is the theme's `ColorScheme` (surface, on-surface; primary for the bar's buttons on
    Apple); `backgroundColor` / `foregroundColor` carry an app's brand, as the identity theme's does.
- **`showZenMessage(context, text, {backgroundColor})`** is a snack bar on Material and a toast on
  Apple platforms, which have no snack bar. A `ScaffoldMessenger` needs a `Scaffold` to show on, and a
  Cupertino page has none, so the message would have been queued and never seen — silently. The toast
  is an `OverlayEntry` in the root overlay, so it works under any page.
  - It is a live region (read when it appears, without moving focus: WCAG 4.1.3), dismissed by a tap
    or after 4 s, and 12 s when `accessibleNavigation` is on (WCAG 2.2.1). One shows at a time; a new
    message replaces it. The timer lives in the toast's state, so it ends with its overlay.
  - A caller's `backgroundColor` (an error's colour) gets black or white text, whichever contrasts;
    without one the toast is the theme's `inverseSurface`.
- **`zen_ui_identity`'s screens and `zen_demo`'s are built on both.** Every identity screen is a
  `ZenPageScaffold` and every message, including `ZenAuthLinkListener`'s, is `showZenMessage`. The
  identity `backButtonTooltip` string, now unused, is removed.

### What this supersedes, and why

- **ADR-056's recorded gap: "a top bar / page scaffold"** → **closed**, and with it the last of
  ADR-056's three. *Why:* the gap was recorded because no control existed, not because Material was
  right on Apple.
- **`ZenAuthLinkListener` must sit "inside `MaterialApp` ... to reach the current scaffold"** → it
  must sit below the `Navigator` (wrapping `home`), to reach its `Overlay`. It already did in
  `zen_demo`; only the stated reason changed.

### Consequence

`ZenPageScaffold` and `showZenMessage` are tested in both idioms directly: heading and actions named
once, a back button that pops, Tab and Enter with the ring, no bar when nothing is given, the body
below the bar, 200% text, and AA contrast across the four audit themes. The identity suites check
that the profile and reset screens show a `CupertinoNavigationBar` on Apple and an `AppBar`
elsewhere, and run under `ZEN_PLATFORM=macos` and `linux`.

---

## ADR-058 — The icon button is a framework control, `ZenIconButton`, Cupertino on Apple

**Date:** 2026-10-07. **Status:** accepted.

### Decision

- **`zen_ui_widgets` gains `ZenIconButton`** (`icon`, a required `label`, `onPressed`), Cupertino on
  Apple platforms and Material elsewhere, on `zenIsApplePlatform`. `zen_ui_identity`'s logout and
  back buttons use it.
  - **The label is required** and is the accessible name on both idioms; on Material it is also the
    tooltip. Material's `IconButton(tooltip:)` was not enough on its own: the tooltip reaches
    assistive technology as a tooltip, with the node's *label* empty, so the name is set as the
    icon's semantic label and the tooltip is excluded from semantics to avoid a double reading.
  - **Same treatment as `ZenButton`:** a `FocusRing`, a 48 px target, a disabled state stated on a
    node that offers no tap (a disabled `CupertinoButton` still advertises one), and Enter mapped to
    activation (a web `CupertinoButton` answers only Space).
  - **Colour is the ambient `IconTheme`'s**, so a button in an `AppBar` follows the bar's foreground
    (the identity theme's brand colour); outside one it is the theme's `onSurface`.

### What this supersedes, and why

- **ADR-056's recorded gap: "an icon button"** → **closed.** *Why:* the gap was recorded because no
  control existed to fall back on, not because Material was right on Apple. The top bar / page
  scaffold remains a gap, so on Apple the identity screens' icon sits in a Material `AppBar` until
  that lands.

---

## ADR-057 — The macOS navigation shell is a sidebar, built in `zen_ui_navigation`

**Date:** 2026-10-07. **Status:** accepted.

### Decision

- **On macOS the `ZenNavigation` desktop layout is a sidebar**, not Material's `NavigationRail`.
  Linux and Windows keep the rail. The choice is a compile-time constant (`zenIsApplePlatform`)
  inside `zen_ui_navigation`, so the other layout is tree-shaken; an application changes nothing.
  - *Why a sidebar:* it is what a macOS app shows for top-level destinations. A tab bar is the iOS
    idiom (and is what iOS already gets), and a Cupertino-styled rail would be the Material layout
    in different colours.
  - *Why built here, from Flutter primitives, and not taken from a package:* a navigation shell is
    the thing a user must be able to operate by keyboard and screen reader, and the framework holds
    the whole accessibility bar for it (STANDARDS "Accessibility"). A third-party control would put
    that bar in a dependency this repository cannot test or change. It lives in `zen_ui_navigation`,
    not `zen_ui_widgets`, because it is navigation-specific (ADR-055's rule for a control's home).
- **One row, one announcement.** Each destination is a single merged node: its label, "button",
  its selected state, the badge as a value ("Inbox, 3 new") and its position as a hint ("2 of 5").
  `NavigationLocalizations` gains `position(index, count)` (en, uk) for that hint; the rail gets
  its "Tab 1 of 3" from Material, the sidebar has no such source and says it in the package's own
  words.
- **Keyboard and focus match the rail:** each row is a tab stop, arrow keys move between rows
  (`NavigationRegion`), Enter, numpad Enter and Space activate. Those three keys are bound on the
  row itself because a web build maps Space but not Enter to activation by default. `FocusRing`
  shows keyboard focus and clears on a pointer press, as everywhere else.
- **Colours come from the theme's `ColorScheme`** (`surfaceContainerLow` for the column,
  `secondaryContainer` / `onSecondaryContainer` for the selected row), so the sidebar follows the
  app's palette and dark mode, and the focus ring's 3:1 against both is asserted per audit theme.
- **The width follows the text size** (210 dp at 100%, never more than two fifths of the window) and
  labels wrap, so 200% text neither clips a label nor squeezes the page.

### What this supersedes, and why

- **ADR-056's recorded gap: "the desktop navigation shell (`NavigationRail` ...)"** → **closed for
  macOS.** *Why:* ADR-056 left it because a hand-built sidebar is a control with its own keyboard
  and screen-reader surface. This change takes that on with its suite rather than leaving macOS on
  Material. The icon button and the top bar / page scaffold remain gaps.

### Consequence

`zen_ui_navigation` tests build the rail and the sidebar directly (`buildRailNavigation`,
`buildSidebarNavigation`), because a run reaches only its host's layout through
`buildDesktopNavigation`. The sidebar has semantics, keyboard, focus-ring, 200%-text and
four-theme contrast suites, run under `ZEN_PLATFORM=macos` and `linux`. The existing rail suites now
call the rail directly, so they still run on a macOS host.

---

## ADR-056 — Text input and spinners are framework controls, Cupertino on Apple; the identity screens are built on them

**Date:** 2026-10-07. **Status:** accepted.

### Decision

- **`zen_ui_widgets` gains `ZenTextField` and `ZenProgressIndicator`**, each Cupertino on Apple
  platforms (iOS **and** macOS) and Material elsewhere, on `zenIsApplePlatform`.
  - `ZenTextField` is a form field with a label, an optional validator or app-decided `errorText`,
    `obscureText`, input formatters and autofill hints. The label, the text and the error are one
    merged accessible node, so the error is read with the field. The Cupertino branch is a
    `FormField<String>` around `CupertinoTextField` (the stock `CupertinoTextFormFieldRow` is a
    list-row idiom with no forced error and a separate error node); it sets its own border,
    text and placeholder colours from the theme's `ColorScheme` rather than the iOS system greys, so
    the field follows the app's palette and its dark mode, and rings keyboard focus with `FocusRing`.
  - It has **no trailing-widget slot**: a control inside the merged node would be announced as part of
    the field. `IdentityTextField.suffixIcon`, which nothing used, is removed with it.
  - `ZenAmountField` is rebuilt on `ZenTextField`; `ZenButton`'s loading spinner is a
    `ZenProgressIndicator`.
- **`zen_ui_identity` depends on `zen_ui_widgets`.** `IdentityButton` is a `ZenButton` (the identity
  theme's brand colour is passed as the scheme's `primary`, so an app's brand is kept; loading now
  keeps the label beside the spinner, which the old button replaced it with). `IdentityTextField`
  renders a `ZenTextField` on Apple platforms and keeps its themed Material field elsewhere. The
  screens' spinners are `ZenProgressIndicator`.
- **Left as recorded gaps, not decided in Material's favour:** the desktop navigation shell
  (`NavigationRail`: Flutter has no Cupertino sidebar, and a hand-built one is a new control with its
  own keyboard and screen-reader surface), an icon button, and a top bar / page scaffold. The
  identity profile and reset screens therefore still sit in a Material `Scaffold` and `AppBar` on
  Apple platforms. Each is its own piece of work; none is blocked by this change.

### What this supersedes, and why

- **"Text input (`ZenAmountField`) is one Material field on every platform."** (ADR-055, Idioms) →
  **reversed.** *Why:* the stated reason for ADR-055's two exceptions was that the Cupertino form is
  not keyboard-operable on desktop. A `CupertinoTextField` is an ordinary editable text with the
  platform's own focus and selection, and it is operable by keyboard; the wheel pickers were the
  inoperable ones. An application's forms are mostly text, so leaving it Material left macOS and iOS
  showing Material on every form.

### Consequence

`zen_ui_widgets` and `zen_ui_identity` suites pass under `ZEN_PLATFORM=macos` and `linux`; the new
controls are tested in both idioms directly, as `ZenButton` is. The identity suite's finders now
name `ZenButton` and `EditableText` rather than `FilledButton` and `TextFormField`, so they hold in
either idiom. Applications gain Cupertino text input and a Cupertino sign-in flow with no change of
their own.

---

## ADR-055 — `zen_ui_widgets` owns the generic controls, and the focus ring lives there

**Date:** 2026-09-29. **Status:** accepted.

### Decision

- **`zen_ui_widgets` is the home of the generic controls apps kept hand-rolling** on stock Material:
  `ZenButton`, `ZenSwitchRow`, `ZenSegmentedControl`, `ZenSelect`, `ZenDateField` /
  `ZenDateRangeField`, `ZenAmountField` / `ZenAmountRangeField`, beside `showAdaptivePresentation`.
  The framework owns the shape (variant, focus, one announcement, contrast); the app supplies the
  content and callbacks. Identity- and navigation-specific pieces stay in their own packages.
- **`FocusRing` moved from `zen_ui_navigation` to `zen_ui_widgets`** (exported), and
  `zen_ui_navigation` now depends on `zen_ui_widgets`. One ring, one modality rule, instead of a
  copy per package. `FocusRing.wrapping` rings a whole control; the ring's subtree is now a stable
  `Stack`, because swapping a bare child for a `Stack` remounted a focused control and dropped focus.
- **Each control is built to STANDARDS "Accessibility" from its first commit**, not audited later:
  merged-semantics, keyboard, focus-ring and contrast tests per control, in both idioms.
- **Idioms.** Cupertino on Apple platforms, Material elsewhere, chosen on compile-time constants.
  Two deliberate exceptions, each because the Cupertino form is not keyboard-operable on desktop:
  `ZenSelect` and `ZenDateField` use a wheel picker only on **iOS** (`zenIsIOS`); macOS keeps the
  Material dropdown and calendar. Text input (`ZenAmountField`) is one Material field on every platform.
- **Range fields close the unenforced `from <= to` / `min <= max` gap once.** Date pickers cannot
  produce an inverted pair (each stops at the other); an inverted pair handed in, and any amount
  pair, is reported in words under the end field and fails an enclosing `Form`.
- **The money type stays app-side.** `ZenAmountField` is the field and validation shape: decimal
  keyboard, the locale's separator, `normalizeAmount` to canonical text. Minor units, currency and
  precision beyond `maxFractionDigits` are the application's.
- **Stock gaps fixed in the wrappers:** a disabled `CupertinoButton` still advertises a tap action and
  no disabled state; a web `CupertinoButton` ignores Enter. `ZenButton` states both.
- **Applications are expected to use these controls, not raw Material.** STANDARDS "Client UI: the
  framework's controls first" carries the rule and a widget-for-widget table; BLUEPRINT "Client UI"
  names the three UI packages. Because `CLAUDE.md`, `AGENTS.md` and `.claude/` are not shipped with
  the packages, the rule also lives where a consumer reads it — the root README ("Building your own
  app on jZen", with a block to paste into an app's own agent instructions), `client/README.md` and
  the `zen_ui_widgets` README; the `use-zen-ui` skill serves agents working inside this repo. The reference app `zen_demo` follows it.
- **The package owns a few strings** (`ZenWidgetsLocalizations`, `en`/`uk`, degrading delegate
  `zenWidgetsLocaleDelegate`, ADR-009/044). The class is prefixed `Zen` because Flutter already
  exports `WidgetsLocalizations`. An app using only `showAdaptivePresentation` needs no delegate.

### What this supersedes, and why

- **"It owns no strings ... so it has no l10n and no delegate to register"** (the `zen_ui_widgets`
  pubspec written for ADR-less #106) → **changed.** *Why:* validation errors and "Select a date"
  are wording the controls speak, and a control that makes the app supply its own error text would
  reintroduce the per-app drift this package exists to close.
- **`FocusRing` as a `zen_ui_navigation` internal** (ADR-054) → **moved.** *Why:* the new controls
  need it and a second copy would be a second source of truth for an accessibility rule.

### Consequence

Apps drop their local buttons/pickers and depend on `zen_ui_widgets`. `zen_ui_widgets` tests are green
on the VM under macos, ios, linux, windows and android defines and under `--platform chrome`.
Not yet covered: an `IdentityStatusChip` extraction (it reads `IdentityThemeExtension`, so it stays
in `zen_ui_identity` until a generic status palette exists).

---

## ADR-054 — WCAG 2.2 AA is the accessibility bar for desktop and web, enforced by tests

**Date:** 2026-09-28. **Status:** accepted.

### Decision

- **Every interactive surface jZen ships meets WCAG 2.2 AA on desktop and web**, and the rules
  are written down in STANDARDS "Accessibility" so they are not re-argued per change.
- **Enforced in `task test`.** Flutter: merged-semantics, keyboard, focus-ring and rendered-contrast
  suites in `zen_ui_navigation` and `zen_ui_identity`. Admin: `task test:admin` now runs a vitest
  suite as well as `tsc -b` — axe-core (WCAG A/AA tags) over the real panel, a keyboard walkthrough,
  focus on navigation, and a palette contrast audit.
- **Framework fixes the audit found**, each guarded by a test that fails when it is reverted:
  - Navigation destinations were announced two or three times, and the web top menu nested three
    `button` nodes of which only one responded. `navigationBadge` now carries no label or role —
    only the badge count, as a localized `value` ("3 new").
  - `IdentityTextField`'s focusable node was named by its hint; its label is now merged into it.
  - Focus was invisible (Material 3's ~1.2:1 overlay). New `FocusRing`, `NavigationRegion`
    (`navigation` landmark, arrow keys on web) and `NavigationContent` (`main` landmark).
  - The web top menu overflowed at 200% text; it scrolls.
  - The admin scaffold exports `Layout` (focus to `#main-content` on navigation) and `lightTheme` /
    `darkTheme` (react-admin's defaults with the skip link at ~1:1 and the light app bar at 3.1:1
    corrected).
  - zen_demo's user list gained Show/Edit buttons (row click is mouse-only) and lost the delete
    affordances the API cannot honour.

### What this supersedes, and why

- **`IdentityStatusChip` drew its label in the status colour** (`zen_ui_identity`, no prior ADR) →
  **changed:** the label is `onSurface`; the colour marks border and tint. *Why:* the status colour
  is the application's, and the mid-tone greens and oranges an application plausibly picks are
  under 3:1 as 12px text. A widget cannot guarantee legibility of text drawn in a colour it does not
  choose; the label already carries the meaning, so the colour does not have to.
- **`IdentityThemeExtension.fallback()` used Material 500 shades** (blue/green/orange/red, grey
  subtitle) → **changed** to the 800/900 shades (and an amber for warning). *Why:* every one of
  the old colours was between 2.2:1 and 3.7:1 on white, and each is drawn as text somewhere.
- **"`task test:admin` — `tsc -b` typecheck of the panel + the scaffold"** (CLAUDE.md; the task's
  own description) → **extended** with the vitest suite. *Why:* a typecheck cannot see an unnamed
  checkbox or an unreachable record; CI already runs `task test:admin`, so extending it wires the
  gate without a new CI step.

### Consequence

- A change that adds a view or widget adds it to these suites in the same change (STANDARDS).
- Not covered: `eslint-plugin-jsx-a11y`. The panel's own JSX is a thin layer over react-admin, and
  every defect found here lived in the rendered DOM of library components, which a lint of our
  source cannot see; axe over the rendered panel can. Revisit if the panel grows hand-written UI.
- Verified green: `zen_ui_navigation` (VM on macos/windows/linux defines, and `--platform chrome`),
  `zen_ui_identity`, `zen_demo_client`, `task test:admin`. Each fix was reverted in turn and its
  suite went red.

---

## ADR-053 — Adding an edge in front of Cloud Run must also re-decide `zen.ratelimit.forwarded-hops`

**Date:** 2026-09-28. **Status:** accepted. **Amends:** ADR-027 ("The trigger"). **Follows:**
ADR-029.

### Decision

- **A third invariant rides on ADR-027's "no edge" position, and it is now named alongside the other
  two.** ADR-027 deferred Cloudflare because an edge would break two written constraints: the
  cookie-carried session (STANDARDS "Deployment model") and the untouched `.well-known` files. The
  rate limiter's client address is a third. `%prod` sets `zen.ratelimit.forwarded-hops=1`, which
  says "exactly one proxy the operator controls appended to `X-Forwarded-For`, and it is Cloud
  Run's own frontend". That is true by construction only while nothing sits in front of Cloud Run.
- **Any ADR that supersedes ADR-027's "No edge is introduced", or any jZen application deployed
  behind something other than bare Cloud Run, must re-decide `forwarded-hops` in the same change.**
  Both halves of that decision are required, not just the new number:
  1. **The count.** Each proxy the operator controls appends one entry; an edge in front of Cloud
     Run makes it 2.
  2. **The origin lockdown.** Raising the count is only correct if the origin cannot be reached
     *around* the edge. If the `run.app` URL still accepts public traffic (Cloud Run `--ingress=all`),
     a caller who goes there directly sends one invented entry, Cloud Run appends the real peer,
     and `hops=2` reads the invented one. Every rate limit, `/api/v1/jobs/trigger` included, then
     keys on a value the caller picks. The edge ADR must restrict ingress to the edge
     (`--ingress=internal-and-cloud-load-balancing` for a Google load balancer; for a third-party
     edge, whatever stops direct access) or keep `hops=1` and accept the edge's own address as
     every caller's identity — which is the other silent failure, the limiter blocking everyone.
- **The trip-wire is documentation, deliberately.** ADR-027's own trigger list, STANDARDS
  "Deployment model", `ClientAddress` and `RateLimitAddressGuard` now point at each other, so the
  change that adds an edge cannot find one of them without the others.

### What this supersedes, and why

- **"Cloudflare free, gated on verifying that cookies and `.well-known` paths pass through untouched
  and that Bot Fight Mode is off. It needs its own ADR, because it amends two invariants this one is
  preserving."** (ADR-027, "The trigger") → **refined: three invariants.** *Why:* the architectural
  security review (`docs/plans/implemented/SECURITY-ARCHITECTURE-REVIEW.md`, §3.9, finding F8, ranked
  first) reproduced the failure against the shipping image: eight requests to the job-trigger
  bucket, each with a different spoofed `X-Forwarded-For`, returned `401` eight times against a
  ceiling of 5; the same eight with one constant value returned `401, 401, 429×6`. ADR-029 already
  says an edge "changes this number", but ADR-029 is not the entry an edge proposal would amend.
  ADR-027 is, and its trigger named only the cookie and `.well-known` constraints — so the one
  property whose failure is total and silent was the one nobody would have been sent to look at.
- **Not superseded:** `RateLimitAddressGuard`'s scope. It compares two configuration values
  (`proxy-address-forwarding` and `forwarded-hops`) for mutual consistency. Behind a new edge both
  would still agree with each other while disagreeing with the network, so it would not fire. That
  limit is now stated on the class rather than left for a reader to infer.

### What was rejected, and why

- **A boot-time topology declaration** (a `zen.ratelimit.trusted-proxy-topology`-style value that
  must accompany `forwarded-hops > 0`, with `RateLimitAddressGuard` refusing to boot without it)
  → **deferred until an edge is actually proposed.** Priced at 0.5–1 day. *Why:* no runtime signal
  distinguishes "no edge" from "edge present" — the frontend's appended entry looks the same either
  way — so the check would be a second configuration value a deploy must remember to set correctly.
  That is the risk this entry exists to close, moved one level down rather than removed, and a
  trip-wire that can be satisfied by inheriting a default is itself a silent no-op. The edge ADR is
  the moment to reconsider it, because it is the first moment the declaration could say something
  other than `cloud-run-direct`.

### Consequence

- ADR-027's trigger, read together with this entry, is: an edge needs its own ADR because it amends
  **three** invariants — cookies, `.well-known`, and `forwarded-hops` plus origin ingress.
- STANDARDS "Deployment model" ("Nothing sits between the client and Cloud Run") names the rate
  limiter as the third thing an edge breaks. `ClientAddress`, `RateLimitAddressGuard`, and the
  `%prod` value's comment in zen_demo's `application.properties` cite this entry.
- No runtime behaviour changes. Closes GitHub issue #103 (F8, option A).

---

## ADR-052 — macOS/iOS join CI, narrowing ADR-045's cost exclusion for this public repo

**Date:** 2026-09-17. **Status:** accepted. **Follows:** ADR-045.

### Decision

`gates`/`android-runner`/`windows-runner` in `.github/workflows/ci.yml` are joined by a new
`macos-runner` job (`runs-on: macos-latest`) that runs `task build:apps:runners`, giving it the
same coverage it already has on Linux and Windows: macOS and, since the same task builds it, the
iOS simulator. Trigger: the 2026-09-14 Dart/Flutter code review's Finding 1 — a partial
CocoaPods→SPM migration left stale `Frameworks` build-phase entries that broke both Apple runners
from a clean checkout, undetected by any suite, and the review notes this exact failure mode had
already recurred once. Nothing before this ADR ever built an Apple runner anywhere but a
developer's own Mac.

### What this supersedes, and why

- **"macOS and iOS remain outside CI on the existing cost reasoning (a `macos-latest` runner bills
  at several times the Linux rate...)"** (ADR-045, "Cost, taken deliberately") → **narrowed for
  this repository.** *Why:* that multiplier is GitHub's **private-repository** minutes billing.
  `jZenDev/jZen` is a public repository, and GitHub Actions on public repositories runs
  GitHub-hosted jobs, `macos-latest` included, without metered minutes or an OS multiplier. The
  cost ADR-045 argued against does not apply here; the reasoning was correct for the case it
  considered; it stops being a reason once the repository's visibility puts it out of scope. If
  jZen or a downstream application built on it is ever run from a private fork or mirror, this ADR
  does not carry over automatically — the cost calculation must be redone against that repo's own
  billing, and CI-file comments should say so if that fork disables the macOS job for cost.
- **The CI file's own comment, "the macOS and iOS runners ... they need Xcode, so they would need
  a `macos-latest` runner at several times the Linux rate. A cost decision, not an oversight"**
  (`.github/workflows/ci.yml`, top-of-file comment) → **removed**, replaced with a comment pointing
  at this ADR and stating the public-repo billing fact plainly, so a future reader does not
  reintroduce ADR-045's now-inapplicable reasoning from memory.

### Consequence

- Every delivery target the reference app declares is now built by CI on every commit — the "except
  the two Apple ones" carve-out ADR-045 left in its own Consequence section no longer holds.
  `build:apps:runners`'s per-host skip logic is unchanged and still fires correctly on Linux/Windows
  runners (Apple targets skipped there, loudly, exactly as before); the new job is simply the host
  on which the Apple branches finally run instead of skip.
- iOS coverage in CI is the **simulator** build only (`ios --simulator`, `--debug`), matching what
  `build:apps:runners` has always built locally — this ADR adds a CI host for the existing check, it
  does not add release-signing, device provisioning, or App Store submission to CI's scope.
- Verified: `task build:apps:runners` was already run successfully on this machine (a real macOS
  host) immediately before this ADR was written, for the same reason the code review demanded it —
  the CI job runs the identical task, so it is expected to reproduce that result on `macos-latest`
  once merged; that first CI run is the actual proof and should be checked once the PR opens.

---

## ADR-051 — The shared `Clock` producer's future home is `zen-transport`, not a new `zen-time` module

**Date:** 2026-09-15. **Status:** accepted. **Follows:** ADR-008.

### Decision

ADR-008 scoped `JobClock`'s `Clock` producer to `zen-jobs` deliberately, with an explicit trigger to
promote it: "a second consumer is the trigger to promote it, on evidence." The 2026-09-14 Java/Quarkus
code review (`docs/plans/JAVA-QUARKUS-CODE-REVIEW.md`, F15) names that evidence:
`UserRetentionService` (`zen-identity`) reads `OffsetDateTime.now()` directly in five places, which
means the same untestable-instant problem `JobClock` exists to solve is now unsolved a second time,
independently, in a different module.

This entry settles *where* the promoted producer goes, ahead of any code that would depend on the
answer: **`zen-transport`**, not a new `zen-time` module. Both current and prospective consumers
(`zen-jobs`, `zen-identity`) already depend on `zen-transport` for the dual-mode HTTP seam, so
neither gains a new module edge; a `zen-time` module would be a real module — its own `pom.xml`, its
own Jandex config, its own place in the parent aggregator — built to host one `@Produces` method.
`zen-core` is ruled out, unchanged from ADR-008: it is deliberately zero-dependency pure Java and
would have to become a CDI bean archive to host a producer.

**This entry does not itself move `JobClock` or inject `Clock` into `UserRetentionService`.**
Writing code against an unsettled module home was rejected in the source review; the sequencing is
this ADR first, then a normal-sized follow-up (`fix/inject-clock-user-retention`) once it is
accepted: move the producer to `zen-transport`, inject `Clock` into `UserRetentionService`, replace
its five `OffsetDateTime.now()` calls, and extend `UserRetentionServiceTest` to assert exact-cutoff
boundary behavior against a fixed clock instead of tolerating flakiness.

### What this supersedes, and why

- **"Scoped to this module rather than promoted into `zen-core` ... `zen-jobs` is the only module
  that needs a controllable clock today; a second consumer is the trigger to promote it, on evidence
  (DECISIONS ADR-008)"** (`JobClock` javadoc, restating ADR-008) → **the trigger condition is now
  met, not reversed.** *Why:* ADR-008 stated a rule and a future test for it; this entry is the
  record that the test came due, with `zen-identity` as the second consumer, and answers the
  question ADR-008 left open (where the promoted producer should live) rather than changing the
  rule itself.

### Consequence

- No module is created or renamed yet, and no `pom.xml` changes yet — this is a location decision,
  not an implementation. `JobClock` keeps producing `Clock` for `zen-jobs` until the follow-up lands.
- The follow-up, once started, is a normal Phase-2-sized fix per the source review: inject `Clock`
  into `UserRetentionService`, remove `JobClock` (or narrow it to a thin `zen-jobs`-local alias if
  `zen-jobs` itself is judged clearer keeping its own name for the same bean — a call for that
  follow-up, not this entry), and extend `UserRetentionServiceTest`.
- Accepted on 2026-09-15, ahead of the follow-up it names: per this repository's own working
  agreement, a decision of this shape is surfaced and confirmed before code is written against it,
  not decided unilaterally in the same change that would depend on it. `fix/inject-clock-user-retention`
  is the implementation.

---

## ADR-050 — Changing a password proves the old one and revokes every other session

**Date:** 2026-09-15. **Status:** accepted.

### Decision

`POST /api/v1/auth/password` (`AuthResource#setPassword`, `IdentityService#setPassword`) changes
shape, closing F3 of the 2026-09-14 Java/Quarkus code review
(`docs/plans/JAVA-QUARKUS-CODE-REVIEW.md`): before this entry the endpoint changed the password of
whoever the bearer token belonged to and touched nothing else — no proof of the password being
replaced, and no session anywhere else was affected by the change.

Two callers reach the same endpoint, told apart by the session's own Supabase `amr`
(Authentication Method Reference) claim — **never by anything the request itself claims**, which
would let anyone skip the check by sending the flag that waives it:

1. **An ordinary signed-in user changing their password** must now supply `current_password`
   (`SetPasswordRequest.current_password`, new optional proto field). It is verified by presenting
   it to Supabase's own password grant before anything is changed. Skipping this would let a
   still-valid but hijacked access token (an unattended device; a token read before `HttpOnly`
   protected it) rotate the password and lock the real account owner out — the token alone was
   sufficient to take over the account permanently, with no proof the caller ever knew the password
   being replaced.
2. **The last step of password recovery** cannot supply it — not knowing the current password is
   the entire reason recovery exists — so a recovery session (`amr` carrying `{"method":
   "recovery"}`) skips the check. This is the asymmetry the source review flagged as the real
   design work: the same endpoint must accept both a proven caller and a caller who by construction
   cannot prove anything beyond having verified the recovery link.

Both paths finish identically: **`IdentityService.setPassword` calls GoTrue
`POST /logout?scope=global`** (extending the `local`/`global` seam `IdentityService.logout` already
carried, unused, since the F4-era logout work) so every session the old password could still open
anywhere else is revoked — not just the one presenting this request, which is what an ordinary
sign-out revokes. It then **re-authenticates with the new password** and returns a fresh session, so
the device that just changed the password is not signed out by its own action; `AuthResource`
turns the fresh tokens into the same cookie set `login`/`register`/`refresh` issue, on what remains
a `204 No Content` response (the client's `setPassword` contract stays void-returning — cookies
carry the new session, not a body).

### What this supersedes, and why

- **"Sets a new password for the identity owning `accessToken` — the final step of password
  recovery, and the only reason a recovery link needs to establish a session at all"**
  (`IdentityService.setPassword` javadoc, pre-existing) → **refined.** *Why:* this was accurate but
  incomplete — it documented only the recovery caller because only the recovery caller existed. An
  ordinary signed-in user changing their password used the identical, unguarded call.
- **"`local`, because that is what a sign-out button means ... 'Sign out everywhere' is a separate,
  deliberate action; when an application wants it, it passes `global` — the seam is here for it, not
  because a second caller is planned"** (`IdentityService` javadoc on `LOGOUT_SCOPE_LOCAL`) →
  **the second caller now exists.** *Why:* a password change is exactly the deliberate
  "sign out everywhere" action that javadoc anticipated without naming; F3 is the evidence.

### Consequence

- `proto/zen/v1/identity.proto`'s `SetPasswordRequest` gains `current_password` (field 2, optional,
  proto3 default `""`) — a full `sync-contracts` regeneration (Java DTOs, Dart messages, admin TS)
  is required and is part of this change, not a follow-up.
- `docs/architecture/BLUEPRINT.md` ("XSRF-TOKEN is checked, and logout revokes") gets a paragraph
  stating the `global`-scope revoke and the `current_password`/recovery split, next to the existing
  `local`-scope logout paragraph it extends.
- The Dart `IdentityRepository.setPassword` contract gains an optional `currentPassword` parameter;
  `zen_demo`'s recovery-only `SetPasswordScreen` is unaffected (it never had an old-password field
  and still sends none), because the app has no ordinary "change my password while signed in" screen
  yet to wire the new parameter into — a future one calls the same repository method with it
  supplied.
- Verified: `IdentityServiceTest` covers the ordinary path (current password verified, wrong current
  password refused before any change, missing current password refused before any change) and the
  recovery path (no current password required, still revoked-and-reissued); a plain unit test
  (`AuthResourceAmrMethodsTest`, `zen-identity`) covers the `amr`-claim parsing against the shape
  jose4j (under SmallRye JWT) actually produces, and defensively against any other shape.

---

## ADR-049 — The consumer rollups land in `Taskfile.app.yml`, and contract regeneration is split from its gate

**Date:** 2026-08-30. **Status:** accepted. **Refines:** ADR-046, ADR-047.

### Decision

Two changes, both driven by the first real consumer of `Taskfile.app.yml` — Prudent
(`jlogicsoftware/prudent`, its issue #20) — needing rollups that only existed in zen_demo-shaped
form.

**1. The dependency install, the whole contract loop, and the local stack move into
`Taskfile.app.yml`**, written against vars, and `Taskfile.yml` delegates to every one:

- `deps` (aggregate) → `deps:server` / `deps:client` / `deps:admin`, each delegating to the
  native tool for its tier. `deps:server` runs `framework:install` first — see *Consequence*.
- `generate:proto` (`:java` + `:dart`), `generate:api` (`:schema` + `:ts`), `generate:l10n`.
- `run:dev` (rollup) → `run:supabase` / `run:server` / `run:client` / `run:admin`, generalising
  `run:demo`'s background-PID + `trap`-on-EXIT + port-scoped teardown from zen_demo to any
  consumer. `run:demo` is now a thin wrapper over `run:dev`.

The reusable file gains `ADMIN_DIR`, `APP_SERVER_MODULE`, `APP_CLIENT_DIR`, `DEVICE`, `WEB_PORT`,
`APP_PORT`, `AUTH_REDIRECT_URI` vars for the parts of a consumer's layout that are not the
single-app default. jZen consumes all of it as zen_demo, the same as ADR-046 established.

**2. `sync:contracts` splits into `generate` (regenerate, always green) and `verify:contracts`
(regenerate, then fail on drift).** One task did both jobs, so a developer who edited a `.proto`
and ran it to "regenerate my code" got a non-zero exit *because the regeneration worked*.
`generate` is what you run after editing a source; `verify:contracts` is the CI gate. `sync:verify`
(the internal gate body) is folded into `verify:contracts:check`.

### What this supersedes, and why

- **"Not moved: the contract loop, the server build, the local stack, the deploy"** (ADR-046,
  *Scope, and what deliberately did not move*) → **refined:** three of the four now move. *Why:*
  ADR-046 deferred them as "migrations to make one at a time, each proven against zen_demo first";
  that is now done for the contract loop and the local stack. The server *build* (native image,
  web staging) and the deploy stay — they are genuinely zen_demo/prod-shaped.
- **"`task sync:contracts` is the gate. … A red `sync:contracts` means the contract and its
  generated clients have drifted"** (STANDARDS "Code generation") → **changed:** the gate is
  `task verify:contracts`. `sync:contracts` and `sync:verify` are **retired, not aliased** — a
  stale reference now fails with "task not found" rather than silently resolving, which is the
  louder failure. STANDARDS, BLUEPRINT, MANIFESTO, ARCHITECTURE.md, the READMEs, CI and the
  `sync-contracts` skill are updated to the new names; ROADMAP's past "verified green" entries are
  left as the historical record they are.
- **"forbidden on any task a gate runs — today `generate:proto`, `generate:api`, and
  `generate:l10n`, which `sync:contracts` composes"** (STANDARDS "Orchestration", *Never
  fingerprint a task that a gate composes*) → **reframed:** the composing tasks are now `generate`
  and `verify:contracts`; the rule is unchanged and upheld. *Why:* the issue asked for
  `sources:`/`generates:` fingerprinting on `generate` as a nice-to-have. It is refused for
  exactly the reason the rule already gives — `verify:contracts` detects drift by regenerating and
  diffing, so a skipped regeneration makes the gate pass having checked nothing.

### Consequence

- `deps:server` runs `framework:install` before `dependency:go-offline`, and that is the one place
  ADR-046's "framework:install is not a `deps:` of a build task" genuinely cannot hold: the jZen
  artifacts are unpublished, so Maven cannot resolve the application server's own dependency tree
  until they are in the local repository. Everywhere else the rule stands.
- The reusable `deps` task was Dart-only before this; it is **renamed to `deps:client`** and the
  new `deps` is the aggregate. Breaking for a pre-existing consumer — done now, while there is
  exactly one, rather than after there are several.
- What this repository's own runs cannot fully exercise, recorded as manual proof rather than a
  gate (as ADR-047 did for the import rewrite): a consumer whose tiers are nested differently from
  zen_demo's. zen_demo sets `APP_SERVER_MODULE` / `ADMIN_DIR` / `APP_CLIENT_DIR` (its tiers live
  under `apps/zen_demo/`), so the override path *is* exercised here; a root-level single-app
  layout (the file's defaults) is the untested shape.
- Verified: `task --list` parses with the app file included; `task deps`, `task generate`,
  `task verify:contracts` (green on a synced tree, red on a hand-edited `*.pb.dart`), `task build`
  and `task run:demo` all run through the delegation; `git grep 'task sync:contracts'` returns
  only the deliberate "before ADR-049" mentions.
- Lockstep version unchanged. No module, no dependency, no Flyway band.

---

## ADR-048 — The Data API exposure gate asserts what a migration role can deliver, and warns about the rest

**Date:** 2026-08-16 (authored 2026-08-14). **Status:** accepted. **Refines:** ADR-041, ADR-036.

> **Provenance, because the gap is part of the record.** This decision was authored on 2026-08-14
> as ADR-044 and shipped to `jzen-prod` — the image `zen-demo-server:8e634e2` served production
> for two days — but its commit was reachable from no ref and never reached `main`, so the log
> never carried it. The next deploy from `main` (2026-08-16) therefore failed in exactly the way
> described below, with the same three `supabase_admin` findings, and the commit was recovered
> from the object store. It is renumbered **048** because `main` has since assigned 044 to the
> supported-locale decision; references to "ADR-044" in the recovered commit message mean this
> entry.

### Decision

`MigrateOnlyRunner`'s Data API exposure check splits `pg_default_acl` findings on
`pg_has_role(current_user, defaclrole, 'USAGE')` — whether the connection is a member of the role
owning that default ACL, which is exactly the condition
`ALTER DEFAULT PRIVILEGES FOR ROLE <r>` requires.

- **Fatal (exit 3), unchanged:** any existing `public` object granting `anon`/`authenticated`
  something (`information_schema.role_table_grants`).
- **Fatal (exit 3), narrowed:** a `pg_default_acl` row naming `anon`/`authenticated` whose role
  this connection **is** a member of. This is ADR-041's actual case — a rotated DDL role whose
  defaults the checksum-triggered repeatable never re-revoked.
- **Warned every deploy, not fatal:** the same row for a role this connection is **not** a member
  of. The log names the residual, says no migration here can clear it, and points at the two things
  that do: per-table row-level security (ADR-036's second layer) and `deploy:cloudrun` ONE-TIME
  SETUP step 1d.

### What this supersedes, and why

- **"plus every `pg_default_acl` row in the `public` namespace whose ACL text names either role …
  Either is a refusal."** (ADR-041, *Decision*) → **refined.** *Why:* that predicate asserts an
  outcome no migration role can produce. `ALTER DEFAULT PRIVILEGES` requires membership in the
  target role, so a default ACL owned by a role the migration role is not a member of is not a
  revoke that failed — it is the gap `R__identity_data_api_lockdown.sql` documents in its own
  header ("Altering another role's default privileges requires membership in it, which the
  migration role does not have"). ADR-041 asserted the outcome without carrying that constraint
  across from the file it was hardening.

  A stock Supabase project ships exactly this: `supabase_admin` holds default privileges granting
  `anon`/`authenticated` on tables, sequences and functions, and it is what the dashboard's table
  editor creates as. So the gate as written refused **every** deploy on **every** Supabase project,
  permanently — and exit 3 has no override by design, so the deploy path was wedged with no
  documented way out. Found on the first deploy after ADR-041, on `jzen-prod`: three findings, all
  `supabase_admin` default ACLs, and **zero** actual table grants. Nothing was exposed; the gate
  simply could not pass.

  This is the failure mode ADR-034 named from the other direction. There the concern was a tool
  reporting success having checked nothing; here it is a gate that cannot report success at all.
  Both end the same way — a gate people learn to route around — which is why the fix is to make the
  assertion true rather than to add an override.

- **"an exposed grant has no legitimate 'proceed anyway' case the way a deliberate rollback does"**
  (ADR-041, *Decision*) → **upheld, and this entry is not an override.** No escape hatch is added.
  The unreachable-role case is reclassified as a warning because it is not something this deploy
  can fix, not because it is acceptable to ship past. A grant the migration role *could* have
  revoked still stops the deploy with no way around it.

### Consequence

- The residual is now stated on every deploy rather than implied by a refusal: a table created by
  the Supabase dashboard is exposed to the Data API on creation, and per-table RLS is what covers
  it. ADR-036's two-independent-layers reasoning is unchanged and is the thing being relied on.
- `verify:deploy:smoke`'s fixture is unaffected: it grants on a *table* (`zen_smoke_exposed`), which
  is the first check above and was not touched, so the gate is still proven to fire.
- Verified: `zen-identity` compiles; `task test:apps:server` green, 155 tests, 0 failures.
- The narrowing is deliberate scope reduction of a security gate and is recorded as such. What it
  gives up, stated plainly: the gate no longer claims "no public-schema object grants anon
  anything". It claims "nothing this role could have revoked is still granting, and here is what it
  could not". The second is true and checkable; the first was neither.

---

## ADR-047 — An application resolves jZen's `zen/v1` messages, never regenerates them; and an empty contract directory fails

**Date:** 2026-08-16. **Status:** accepted.

### Decision

Two defects, found while building the first application on jZen that is not `zen_demo`. Both sit in
the Dart proto codegen path, and neither is visible from inside this repository — which is the
point: they are the first findings that could only come from a second consumer.

**1. `protoc-gen-dart` writes relative imports, so framework messages could not cross a repository
boundary.** It has no equivalent of Go's `M` mapping. An application `.proto` that does
`import "zen/v1/common.proto"` gets generated code containing
`import '../../../zen/v1/common.pb.dart'` — a path that resolves to nothing inside the
application's package. Latent here: no `.proto` under `proto/zen/v1/` imports another one, so no
generated file in this repository has a cross-file import at all.

Two branches look like fixes and are not.

- *Forbid application protos from importing `zen/v1`.* Every application then redefines the shapes
  `ZenClient` already speaks — `ZenError`, `ZenStatus`, the page envelopes — and the redefinitions
  are not interchangeable with what the framework returns.
- *Let each application regenerate `zen/v1` into its own tree*, so the relative imports resolve.
  Worse, and **silently** so: the application's `zen.v1.ZenError` becomes a **different Dart type**
  from `zen_transport`'s, so the framework's own API stops type-checking against the messages the
  application built. Two copies of one proto type in one program is the failure, not the fix.

**What was done instead**, in three parts:

- The framework's generated messages move from `client/zen_transport/lib/src/generated/` to
  **`client/zen_transport/lib/generated/`** — a *public* path. Generated code imports per file, and
  a barrel cannot satisfy a per-message import; `package:zen_transport/src/…` is an implementation
  import, which the recommended lint set rejects. The directory keeps the name `generated` rather
  than becoming `proto/`, so the repository's existing `**/generated/**` conventions — the analyzer
  exclude in both `analysis_options.yaml`, `DART_FORMAT`'s find, `.gitattributes` — keep covering it
  without a second pattern to remember.
- **`zen:generate:proto:dart` in `Taskfile.app.yml`** generates the *application's* models: protoc
  is given both contract roots with `-I` (jZen's, via `TASKFILE_DIR`, and the application's) but
  only the application's protos as **arguments**, so `zen/v1` is resolved for typing and never
  emitted. The dangling relative imports are then rewritten to
  `package:zen_transport/generated/zen/v1/…`.
- The task **refuses to continue** if a `zen/v1` file lands in the application's tree anyway. The
  type-identity rule above is the one failure here that would not announce itself, so it is
  enforced rather than documented.

**2. `generate:proto:dart` printed "No .proto files yet, skipping" and exited 0.** Right for the
week in 2025 when `proto/` was an empty skeleton; wrong ever since (the directory holds six files),
and wrong for an application, where an empty contract root is a broken checkout. The branch is
deleted on both sides. No `PROTO_REQUIRED` knob: the framework does not need the tolerance either,
so with the branch gone the application-facing task inherits strictness with nothing to configure.
An application that has protos but declares none of its *own* — every one framework-owned, which is
zen_demo's case — is a different and legitimate state, and is reported rather than failed.

### Supersedes

- STANDARDS "Code generation", which named `lib/src/generated/**` as the tracked path. Also
  `proto/README.md`, `client/README.md`, `client/zen_transport/README.md`, ROADMAP step 3, and the
  `sync-contracts` skill, all of which carried the old path.
- ADR-046's list of what has moved into `Taskfile.app.yml` — `generate:proto:dart` is the third
  task to move, and the first that an application needs and this repository can only partly
  exercise.

### Consequence, and what is and is not proven

`task generate:proto:dart` regenerates the framework messages **byte-identically** at the new path
(only renames in `git status`), `dart analyze zen_transport` is clean, and `task test:client` is
green at 42 passing.

The import rewrite itself **cannot be exercised by this repository**: zen_demo declares no protos of
its own — `demo.proto` is framework-owned, under `proto/zen/v1` — so running the application-facing
task here correctly reports "no application protos" and emits nothing. It was instead verified
against a throwaway application repository outside the tree: a proto declaring `package demoapp.v1`
and importing `zen/v1/common.proto` generated `thing.pb.dart` carrying
`import 'package:zen_transport/generated/zen/v1/common.pb.dart' as $0;`, with no relative import
left and no `zen/v1` directory emitted, idempotent across two runs. That is a manual proof, not a
gate. The gate arrives with application #2's own contract check, or with the conformance test-jar
ADR-042 defers to the same moment; asserting it here would mean maintaining a fake application
inside the framework, which is the cost ADR-042 already declined to pay early.

Two smaller things were measured rather than assumed, and are recorded because both cost time. A
var in `Taskfile.app.yml`'s `vars:` map that references another var in the same map reads that
var's **default**, not the value the include supplied — `{{.APP_NAME}}_client` resolved to
`app_client` for an application that had passed `APP_NAME` — so the default output path is built in
the task body, where the reference resolves correctly. And a walk-up loop terminating on `"."` or
`"/"` never terminates on a relative path, because `${p%/*}` returns `p` unchanged once no slash is
left; it terminates on the previous value instead.

---

## ADR-046 — The orchestration an application needs is extracted into `Taskfile.app.yml`, and jZen consumes it the same way

**Date:** 2026-08-15. **Status:** accepted.

### Decision

`Taskfile.yml` was written when there was exactly one application, and it shows: `DEMO_SERVER_DIR`,
`DEMO_CLIENT_DIR`, `SERVICE_NAME: zen-demo-server`, paths relative to this repository's root. An
application built on jZen could not reuse any of it. It could copy the shapes, or it could
`includes:` the file and get tasks that build **zen_demo** — reuse in appearance only.

**The application-facing half moves into `jZen/Taskfile.app.yml`**, written against variables
rather than against zen_demo, and included by the consuming repository:

```yaml
includes:
  zen:
    taskfile: ../jZen/Taskfile.app.yml
    vars: {APP_NAME: prudent, CLIENT_DIR: client, SERVER_DIR: server}
```

Three go-task facts make it work, and they were **measured before the file was written**, not
assumed: an included file's tasks run in the *including* repository's directory; `ROOT_DIR` is the
consumer's root while `TASKFILE_DIR` is jZen's, which is how a task operates on the application's
files while reaching back into the framework checkout (`{{.TASKFILE_DIR}}/server/mvnw`); and
`vars:` on the include override the file's defaults.

**One file, not a `taskfiles/` directory.** A folder whose only job is to hold a single member is a
container for something that does not need containing — `ZEN_ARCHITECTURE.md` §5, "fewer files,
fewer indirections". A second reusable taskfile is what earns a folder, and there is not one.

**jZen consumes it exactly as an application does**, through `includes:` in its own `Taskfile.yml`
with `APP_NAME: zen_demo`. This is the load-bearing half of the decision. A reusable file the
framework does not itself use is a file that drifts, and the claim "an application can orchestrate
itself with this" is only true while something does. `generate:l10n` and `build:apps:runners` are
the first two tasks moved; both now exist once, and `Taskfile.yml` keeps their documented names by
delegating.

### Scope, and what deliberately did not move

Moved: `info` (which jZen checkout, at which revision, and whether it is dirty),
`framework:install` (the local-repository prerequisite an application's own Maven build cannot
express), `deps`, `generate:l10n`, `test:client`, `build:runners`.

Not moved: the contract loop, the server build, the local stack, the deploy, and every framework
gate. They are still zen_demo-shaped and are migrations to make one at a time, each proven against
zen_demo first. **Recording that as a known limit rather than a plan**: a task living in both files
can drift, which is an argument for finishing the move, never for keeping two copies.

Anything that names zen_demo stays out, as does anything an application would have to fight rather
than configure — a task needing `if APP_NAME == …` has been put in the wrong file.

### What this supersedes, and why

- **ADR-014 and ADR-032's framing of `Taskfile.yml` as "the single orchestrator"** → **refined:**
  one orchestrator, now in two files, one of which is the reusable half. *Why:* the rule was about
  never running a second build driver beside `task`, and that is untouched — `includes:` is
  go-task composing itself, not a second tool. What changes is that "single" described a *file*
  when it meant a *tool*.
- **STANDARDS "Orchestration", by extension.** The prohibition on a second build driver stands;
  the implication that all orchestration lives in one file does not.

### Consequence

An application can orchestrate itself against jZen without copying anything, and the parts it
reuses are the parts jZen itself runs. `task zen:info` answers the question a path-consumed
framework otherwise leaves unanswerable — *which* jZen is this — by reporting the checkout's
revision and warning when it is dirty, because with no version boundary between the repositories
a commit is the only honest answer.

Two defects were found by running the extracted file rather than by reading it, and both are worth
recording because they are the failure modes this repository legislates against:
`[ -d dir ] && build || true` turns a **failed build into a pass** (the `|| true` cannot tell a
missing directory from a compiler error), and under `set -e` a false `[ -d "$root" ] &&` as a
loop's last statement makes the loop's status 1 and kills the script — a task that fails without
running anything. Both are now `if` statements, with the reason written beside them.

Verified: `task build:apps:runners` through the delegation is byte-for-byte the same outcome as
before it (macOS, iOS simulator and Android built; Linux and Windows skipped audibly), a scratch
consumer outside this repository resolves `zen:info`, `zen:generate:l10n` and `zen:test:client`
against its own root, and `task generate:l10n` still finds all four localized packages.

Lockstep versioning is unchanged at `0.1.0`. No module, no dependency, no Flyway band.

---

## ADR-045 — Linux and Windows are delivery targets; their gate is a real build on a real host, in CI

**Date:** 2026-08-15. **Status:** accepted.

### Decision

jZen claims to be a framework for new applications (ADR-001). A framework that cannot deliver a
desktop app on two of the three desktop operating systems is not complete, so **Linux and Windows
join macOS, iOS, Android and web as first-class delivery targets of the client tier.**

Most of the framework already handled them and nothing knew it:

- `zen_core` has declared `zenIsLinux`, `zenIsWindows` and `zenIsDesktop = macOS ‖ linux ‖ windows`
  all along, and `zen_ui_navigation` branches on `zenIsDesktop` — the desktop navigation was never
  macOS-specific.
- The transport codec seam splits **native vs web**, not per-OS, so `test:client:matrix` needs no
  new rows: Linux and Windows are already covered wherever macOS is.
- CI runs on `ubuntu-latest`, and `test:client` compiles every Flutter widget test with
  `ZEN_PLATFORM=linux`. The Linux *code path* has been compiled and tested on every commit for
  as long as CI has existed.

What was missing was the only thing that actually proves a delivery target: **a build of the real
runner.** The reference app had `android ios macos web` and no `linux/` or `windows/` directory, so
neither had ever been built. That is now closed:

1. **`zen_demo_client` gains `linux/` and `windows/` runner directories.** The reference app is the
   framework's evidence; a target it cannot build is a target jZen does not have.
2. **`build:apps:runners` builds every runner the host can, and says so when it cannot.** It gains
   a Linux branch and a Windows branch beside the existing Apple and Android ones, host-detected
   (`uname -s`, with `MINGW*`/`MSYS*`/`CYGWIN*` recognised as Windows), and skips **loudly** — the
   rule ADR-012 set for the Apple targets, applied to two more.
3. **CI is where the desktop gate lives, because it cannot live anywhere else** (see below). The
   existing Linux job additionally builds the Linux desktop runner, and a new `windows-latest` job
   builds the Windows one.
4. **`run:demo:native` and `test:client` learn the two platforms** — the former's allowlist was
   `macos|ios|android`, the latter mapped every non-Darwin host to `linux`.

### The verification boundary, stated precisely

Flutter does **not** cross-compile desktop targets, and this is measured, not assumed — on the
delivery machine (`arm64` macOS), against a throwaway project:

```
flutter build windows  →  "build windows" only supported on Windows hosts.
flutter build linux    →  "build linux" only supported on Linux hosts.
```

So the three tiers of verification are different things, and conflating them is how a framework
claims a platform it has never shipped:

- **Logic** — verified everywhere, including the delivery machine. The per-OS branching is
  compile-time constants (`zenIsLinux`, `zenIsWindows`) and the only conditional imports are
  `dart:io` vs `dart:html`, not per-OS, so widget tests compile and pass under any `ZEN_PLATFORM`
  on any host. This proves the code path, **not the app**.
- **The runner build** — only on a matching host, therefore only in CI. This is the gate.
- **Running the built app** — possible for Linux in CI under `Xvfb`, and deliberately **not done
  yet**; a named next step rather than a silent gap. The full-stack `test:e2e` (Supabase + Quarkus
  + the app, no mocks) stays **Linux-only**: the Windows runner cannot practically host the Linux
  containers Supabase needs, so a Windows end-to-end would be a different, weaker test wearing the
  same name.

**This forces a documented exception to a rule jZen has held since ADR-012**: "every command shown
was run on the delivery machine". For Windows that is now structurally impossible — no macOS
machine can run it. The Windows claim is therefore phrased as **"verified on `windows-latest` in
CI"** wherever it appears, and the difference is stated rather than blurred. A README that claimed
otherwise would be a claim nobody could reproduce.

### Cost, taken deliberately

CI goes from one operating system to two. That is the full-fanout wall-time pressure STANDARDS §25
and ADR-026 name as a second-application trigger, arriving early and for a different reason. It is
accepted because the alternative is a framework whose platform list is aspirational. **macOS and
iOS remain outside CI** on the existing cost reasoning (a `macos-latest` runner bills at several
times the Linux rate, and `build:apps:runners` covers them on a developer's machine) — so the
matrix is `ubuntu-latest` + `windows-latest`, not three.

### What this supersedes, and why

- **ROADMAP and the client READMEs' implied platform set (Apple, Android, web)** → **widened to
  include Linux and Windows.** *Why:* the constants and the desktop navigation branch already
  existed, so the documents understated what the framework contained while overstating what it had
  proven. Both halves are now true.
- **ADR-012's "every command shown was run on the delivery machine"** → **narrowed**, with Windows
  named as the exception and CI named as its evidence. *Why:* a rule that cannot hold must say so;
  silently breaking it is how documentation stops being trustworthy.
- **The CI comment "the macOS and iOS runners … a cost decision, not an oversight"** → **kept, and
  extended** to say why Windows was worth the cost when Apple was not: Apple targets are verifiable
  on the delivery machine, and Windows is verifiable nowhere else.

### Consequence

Every delivery target the reference app declares is now built by something on every commit, except
the two Apple ones, which are built locally and announced when skipped. `zenIsWindows` is compiled
for the first time. An application choosing Linux or Windows is choosing a supported platform
rather than breaking new ground — which is what ADR-001's claim requires, and what the second
application asked for.

Lockstep versioning is unchanged at `0.1.0`. No Flyway band is claimed, no module was added, and
no dependency was added: the runner directories are Flutter scaffolding, and the rest is
orchestration.

---

## ADR-044 — The supported locale set belongs to the application; jZen declares only what it ships

**Date:** 2026-08-15. **Status:** accepted.

### Decision

`ZenLocales` conflated two sets under one name, and the second application broke on it immediately.
The two are separated, and the framework's half becomes a **floor, not a ceiling**.

- **A — the locales jZen's own packages ship strings for.** Legitimately the framework's, and an
  honest thing to declare. Today `{en, uk}`.
- **B — the locales the product supports.** Always an application decision.

`ZenLocales` declared **A** and every consumer used it as **B**. The framework did not merely omit a
locale it had no strings for; it **erased** one, in three places: `resolve()` clamped any unknown
tag to `en` and `UserStore` ran every registration's `Accept-Language` through it, so a Polish
user's `users.language` was written `en`; each generated delegate answered
`isSupported(locale) => ['en','uk'].contains(...)`, so under `Locale('pl')`
`IdentityLocalizations.of(context)` was null and a framework screen **crashed** rather than
degrading; and each localized package asserted its generated `supportedLocales` equalled
`ZenLocales.supported`, so the framework's own suite failed on the application's decision.

Five coupled changes, and **no locale is added to jZen**:

1. **`supported` → `shipped`, on both stacks.** `ZenLocales.shipped` / `ZenLocales.SHIPPED` is "the
   locales jZen's own packages ship strings for", still `{en, uk}`, still hand-mirrored across the
   two declarations. The rename is the load-bearing part: the old name is what invited every
   consumer to read an inventory as a policy. (`default` was considered and is impossible — a
   reserved word in both languages.)
2. **The supported set is supplied by the application, per tier, the way that tier already does
   config.** Server: the runtime MicroProfile property `zen.i18n.supported`, defaulting to the
   shipped set, injected where resolution happens (`UserStore`, `EmailService`). Client: a
   compile-time `const` list the app hands to the delegates it composes. This is not a new
   concept — it is the existing runtime-server / compile-time-client split (BLUEPRINT "The
   compile-time config rule") applied to one more value.
3. **Resolution takes the set as an argument.** `resolve(tag, against:)` /
   `resolve(tag, supported)` and `fromAcceptLanguage(header, supported)`; the single-argument forms
   remain, delegating to `shipped`, so a caller that genuinely means "the framework's own set"
   still reads that way. `users.language` can now hold a tag jZen ships no strings for.
4. **Framework delegates degrade instead of refusing.** Each localized package exports a delegate
   whose `isSupported` is unconditional and whose `load` resolves exact → primary subtag →
   `fallback`. An application supporting a locale jZen has no strings for now gets **framework
   chrome in English and its own content in Polish**, rather than a null-assertion crash. The
   pure resolution stays in `zen_core`; the Flutter glue is four lines per package, which is why
   this needs no new package and no shared base class.
5. **An application may translate framework strings without the framework shipping that locale.**
   The generated `XLocalizations` classes are `abstract` and exported, so an app subclasses one and
   composes its own delegate **before** jZen's — Flutter's `Localizations` takes the first delegate
   per type that supports the locale. The override is deleted the day jZen ships that locale. This
   is a documented seam, not a fork.

**Rejected: `MyLocales extends ZenLocales`.** It reads well and cannot work. `ZenLocales` is a
static holder (`abstract final class` in Dart, a private-constructor `final class` in Java); Dart
does not inherit static members at all, and Java *hides* rather than overrides them — so
`PrudentLocales.SUPPORTED = {en,uk,pl}` would compile while every framework call site kept reading
`{en, uk}`. A silent, compiling, wrong result is the failure mode this codebase reserves its
loudest rules for. It is also the ceremony `ZEN_ARCHITECTURE.md` §5 rejects: the app supplies a
value, it does not extend a base class.

### What this supersedes, and why

- **BLUEPRINT "Client localization": "`ZenLocales` (in `zen_core`) is the client's single
  declaration of the supported set … Each package tests its generated `supportedLocales` against
  it, so an ARB set cannot drift from what the server can answer in"** → **split.** *Why:* the
  drift check is worth keeping and is retained against `shipped`; the claim that one declaration is
  *the* supported set is what an application cannot live with. The set a package ships and the set
  a product supports are different facts.
- **ADR-009's "Adding a locale to jZen … needs no code edit on either [stack]: … then the tag in
  `ZenLocales` on each side"** → **refined.** *Why:* it described adding a locale **to the
  framework**, which is still exactly right. It was silently read as the only way an application
  could gain one, which is what this entry corrects.
- **ADR-008 pt.3's "`ZenLocales` (in `zen-core`) is the single declaration of the supported set"**
  → **reframed** to the single declaration of the *shipped* set, with the supported set config-
  supplied. *Why:* same conflation, server side. The `users.language` clamp it produced was a data
  defect, not a styling one.
- **`client/README.md` and `client/zen_core/README.md`, "the single declaration of the locales jZen
  supports (`{en, uk}`)"** → **corrected** to what jZen *ships*.

**Not superseded, and worth stating:** ADR-007 (the locale is ambient, sent as `Accept-Language`
per request), ADR-009's typed-generated-accessors decision, and the tracked-vs-generated rule are
all unchanged. So is ADR-010's bar — this entry adds no capability on speculation. It removes a
coupling that the first real second consumer broke on, which is the evidence ADR-010 asks for.

### Consequence

An application declares its own languages and jZen stops ratifying them. jZen ships `{en, uk}` and
says so; an app shipping `{en, uk, pl}` needs no framework change, no fork, and no locale added
upstream. A locale the framework has no strings for degrades per delegate instead of crashing, and
the ARB-drift gate that motivated the original assertion survives intact against `shipped`.

The trigger for jZen to *ship* a new locale is unchanged and unmet: ARB files in every localized
package plus a `@Localized` bundle variant and templates server-side. An application wanting one
language is not that trigger — it is what item 5 exists for.

Lockstep versioning is unchanged at `0.1.0`. No Flyway band is claimed (200-299 remains free), no
module was added, and no dependency was added on either stack.

**Verified on the delivery machine.** `task test:client` green — **321** tests (`zen_core` 89,
`zen_identity` 54, `zen_secure_store` 8, `zen_transport` 68, `zen_ui_identity` 58, navigation
example 2, `zen_ui_navigation` 42); `task test:apps:client` **11**; `task test:apps:server` **158,
0 failures**. `task verify:boundaries`, `task verify:docs` (18 LICENSE copies byte-identical) and
`task sync:contracts` ("Contracts in sync.", "Generated localizations correctly untracked.") are
green.

The new proof is behavioural on both stacks, because every failure this entry fixes was silent:

- `ApplicationLocaleSetTest` (`@QuarkusTest`, `zen.i18n.supported=en,uk,pl` via `@TestProfile`)
  registers a user with `Accept-Language: pl-PL` and asserts `users.language` **reads `pl` out of
  the database** — the clamp wrote `en` there, and that column is email's only locale source. Its
  second case registers `de` and asserts `en`: the set is wider, not open.
- `identity_localizations_test.dart` pumps a real `LoginScreen` at `Locale('pl')` under an app set
  of `{en, uk, pl}` and asserts it renders English rather than throwing, then pumps the same tree
  with an app-supplied Polish delegate and asserts the app's wording wins.
- `navigation_localizations_test.dart` asserts the same degradation for its own delegate, and both
  packages pin that the *generated* delegate still refuses `pl` — the difference between the two
  is the entire mechanism.
- `zen_locales_test.dart` adds the `against:` case: `pl` survives an application set and still
  falls back under the framework's own.

**Checked against the artefact production actually ships, not only the JVM.**
`task build:server:native` is green (6m03s, a 145 MB `linux/amd64` binary), and that binary was
run in an `amd64` container against a throwaway Postgres: the migrate job applied its 9 migrations
and the service started in **1.010s under `%prod` with `ZEN_I18N_SUPPORTED=en,uk,pl` set and no
configuration complaint**. This mattered because the injected value is an `Optional<List<String>>`
and native images resolve config differently from a JVM - it is read from an instance field at
runtime, so nothing about it is folded into the image, while `ZenLocales.SHIPPED` is a genuine
constant and correctly is.

**One correction found by testing rather than by reading.** The seam works only if the
application's delegate is composed **first** and returns a `SynchronousFuture`. An override placed
after jZen's loses (`Localizations` takes the first delegate per type that supports the locale),
and an `async` load leaves the type unresolved for a frame, during which the framework's delegate
answers in its place. Both are now stated where an implementor will read them — the delegate
doc comments, the `zen_ui_identity` library docs, and the test that would otherwise pass for the
wrong reason.

**One asymmetry the native image forces, and it is not obvious.** `zen.i18n.supported` is
*runtime* config, so an operator can widen the set on a deployed service — but the native image
bakes JDK locale data at **build** time, and Quarkus defaults to `-H:IncludeLocales=en-US`.
Anything resolving through `java.util.Locale` (date, number and currency formatting) therefore
formats as `en-US` in a native binary no matter what the runtime set says. jZen's own i18n is
unaffected because it is string-keyed throughout — Qute picks a template by filename and
`@Localized` picks a bundle by tag — but an application that formats money or dates server-side
must also set the build-time `quarkus.locales`. Two properties, deliberately: the languages a
product *answers in* are an operational choice, while the locale data compiled into a binary is a
build artefact, and pretending otherwise would produce a service that accepts `pl` at runtime and
silently formats it as English. The Cloud Run deploy passes `ZEN_I18N_SUPPORTED` through
(`--set-env-vars` replaces the whole environment, so a variable not passed is a variable removed),
and treats a blank value as unconfigured rather than as an empty set — `BlankLocaleSetTest` pins
that, because a blank variable is what an unset export actually produces at deploy time.

Two smaller things landed with it: the Java `resolve` now splits on `[-_]` like its Dart mirror
(it split on `-` only, so `uk_UA` resolved to the fallback on one stack and to `uk` on the other),
and the per-locale generated classes (`IdentityLocalizationsEn` and friends) are now exported,
without which "subclass the fallback and override a few getters" was not actually reachable from
outside the package.

---

## ADR-043 — The shipped image gets an SBOM and a keyless signature; the build itself stays where it is

**Date:** 2026-08-14. **Status:** accepted. **Closes:** `docs/plans/SECURITY-ARCHITECTURE-REVIEW.md`
F6.

### Decision

- **Record what shipped.** `cyclonedx-maven-plugin` is added to
  `apps/zen_demo/zen_demo_server/pom.xml` — the one `<packaging>quarkus</packaging>` module — bound
  to the `package` phase, writing a CycloneDX SBOM to `target/bom.json` on every `mvn package`,
  including the native build `deploy:cloudrun` runs. Measured: 253 components, generated in
  roughly a second — negligible against the ~5m35s native build it rides along with.
  `skipNotDeployed=false` is set explicitly: the plugin's default skips any module with
  `maven.deploy.skip=true`, which `quarkus-maven-plugin` sets for every app module (none of them
  are ever `mvn deploy`ed to a Maven repository — they ship as container images instead), and that
  default would have silently produced no SBOM for the only module that needs one.
- **Sign the image, keyless.** `Taskfile.yml`'s `deploy:cloudrun`, immediately after `docker push`
  and before the migration job starts, runs `cosign sign` on the pushed image and `cosign attest
  --type cyclonedx` on `target/bom.json` — both **keyless** (Sigstore Fulcio + Rekor), not a stored
  key pair. No private key is generated, stored in Secret Manager, or rotated.
- **Verify before trusting.** `cosign verify` and `cosign verify-attestation` must both succeed
  against `COSIGN_CERT_IDENTITY`/`COSIGN_CERT_OIDC_ISSUER` before the migration job or `gcloud run
  deploy` runs — fail-closed, the same shape `MigrateOnlyRunner`'s schema gate (ADR-041) already
  uses. `COSIGN_CERT_IDENTITY` has no default; `deploy:cloudrun` refuses to run without it, the
  same shape `RUNTIME_SERVICE_ACCOUNT` (F1) already established — an empty identity would make the
  gate accept a signature from anyone, which is not a gate. `COSIGN_CERT_OIDC_ISSUER` defaults to
  `https://accounts.google.com`. `cosign` is added to `task doctor` as presence-only, the same
  category as `docker`/`gcloud` — a deploy-time client, not a pinned build input.
- **Keyless over a stored key pair, and why.** The review asked for a deliberate choice, not a
  default. Keyless wins on this repository's actual shape for three reasons: (1) there is no CI
  deploy credential at all (F6's own finding — deploy is manual, by a person), so there is no
  automation identity a stored key would need to represent; a human is already the one authorizing
  every deploy, and keyless just makes that identity verifiable instead of implicit. (2) The trust
  anchor becomes a real OIDC identity, checkable against Sigstore's public Rekor transparency log,
  rather than "whoever holds this key file" — stronger, not weaker, for a single maintainer. (3) It
  adds no new Secret Manager entry and no private-key rotation story. The cost is real and is taken
  knowingly: a live dependency on Fulcio/Rekor availability at deploy time, and an interactive
  browser OIDC login partway through `task deploy:cloudrun`. That was judged acceptable because the
  same command already depends on an interactive `gcloud auth login` — this adds one more login to
  a flow that already has one, not a new category of friction.
- **Not done, deliberately.** The native build stays local. `.github/workflows/ci.yml`'s own
  "Deliberately NOT here" reasoning (CI verifies; it never ships) is not reopened by this entry —
  the review was explicit that this finding is about the artifact that ships, not about moving the
  build, and this decision agrees.

### What this supersedes, and why

- **Nothing in an earlier doc is reversed.** F6 found no SBOM, no signature, no attestation
  anywhere in the pipeline — SLSA level 0, stated as a finding rather than a prior decision. This
  entry is the first decision recording the resulting posture, not a change to one.

### Consequence

**State plainly what is now verifiable and what still isn't — no SLSA level number is claimed.**
Verifiable: the image that ships carries a CycloneDX SBOM and a signature, both bound to a specific
human OIDC identity and anchored in Rekor's public transparency log, and `deploy:cloudrun` will not
proceed to migrate or deploy an image that fails that check. Not verifiable, and not claimed to be:
the build itself is neither hermetic nor reproducible — it still runs on a developer's workstation
(`task build:server:native`), and CI still never touches the artifact that ships, exactly as
`ci.yml`'s own comment already argues it should not.

**Verified this pass, and how.** `task doctor` (cosign added, green), `task sync:contracts`
(in sync), and `task test` (155 backend tests green; `test:e2e` did **not run** — ports
54321/54322 were held by another product on this machine, the same constraint prior passes
recorded, not a result of this change) all ran clean. The `cosign sign` / `cosign attest` /
`cosign verify` / `cosign verify-attestation` mechanics were verified functionally against a
disposable local scratch registry (`localhost:5500`, torn down after), using a throwaway
`cosign generate-key-pair` key pair as a stand-in for the interactive keyless flow: all four
commands succeeded, `verify-attestation`'s payload round-tripped the actual `bom.json` content
through the in-toto envelope, and `cosign verify` was separately confirmed to fail closed
(non-zero exit) against an unsigned image. **The real keyless OIDC round trip was not exercised
end to end in this pass** — completing Sigstore's login requires a browser this environment does
not have; it will run for the first time on the next actual `task deploy:cloudrun`, with the
operator's own go-ahead.

---

## ADR-042 — Framework wiring gets proof, not just logic: a conformance test-jar, decided now, built when app #2 starts

**Date:** 2026-08-14. **Status:** accepted (shape only — no module built yet). **Closes:**
`docs/plans/SECURITY-ARCHITECTURE-REVIEW.md` F8.

### Decision

- **Shape: a conformance test-jar**, not a static `verify:assembly` gate. When it is built, the
  six `*WiringTest` classes that exist today only in `apps/zen_demo/zen_demo_server`
  (`SecurityHeadersWiringTest`, `CsrfWiringTest`, `RateLimitWiringTest`,
  `CorsCredentialsGuardWiringTest`, `MigrateOnlyWiringTest`, `StaticCacheHeadersWiringTest` — one
  more than the review counted) move into a new module, `zen-conformance`, or ship as
  `zen-transport`'s Maven `test-jar` classifier. An application declares it in test scope and the
  tests run against that application's own assembled container.
- **Why a test-jar and not a static gate.** The two candidates check different things. A
  `verify:assembly` script can only inspect a built artifact's Jandex index and bean list —
  static presence. The existing `*WiringTest` classes already do something strictly stronger:
  each is `@QuarkusTest` code that asks a **live CDI container**,
  `beanManager.resolve(beanManager.getBeans(SomeClass.class))`, whether the bean actually
  activated — which also catches a bean that is discoverable but fails to wire correctly for some
  other reason a static index can't see. Every one of the six already follows the same
  mechanical shape (confirmed by reading `SecurityHeadersWiringTest`: inject `BeanManager`,
  assert one class resolves), which is what makes relocating them cheap rather than requiring a
  new mechanism to be invented.
- **What a second application has to do to use it:** declare the test-jar in test scope. Nothing
  else — the assertions ship with the jar and run against whatever container the app assembles.
- **Overlap with F9's `verify:modules` gate (ADR-039's sibling, already shipped): none that makes
  either redundant.** `verify:modules` is static — a `pom.xml` either runs `jandex-maven-plugin`
  or it doesn't. This test-jar is dynamic — the bean is actually resolvable in *this* assembled
  container. A module can pass the static gate and still fail a wiring test if some other
  assembly step (an exclusion, a dependency-version mismatch) breaks discovery a Jandex-presence
  check cannot see. Both stay.

### What this supersedes, and why

- **Nothing in an earlier doc is reversed.** F8 named the gap; this decides how it will be closed
  without closing it yet. Extends ADR-001's framework/application split: proof of wiring is
  something the framework now owns delivering, the same way it owns delivering the code.

### Consequence

**No module exists yet, deliberately.** The review argued, and this entry agrees, that the
payback arrives when a second application starts (ADR-026) — building `zen-conformance` today
would be six test classes maintained against a single consumer that already has them. What
changes today is that the shape is **decided**: when app #2 begins, this is "relocate six
classes into the already-agreed module" rather than "have the test-jar-vs-gate conversation
again." `apps/zen_demo/zen_demo_server` keeps its six `*WiringTest` classes exactly as they are
until that migration happens.

---

## ADR-041 — The Data API lockdown's outcome is asserted at deploy time, not re-derived from its cause

**Date:** 2026-08-14. **Status:** accepted. **Refines:** ADR-036, ADR-038. **Closes:**
`docs/plans/SECURITY-ARCHITECTURE-REVIEW.md` F10.

### Decision

- **`MigrateOnlyRunner`** (`server/zen-identity`) now runs a Data API exposure check
  immediately after a successful migration, on the same DDL-credentialed connection the
  migration itself used — not a second connection, and not once per boot (ADR-038's whole point
  is that nothing runs per boot in `%prod`). Guarded on the `anon` role existing, the identical
  guard `R__identity_data_api_lockdown.sql` already uses, so it is a no-op against the plain
  Postgres `@QuarkusTest`/Dev Services provisions.
- **What it checks:** every object in `information_schema.role_table_grants` for `table_schema =
  'public'` and `grantee IN ('anon', 'authenticated')` (objects that already exist and are
  exposed today), plus every `pg_default_acl` row in the `public` namespace whose ACL text names
  either role (a role other than the one the lockdown last captured is still handing out future
  grants). Either is a refusal.
- **New exit code, `EXIT_DATA_API_EXPOSED = 3`,** alongside the existing `0`/`1`/`2`. There is no
  override for it (unlike `zen.allow-schema-rollback` for exit `2`) — an exposed grant has no
  legitimate "proceed anyway" case the way a deliberate rollback does. `deploy:cloudrun`'s
  failure message and `verify:deploy:smoke`'s native-image integration test were both updated to
  know about it; the smoke test creates a throwaway `anon` role and a live grant specifically to
  prove the gate actually fires, not merely that its no-op guard compiles.

### What this supersedes, and why

- **"[the lockdown] holds for tables not yet written"** (`R__identity_data_api_lockdown.sql`'s
  own header, and ADR-036's reasoning) → **refined, not reversed.** *Why:* the security
  architecture review of 2026-08-13 (F10) found the future-table protection binds to
  `ddl_role := current_user`, captured once, at the moment the repeatable migration last ran. A
  repeatable only re-runs on checksum change; rotating the DDL role — which
  `application.properties` already contemplates as an operator action — does not touch that
  checksum. So the SQL file's own guarantee about future tables can silently stop applying to
  whoever is creating tables now, and nothing was checking that it still held. The SQL file is
  unchanged and still correct for the role it captured; this entry adds a second, independent
  check of the *outcome* rather than trusting the *mechanism* to still be aimed at the right
  role.
- **Two options were on the table** (widen `ALTER DEFAULT PRIVILEGES` to every table-owning role,
  vs. assert the outcome in `MigrateOnlyRunner`) and the outcome-assertion was chosen because it
  is strictly stronger: it also catches the file's own documented gap — a table created via the
  Supabase dashboard's table editor, which runs as `supabase_admin` and which no default-privilege
  widening naming Flyway-created-table owners would ever reach.

### Consequence

Verified functionally against a throwaway Postgres (not the hosted Supabase project — ports
54321/54322 were held by another product on this machine for the whole of this pass, same
constraint the original review recorded): a clean database migrates and exits `0`; manufacturing
an `anon` role plus a live `GRANT SELECT ... TO anon` on a scratch table makes the same image
exit `3` and name the exposed table in its log; revoking the grant returns it to exit `0`. This
is deliberately closer to the real failure mode than the SQL file's own guard, which only proves
"no anon role" rather than "no exposure" — see §8 Q2 of the review for the `psql` query that
would additionally verify this against the hosted project once the ports are free, which remains
unverified by this entry.

`R__identity_data_api_lockdown.sql` is untouched. Widening its `ALTER DEFAULT PRIVILEGES` to
every table-owning role (the review's Option 1) was not taken — the outcome assertion in
`MigrateOnlyRunner` makes it unnecessary as a *detection* mechanism, though it would still
narrow the window between a role rotation and the next deploy catching it, and is left as a
cheap follow-up if wanted rather than bundled into this scope.

---

## ADR-040 — The undocumented `msgpack` alias is removed from `X-Zen-Transport`

**Date:** 2026-08-13. **Status:** accepted. **Amends:** ADR-011. **Closes:**
`docs/plans/SECURITY-ARCHITECTURE-REVIEW.md` F15.

### Decision

- **`ZenTransportFormat.parseOrNull`** (`server/zen-transport`) no longer accepts `"msgpack"` as an
  alias for the binary format. The header now parses exactly `json` and `protobuf` — the two values
  every tracked document already claimed it supported — and any other value, `msgpack` included,
  falls through to `negotiate()`'s existing behaviour: a content-type sniff, then default JSON. No
  request is ever rejected by an unrecognised header value; that property is unchanged.
- **Deleted, not documented.** `client/zen_transport`'s Dart `ZenTransportFormat` never emitted
  `msgpack` — confirmed by grep across `client/` and `apps/` before deletion — so nothing in the
  product depended on the alias resolving to protobuf. Documenting a third wire value nobody sends
  would have cost more than it returned.
- **`CLAUDE.md` and `BLUEPRINT.md`** are also corrected in the same change: both stated that
  `ZenTransportFilter` "rewrites `Accept`/`Content-Type`". It rewrites only `Accept`
  (`ZenTransportFilter.java:44`) — the **request** body's parser is selected independently, by the
  client's own `Content-Type` via `@Consumes`, not by `X-Zen-Transport`. The behaviour was always
  safe (the two selections are independent, so the header could never steer a body into the wrong
  parser), but the documents described the framework's core mechanism incorrectly.

### What this supersedes, and why

- **"One item is deliberately left alone. … Removing the alias is a small behavioural decision for
  a later step."** (ADR-011, discussing `ZenTransportFormat.parseOrNull`) → **fulfilled.** *Why:*
  the security architecture review of 2026-08-13 (F15) is that later step — it re-confirmed no test
  asserted the alias and no client emitted it, which is exactly the precondition ADR-011 named for
  removing it without a compatibility concern.
- **"`ZenTransportFilter` … rewrites `Accept`/`Content-Type`"** (`CLAUDE.md` "The dual-mode transport
  seam", `BLUEPRINT.md` "Quarkus implementation" step 1) → **corrected.** *Why:* verified on the wire
  and in source — a protobuf body sent with `X-Zen-Transport: json` is still parsed by the protobuf
  reader, because request parsing never consulted the header to begin with.

### Consequence

**This is a public wire-contract change**, stated plainly: a caller that was (undocumentedly)
relying on `X-Zen-Transport: msgpack` resolving to protobuf now gets JSON instead — matching the
two-value contract the documentation always described, never a rejected request. `task test` and
`task sync:contracts` are green with no other change required, since neither language's test suite
asserted the alias. `CLAUDE.md` and `BLUEPRINT.md` now describe the seam's actual behaviour;
`task verify:docs` passes.

---

## ADR-039 — `task audit` is wired into CI on a schedule; it had never actually run there

**Date:** 2026-08-13. **Status:** accepted. **Amends:** ADR-034. **Closes:**
`docs/plans/SECURITY-ARCHITECTURE-REVIEW.md` F5.

### Decision

- **A new, separate workflow file, `.github/workflows/audit.yml`,** runs `task audit` on a weekly
  `schedule:` (`cron: "17 6 * * 1"`) and on `workflow_dispatch:`, with `permissions: contents:
  read`. Not a job inside `ci.yml`: a third-party advisory published overnight must not block an
  unrelated pull request the way a red `ci.yml` run would, which is the same reasoning ADR-034
  already gives for keeping `task audit` out of `task test` — it asks a remote service a question
  whose answer changes when nothing in the repository changed.
- **`.github/dependabot.yml`** now covers the `github-actions` ecosystem (weekly). Not the Java or
  TypeScript ecosystems `task audit` already checks — that would be two tools answering the same
  question on two different schedules — but the third-party Actions `ci.yml` invokes, which nothing
  previously watched, and which is what would keep F12's SHA pins current if that finding is worked.
- **The one live advisory closed.** `task audit:admin` was failing on a moderate DOMPurify XSS
  (GHSA-55q2-fjhq-7xh7), transitive through `react-admin > ra-ui-materialui > dompurify` in the
  admin panel — the highest-privilege surface in the system. `ra-ui-materialui`'s own dependency
  range on `dompurify` (`^3.2.4`) already permitted the patched `3.4.13`; the lockfiles
  (`admin/pnpm-lock.yaml`, `apps/zen_demo/zen_demo_admin/pnpm-lock.yaml`) were simply pinned to a
  stale resolution. No `react-admin` version bump was needed — `pnpm update dompurify` in each
  package sufficed.

### What this supersedes, and why

- **"[`task audit`] belongs in CI on a schedule and before a release"** (ADR-034, Decision) →
  **fulfilled, not reversed.** *Why:* the security architecture review of 2026-08-13 found
  `.github/workflows/ci.yml` had no `schedule:` trigger and never invoked `task audit` at all —
  `grep -n 'audit' .github/workflows/ci.yml` matched nothing. The gate ADR-034 built was correct
  and, on the one occasion it had been run by hand, had already caught a real advisory; nothing
  had ever made it run on its own. ADR-034's reasoning stands unchanged — only the wiring it
  asserted, and did not yet have, now exists.
- **"before a release"** is *not* closed by this entry. No release checklist exists in this
  repository yet for `task audit` to be wired into; that half of ADR-034's sentence remains
  aspirational until one does.

### Consequence

`task audit` is green (`task audit:server`: 259 Java dependencies, clean; `task audit:admin`:
clean on the finding this entry closes). The gate now fires on its own weekly and on demand,
rather than only when a human remembers to type the command — which is the defect the review
named: not that the gate could lie, but that nothing made it run.

---

## ADR-038 — Migration runs at the deploy, and the binary-and-schema agreement check is abandoned at boot rather than moved

**Date:** 2026-08-10. **Status:** accepted. **Supersedes:** STANDARDS "Deployment model" and
"Database migrations" in respect of *when* Flyway runs, and STANDARDS "Deployment model"'s boot
figures (ADR-027's 2.9–4.8 s / 3.0 s boot), which the performance audit re-measured.
**Refines:** ADR-031, whose separate Flyway connection now leaves the boot path entirely as a side
effect. ADR-008's version-band reasoning and ADR-033's timestamp versions are untouched: this entry
changes *when* migrations are applied, not what they are or how they are named.

### Context, and the measurement the decision was taken on

`quarkus.flyway.migrate-at-start=true` was unprofiled, so every cold start migrated and validated.
Production is `--min-instances=0`, so the container is replaced around two dozen times a day, and
each of those boots paid the full cost to conclude there was nothing to do. Measured in the
performance audit (2026-08-08, 173 cold starts out of seven days of logs; the `Database:` →
`Schema "public" is up to date` window was **1.423 s** median over 44 boots of one revision and
**1.434 s** over 36 of another — flat to within 25 ms, i.e. a fixed charge):

| Configuration | DB round trips at boot | Connections | Saving |
|---|---|---|---|
| As shipped: migrate + validate at start | 53 | 4 | — |
| `migrate-at-start=false`, `validate-at-start=true` | 41 | 4 | ~420 ms |
| **`migrate-at-start=false`, `validate-at-start=false`** | **12** | **2** | **~2,100 ms** |

**Validation is ~80% of that cost, and validation is the guarantee.** So the decision the owner took
on 2026-08-08, with this split in front of them, is not "move migration": relocating migration alone
buys ~420 ms and needs all of the deploy machinery anyway. It is to take the full ~2,100 ms, which
means **giving up the boot-time check that a running binary and its schema agree**. Recording it as
a relocation would misdescribe it.

**What it is worth, honestly.** ~2.1 s of cold start and **$0.05/month**. It is the largest task in
the remediation and its smallest saving. The case for it is the 2.1 seconds a visitor waits for a
first request, not the bill, and a report of this work that presents it as a cost saving is
misrepresenting it.

### Decision

- **`%prod` neither migrates nor validates at start.** `%dev` and `%test` still migrate at boot and
  must: Dev Services provisions a throwaway database per run, `task test:e2e` depends on it, and the
  database is a sibling container ~0.1 ms away, so there is nothing to save.
- **A migrate-only mode on the same image.** `zen.identity.schema.MigrateOnlyRunner` observes
  `StartupEvent`; when `zen.migrate-only=true` it runs Flyway and terminates. **The same binary, the
  same Flyway, the same `db/migration` location.** A Flyway CLI container was rejected: it is a
  second migration runner and a version-drift risk against "Flyway is the single migration
  authority", which is the rule this design exists to preserve.
  - **It lives in `zen-identity`**, which owns the schema baseline every application inherits — the
    same reasoning that puts `AuthResource` there. The cost is stated rather than hidden:
    zen-identity now declares `quarkus-flyway`, having previously shipped migrations without the
    migrator. An app module would have made every future application re-implement the deploy step.
  - **Exit codes are distinct because the deploy reads them:** 0 migrated or already current, 1
    Flyway raised, 2 the schema gate refused. Nothing returns 0 on a failure.
  - **`Quarkus.asyncExit`, not `System.exit`** — measured, not assumed. `System.exit` from a startup
    observer *deadlocks*: the calling thread blocks in `Runtime.exit` awaiting the shutdown hooks
    while Quarkus's own hook waits in `Application.awaitShutdown()` for a startup that can no longer
    finish. Reproduced here with a thread dump, with the migration already applied — the worst
    outcome available, because Cloud Run would then hold the deploy open until the task timeout for
    a job that was done. The job also sets `quarkus.http.host-enabled=false` so no port is bound.
- **A Cloud Run Job runs it** (`deploy:cloudrun` ONE-TIME SETUP step 1e), on the **DDL** credentials
  and deliberately not `APP_DB_*`: ADR-031 gave Flyway its own connection precisely because
  migrating and serving are different privileges, and `zen_runtime` cannot even read
  `flyway_schema_history`. A job rather than a local `docker run`, so the production database
  password stays in Secret Manager instead of on a developer's machine.
- **The deploy order is build → push → migrate with the image just pushed → `gcloud run deploy`.**
  Migration must not run with the old image, which does not carry the new migrations, and the
  service must not go live in front of a schema that is not ready. The job's exit code aborts the
  deploy, and the deploy prints which branch it took, the habit ADR-031's privilege-split line set.
- **A deploy-time schema gate replaces the boot-time one.** Before migrating, the job compares its
  own migration set against `flyway_schema_history` and refuses when the database has applied
  migrations this image does not carry (`MISSING_*` / `FUTURE_*`) — the rollback case, and the one
  thing boot validation caught that nothing else did. `ALLOW_SCHEMA_ROLLBACK=1` overrides it in the
  shape `ALLOW_DIRTY=1` already establishes: explicit, loud, and it says what it gives up. The
  override reaches Flyway too (`ignoreMigrationPatterns=*:missing,*:future`), scoped to those two
  states only — a checksum mismatch on a migration this image *does* carry still fails, because that
  is a rewritten migration rather than a rollback.

### What this supersedes, and why

- **"Flyway migrates at start and is the single migration authority"** (BLUEPRINT "Persistence") →
  **changed in half.** Single authority is untouched and is the constraint that shaped the design;
  "at start" is now true only of `%dev` and `%test`.
- **STANDARDS "Database migrations"** → **refined.** It gains the rule that migration is an act of
  the deploy, the three properties that hold it together, and a plain statement of what is given up.
- **STANDARDS "Deployment model"**'s boot decomposition, quoting ADR-027's 2.9–4.8 s cold request
  and 2.6–3.3 s boot → **superseded by measurement.** The audit's decomposition of 173 cold starts
  puts a cold request at ≈4.51 s, of which 726 ms is platform. *Why:* ADR-027 sampled twelve
  wake-ups by hand; the audit read the recorded logs and attributed the phases.
- **ADR-031** → **refined, not reversed.** Its Flyway connection was an unpriced ~660 ms on every
  boot (audit F8). That cost disappears here as a consequence of Flyway leaving the boot path, which
  is the whole of F8 resolved without touching the privilege split. ADR-031 stands exactly as
  written.

### Consequence

- **A `%prod` process now assumes its schema is already there.** `UserRoleLoader`'s `to_regclass`
  latch stops being a millisecond-wide startup nicety and becomes the only thing between a
  mis-ordered deploy and a confusing failure: role augmentation degrades to "no such user" — every
  authenticated request refused — instead of every request dying on a missing relation. Its javadoc,
  which asserted `migrate-at-start=true` creates the table "before the HTTP server accepts
  anything", is corrected.
- **A deploy now has two failure points instead of one**, and neither is allowed to be quiet. The
  job exits non-zero and the deploy stops; `task test:native` asserts the migration container's exit
  code, that it bound no port, that it created the schema, and that the serving container's log
  contains no Flyway at all.
- **The local release gate runs the production sequence.** `test:native` used to rely on
  migrate-at-start to create its schema; it now migrates in a separate container first, exactly as
  the deploy does, and exercises the schema gate in both directions. Special-casing the smoke
  container would have left the real path untested by anything.
- **Discovery is asserted.** `MigrateOnlyWiringTest` fails if `zen-identity` ever stops running
  `jandex-maven-plugin` — without the index the bean is never instantiated, and the job would boot,
  migrate nothing and exit 0, letting a deploy ship over a schema that was never created. Same
  reasoning, same shape, as `RateLimitWiringTest` (ADR-029).
- **Verified locally, and only locally** — this entry records no deployment. Measured against a
  Postgres with `log_connections`/`log_statement` on, `%prod` profile, steady-state schema: boot
  goes from **3 connections and 52 round trips** to **1 connection and 11 round trips**, and the
  boot log contains no `DbMigrate`/`DbValidate`. (Three, not the audit's four, because Wave 0's
  `jdbc.min-size=1` had already landed; the 41 round trips and 2 connections removed here are
  exactly the audit's attribution.) Local `started in` moves 1.63 s → 1.38 s and that number means
  nothing: the local database is 0.1 ms away where production's pooler is ~35 ms per round trip and
  ~332 ms per connection. **The counts are the measurement.** The migrate-only mode was exercised
  against an empty database (exit 0, schema created, no port bound), an unreachable one (exit 1,
  naming the refused connection), a database ahead of the image (exit 2, naming the migration and
  the override), and with the override (exit 0). `task test` (155 backend tests, 8 Dart suites, the
  admin typecheck, `test:e2e`) and `task test:native` are green.

---

## ADR-037 — A deploy performs the privilege cutover whether or not the plan said so, and a build define that silently does not apply must fail the build

**Date:** 2026-08-04. **Status:** accepted. **Corrects:** ADR-036's consequence "this is not the
`zen_runtime` cutover, and deliberately ships without it". **Refines:** ADR-031 (the cutover),
`build:web`.

Two things the deploy of ADR-036 taught, neither of which was visible from the repository.

### The separation ADR-036 described was not the deploy's to make

ADR-036 states that the Data API fix ships without ADR-031's `zen_runtime` cutover, so that a wrong
policy and a wrong role could not produce the same zero-rows symptom in one deploy. That was the
right reasoning and it did not survive contact with `deploy:cloudrun`, which **enables the privilege
split whenever `APP_DB_USERNAME` and `APP_DB_PASSWORD` exist in Secret Manager**. They had existed
since ADR-031 provisioned them. The deploy printed `Database privilege split ON: the app will serve
as the least-privilege role` and the cutover happened in the same revision as the migrations.

**The lesson is not "add a flag".** It is that a sequencing decision recorded only in a plan is not a
sequencing decision — the tooling had already decided, months earlier, that the presence of a secret
means "use it", and no document outranks that. Either the tool takes the switch or the plan should
not claim the property.

It was verified rather than assumed, and it is healthy. Measured against the deployed database
immediately after, which is ADR-031 step 1c's own check:

| As `zen_runtime` | As the DDL role |
|---|---|
| `current_user` = **`zen_runtime`** | — |
| `users` = **8** | `users` = **8** |
| `zen_jobs` = **2** | `zen_jobs` = **2** |
| `zen_rate_limit_counters` = **35** | `zen_rate_limit_counters` = **35** |

Equal counts on every table is the whole point: it means `users_application`, `zen_jobs_application`
and `zen_rate_limit_counters_application` all cover the runtime role, and the zero-rows trap ADR-036
was written around is absent. The application path was exercised too — a job forced due by hand ran
on the next trigger and its `run_count` went **17 → 18** with `last_status = SUCCESS`, which required
reading `zen_jobs` under RLS, deleting from `zen_rate_limit_counters` under RLS, and writing the
outcome back.

**Why a job had to be forced due, and it is worth keeping.** The first trigger returned `200` and
changed nothing, because nothing was due. "Nothing due" and "the table read zero rows" are the same
observation from outside — the exact indistinguishability the policy exists to prevent — so the
trigger alone proves nothing. Making a job due is what turns a silent success into a measurable one.

### A build define that silently does not apply must fail the build

The deployed web app could not log in. The browser refused
`http://localhost:18080/api/v1/auth/login` under the Content-Security-Policy — correctly, because
the bundle was asking for a foreign origin.

**Flutter's web build cache does not invalidate on a `--dart-define` change.** A build differing only
in `ZEN_API_URL` is answered from cache and keeps whatever URL the previous build baked in.
`test:native` builds against its smoke container at `http://localhost:18080`; every deploy after that
reused the output. Measured: **818ms cached against 18.9s real**, and the staged `main.dart.wasm`
carried a timestamp four hours older than the deploy shipping it. Revision `00016` shipped it too, so
this was not new to the ADR-036 deploy — it was inherited by it.

**Nothing caught it, and the reason generalises.** `build:web` printed the correct URL, because it
prints what it *requested*. `flutter` reported success. `deploy:cloudrun` succeeded. `verify:deploy`
passed every check — and every check it makes is unauthenticated: the shell loads, the wasm is served
as `application/wasm`, the CSP is right. The app is broken only at the first API call a user makes,
in a browser. A gate that only exercises anonymous surfaces cannot see a broken client config.

So `build:web` now discards `build/web` and `.dart_tool/flutter_build` before compiling, and then
**reads the bundle it just staged and fails if the host is absent**. The printed line says what was
asked for; only the assertion is evidence. The check is a byte search in Python rather than
`strings | grep`, because dart2wasm packs string literals without the terminators `strings` looks
for — it finds nothing and would pass vacuously, which is the failure mode being fixed, reintroduced
inside the fix. Asserted both ways: the correct host passes, a wrong host exits 1.

### Consequence

- STANDARDS "Frontend split" gains the rule: a compile-time client define that reaches a deployed
  artifact is asserted in that artifact, not trusted to the build tool.
- `verify:deploy` remains unauthenticated by design, and this entry records what that costs: it is a
  deployment gate, not a client-correctness gate. The thing that catches a bad client config is the
  build asserting its own output.
- ADR-036's separation stands as reasoning and is withdrawn as a description of what shipped. Both
  changes went out together in revision `00017`, and the cutover is measured above.
- The web bundle regression is fixed in revision `00018`, verified by byte-searching the **served**
  bundle (`tovqpjhspa` present, `localhost:18080` absent) and by the page making its first call
  same-origin: `GET /api/v1/auth/identity` → `204`. The macOS client reaches the same service:
  `Dart/3.12 (dart:io)` → `/api/v1/auth/identity` → `204`.
- **A real macOS login closed the loop that no database query could.** Read out of the deployed
  service's request log: `POST /api/v1/auth/login` → **200**, then `/api/v1/demo/ping` → 200,
  `/api/v1/demo/terms` → 200, `/api/v1/demo/ping` → 200. An authenticated request is the one path
  that makes `RoleAugmentor` read `users` — under row-level security, as `zen_runtime`, on the real
  application path rather than through a psql session standing in for it. The counts in the table
  above say the policy is right; this says the application agrees.
- The same run reproduced ADR-023's macOS exception, and it is worth naming so it is not read as a
  regression of this work: `PlatformException(..., Code: -34018, A required entitlement isn't
  present)` from the Keychain write, logged as *"Could not persist the session; it will not survive
  a restart"*. It is caught, the login proceeds — the four `200`s above are after it — and it is the
  documented consequence of the MVP's no-signing boundary, not a fault in the session path.
- Note the service answers on two hostnames — the configured origin (`SITE_URL`, `CORS_ORIGINS`,
  `AUTH_REDIRECT_URI`, and `gcloud run services describe` all agree on
  `zen-demo-server-tovqpjhspa-lm.a.run.app`) and the newer name `deploy:cloudrun` prints on success.
  The bundle is built for the configured one, so **that is the URL to open**; the other serves the
  same app and then blocks its own API calls as cross-origin. Recorded because the deploy's final
  line invites exactly that mistake.

---

## ADR-036 — Every table jZen creates is exposed to the Supabase Data API until two independent layers say otherwise

**Date:** 2026-08-04. **Status:** accepted. **Corrects:** ADR-031, which identified PostgREST's
`anon`/`authenticated` roles as the surface row-level security defends in jZen and then defended
only one table on it. **Refines:** STANDARDS "Database migrations".

### What was found, and it was live

A Supabase project publishes a REST interface (PostgREST) over the `public` schema, reached with the
project's anon key — a key Supabase publishes on purpose and documents as public. Three tables jZen
migrates into that schema had no row-level security: `zen_jobs` (`V100`),
`zen_rate_limit_counters` (`V200`), and Flyway's own `flyway_schema_history`. Only `users` was
covered, by `V2`'s `users_owner` policy.

This was not a theoretical gap. **Measured against the deployed project on 2026-08-04, before any
change**, using the `SUPABASE_KEY` the deployment already holds:

| Request, as `anon` | Result |
|---|---|
| `GET /rest/v1/zen_jobs` | **200**, every job row — id, enabled, interval, last run |
| `GET /rest/v1/zen_rate_limit_counters` | **200**, live counters with their subject hashes |
| `GET /rest/v1/flyway_schema_history` | **200**, the full migration history |
| `GET /rest/v1/users` | **200 `[]`** — `users_owner` matching nothing, exactly as designed |
| `PATCH /rest/v1/zen_jobs` (filter matching no row) | **204** — the UPDATE was accepted |
| `DELETE /rest/v1/zen_rate_limit_counters` (filter matching no row) | **204** — accepted |

The two write probes used filters that match nothing on purpose: a `204` proves the statement was
executed and zero rows qualified, while a missing privilege answers `401` with SQLSTATE `42501`.
The privilege is what was being measured, and it was there, without touching a row.

**The `users` row is the control that makes the rest legible.** The same key, the same schema, the
same request shape — and an empty array, because that table had a policy. Nothing about the
transport or the key was ever the problem.

### Why this is severe, and it is not about the rows

None of these tables holds a secret. `zen_rate_limit_counters` stores salted hashes by design
(ADR-029), and a job's schedule is not confidential. What they hold is **control**:

- One `UPDATE` setting `zen_jobs.enabled = false` stops the retention job. Retention is the whole
  of how jZen discharges its GDPR obligation (ADR-008), and nothing raises when it stops — the next
  tick simply finds nothing due and reports success. Setting `interval_seconds` to something
  enormous is the same attack with a slower fuse.
- A `DELETE` against `zen_rate_limit_counters` clears an attacker's own window on demand. That
  table exists precisely because the hour-scale windows cannot live in memory under
  `--min-instances=0`, where the process is replaced about hourly (ADR-027). A limiter whose
  counters anyone may erase is decoration. The mirror case is worse: rows written against someone
  else's subject hash lock a legitimate address out.
- `flyway_schema_history` decides what the schema *claims* to be. ADR-031 already revoked it from
  `zen_runtime` for that reason; it was reachable over HTTPS the entire time.

### The decision: two independent layers, and neither is the other's backstop

**Layer one — row-level security on the tables, shipped by the module that owns each.**
`R__jobs_row_level_security.sql` and `R__ratelimit_row_level_security.sql` enable RLS and create a
`FOR ALL TO zen_runtime USING (true) WITH CHECK (true)` policy, the same shape `users_application`
has. No `FORCE ROW LEVEL SECURITY`, for ADR-031's unchanged reason: the owner must keep bypassing.

**The policy is not decoration, and its absence is the trap this decision most had to avoid.** The
deployed application still connects as the owner, so RLS does not apply to it *today*. The moment
ADR-031's cutover happens it does — and an RLS table with no policy for `zen_runtime` returns **zero
rows, not an error**. `JobScheduler` would find nothing due, run nothing, and report a successful
tick, forever. That is why both migrations ship the policy in the same file as the `ENABLE`, and why
`DatabasePrivilegeTest` asserts the row count in both directions rather than asserting that no
exception was thrown.

**Layer two — the Data API roles lose their privileges on the schema.**
`R__identity_data_api_lockdown.sql` revokes ALL on all tables, sequences and functions in `public`
from `anon` and `authenticated`, and revokes the `ALTER DEFAULT PRIVILEGES` that would otherwise
re-grant every future table. It ships from `zen-identity` because it names *roles* and never a
sibling module's table — the same rule `R__identity_application_role.sql` states for its
schema-wide grants.

They are independent on purpose. RLS protects the tables that exist and says nothing about the next
one someone adds; the revoke covers tables not yet written and would be undone by one `GRANT` typed
into the dashboard. `DatabasePrivilegeTest` therefore proves each **with the other switched off**:
`rowLevelSecurityAloneStopsTheDataApiRoles` holds the grants and toggles RLS, and
`theDataApiRolesLoseEveryPrivilegeOnThePublicSchema` disables RLS and runs the lockdown.

### Two things the measurement changed about the plan

**The first draft revoked `USAGE ON SCHEMA public`, and that was wrong in both directions.** Schema
usage is held by `PUBLIC`, not only by the Data API roles — measured on a stock Supabase database,
`nspacl` contains `=U/pg_database_owner`. So revoking it from `anon` changes nothing at all, and
revoking it from `PUBLIC` would strip every role holding no explicit grant, which includes
PostgREST's own `authenticator` login role. A control that either does nothing or breaks an
unrelated component is not a control. **Table privileges are the lever**: PostgREST needs `SELECT`
on a table whatever it holds on the schema, and without it answers `42501` before a row is read.

**The exposure is version-dependent, which is the argument for establishing the property rather than
inheriting it.** A Supabase stack started from today's CLI grants `anon` only `Dxtm` — TRUNCATE,
REFERENCES, TRIGGER, MAINTAIN — so its PostgREST already refuses a read. The deployed project,
created earlier, carries `arwd` as well, and that is why it answered `200`. A second stock database
inspected the same day still showed `postgres | r | {anon=arwdDxtm/postgres}` in `pg_default_acl`,
so this is not a setting that has been retired. Depending on which defaults a project happened to be
created under is exactly the kind of inheritance jZen does not accept, and it is also why the revoke
says `ALL` rather than naming the four DML verbs: **`TRUNCATE` is granted even on the "safe"
defaults**, and it empties a table without deleting a row.

### What this does not cover, said plainly

The default-privileges revoke names the role Flyway connects as, because that is the role which
creates jZen's tables. A table created by something else — the dashboard's table editor runs as
`supabase_admin` — takes that role's defaults instead, which still grant `anon` everything, and
altering another role's default privileges requires membership in it. So a table created outside
these migrations is exposed until someone revokes it, and per-table RLS is what stands in for this
layer there. That is a limit of the mechanism, not an oversight.

`flyway_schema_history` deliberately gets no policy. Flyway owns that table, takes its migration
lock on it and rewrites it on every run; RLS there is a way to break the lock rather than a way to
protect anything, and the revoke already removes the Data API's reach.

### What this supersedes, and why

- **"RLS is genuinely load-bearing for the client Postgres *does* know per request — PostgREST's
  `anon` and `authenticated` roles … That is the surface `users_owner` defends, and this entry
  narrows the claim to it rather than deleting it"** (ADR-031) → **corrected in scope, not in
  reasoning.** *Why:* every word of it is right, and it was applied to one table. `zen_jobs` and
  `zen_rate_limit_counters` are on the same surface, reached by the same roles, with the same key,
  and nothing in the repository noticed — because the modules that own them were written after the
  entry that would have covered them, and no rule connected the two. A decision that holds only for
  the tables that existed when it was written is a decision with a expiry date nobody wrote down.
  The rule added to STANDARDS is the durable half of this correction.
- **STANDARDS "Database migrations"** → **gains a rule**: a table added to `public` is exposed to
  the Data API until something says otherwise, so every new table ships RLS and an application
  policy in the same change. *Why:* the band table and the timestamp rule govern how a migration is
  *named*; nothing governed what a migration must *contain*. This gap was created by ordinary,
  careful work — two modules each adding a table the normal way — which is the signature of a
  missing rule rather than a missing review.

### Consequence

- Three repeatable migrations, one per owning module. Repeatable and not versioned for the reason
  `R__identity_application_role.sql` records: these are desired state, they must reach tables from
  any band, and a low version is out-of-order on any database past it (ADR-033).
- **`DatabasePrivilegeTest` grows a third stand-in.** Dev Services is plain PostgreSQL with no
  `anon` role, so the test creates `anon` and `authenticated` **and grants them what Supabase grants
  them**, including the `ALTER DEFAULT PRIVILEGES` half — otherwise "a new table anon cannot read"
  would be true of a database where nothing ever granted anything, and would prove nothing.
- Verified green: `DatabasePrivilegeTest` 14/14, the backend suite **136** tests, and the live
  release gate `task test:e2e` **16/16** against real Supabase + Quarkus.
  `verify:boundaries`, `verify:docs` and `sync:contracts` all pass.
- **Measured before and after on one local Supabase database**, which is the evidence that the
  migrations do what the prose says. Before: `anon=Dxtm,authenticated=Dxtm` on all four tables,
  `relrowsecurity = false` on the three. After: **neither role appears in any table's ACL at all**,
  `relrowsecurity = true` on `zen_jobs` and `zen_rate_limit_counters`, both `_application` policies
  present, and PostgREST answering `401 / 42501` on all four — including `users`, which had
  previously answered `200 []`. `service_role` is untouched, by design: it is the operator's key,
  not a client's.
- The application path is unaffected, which is the other half of what had to be true: `/api/v1/health`
  and `/api/v1/demo/terms` answer normally against the locked-down database, and the e2e gate covers
  the rest.
- **This is not the `zen_runtime` cutover**, and deliberately ships without it. ADR-031's role and
  its secrets exist in `jzen-prod` but the revision does not reference them, so the application still
  connects as owner and the new policies are inert until it does. Shipping both at once would give
  a wrong policy and a wrong role the identical symptom — zero rows, no error — and one deploy in
  which to hide. The cutover is its own deploy, with one variable changed.
- A third layer exists and is operator-side rather than schema: stop exposing `public` through the
  Data API at all. It is now `deploy:cloudrun`'s ONE-TIME SETUP step 1d, outside this repository
  because it is a project setting.

---

## ADR-035 — The security headers sit on the Vert.x router, the app self-hosts its renderer, and HSTS stops short of the two additions that are one-way doors

**Date:** 2026-08-04. **Status:** accepted. **Refines:** ADR-016 (the Wasm delivery target),
ADR-027 (what "no edge" costs and buys), STANDARDS "Deployment model". **Closes:**
`docs/plans/SECURITY-REMEDIATION.md` F8.

### Context

The audit found jZen serving no security headers at all: no `Content-Security-Policy`, no
`Strict-Transport-Security`, no `X-Frame-Options`, no `X-Content-Type-Options`, no
`Referrer-Policy`. Confirmed against the deployed service before this work began — the response to
`GET /` carried `cache-control`, `content-type`, and nothing else jZen had chosen.

Three questions had to be answered with evidence rather than convention, and each of them had an
obvious answer that was wrong.

### 1. Which layer, and the answer is not JAX-RS

The instinct is a `ContainerResponseFilter`, because `zen-transport` already hosts JAX-RS
providers. It would have covered the API — the part of the surface with no DOM, no frames and no
scripts — and left bare the two responses that actually need a CSP: the Flutter web app at `/` and
the admin panel at `/admin/`, both served by Quarkus's static-resource handler, which sits on the
Vert.x router well before any JAX-RS provider runs.

So the headers install as a Vert.x route at `Integer.MIN_VALUE` with an `addHeadersEndHandler`, and
`SecurityHeadersTest` asserts all three path shapes separately rather than trusting the argument.

**It is an `@Observes Router` route, not a `@RouteFilter`**, which the plan had proposed. Both are
the Vert.x layer and the decision between them is not architectural: `@RouteFilter` would mean
adding `quarkus-vertx-web` to `zen-transport` for a capability the router already exposes.
`StaticCacheHeaders` established the pattern in this module and is the empirical evidence it
reaches the static handler — its `Cache-Control: no-cache` override is observable on the deployed
`/` today.

### 2. The CSP, measured against the deployed page rather than a local `flutter run`

This is the half that white-screens production if it is reasoned about instead of measured. The
real page load fetched two things cross-origin:

| Fetched from | What it is | Outcome |
|---|---|---|
| `www.gstatic.com/flutter-canvaskit/<rev>/skwasm.{js,wasm}` | the renderer | **removed**, not allow-listed |
| `fonts.gstatic.com/s/roboto/…woff2` | the default typeface | **allow-listed**, in `font-src` only |

**The renderer is self-hosted, and it costs nothing.** `flutter build web --wasm` already stages a
complete `canvaskit/` directory (~37 MB) into the image and then ignored it, because the loader
defaults to Google's CDN unless `useLocalCanvasKit` is set. `--no-web-resources-cdn` makes the app
use the copy it was already shipping. The bundle does not grow; the image does not grow; what
changes is that `script-src` stays `'self'`. Allow-listing a CDN in `script-src` is permission to
execute whatever that host serves, which is the single thing a CSP exists to withhold.

**The font is allow-listed**, and it is the only third-party host in the policy. There is no build
flag for it the way there is for the renderer — removing it means bundling a typeface and setting
the theme's family, which is application UI work. `font-src` grants no ability to execute anything,
so this is the cheapest possible relaxation and it is scoped to the one directive.

The three remaining relaxations are named in `SecurityHeaders`' javadoc with what each buys:
`'wasm-unsafe-eval'` (without it the Wasm app does not start — and it exists precisely so Wasm need
not be bought with `'unsafe-eval'`), `'unsafe-inline'` in `style-src` (Material UI and the Flutter
engine both inject styles at runtime with no nonce available), and `blob:` in `worker-src` /
`img-src` (the Wasm renderer rasterises on workers created from blob URLs).

**Is a policy with those relaxations worth having?** Yes, and the reason is what remains closed
rather than what is open: `script-src` names no host but this one, `object-src` and
`frame-ancestors` are `'none'`, `base-uri` is `'self'` so an injected `<base>` cannot re-point every
relative URL on the page, and `connect-src 'self'` means an injected script cannot exfiltrate
anywhere. The relaxations are about *styling* and *how Wasm is loaded*; none of them re-admits
remote code.

### 3. HSTS: `max-age` only, and the omissions are the decision

`Strict-Transport-Security: max-age=31536000`. **No `includeSubDomains`, no `preload`.**

Cloud Run serves this application over HTTPS and nothing else, so the header is nearly free. The
two usual additions are refused for one reason: **they are promises about a hostname that is not
settled.** The service answers on a generated `*.run.app` address, and the domain question is open
by decision (ADR-027 defers Cloudflare, and a domain arrives with it for App Links and mail).
`includeSubDomains` would bind names that do not exist and cannot be tested. `preload` is worse: it
is a submission to a list browser vendors ship, enforced by software this repository does not
control and unwound over months rather than by a deploy. A one-way door is not something to walk
through for a demo service on a generated hostname. Both become correct once there is a real
domain, and are cheap to add then — which is why the assertion that they are *absent* is a test
rather than a comment.

**It is sent only when the client actually used TLS**, and that is not fussiness. On
`localhost:8080` a browser honouring an HSTS header would pin the developer's machine to HTTPS for
a year against a port with no TLS on it. In production TLS terminates at Cloud Run's frontend, so
the connection Quarkus sees is plain and the truth arrives in `X-Forwarded-Proto` — which Vert.x
reads into `scheme()` only because `%prod` sets `proxy-address-forwarding`. Both directions are
asserted, because a gate that always closes and a gate that never opens look identical from the
closed side.

### Consequence

- The route lives in `zen-transport`, which is Jandex-indexed, and is therefore silent if the index
  is ever lost. `SecurityHeadersWiringTest` resolves it from the `BeanManager` for the same reason
  `RateLimitWiringTest` resolves the limiter. Headers are a particularly bad thing to lose this
  way: a missing rate limiter eventually shows up as abuse, a missing CSP shows up as nothing until
  it is the reason an injection became an account takeover.
- `task verify:endpoints` asserts the headers on `/`, `/admin/` and `/api/` against the **real
  served artifact**, and asserts `script-src` names no host but this one. The `@QuarkusTest` cannot:
  the web bundle is gitignored, so those paths 404 on a clean checkout.
- **`--no-web-resources-cdn` is now load-bearing.** Removing it from `build:web` does not fail a
  build or a test; it makes the deployed page request a script from a host the CSP refuses, and the
  app renders nothing. The flag carries a comment saying so, and the `verify:endpoints` assertion on
  `script-src` is what would catch the policy being widened to accommodate it.
- ADR-027's "no edge" position gains a third thing depending on it, alongside the cookie path and
  `.well-known`: an edge that injects its own CSP, or a challenge script, would break the page in a
  way that looks like an application bug.

---

## ADR-034 — Dependency vulnerabilities get a gate that cannot pass quietly, and it is not part of `task test`

**Date:** 2026-08-04. **Status:** accepted. **Refines:** STANDARDS "Orchestration" (a gate that
needs a network), STANDARDS "Failures surface; nothing is swallowed". **Closes:**
`docs/plans/SECURITY-REMEDIATION.md` F20.

### Context

The security audit named one outright **GAP** rather than a finding: jZen's Java dependencies had
**never** been scanned for known vulnerabilities. Not scanned and clean — never scanned. The
TypeScript side had `pnpm audit`; the Dart side has no equivalent worth running (pub has no
advisory database of its own); the Java side, which is the entire server, had nothing.

The first attempt to close it is the reason this entry exists, because the tool that looked like
the obvious answer failed in the exact way this repository has a written rule against.

### What was measured, and what it disqualified

| Candidate | Needs a credential | Fails on a finding | **Fails when it cannot check** |
|---|---|---|---|
| `ossindex-maven-plugin` | yes, now | yes | **no** |
| `dependency-check-maven` | yes (NVD API key) | yes | yes |
| `osv-scanner` on `pom.xml` | no | yes | **no** |
| Maven resolves + a script queries OSV | no | yes | yes |

- **`ossindex-maven-plugin`** is the keyless option on paper and was tried first. Sonatype's OSS
  Index now answers an anonymous request with `401 Unauthorized`, and the plugin logs
  `[WARNING] Failed to fetch component-reports` and **lets the build succeed**. A full run across
  this repository's eight modules reported `BUILD SUCCESS` having checked nothing. That is not a
  weak gate, it is an anti-gate: it manufactures the evidence that no one needs to look.
- **`dependency-check-maven`** is the industry standard and does fail properly. It needs an NVD API
  key; without one the database sync is throttled into uselessness, and the documented remedy is a
  flag that makes the build pass regardless. A key is a credential that cannot be committed, and
  the same cost and secret discipline that produced ADR-027's rejection of Cloud Armor rules it out
  here — not any doubt about the tool.
- **`osv-scanner` pointed at `pom.xml`** resolves transitively against Maven Central, so it cannot
  see the `zen:*` SNAPSHOT modules that are the whole point of this repository. It printed the
  resolution failure, reported `0 packages`, and **exited 0**. The ossindex failure again, in a
  different tool.

### Decision

- **Maven resolves; a script understands the result.** `mvn dependency:list` produces the real
  graph — it is the only thing here that can, because it knows the local repository — and
  `scripts/audit-maven.py` parses it, queries `api.osv.dev` (no key, no local database), and exits
  non-zero. That split is STANDARDS "Scripting" Rule 3 applied literally, and ADR-032's rule
  picked the language without anyone choosing it.
- **It fails when it cannot answer.** A network error, an HTTP error, a malformed response, a
  result count that does not line up with the query, an unreadable suppressions file, or an *empty
  dependency list* all exit 1 with the reason. "We did not look" and "we looked and it was clean"
  must not produce the same exit code. The empty-list case is the one that matters most and is the
  one every tool above got wrong.
- **Suppressions carry their reason inline, or the file does not parse.**
  `scripts/audit-suppressions.txt` is `<ADVISORY-ID>  <why this is accepted>`, and a line without
  the second half is a hard error. A suppression list rots because adding to it is cheaper than
  justifying an entry, and the conventional shape — an XML file of bare `<suppress>` elements —
  makes that exactly true. This makes the two cost the same. It is empty today, which is the
  correct state.
- **It is NOT part of `task test`, and that is the deliberate half.** `task test` is the release
  gate and has to be a statement about the code. This task asks a remote service a question about
  the outside world, and the answer changes when nothing in the repository changed — a suite that
  goes red overnight because an advisory was published, or because a developer is on a train,
  teaches people to ignore it. `task audit` stands alone, says in its own description that it needs
  a network, and belongs in CI on a schedule and before a release.
- **`task audit:admin` covers both TypeScript packages.** `admin/` (the scaffold) and
  `apps/*/*_admin` (the panel) resolve independently — the panel imports the scaffold from source
  via a TypeScript paths alias rather than a pnpm dep edge (ADR-005) — so a package vulnerable in
  one tree is invisible from the other. Checking only the panel missed the scaffold's own copy of
  the react-router advisory, which is how this was found.

### What the gate found on its first run

Not a formality. **14 vulnerable Java dependencies**, and two of them were about jZen's own
guarantees rather than a transitive library: `quarkus-vertx-http` 3.32.2 carries
**GHSA-qcxp-gm7m-4j5v** and **GHSA-rc95-pcm8-65v9**, both HIGH
*authentication/authorization bypass* advisories, in the extension jZen's entire authorization
model runs through. The deployed revision was running that version.

Moving the platform to **3.38.0** closed those two and eleven of the rest (netty's codec, http,
http2, handler and resolver-dns; vertx-core; pgjdbc; opentelemetry), because all of them arrive
through that BOM. The last one, jackson 2.22.0, is pinned one patch forward to **2.22.1** by
importing `jackson-bom` ahead of the platform's. The gate now reports **259 dependencies, no known
vulnerabilities**.

That result is the argument for the entry: a gate whose first run finds two HIGH auth bypasses in
the running version is not a formality that was missing, it is a check that was missing.

### What this supersedes, and why

- **"Two areas are not covered and must not be read as clean: Maven dependencies have never been
  CVE-scanned (F20)"** (`SECURITY-REMEDIATION.md` §, preamble) → **closed.** *Why:* it is covered
  now, by a gate rather than by an audit, so it stays covered.
- **"Baseline: Quarkus 3.32.2 on Java 25"** (`CLAUDE.md`) → **3.38.0 on Java 25.** *Why:* the
  version moved for a security reason and the baseline sentence is the one place a reader looks
  for it.

### Consequence

- The gate needs no new binary and no secret: `python3` was already a declared toolchain (ADR-032)
  and `curl`-equivalent access to `api.osv.dev` is all it adds. `task doctor` is unchanged.
- Test-scoped dependencies are excluded by default, and `--include-test-scope` asks the other
  question. A vulnerable test library is a real finding about a developer's machine, but it is not
  shipped, and one verdict cannot honestly mean both things at once.
- **A green `task audit` is a statement with a date on it.** Nothing in this repository changes
  when a new advisory is published, so the gate's value is entirely in being run again. That is
  why it is wired for CI rather than left as a thing someone remembers.

---

## ADR-033 — A migration version is a timestamp: monotonic by construction, because a band cannot be

**Date:** 2026-08-04. **Status:** accepted. **Supersedes:** ADR-008's version-band table, for every
migration written from now on. **Refines:** STANDARDS "Database migrations", ADR-031 (which found
the problem and solved one instance of it).

### Context

ADR-031 discovered, by the application failing to boot, that a reserved version band allocates
ownership but does not stay reachable: production has run `V100` (zen-jobs) and `V200`
(zen-ratelimit), so a new `V3` inside zen-identity's 1-99 band is out-of-order and Flyway refuses
to start at all. It escaped by making that file **repeatable**, which was the right shape on the
merits — grants and policies are a desired state, not a step.

Wave 4 has a migration that cannot take the same exit. Adding `UNIQUE` to `users.email` is a schema
**step**: it happens once, it is checksummed, and expressing it as an `R__` file that re-runs on
every checksum change would be a lie about what it is. It needs a version, and the version has to
be above every version any database has already applied.

**A band cannot express that.** "Above everything applied" is a fact about the whole repository over
time; a band is an allocation to one module. The two are not the same kind of statement, and
ADR-008's table silently implied they were.

### What was rejected, and why

- **Extend the band scheme — give zen-identity a second, higher range.** It fails on the second
  occurrence, not the first. Say zen-identity gets 2000-2099 and zen-jobs 2100-2199; the moment
  zen-jobs ships a `V2100`, zen-identity's *next* migration is out-of-order again. Every scheme
  that allocates contiguous per-module ranges has this property, because interleaving over time is
  exactly what ranges cannot represent. Moving the trap further away is not removing it.
- **A hand-assigned globally monotonic integer** — `V201`, then `V202`. It works, and it re-creates
  the collision the bands were invented to prevent: two libraries developed on parallel branches
  both pick the next free number, and the merge produces two `V201` files. Flyway catches that
  loudly, so it is a nuisance rather than a hazard — but it is a nuisance on every branch forever,
  and it needs a human to look up "what is the highest number anywhere" before writing a file.
- **`out-of-order=true` / `ignoreMigrationPatterns`.** Both work by making Flyway stop checking, the
  same shape of change as `validate-on-migrate=false`, which STANDARDS already refuses. Not
  considered further, and named here so nobody has to consider them again.

### Decision

- **A new versioned migration is named `V<UTC timestamp>__<module>_<what>.sql`**, timestamp as
  `YYYYMMDDHHMMSS`. The first is `V20260804113000__identity_email_unique.sql`.
- **This is monotonic by construction and needs no coordination.** Two branches cannot collide
  without being written in the same second, and whichever merges second is still ordered after
  whatever shipped in between. It is the industry-standard answer to this exact problem for the
  same reason.
- **The owning module moves into the description**, which is where `R__` migrations already carry
  it (`R__identity_application_role.sql`). Nothing is lost: the band never appeared in a query, a
  log line or an error message — the file name is what a human reads, and the file name still says
  `identity`.
- **The applied migrations keep their numbers and their meaning.** `V1`, `V2`, `V100`, `V200` are
  immutable, and the band table stays in STANDARDS as the record of what they are. It stops being
  an instruction for new work.
- **Applications keep 1000+ as a floor, and it is now advisory.** A timestamp is above 1000 by
  several orders of magnitude, so the "no library can grow into an application's numbering" rule is
  satisfied automatically rather than by discipline.

### What this supersedes, and why

- **"Each framework library owns a reserved version band, and never numbers outside it"**
  (STANDARDS "Database migrations", ADR-008) → **superseded for new migrations.** *Why:* the rule
  solves the collision problem correctly and does not solve the ordering problem at all, and the
  second one is the one that stops a deployment from booting. A timestamp solves both. The table
  is retained as history, because four applied migrations are described by it.
- **"A library's second migration either takes a number above every applied version, or … is
  repeatable"** (STANDARDS "Database migrations", ADR-031) → **refined into a rule that does not
  need judgement.** *Why:* it is accurate and it leaves the number to be chosen correctly each
  time, by a person, against a fact they have to go and look up. "Use a timestamp" needs no lookup
  and cannot be got wrong by omission.

### Consequence

- STANDARDS "Database migrations" gains the timestamp rule and marks the band table historical.
- Verified rather than assumed: on a fresh database Flyway applies
  `1, 2, 100, 200, 20260804113000` in that order and then the repeatable, and reports
  `now at version v20260804113000`. Ordering across the boundary is the property this entry rests
  on, so it is the one that was watched.
- **pgcrypto was not dropped, and F18 is therefore half-closed on purpose** — recorded here because
  it is a decision and not an omission. The audit paired the `UNIQUE` constraint with dropping the
  unused `pgcrypto` extension `V1` creates. Measured against the live database: on Supabase, in
  production and locally alike, **pgcrypto is provisioned by the platform in the `extensions`
  schema before jZen's first migration runs**, so `V1`'s guard has never fired there and jZen has
  never created it. Dropping it would delete platform infrastructure out of a schema this
  application neither owns nor migrates. On plain PostgreSQL — Dev Services, the native smoke
  container — `V1` does create it, unused, and dropping it only there would make the migration
  behave differently depending on which database it met. It is left alone in both places. The
  reasoning is in the migration's own header, where the next person to reach for `DROP EXTENSION`
  will be standing.

---

## ADR-032 — `scripts/` is bilingual by rule: sh runs things, Python understands things

**Date:** 2026-08-04. **Status:** accepted. **Refines:** ADR-014.

### Context

Python entered this repository without a decision. `scripts/pick-device.py` landed on 2026-08-01,
eight days after ADR-014 argued the orchestrator choice at length, and nothing recorded that a
second scripting language had joined the repository or what it was allowed to do. The consequence
is measurable: every other toolchain is pinned in the file its own ecosystem reads and checked by
`doctor` — `java` (`.sdkmanrc`), `flutter` (`.fvmrc`), `node` (`.nvmrc`), `pnpm` (`packageManager`)
— while `python3` is pinned nowhere, checked nowhere, and set up in no CI job. `run:demo:native`
fails with a raw `env: python3: No such file` on a machine without it.

The question that forced the issue was a different one: `Taskfile.yml` has reached 1976 lines, and
the maintainer is fluent in Java, Dart and TypeScript but not in sh. Two answers suggested
themselves and both are wrong.

**Replacing `task` with a runner written in a product language** (Gradle/Maven-driven Java, a Dart
CLI, an npm-script layer) fails on ADR-014's own grounds plus one this repository has not written
down: `doctor` exists to verify the toolchain, so the tool that runs it cannot depend on the
toolchain. A Java runner needs a JDK resolve before it can report that the JDK is missing. It also
elevates one of three peer product languages to the language that builds the other two, which is
the language-neutral-root rule (ADR-014 point 4) arriving from the inside.

**Converting the shell to Python wholesale** fails on measurement. Of the 1976 lines, 605 are
`summary:` prose, 271 are YAML structure, and 171 are comments and `desc:`; only **539 are shell
logic**, and 109 of those are bare tool invocations (`gcloud run deploy …`, `./mvnw …`) that read
identically in any language. The lines that genuinely cannot be reviewed by inspection — nested
`grep` pipelines, the `awk` comment-strippers, and the backtick smuggled past command substitution
as `bt=$(printf '\140')` because a literal one would be command substitution before `grep` saw it —
amount to **72 lines in two tasks**.

So the real problem was never the volume of sh, and never the number of languages. It was that a
small, identifiable subset of the shell implements *algorithms* whose correctness is not visible
from reading them, and that subset is exactly where a defect hides silently.

### Decision

**1. Python is a declared, first-class scripting language of this repository, bounded by a rule.**
It is not the default and sh is not the default; each has a domain, and `scripts/` holds both
because both are scripting languages serving the dev loop.

**2. The rule is four ordered tests. First match wins.**

| # | Test | Language |
|---|---|---|
| 0 | Must it run *before* the toolchain is verified? | **sh** |
| 1 | Does it start, background, signal, wait on, or kill a process — or export environment into its caller? | **sh** |
| 2 | Does it only run commands and branch on exit codes or scalars a tool hands it? | **sh** |
| 3 | Must it understand *content* — parse structure out of text, or construct structure safely into it? | **Python** |

**Tiebreak:** if Rule 3 work is ≲3 lines inside a Rule 1/2 script, it stays sh. If Rule 3 work *is
the point* of the script, Python. In one sentence: **sh runs things; Python understands things.**

Rule 0 is not an exception carved for `doctor`; it is ADR-014 point 1's reasoning applied one level
down. The tool that verifies the toolchain cannot depend on the toolchain, which is why `task` is
itself unpinnable (ADR-014, Consequence) and why `doctor` stays sh permanently.

Rule 1 is the one that is structural rather than stylistic. `lib.sh`'s `ensure_supabase` runs
`eval "$(supabase status -o env | sed 's/^/export SB_/')"` and exports into **its caller**, which
`start_backend` then relies on `java` inheriting. A Python child process cannot export into its
parent — that is an operating-system property, not a shortcoming of the language — so the launchers
are not sh by preference, they are sh by necessity.

**3. Applying the rule to what exists.** It reproduces every choice already made, and disagrees
with exactly three files:

| Artifact | Rule | Verdict |
|---|---|---|
| `doctor` | 0 — bootstrap | sh, permanently |
| `lib.sh`, `admin.sh`, `demo.sh`, `stop.sh` | 1 — trap, background, foreground, kill, export-into-caller | sh |
| `deploy:cloudrun`, `destroy:cloudrun`, `test:e2e`, `test:native`, `run:demo*`, `build:*` | 2 — invocation | sh |
| `sync:verify` | 2 — `git status --porcelain`, emptiness check | sh |
| `verify:endpoints`, `verify:deploy` | 2 + one parse line → tiebreak | sh |
| `pick-device.py` | 3 — parses `flutter devices --machine` JSON | Python *(already)* |
| **`seed-admin.sh`** | **3 — constructs JSON and SQL** | **→ Python** |
| **`verify:boundaries`** | **3 — parses Dart/TS source, strips comments** | **→ Python** |
| **`verify:docs`** | **3 — parses docs** | **→ Python** |

That the rule independently re-derives `pick-device.py` as Python and all four launchers as sh is
the evidence that it describes this repository rather than imposing a preference on it.

**4. Python is floored, not pinned — and the distinction is the existing one.** `doctor` already
separates `checkv` (presence **and** pinned version, for the four build-input tools) from `check`
(presence only, for services and clients), on the principle that a version is pinned when it shapes
the artifact. Python shapes no artifact: it returns verdicts and seeds a dev database. It therefore
joins the `check` group with a **minimum of 3.9**, verified against Apple's `/usr/bin/python3`
(3.9.6), so the scripts run on a Mac carrying nothing but Xcode Command Line Tools. No
`.python-version` file is created: nothing but `pyenv` reads one, so it would be an inert file
making a pin-shaped claim about a tool that is not pinned.

**5. Stdlib only.** No `pip`, no virtualenv, no `requirements.txt`. This preserves the property
that made `task` the right orchestrator — the dev loop bootstraps from what is already installed.
A gate that needs a third-party library has grown past being a gate.

**6. `make` is closed, not deferred.** ADR-014 left one door open: a trigger under which moving
recipe bodies into `scripts/` would make `make`'s ubiquity win. This entry moves two bodies into
`scripts/` and, in doing so, establishes that the door was never real — the trigger's premise is
false, on the evidence below. **`go-task` is the orchestrator for the life of this repository**, and
a future proposal to adopt `make` is arguing against a measured decision, not filling a silence.
What remains open is a different and still-sound question: ADR-014's *second* trigger, about CI
wall-time once a second application lands, is untouched and still points at `sources:`/`generates:`
fingerprinting, then affected-detection, then Moon. Closing `make` is not closing orchestration.

### What this supersedes, and why

- **"If the Taskfile's recipe bodies collapse to one-line wrappers with the real logic living in
  `scripts/`, then `task` is adding nothing that `make` does not, the four objections in point 2
  evaporate along with the multi-line blocks that cause them, and `make`'s ubiquity wins. Revisit
  then."** (ADR-014 point 7, first reversal trigger) → **retired.** *Why:* the trigger rests on a
  premise that measurement does not support — that all four objections in ADR-014 point 2 are
  consequences of multi-line bodies. **Two of them are independent of body length, and two more
  that ADR-014 never weighed are as well.**

  1. **Discovery does not evaporate.** `verify:docs` (ADR-012) mechanically asserts that every
     `task <name>` named in a doc resolves in `task --list` — **57 distinct references** across the
     READMEs and architecture docs today. `make` has no `--list`; the substitute is a hand-rolled
     `##`-comment convention plus an `awk` parser, in a repository whose headline rule is "no custom
     magic". ADR-014 already called this "the objection this entry finds hardest to answer", and it
     is exactly as hard when every body is one line.
  2. **The phony tax does not evaporate.** All 51 targets need `.PHONY` regardless of body length.
  3. **`summary:` was never weighed, and is now the largest loss.** The Taskfile carries **18
     `summary:` blocks spanning 605 lines — 31% of the file** — reachable as
     `task <name> --summary`. That is the operator-facing contract for things like
     `deploy:cloudrun`'s capacity knobs (ADR-028), and `make` has no equivalent at any body length.
     This surface barely existed when ADR-014 was written and has since become load-bearing.
  4. **Task naming was never weighed, and is disqualifying on its own.** **44 of 51 task names
     (86%) contain `:`** — `deploy:cloudrun`, `test:apps:server`, `generate:proto:java` — which is
     `make`'s rule separator. Adopting `make` means renaming every one of them, breaking the 57
     documented references above, `CLAUDE.md`, and `ci.yml`. Body length has no bearing on this.

  The direction of travel confirms it independently: the Taskfile has gone from **12 multi-line
  blocks across 40 tasks** (ADR-014, 2026-07-24) to **23 across 51**, and stands at **22** after
  this entry's first conversion — accreting inline logic roughly twice as fast as this removes it. The
  trigger anticipated a collapse that is not happening and, per Rules 0–2, is not permitted to: a
  body that supervises a process or invokes a tool is *required* to stay in the Taskfile. The
  condition is therefore not merely unmet, it is unreachable while this rule holds, and a condition
  that cannot be reached is not a trigger. It is retired rather than left standing, because a dead
  trigger in a live document is an invitation to relitigate `make` on a technicality.
- **"Shared logic (colors, Supabase bring-up, backend start, health wait, port freeing) lives in
  `lib.sh`, which the runners source."** (`scripts/README.md`) → **refined.** *Why:* accurate for
  the sh side and now incomplete. `lib.py` becomes its Python counterpart for the scripts that
  cannot source a shell file, and the README states which language a helper belongs to rather than
  implying there is only one.
- **Python's undeclared arrival on 2026-08-01** → **legitimised and bounded.** *Why:* `pick-device.py`
  was the correct call — parsing `flutter devices --machine` JSON in sh is precisely the Rule 3 work
  that hides defects — but it was made without a recorded decision, which is how it ended up as the
  only toolchain in the repository that `doctor` cannot see. This entry is the decision it should
  have arrived with, and it constrains the language rather than merely permitting it.

### Consequence

- **`doctor` gains a `python3 >= 3.9` check**, so the one tool `run:demo:native` silently depended on
  is now reported like every other. The CI `gates` job gains `actions/setup-python`, because
  `verify:boundaries` and `verify:docs` run there and will execute Python once converted; the
  dependency is declared before it is relied upon rather than after.
- **`.gitignore` gains `__pycache__/`.** This is cheap insurance and not a live fix: a `__main__`
  script is never byte-cached and `pick-device.py` imports only stdlib, so nothing is generated
  today. It matters once scripts import `lib.py`, because `deploy:cloudrun` computes `GIT_DIRTY`
  from `git status --porcelain` where untracked files count — an untracked `__pycache__/` would tag
  every image `-dirty`.
- **The `summary:` blocks stay in the Taskfile** when a body moves to `scripts/`. They are the
  operator-facing contract and are reachable as `task <name> --summary`; the Python file carries a
  module docstring about implementation. Two audiences, no duplicated text — `pick-device.py` and
  `run:demo:native` already model this split.
- **The conversions are not in this entry.** This records the rule and closes the declaration gap;
  `verify-boundaries.py`, `verify-docs.py` and `seed-admin.py` follow as separate work, and until
  they land the three rows above marked **→ Python** describe an intent, not the tree. ADR-014 set
  the precedent for an entry whose diff is a decision plus a STANDARDS cross-reference.
- **One defect is the reason `verify:boundaries` converts first.** Its scans end in
  `2>/dev/null … || true`, so if a glob stops matching — a directory renamed under `client/` — the
  gate reports success having examined nothing. That is STANDARDS "Failures surface; nothing is
  swallowed" broken by the gate that enforces the boundary rule, and the Python version asserts its
  scan matched source roots and gets fixture tests proving it still catches a planted
  `supabase_flutter` dependency.

**No behaviour changed by this entry.** The diff is this ADR, a STANDARDS section, the `doctor`
check, the `.gitignore` line, the CI step, and `scripts/README.md`; no task body, module, or
generated artifact is touched. What was measured on the delivery machine: `/usr/bin/python3` reports
3.9.6 and parses `pick-device.py` clean, Homebrew's reports 3.14.6 and wins `PATH`; the Taskfile
holds 23 multi-line shell blocks and 19 `dir:` declarations across 51 tasks, 44 of whose names
contain `:`.

---

## ADR-031 — The application stops being the database owner, and row-level security is Supabase-side only

**Date:** 2026-08-04. **Status:** accepted. **Supersedes:** `V2__row_level_security.sql`'s
implication that the `users_owner` policy is a line of defence the application path receives.
**Refines:** STANDARDS "Database migrations" (a fourth zen-identity migration; migrations may now
carry grants), STANDARDS "The client talks to one server" (the gate's language coverage).

### Context

The audit's F5 (`docs/plans/SECURITY-REMEDIATION.md`): the application connects to PostgreSQL as
the owner. **Nothing exploits this today** — every admin filter uses named Panache parameters,
sort is whitelisted, and `UserRoleLoader`'s native query takes no user input, all of it verified
during the audit. This entry is therefore blast-radius reduction and not a fix, and it is worth
being plain about which of the two it is.

What it changes is what a *future* injection, or a leaked `DB_PASSWORD`, is worth. Supabase's
`auth` schema lives in the same database as the application's `public` schema, so under the owner
role the answer is "`auth.users`, password hashes, and the ability to forge identities". Under a
role that holds DML on `public` and nothing else, the answer is the application's own data.

The second half of F5 is the more interesting one. `V2` enables row-level security on `users` and
creates `users_owner` (`id = auth.uid()`), and its own header already says the owner connection
bypasses it. So the migration reads as a second line of defence that the application path does not
get — and that ambiguity is not merely cosmetic, because **the two halves of this wave interact in
a way that fails silently.** `auth.uid()` reads a request-scoped Supabase JWT claim. jZen reaches
Postgres over a plain pooled JDBC connection carrying no such claim, so `auth.uid()` is NULL and
the predicate matches nothing. Give the application a non-owner role while that policy stands and
every query against `users` returns **zero rows** — not an error, an empty result. `RoleAugmentor`
fails closed on every request, `@RolesAllowed` refuses everything, the admin panel dies, and the
whole thing reads as a permissions bug rather than a database one.

### Decision

- **Two roles, one database.** `zen_runtime` serves traffic; the existing DDL role migrates. The
  name is deliberate: it is the role the running server *connects as*, the counterpart of the DDL
  role. The first draft called it `zen_app`, which reads as "the zen application" in a repository
  whose `apps/` directory holds exactly that — a name inviting the misreading is a defect even
  when the code is right. One role serves every application, the way one `users` table does.
- **The migration lives in `zen-identity`, and the role is framework-wide.** Worth stating rather
  than leaving to be noticed, because they are in tension: the role needs privileges over
  zen-jobs' and zen-ratelimit's tables too. It sits in zen-identity because that library owns the
  schema baseline and every application depends on it, so the role exists before anything needs
  it — and because the grants are **schema-wide** and never name a sibling's table, so no library
  reaches into another. A `zen-db` module for one repeatable migration and no code was considered
  and rejected as more layering than the problem has.
  `R__identity_application_role.sql` creates `zen_runtime` **NOLOGIN** and grants it `CONNECT`,
  `USAGE` on `public`, and `SELECT/INSERT/UPDATE/DELETE` on that schema's tables — plus `ALTER
  DEFAULT PRIVILEGES` so tables from later migrations are covered. It gets nothing on `auth`,
  nothing on `flyway_schema_history`, and no DDL.
- **The migration is repeatable, and that is forced rather than stylistic** — see the next section.
- **Flyway holds its own credentials.** `quarkus.flyway.jdbc-url` / `username` / `password`
  (Quarkus 3.32.2; all three are required together, and Quarkus only opens a separate Flyway
  connection when `jdbc-url` is present). `%test` sets none of them, so Dev Services is unchanged.
- **The migration deliberately does not create a usable credential.** A password written into a
  migration is plaintext in git, readable by everyone who can read the repository, and rotated
  only by editing source. `ALTER ROLE zen_runtime WITH LOGIN PASSWORD …` is **operator work, outside
  the repository**, and `deploy:cloudrun`'s summary step 1c carries the commands alongside the other
  fourteen secrets.
- **The split is opt-in, and the deploy says which branch it took.** `APP_DB_USERNAME` /
  `APP_DB_PASSWORD` fall back to `DB_USERNAME` / `DB_PASSWORD` when absent, and `deploy:cloudrun`
  attaches them only when both exist in Secret Manager, printing "privilege split ON/OFF" either
  way. Refusing to boot without them would break a deploy on configuration the deploy itself
  cannot supply; printing nothing would be the silent regression this wave exists to remove.
- **Row-level security on `users` is Supabase-side only, and says so in the schema.** The migration
  adds `users_application` (`FOR ALL TO zen_runtime USING (true) WITH CHECK (true)`). `FORCE ROW LEVEL
  SECURITY` is **not** set, and that is now a decision rather than an omission.

### A version band allocates ownership, and does not stay reachable

Discovered by the migration failing to boot, not by reading the rule. The obvious name for this
file was `V3`, inside zen-identity's band 1-99. Every database that has run `V100` (zen-jobs) and
`V200` (zen-ratelimit) — which is production, and the local dev database — is already past
version 3, so a new `V3` is **out-of-order** and Flyway refuses to start the application at all:

```
Caused by: org.flywaydb.core.api.exception.FlywayValidateException: Validate failed:
Detected resolved migration not applied to database: 3.
```

The band scheme (ADR-008) does exactly what it was designed to do — it stops two libraries
colliding on a version — and it silently implies something it never guaranteed, that a library can
keep adding migrations inside its band. It cannot, once a higher band has shipped. Flyway offers
`out-of-order=true` and `ignoreMigrationPatterns` as the remedies, and both work by making Flyway
stop checking, which is the same shape of change as `validate-on-migrate=false` that STANDARDS
already refuses.

So this file is **repeatable** (`R__`), which is also what it should have been on the merits.
Repeatables run after every versioned migration — so `GRANT … ON ALL TABLES IN SCHEMA public`
reaches every band's tables, on a fresh database and an existing one alike — they are keyed by
description rather than version, and they re-run when their checksum changes. What that buys is
the honest semantic for this content: grants and policies are a **desired state**, not a step, and
a privilege model that can be edited and re-applied is better than one frozen by a checksum. The
price is idempotence, which every statement in the file is written for. Nothing here weakens
validation: the versioned migrations remain immutable and validated exactly as before.

### Measured against the live database

Taken 2026-08-04 against `jzen-prod`'s Supabase project, through the **session pooler** — the same
connection Cloud Run uses. Three of these were open questions that reasoning could not close, and
one of them changed the migration.

| Question | Measured |
|---|---|
| Does the pooler accept a non-`postgres` role in the `<role>.<ref>` form? | **Yes.** `current_user` and `session_user` both answer `zen_runtime`. |
| Is the production database past the identity band? | **Yes** — `V1, V2, V100, V200` applied, so a `V3` refuses to boot. |
| Does `zen_runtime` still see rows with RLS on and `users_owner` present? | **Yes** — 8 of 8, then 9 of 9 after seeding one. Owner and application counts agree. |
| Can the DDL role revoke on the `auth` schema? | **No.** `auth` is owned by `supabase_admin`; `postgres` holds `USAGE` without grant option. |
| Can the DDL role drop or impersonate the runtime role? | **No, by default.** PostgreSQL 16+ gives a `CREATEROLE` creator membership with `ADMIN` but `inherit_option = f, set_option = f`, so `DROP OWNED BY` is refused until the membership is re-granted `WITH SET TRUE, INHERIT TRUE`. |

Every denial was exercised rather than assumed: `auth.users` (schema denied), `flyway_schema_history`
(select and delete denied), `CREATE TABLE`, `ALTER TABLE users`, `DROP TABLE users` — and the
permitted side too, insert/update/delete on `users` and reads of `zen_jobs` and
`zen_rate_limit_counters`.

**The `auth` measurement changed the migration.** It originally revoked — `REVOKE ALL ON SCHEMA
auth`, and on its tables, sequences and functions. PostgreSQL answers a revoke the caller is not
entitled to make with a **warning, not an error**, one per object and per *column* for tables, so
that version printed dozens of "no privileges could be revoked" lines on every boot while changing
nothing. It now **asserts** instead: if `zen_runtime` ever holds `USAGE` on `auth`, the migration
raises and the application refuses to start. That is strictly better than what was intended — the
revoke was always a no-op on a freshly created role, and the property that matters is that it
stays true. A control that cannot enforce itself should fail closed rather than warn.

### Why RLS cannot be the application's second line

The tempting reading is that `FORCE ROW LEVEL SECURITY` plus a policy the application can satisfy
would make this a real defence. It would not, and the reason is about access patterns rather than
plumbing: **the application legitimately reads rows it does not own.** The admin panel lists every
user; `UserRetentionService` scans every user. Any policy the application path can satisfy is
therefore a policy that permits everything the application path does. Making the application
satisfy `id = auth.uid()` would additionally require binding a per-request identity onto a pooled
connection (`SET LOCAL request.jwt.claims` per transaction), which is real architecture bought for
a predicate that then has to be widened until it protects nothing.

RLS is genuinely load-bearing for the client Postgres *does* know per request — PostgREST's `anon`
and `authenticated` roles, where the JWT claim is present by construction. That is the surface
`users_owner` defends, and this entry narrows the claim to it rather than deleting it.

### What this supersedes, and why

- **"The Quarkus JDBC connection uses the postgres/service role, which is the table owner and
  bypasses RLS (no FORCE ROW LEVEL SECURITY); the policy guards direct Supabase-side access"**
  (`V2__row_level_security.sql`, header) → **narrowed and made enforceable.** *Why:* the sentence
  is accurate and was always honest about the bypass; what it left open is whether the bypass was
  intended or pending. It was pending, and an undecided middle is the worst of the three available
  positions — it is the state in which someone tightens the role, gets zero rows, and spends a day
  in the wrong subsystem. **The file itself is not edited**: `V2` has run on production and Flyway
  checksums comments along with DDL, so correcting it is indistinguishable from rewriting its DDL
  and would refuse to boot every database that already ran it (STANDARDS "Database migrations").
  `V3`'s header and this entry carry the correction, which is exactly the mechanism that rule
  prescribes.
- **"A dedicated least-privilege database role for the application … Coordinate with Supabase
  project setup"** (SECURITY-REMEDIATION §4.3, task 3.1) → **refined.** *Why:* it reads as
  repository work and it is not entirely. The role's password cannot live in a migration, so
  provisioning is operator work by construction, and `deploy:cloudrun`'s summary step 1c is where
  those commands belong. The pooler's `<role>.<ref>` form was the open question the task rested on
  and it is now measured (above), so the arrangement the plan assumed is the one that ships — no
  direct-connection fallback, and therefore no collision with the IPv4/IPv6 constraint.
- **"Scope is `client/*/lib` and `apps/*/*/lib`"** (`verify:boundaries`, summary) → **extended to
  TypeScript.** *Why:* covering only Dart read as a statement that the boundary rule was about
  Flutter. It is about clients, and react-admin is one — a browser application holding a session
  cookie, for which `@supabase/supabase-js` is one `pnpm add` away and better documented than the
  Dart SDK. `schema.generated.ts` is excluded as generated output, and `config.ts` is the
  TypeScript analogue of `zen_identity_config.dart`.

### Consequence

- `zen-identity` still owns `V1` and `V2` in band 1-99 and now also ships one repeatable. STANDARDS
  "Database migrations" gains two rules: a band allocates ownership but does not stay reachable,
  and repeatables are named with the owning module's prefix and must be idempotent.
- **Production is unaffected until an operator acts.** The migration applies cleanly to the running
  database and changes nothing about how the application connects, because `zen_runtime` cannot log
  in. That is what makes this deployable in the same release as the rest of Wave 3.
- **`%test` still runs as the Dev Services owner**, because those credentials are generated and
  there is nothing to point at `zen_runtime`. `DatabasePrivilegeTest` therefore proves the *privileges*
  by opening its own connection as the role and trying — reading `auth.users`, creating a table,
  editing Flyway history, all refused with SQLSTATE 42501 — rather than proving the application
  path end to end. Stated here so the coverage is not read as more than it is; the end-to-end half
  was measured against the live database instead (above).
- The migration re-runs cleanly (it is repeatable, so "runs twice" is ordinary), and the
  auth-schema assertion is itself asserted: granting `zen_runtime` `USAGE` on `auth` makes the
  migration refuse, and revoking it makes it migrate again.
- `jzen-prod` is **provisioned but not yet cut over**: `zen_runtime` exists with its login, and
  `APP_DB_USERNAME` / `APP_DB_PASSWORD` are in Secret Manager. The deployed revision does not
  reference them, so the split takes effect on the next deploy and can be undone by removing two
  secrets.
- The zero-rows trap is asserted **in both directions**: with RLS enabled and a stand-in for
  `users_owner` in place, the application role still reads its rows; dropping `users_application`
  makes the same query return 0. The second half is what stops the first from passing for some
  unrelated reason, and it is why the assertion is on rows returned rather than on the absence of
  an exception.
- Verified green: `task test` (111 backend tests, including the nine above, and the live e2e gate
  at 16), `task sync:contracts`, `task test:admin`, `task verify:docs`. `verify:boundaries`'
  TypeScript extension was verified by planting a violation of each of its three checks and
  confirming it fails, then confirming both exemptions (`schema.generated.ts`, `config.ts`) hold.

---

## ADR-030 — An unverifiable session cookie means anonymous, not an error: the ambient-credential rule

**Date:** 2026-08-03. **Status:** accepted. **Supersedes:** the implicit rule in
`application.properties` that `quarkus.http.auth.proactive=true` may reject any bad credential
before routing. **Corrects:** ADR-029's coverage claim for the rate limiter. **Refines:** ADR-027
(the perimeter), STANDARDS "Deployment model" (the cookie path).

### Context

jZen keeps proactive authentication on, so every request is authenticated before it reaches JAX-RS.
Quarkus's default answer to a `zen_access_token` cookie that does not verify is an
`AuthenticationFailedException`, which proactive auth turns into a 401 **immediately** — before any
resource, filter or provider.

For a token offered in an `Authorization` header that is the right answer: the caller deliberately
presented a credential and it was bad. For a cookie it is the wrong answer, and the distinction is
the whole of this entry. **A cookie is ambient.** The browser attaches it with nobody deciding to,
so "the cookie in your jar is an hour old" is the most ordinary state a session ever reaches — not
an error condition, and not a statement of intent by anyone.

Three failures followed from treating it as one. All three were **measured against a running
server**, not inferred:

| Request (with an unverifiable access cookie) | Was | Should be |
|---|---|---|
| `POST /api/v1/auth/logout` | 401 | 204, cookies cleared |
| `POST /api/v1/auth/refresh` | 401 | 200, session renewed |
| `GET /api/v1/auth/identity` | 401 | 204, anonymous |

- **Sign-out was impossible.** The one action that ends a stale session was the one action a stale
  session could not perform — and after Wave 2 it is also where upstream revocation happens, so the
  refresh token stayed live for its remaining days.
- **Recovery was impossible.** `/auth/refresh` exists to be called *after* the access token dies,
  and its credential is the refresh cookie — but the expired access cookie travelling beside it
  killed the request first. A seven-day refresh token was unreachable from any client still holding
  the dead one, which on native is every client until the process restarts.
- **The rate limiter was bypassable**, and this is the one that changes a shipped decision.
  `RateLimitFilter` is a JAX-RS filter, so a request rejected before JAX-RS is never counted.
  Measured on the durable counter: three calls carrying a junk `zen_access_token` moved it by
  **0**; three identical calls without the cookie moved it by **3**. Attaching any junk value made
  a request unmetered on **every** endpoint while still occupying one of the 200 concurrency slots
  that are the entire capacity of the service.

### Decision

- **`SessionCookieAuthenticationMechanism`** (zen-identity) wraps Quarkus's `JWTAuthMechanism` as an
  `@Alternative @Priority(1)` bean and recovers an authentication *failure* into **no identity**.
  The request proceeds as anonymous. Everything else — challenge, credential types, transport — is
  delegated unchanged.
- **It fails closed.** Recovery yields no identity, never a partial or assumed one, so
  `@Authenticated` and `@RolesAllowed` still answer 401 through the delegated challenge and
  `RoleAugmentor` has nothing to augment. What changes is *when* the 401 is decided and *by whom* —
  the route, on its own terms, rather than the transport layer on everyone's. Refusing later is not
  refusing less.
- **The CSRF check keys on the identity, not on a cookie being present.** Forgery rides on an
  ambient credential the server *accepts*; a request it does not accept has nothing to forge with.
  The earlier rule — enforce when the access cookie is present — was only safe because an
  unverifiable cookie 401'd first, and would now answer 403 to a client whose session had merely
  aged out, with no way to clear it (the CSRF cookie expires alongside the access token). Signing
  out would have been impossible for exactly the sessions that most need to end.
- **The client renews and replays.** `ZenClient.recoverSession` is an optional callback: on a 401 it
  runs once, and on success the request is replayed once. Safe because a 401 is decided before the
  resource runs, so the original had no effect to repeat. Concurrent 401s **join** one in-flight
  attempt rather than each starting their own — the refresh endpoint sits in the limiter's
  credential bucket at 10/min, so a client recovering in parallel would throttle itself out of
  recovering. The callback's own requests are excluded by the `Zone` they run in, not by "is an
  attempt in progress", because those two look identical from outside.

### What was rejected, and why

- **`quarkus.http.auth.proactive=false`** — the documented lever, and far broader: it changes the
  posture of every route at once. It also **does not fix this**, because any `@PermitAll` route that
  touches `SecurityIdentity` (`AuthResource` does) forces the same failure lazily.
- **A path-scoped `quarkus.http.auth.permission.<n>.policy=permit`** — measured, and it does not
  suppress the challenge. Config alone cannot fix this.

### What this supersedes, and why

- **"Coverage is three buckets … and everything else under `/api/`"** (ADR-029, Consequence) →
  **corrected.** *Why:* it described the buckets accurately and the coverage optimistically. Any
  request carrying an unverifiable session cookie reached none of them, so the limiter shipped with
  a one-cookie opt-out. `RateLimitFilter`'s own javadoc already stated the intended rule — "the 429
  is charged before authentication, not after" — and this is what makes it true.
- **"proactive=false so login and register are not 401'd before it runs"** (`application.properties`,
  the JWT block) → **refined.** *Why:* the comment names proactive auth's blast radius correctly but
  treats it as a property of a hypothetical packed-cookie future. It is a property of *today's*
  cookie path, and the narrow fix is one credential source reclassified rather than the whole
  posture inverted.

### Consequence

- An expired session now behaves the way a client can act on: 401 on the routes that need a user,
  204 from the identity probe, and a refresh that works. The seven-day refresh token is reachable
  for the first time on the web at all.
- Enforcement widened where it should: an authenticated mutation without a CSRF token is refused
  even when the caller never presented a cookie. `AdminUserResourceTest.update_persistsEditableFields`
  was updated to send the pair the real panel sends, and a new
  `update_withoutTheCsrfToken_isRefused` asserts the omission is refused and writes nothing —
  the assertion is stronger than the one it replaced, not weaker.
- Verified green: `task test` (102 backend tests including the bean-discovery guard, the
  dead-cookie behaviour in both directions, and the limiter counting a dead-cookie request;
  every client suite; the live e2e gate at 16 tests, three of which drive an unverifiable cookie
  against a real provider-issued session), `task test:client:matrix` under dart2js **and**
  dart2wasm, `task test:admin`, `task verify:docs`.
- The mechanism lives in a Jandex-indexed module and is therefore silent if lost.
  `ExpiredSessionCookieTest` resolves it from the `BeanManager` for the same reason
  `RateLimitWiringTest` resolves the limiter: without the index the default returns, and nothing
  else would say so.

---

## ADR-029 — The rate limiter is two tiers: in-memory burst, PostgreSQL for anything that outlives a process

**Date:** 2026-08-03. **Status:** accepted. **Supersedes:** STANDARDS "Deployment model", the
bullet *"One instance makes in-process state valid"*. **Refines:** ADR-027 (the perimeter),
ADR-028 (what each capacity knob invalidates), ADR-020 (the max-instances trigger).

### Context

A security audit found the backend had no rate limiting anywhere
(`docs/plans/SECURITY-REMEDIATION.md`, F1). ADR-027 already accepted that the perimeter is the
application's own limiter and nothing else, so this is the component that decision was resting on.

The obvious place to put counters is memory, and STANDARDS said so in as many words:

> **One instance makes in-process state valid.** Because at most one instance ever runs, in-process
> state — rate limiting, in-memory caches, login-attempt counters — is correct by construction.
> […] **The trigger to externalize state (Postgres/Redis) is the decision to raise
> `--max-instances` above 1**.

That is right about sharing and **wrong about lifetime**, and the second half is what a rate
limiter depends on. ADR-027's measurement is the evidence: under `--min-instances=0` the container
exists only while it is serving, and the live service's process is replaced **about every hour** —
zen_demo's only recurring traffic is one scheduler tick an hour, so it starts, serves, and scales
back to zero, twenty-four times a day.

A login counter with a one-hour window, held in memory, therefore resets itself roughly as often as
an attacker fills it. It is not weakened by scale-to-zero; it is *defeated* by it, silently, while
looking exactly like a working control. Raising `--max-instances` was never the trigger for that
one — `--min-instances=0` already was, and STANDARDS stated the very same constraint correctly one
bullet later for *scheduling* ("Scale-to-zero makes in-process scheduling invalid") without
carrying it to counters.

### Decision

- **Two tiers, split on how long the window is.**
  - **Burst — in memory.** Fixed windows, second- to minute-scale. Valid because at most one
    instance runs, and valid *in time* because a window shorter than the process's life is one the
    attacker's own traffic keeps alive: the flood that would exceed it is what stops the instance
    scaling to zero.
  - **Durable — PostgreSQL.** Hour-scale windows, in a Flyway-migrated table
    (`zen_rate_limit_counters`, `V200`, band 200-299 claimed for `zen-ratelimit`). Incremented with
    a single `INSERT … ON CONFLICT DO UPDATE … RETURNING`, because a read-then-write is a lost
    update and a rate limiter that loses updates has whatever limit concurrency happens to produce.
- **Redis rejected.** Memorystore has no free tier (~$35/month floor); Upstash adds a vendor, a
  secret, a network hop and a failure mode. Postgres is already provisioned, already under Flyway,
  already migrated at start, and costs $0 incrementally. The application cannot serve an
  authenticated request without it anyway, since roles are loaded from the `users` table on every
  one — so it adds no new dependency, only a new table.
- **The client address is resolved by counting `X-Forwarded-For` from the right**, by a configured
  number of trusted hops (`zen.ratelimit.forwarded-hops`, default **0** = ignore the header
  entirely). The conventional leftmost reading — which is what `quarkus.http.proxy.allow-x-forwarded`
  does — is attacker input, because a proxy appends rather than replaces. `%prod` sets 1: Cloud Run
  is itself a proxy and its frontend appends the real peer. **An edge in front of Cloud Run changes
  this number**, which is one more thing ADR-027's "no edge" position is holding up.
- **Two guards, because all three failure modes here are silent.**
  `RateLimitAddressGuard` refuses to boot when `proxy-address-forwarding` and `forwarded-hops`
  contradict each other (either pairing throttles nobody). `RateLimitWiringTest` resolves the
  filter from the `BeanManager`, so losing `jandex-maven-plugin` from the module fails the build
  rather than producing a limiter that permits everything.
- **Cleanup is a `zen-jobs` `ZenJob`, never `@Scheduled`** — the rule this ADR is restating, applied
  to itself.
- **Production limits are the framework's defaults**, shipped in the module's
  `META-INF/microprofile-config.properties`. `%dev` and `%test` deliberately run looser ones, and
  the reason is recorded next to them: a suite drives hundreds of requests from `127.0.0.1` in
  seconds, so production values would test the limiter instead of the endpoint. `%dev` needs looser
  *durable* limits for a further reason `%test` does not have — it points at the persistent local
  Postgres, so an hour-scale counter accumulates across every `task test:e2e` run in that hour.
  Enforcement is not taken on trust: `RateLimitEnforcementTest` boots its own `@TestProfile` with
  deliberately tiny limits and asserts a real 429.

### What this supersedes, and why

- **"One instance makes in-process state valid […] The trigger to externalize state
  (Postgres/Redis) is the decision to raise `--max-instances` above 1"** (STANDARDS "Deployment
  model") → **refined, and one constraint added.** *Why:* it names one of two constraints.
  `--max-instances > 1` governs whether state is *shared*; `--min-instances = 0` governs whether it
  *survives*, and only the second is measurable — ADR-027 measured it. The corrected rule is that
  the state's window decides where it lives: minute-scale in memory, hour-scale in Postgres. The
  original claim stays true for caches and for `JobScheduler`'s overlap flag, which only has to
  outlive a tick.
- **"Rate limiting" as an example of valid in-process state** (same bullet) → **split.** *Why:* it
  was the one example in that list where the lifetime constraint bites, and it was leading by
  example toward a limiter that could not work.

### Consequence

- `zen-ratelimit` is the sixth framework library and claims Flyway band **200-299**; STANDARDS
  "Database migrations" updated. The next library takes 300-399.
- Coverage is three buckets, tightest first: `POST /api/v1/jobs/trigger` (20/hour durable — its
  real caller is one Cloud Scheduler entry once an hour, and a successful call anonymises
  accounts), the credential-bearing auth endpoints (10/min, 100/hour), and everything else under
  `/api/` (120/min burst only — below the ~3.3 req/s that saturates all 200 slots per ADR-027,
  and far above any real client).
- The counter table stores a **salted hash** of the address, never the address: an IP is personal
  data under GDPR Recital 30 and the limiter only ever needs equality.
- ADR-027's residual risk is unchanged. This closes the single-source attack; a distributed one
  still saturates 200 slots, and that remains accepted rather than closed.
- Verified green: the app's `@QuarkusTest` suite (80 tests, including the 429 enforcement proof and
  the bean-discovery guard), `zen-ratelimit`'s own 31 unit tests, and the live `task test:e2e` gate.
  One existing assertion changed and was made *stronger*, not weaker:
  `JobTriggerResourceTest` asserted `due == 1`, which encoded "this application has exactly one
  job"; it now identifies the retention job by id among the due runs and additionally asserts that
  nothing failed.

---

## ADR-028 — Deployment capacity is the application's choice: the framework ships defaults, not constants

**Date:** 2026-08-03. **Status:** accepted. **Refines:** ADR-027, ADR-020, ADR-001 (the
framework/application boundary).

### Context

`Taskfile.yml`'s `deploy:cloudrun` writes `--memory=256Mi --cpu=1 --min-instances=0
--max-instances=1 --concurrency=200 --timeout=300s` as **literals**, while `GCP_PROJECT`,
`GCP_REGION`, `SERVICE_NAME` and `AR_REPO` sitting a thousand lines above are overridable `vars`.

The repository root is language-neutral and framework-level; `zen_demo` is the only application
today, not the only application there will be. So the framework's orchestrator currently fixes one
particular application's capacity envelope for every application that will ever use it. That is a
layering defect by the repository's own rules, and it is invisible precisely because there is only
one app to notice it.

It also quietly misrepresents ADR-020 and ADR-027, both of which read as though `--max-instances=1`
were a property of *jZen* when it is a property of *zen_demo's deployment*.

### Decision

- The capacity parameters become `vars` with **today's values as defaults**. jZen's own posture is
  unchanged: `zen_demo` still deploys at 256Mi / 1 CPU / min 0 / max 1 / concurrency 200.
- An application may override them. Concretely, an operator willing to pay for it may deploy at
  `--min-instances=1 --max-instances=10`, and the framework must not stand in the way.
- The framework's obligation in exchange is to say **what each knob invalidates**, next to the knob
  and not only here. A framework that lets an operator raise `--max-instances` without telling them
  what it breaks is a trap, and the things it breaks fail silently.

### What each knob costs

- **`--max-instances > 1`** invalidates three pieces of in-process state, none of which fails loudly:
  1. **The burst tier of the rate limiter.** N instances keep N independent counters, so the
     effective limit is N× the configured one.
  2. **`JobScheduler`'s overlap guard.** The `AtomicBoolean ticking` flag is per-instance, so two
     instances can run the same tick concurrently. `JobScheduler`'s own javadoc already names the
     remedy — a Postgres advisory lock — and ADR-020 already names the trigger. Worth stating the
     stakes plainly, because the tick runs retention: concurrent ticks mean concurrent **account
     anonymisation**. The retention queries exclude already-anonymised rows, so the operation is
     idempotent and the damage is bounded, but that is a property to verify rather than assume.
  3. **Any in-memory cache**, which diverges per instance.

  The **durable** tier of the rate limiter is unaffected: it lives in Postgres precisely so that it
  depends neither on how many instances run nor on any one of them surviving. The second half of
  that is measured rather than assumed — under `--min-instances=0` the live service's process is
  replaced every hour (ADR-027), so a counter whose window outlives an hour cannot be held in
  memory at all, whatever `--max-instances` says.
- **`--min-instances ≥ 1`** is the opposite axis and invalidates nothing. It removes cold starts and
  would make an in-process `@Scheduled` viable again — but `zen-jobs` stays correct either way, so
  there is no reason to undo it. Paying for a warm instance buys latency, not a simpler
  architecture. **What it buys is now measured** (ADR-027): a cold request costs 2.9–4.8s against
  26ms warm, and in `zen_demo`'s deployment the instance is cold for practically every real
  visitor, because the only recurring traffic is one scheduler tick an hour.
- **`--concurrency` and `--timeout`** carry no invariant at all. They are capacity and latency
  trade-offs, and `--timeout` is additionally a denial-of-service lever (ADR-027).

### What this supersedes, and why

- **The literal capacity flags in `deploy:cloudrun`** → **replaced by defaults.** *Why:* a framework
  whose orchestrator hardcodes one application's cost envelope has stopped being a framework at that
  line. The values were right for `zen_demo`; being right for one app is not a reason to be
  mandatory for all of them.
- **"`--max-instances=1` stays valid for the MVP, with the documented trigger unchanged"** (ADR-020,
  Consequence) → **reframed, not reversed.** *Why:* the trigger is unchanged and still correct. What
  changes is whose decision it is — the application's, not the framework's — and that the framework
  now has to publish the consequences instead of assuming a single deployment reads the ADR.

### Consequence

- Defaults are unchanged, so ADR-027's acceptance of the 200-slot ceiling still describes what
  `zen_demo` actually runs. An application that raises the ceiling opts out of ADR-027's reasoning
  along with its cost floor.
- `deploy:cloudrun`'s summary is where the knob-by-knob consequences above belong, because that is
  what an operator reads before changing them.

---

## ADR-027 — The 200-slot ceiling is accepted: the perimeter stays inside the application, and what would move it

**Date:** 2026-08-03. **Status:** accepted. **Refines:** ADR-020 (the `--max-instances=1` trigger),
STANDARDS "Deployment model".

### Context

A security audit of the whole surface (`docs/plans/SECURITY-REMEDIATION.md`) found that the backend
has no rate limiting at all, and that the deployment shape makes denial of service cheap. Two
numbers carry the argument:

- `--concurrency=200` on `--max-instances=1` means 200 concurrent requests is the entire capacity of
  the service, and by design that capacity cannot grow.
- `--timeout=300s` means holding all 200 slots costs an attacker `200 / 300` = **0.67 requests per
  second**. One slow connection. No botnet, no load.

The second number is a configuration mistake and is fixed. The first is not a mistake — it is the
cost floor working as intended — and it cannot be configured away.

### Measured on the live service

Taken 2026-08-03 against `zen-demo-server` revision `00013-qw9` in `jzen-prod`, from Cloud Run
request logs and browser Navigation Timing. This ADR rests on these numbers rather than on estimates.

| | Measured | Samples |
|---|---|---|
| Cold request, end to end | 2.9–4.8s, mean **3.7s** | 12 |
| — of which Quarkus native boot | 2.6–3.3s, mean 3.0s | 15 |
| Warm request, time to first byte | **26ms** | 1 |
| Deployed flags | concurrency 200, timeout 300s, min 0, max 1, 256Mi / 1 CPU | — |

Two findings came out of the measurement that reasoning had not produced:

- **The service is almost never warm.** Its only recurring traffic is the hourly Cloud Scheduler
  tick, so the container starts, serves one request and scales back to zero — 24 cold starts a day,
  and a visitor arriving between ticks pays the full 3.7s.
- **The heaviest operation takes about 0.7s of actual work.** The hourly trigger completes in 3.7s
  *including* the 3.0s boot, which is what makes a 60s timeout generous rather than a guess.

### Decision

1. **The application closes what it can.** Lower `--timeout` to roughly 60s — the measurement above
   shows the only long-running operation needs under a second — and add the rate limiter. Together
   these raise the single-source cost about fivefold and put the remaining 3.3 req/s within reach of
   a per-address limiter.
2. **The residual is accepted, not closed.** A distributed attack from a pool of addresses still
   saturates 200 slots, and nothing in the application can prevent that.
3. **No edge is introduced.** jZen continues to serve Cloud Run directly.

### What was rejected, and why

- **Cloud Armor** → **rejected on cost.** It cannot attach to Cloud Run directly; it requires a
  Global External Application Load Balancer in front. The floor is roughly **$25–30/month before a
  single request** (ALB forwarding rule ~$18/mo, policy $5/mo, $1/mo per rule). *Why this is
  consistent rather than a compromise:* the same cost discipline that produced `--max-instances=1`
  and `--min-instances=0` cannot then buy a $30/month appliance to defend them.
- **Cloudflare's free tier** → **deferred on invariants, not on price.** It is $0, and a domain is
  already on the critical path for App Links and email deliverability, so it adds no money either.
  It is deferred because **two written constraints depend on there being no edge**: STANDARDS
  "Deployment model" (an edge that strips or renames cookies breaks the entire auth path, since the
  session is a normally-named cookie SmallRye JWT parses directly) and `WellKnownResource` (the
  `.well-known` association files must not be rewritten and must not redirect — and a *failed* App
  Links verification is cached by both Android and iOS, which is painful to recover from).
  Free-tier Bot Fight Mode, which injects a JavaScript challenge, would break every API client
  outright. One wrong toggle in a third-party panel breaks two invariants at once.

### Why acceptance is a position rather than negligence

`--max-instances=1` is simultaneously the vulnerability and its own fuse. Because at most one
instance ever runs, an attack cannot produce a surprise bill: **it costs availability, not money.**
That asymmetry is what makes accepting the residual an engineering judgement instead of an omission
— the blast radius is bounded by the same constraint that creates the exposure.

### The trigger

Revisit on **observed abuse**, not on a date and not pre-emptively. In that order:

1. **Cloudflare free**, gated on verifying that cookies and `.well-known` paths pass through
   untouched and that Bot Fight Mode is off. It needs its own ADR, because it amends two invariants
   this one is preserving.
2. **Raising `--max-instances`**, which ADR-020 already names as the trigger that forces in-process
   state out to Postgres or Redis.

### Consequence

- The perimeter is the application's own rate limiter and nothing else. There is no network-level
  protection in front of jZen, and that is a chosen position, recorded here so it is not later
  mistaken for an oversight.
- `docs/plans/SECURITY-REMEDIATION.md` carries the execution and is disposable once executed. This
  entry carries the reasoning and is not.

---

## ADR-026 — A second product consumes jZen from a sibling checkout: one Maven aggregator, path dependencies everywhere else

**Date:** 2026-08-02. **Status:** accepted. **Refines:** ADR-020 (backlog item 1's trigger).

### Context

The second product (ROADMAP step 4) lives in its **own repository**, which is what makes it an
honest test of the framework/application boundary — `zen_demo` cannot be, because it was written
alongside the framework and an awkward API gets fixed in the same commit that revealed it.

But a separate repository cannot use the `path:` dependencies and `<relativePath>` parents that
`zen_demo` relies on, and publishing every iteration is exactly the tax ADR-020 postponed
publishing to avoid. The question is how a sibling checkout consumes an unpublished framework.

Both repositories are cloned side by side under a plain working folder:

```
workspace/
  pom.xml          jzen/          <product>/
```

### Decision, and what was measured rather than assumed

- **Maven: a root aggregator POM.** It lists `jzen/server` and `<product>/<product>_server` as
  modules, so both build in one reactor and the product resolves `zen-core` from it directly. The
  product's server keeps `zen-parent` as its parent with a `<relativePath>` into `jzen/`, exactly
  as `zen_demo_server` already does across directories. **Verified:** a probe module compiled
  against `zen.core.http.ZenStatus` with `BUILD SUCCESS`, no `~/.m2` install and no registry.

  This is required rather than chosen. Maven has **no path dependencies and no git dependencies** —
  `<relativePath>` resolves a *parent POM*, never a dependency — so of the three ecosystems only
  Java cannot manage on its own.

- **Dart: plain `path:` dependencies, package by package.** **Verified** that a package outside
  jZen's workspaces resolves `path: ../jzen/client/zen_core` cleanly, and that a git dependency
  with a `path:` subdirectory works too. `resolution: workspace` does not obstruct an external
  consumer, which was the open worry.

- **TypeScript: the existing source alias**, or an outer `pnpm-workspace.yaml`. jZen declares no
  pnpm workspace at all, so nothing conflicts.

- **No root `pubspec.yaml`.** Two variants were built and both *worked*, and both were rejected:

  1. *An outer Dart workspace over jZen's* is impossible without adding `resolution: workspace` to
     `client/pubspec.yaml` and `apps/pubspec.yaml` — which **breaks jZen standalone**, verified:
     a member with no root above it fails with *"found no workspace root including it"*. The
     framework would resolve only from inside one particular folder layout. Its own CI would fail.
  2. *A facade package re-exporting the framework* compiles, but changes every import in the
     product to `package:<facade>/…`, so the day the packages are published **every import
     changes**. A `path:` dependency leaves imports as `package:zen_core/…` — character for
     character what a published consumer writes — making that migration a pubspec edit with zero
     code churn.

  Importing a package transitively without declaring it also works, and is precisely what
  `depend_on_referenced_packages` exists to stop; the lint was confirmed to fire.

### The reason that is not mechanical

A facade would **erase the signal the second product exists to produce**. `import
'package:zen_identity/…'` says the product reached into identity; `import 'package:<facade>/…'`
says nothing. A product's dependency list naming five framework packages *is the finding* — the
real coupling surface, visible. One umbrella dependency hides it behind a name we invented.

The verbosity is therefore the feature, and it is also the exact dependency list that will be
published against.

### What this supersedes, and why

- **"The one thing that would force [publishing] earlier is a consumer in a *different
  repository*, since path dependencies do not reach across repos"** (ROADMAP, backlog item 1;
  ADR-020) → **refined, and it was half wrong.** Path dependencies reach across repositories
  perfectly well in **Dart**, and TypeScript needs no dependency edge at all. It is **Java** that
  cannot, and even Java is satisfied locally by the aggregator. So the trigger is not "a separate
  repository" but **"the second product gets its own CI"** — a lone clone has no sibling `jzen/`
  and no root POM, so the reactor is not there and the Java half must resolve from a registry.

### Consequence

The second product can start immediately, in its own repository, with no publishing at all, and
the framework stays buildable on its own. Publishing (backlog item 1) keeps its postponement and
gains a sharper trigger — **the product's first CI run, and Java first**.

That last point is itself the first signal from crossing the boundary, and it arrived before a line
of the product was written: the ecosystems disagree about what "depend on something unpublished"
means, and the framework's Java half is the one that will force the decision.

**Date:** 2026-08-01. **Status:** accepted. **Refines:** ADR-018, ADR-019, ADR-021. **Closes:** backlog item 8 (Android half).

### Context

`zendemo://auth-callback` is a private-use URI scheme, and RFC 8252 §8.6 is explicit that no
application can claim one exclusively — any app on the device may register the same string. That
would be a small matter if the link carried a one-time code. It does not: jZen uses the implicit
fragment flow (ADR-018), so the URL contains a live **access and refresh token**. An app that wins
the scheme race has the account, and every signal the victim can check says they are safe — they
requested the email, it came from the right sender, they followed their own link.

The server-side allowlist (ADR-019) does not help, and the reason is worth stating because it looks
like it should: it governs which return address may be **requested**, and the attacker requests
nothing. They listen for the address the real app already asked for.

### Decision

- **Serve the association files from the backend** — `GET /.well-known/assetlinks.json` and
  `GET /.well-known/apple-app-site-association` (no extension, as iOS requires), both
  `application/json`, both anonymous, neither redirecting. A `WellKnownResource` in `zen-identity`,
  framework-side like the rest of auth, with the values coming from configuration.
- **404 until configured, never an empty document.** Android and iOS both *cache* the outcome of
  verification, so a file that exists but does not name the app teaches the platform that the
  association **failed**. Absent is a state they retry from cleanly; wrong is not. This is why the
  `verify:deploy` assertion fails on a malformed file but merely reports an absent one.
- **The values are public, so they are environment variables, not secrets.** The server serves them
  to anyone who asks — that *is* the mechanism. Putting them in Secret Manager would imply a
  confidentiality they do not have and cannot enforce.
- **Android gets an `autoVerify` https intent-filter beside the custom-scheme one.** Both, not
  either: the scheme is what makes a local run work with no domain and no signing, and it is what a
  developer replays from the terminal. The https filter is what a deployed environment mails.
- **The host is a manifest placeholder, not a literal** (`-Pzen-applinks-host=…`), defaulting to
  `applinks.invalid` — a reserved TLD (RFC 2606) that can never resolve. An environment fact
  baked into the manifest would outlive the environment it names, and `destroy:cloudrun` cannot
  edit the repository (STANDARDS "Deployment model"). A manifest placeholder cannot be empty, so
  the default had to be a host that exists syntactically and can never match.
- **Every signing certificate is listed, not just the release key.** A debug keystore signs the
  build a developer actually installs; a build signed by an unlisted key fails verification with no
  error anyone sees.

### iOS is deliberately not finished, and not for a technical reason

The server half is done — configure `APPLINKS_APPLE_APP_IDS` and the file is served. The app half
needs the **Associated Domains** capability, which Apple grants only to a **paid Developer Program
membership**; free provisioning cannot sign it. Adding the entitlement now would break every iOS
build on a machine without that membership, which is exactly the trap the macOS Keychain
entitlement sprang earlier (ADR-023): an entitlement that requires signing turns a working build
into `"entitlements that require signing with a development certificate"`.

So the entitlement is **not** added. The custom scheme continues to serve iOS, and the remaining
step is one entitlement plus one config value on the day a paid membership exists.

### What this supersedes, and why

- **"Blocked on signing identities, so it sits with item 6"** (ROADMAP, backlog item 8) →
  **split.** True for iOS, false for Android: an App Link is verified against the SHA-256 of
  whatever key signed the build, and a *debug keystore* is a perfectly good key to list. The
  Android half needs no paid account, no store, and no release signing — so it was never actually
  blocked, and treating the item as one indivisible thing is what kept it closed.

### Consequence

The hijack is closed on Android for any environment that configures it, and the mechanism is in
place for iOS. What remains true, and is the reason both filters stay: **a deployment that has not
adopted App Links is not broken**, it is simply back to the custom scheme with its known weakness.
Retiring the scheme in production is a configuration change (`AUTH_REDIRECT_URIS`), not a code one.

Verified: `WellKnownResourceTest` + `WellKnownResourceConfiguredTest` cover both sides of
"configured" — 404 when unset, and the exact documents the platforms parse, served as JSON, without
redirect, anonymously, and with the Apple file refusing a `.json` suffix. `task test:apps:server`
72/72. The Android build produces both intent-filters, confirmed by dumping the manifest out of the
built APK; the default placeholder and a real host both build. The served `assetlinks.json` was
fetched from a running backend and matches Digital Asset Links byte for byte. `verify:deploy`
against the live service correctly reports the association as *not adopted* rather than failing,
because that environment has not been redeployed with the values yet.

**Date:** 2026-07-31. **Status:** accepted. **Refines:** ADR-016, ADR-023.

### Context

Adding `flutter_secure_storage` for native session persistence (ADR-023) **broke the web build
entirely**, and nothing found it until `deploy:cloudrun` ran `build:web`:

```
Target dart2wasm failed:
  flutter_secure_storage_web-1.2.1/lib/flutter_secure_storage_web.dart:5:8:
  Error: Dart library 'dart:html' is not available on this platform.
  main.dart => web_plugin_registrant.dart => package:flutter_secure_storage_web => dart:html
```

Two facts collide. jZen delivers the web app as **WebAssembly** (ADR-016), and dart2wasm has no
`dart:html`, `dart:js_util` or `package:js`. And a Flutter web build compiles a **generated
`web_plugin_registrant.dart` that imports every web plugin in the dependency graph**, whether the
application calls it or not.

The consequence is worth stating plainly, because it defeated a guard that looked sufficient:
**`zenIsWeb ? null : SecureTokenStore()` does not help.** The value is never constructed on web,
the constant folds away, and the build still fails — the plugin is reached through the registrant,
not through jZen's code. The same is true of any conditional import. A pubspec dependency is
unconditional, and plugin registration is downstream of every mechanism jZen has for saying
"not on this platform".

### Decision

- **Any Flutter plugin entering a client or app package must be Wasm-clean**: its web
  implementation may not import `dart:html`, `dart:js_util` or `package:js`. `package:web` and
  `dart:js_interop` are the Wasm-compatible equivalents.
- **`flutter_secure_storage` is pinned to `^10.3.1` as a floor, not a preference.** 9.x is the
  `dart:html` implementation. The bound carries a comment saying so, because "upgrade blocked, pin
  it back" is an entirely reasonable-looking change that would silently un-ship the web app.
- **The Android `encryptedSharedPreferences` option is dropped** — deprecated in 10.x (Google
  deprecated the Jetpack Security library behind it), ignored when passed, and removed in 11. The
  plugin encrypts with its own ciphers and migrates existing data on first access.

### What this supersedes, and why

- **"Null on web is not a gap … the web session client ignores the store for exactly that
  reason"** (ADR-023's `main.dart` reasoning) → **refined.** The runtime reasoning was correct and
  is unchanged; what it did not cover is that a plugin costs something at *compile* time no
  runtime guard can refund. ADR-023 called the web dependency "dead weight on a bundle you
  deliberately optimize" — that was too generous. It is not weight, it is a build failure.
- **STANDARDS "Client config is compile-time"** → **extended**, not altered. Conditional imports
  and compile-time constants select jZen's *own* code. They have no authority over a plugin's
  generated registration, which is the gap this ADR names.

### Consequence

Verified: `flutter build web --wasm` compiles and stages the bundle (45M) after the upgrade, and
`task test:e2e`, `test:client`, `test:apps` and the native suites stay green — the keystore path on
iOS and Android is unaffected by the version change.

The lesson is the same shape as ADR-022's, one layer down: **the checks that pass are not evidence
about the thing they do not compile.** `task test` never builds the web bundle, so every suite was
green on a commit that could not produce a web app at all. The deploy caught it, which is the gate
working — but the cheap habit is to run `task build:web` after adding any Flutter dependency,
rather than to discover it while shipping.: the refresh token in the platform keystore, behind a port `zen_transport` cannot import

**Date:** 2026-07-31. **Status:** accepted. **Refines:** ADR-018, ADR-020, ADR-021.

### Context

A browser persists session cookies to disk for their `Max-Age`. Nothing did that on native, so
the jar was in-memory and **a native user signed in again on every launch** — a defect the web
flow could never surface, and one ADR-020 named in advance as MVP work ("cookie persistence").

Devices have exactly the right facility for this: Keychain on iOS/macOS, Keystore-backed storage
on Android. The reason it was not simply used is mechanical. Reaching it means a Flutter plugin,
which imports `package:flutter/services.dart`, which imports `dart:ui` — and **a `dart:ui` import
anywhere in the graph cannot be compiled by the Dart VM at all**. `dart test` fails while
*loading* such a file, called or not. `task test:e2e`, the release gate, is a plain `dart test`
process that imports `zen_transport`. Putting the keystore there would not degrade the gate, it
would end it. Verified directly rather than assumed: a probe test importing
`package:flutter/services.dart` fails to load under `dart test`.

Conditional imports do not solve it. They select *code*; a pubspec dependency is unconditional,
so a plugin behind `if (dart.library.io)` is still in the graph.

### Decision

- **`zen_transport` declares a `TokenStore` port** (pure Dart, three methods, one value) with an
  `InMemoryTokenStore` default that touches nothing. `createSessionClient({TokenStore? store})`.
- **`zen_secure_store`**, a new Flutter package, implements it over `flutter_secure_storage`. The
  app's `main` wires the two — the composition root is the one place allowed to know both.
- **Only the refresh token is persisted.** The access token stays in memory: an hour long and
  re-obtainable, so writing it down widens what sits at rest to save one round trip. This is a
  defence-in-depth judgement, *not* a rule from a standard, and is recorded as such. What is a
  rule: **OWASP MASVS-STORAGE-1** requires any persisted token to live in platform secure storage,
  which is what rules out the tempting app-support file. And because a native app is a public
  client, the **OAuth 2.0 Security BCP (RFC 9700)** wants refresh tokens rotated — Supabase issues
  a new one per refresh, and persisting on every arrival keeps the stored copy the live one.
- **Restore feeds `POST /auth/refresh`**, before the ordinary identity probe. The probe asks "is
  there an access token?", and on a native launch there is not — only a restored refresh cookie.
- **Expiry travels with the value**, so a token past its seven days is discarded rather than sent.
- **A keystore failure degrades to "no session", loudly.** It is a platform service and can
  refuse; a crash on launch would be the worse trade. Reported through `ZenLogger`, never hidden —
  "nothing to resume" is a real answer, not a swallowed failure.
- **`ZenSessionClient`**, a neutral return type, so the app can say `restore()` without naming
  `CookieJarClient`, which does not exist in a web build.

### macOS is the exception, and the boundary is the reason

**Session persistence does not work on macOS, deliberately.** A sandboxed macOS app reaches the
Keychain only with the `keychain-access-groups` entitlement, and Xcode refuses to sign that
without a development certificate: the build fails outright with *"entitlements that require
signing with a development certificate"*. The MVP's stated boundary is a local run with **no
signing identity** (ROADMAP "What the MVP is"), so requiring one would trade a session that
survives a restart for a macOS build that does not happen at all. The entitlement is therefore
absent and the failure is contained — the store reports nothing to restore and the session ends
with the process, exactly as before. A *distributed* macOS build is signed anyway (backlog item
6), which is the point at which this costs nothing.

### What this supersedes, and why

- **"The jar is a simple in-memory map keyed by cookie name, sufficient for a single-origin demo
  session"** (`session_client_io.dart`) → **reversed for the refresh token, kept for everything
  else.** "Sufficient for a demo" stopped being true when the demo became the MVP on real
  devices; a per-launch sign-in is not a rough edge on a phone, it is the product being unusable.
- **"Whatever the native targets break that the web never exercised … cookie persistence"**
  (ROADMAP, "What the MVP is") → **resolved**, and with a result the row did not anticipate: two
  of three native targets, with macOS blocked by a boundary the same document sets.
- **`zen_transport` as a pure-Dart package** → **reframed.** The value is not package purity, it
  is that the VM gate stays a plain process. Stated precisely because the imprecise version
  ("keep it framework-free") suggests the port could be dissolved by relaxing a preference, when
  in fact the toolchain forbids it.

### Consequence

Verified by running it, not only by testing it — a real dart:io backend, a real device keystore,
a real process restart, with the server's access log as the evidence:

| Target | Restart behaviour | Evidence |
|---|---|---|
| iOS Simulator | **Session survives** | `POST /api/v1/auth/refresh 200` on relaunch |
| Android emulator | **Session survives** | `POST /api/v1/auth/refresh 200` on relaunch |
| macOS (sandboxed, unsigned) | Signs in again, as before | `GET /api/v1/auth/identity 204` on relaunch |
| Web | Unchanged | the browser persists its own cookies; the store is ignored |

Suites: `zen_transport` 58 tests (13 new, covering persistence, rotation, expiry, corruption,
logout, and a keystore that refuses), `zen_secure_store` 5 (pinning the storage key, whose
renaming would silently sign every user out), `task test:e2e` 10/10 — the gate still compiles on
the VM, which is the design's own proof.

A note for whoever reads this next: the macOS row is a *finding*, not a defect to file. The
interesting part is that it was invisible to every test — the suites pass identically on all four
targets, and only launching the app twice tells them apart.

**Date:** 2026-07-31. **Status:** accepted. **Refines:** ADR-019, ADR-020, ADR-021.

### Context

MVP step 3 is "MVP live and tested on the real stack". The first thing testing the real stack found
was that **no native client can authenticate against it at all**. The deployed service refuses
`zendemo://auth-callback` with `400 invalid_redirect`:

```
$ curl -X POST $URL/api/v1/auth/restore-password \
    -d '{"email":"…","redirectUri":"zendemo://auth-callback"}'
invalid_redirect;That return address is not configured for this application.  HTTP 400
```

Nothing was broken. `auth.redirect-uris` is empty by default — deliberately, per ADR-019, because
an unchecked return address mails a live session token to a destination an attacker names — and
`deploy:cloudrun` never provisioned it. The native work of ADR-021 was verified locally, where the
value was passed by hand; the deployment contract was never taught it existed.

### Decision

- **`AUTH_REDIRECT_URIS` is part of the deployment contract**, not an optional extra: a fourteenth
  configuration secret in `deploy:cloudrun`'s one-time setup, and wired into `--set-secrets` so a
  deploy *fails* when it is absent rather than succeeding into a half-working environment.
- **`verify:deploy` asserts it against the real environment.** One `POST /restore-password` with a
  nonexistent user (the endpoint answers 204 regardless of whether the account exists, so it reads
  the allowlist and nothing else, and mails no one). A non-204 fails the task and prints the
  `gcloud secrets create` line that fixes it.
- **The assertion lives in `verify:deploy`, not the shared `verify:endpoints`.** It needs a real
  Supabase behind the service, which the `test:native` smoke container deliberately does not have —
  the same boundary that file already draws for anything needing real Supabase or SMTP.
- **Both gates are named together in the operator step.** They fail differently and only one is
  visible: the backend refuses an unlisted target with a 400, while GoTrue *silently drops* a target
  missing from the Supabase dashboard's Redirect URLs and falls back to the Site URL — the email
  arrives, the link opens the web app instead of the phone app, and nothing reports an error.
- **`RedirectTargetsTest` covers the additional-entries path**, which nothing did before.

### What this supersedes, and why

- **"`auth.redirect-uris` — additional permitted targets, comma-separated. Empty until an
  application ships a client that needs one, which is the safe default"** (`RedirectTargets`
  javadoc; ADR-019) → **refined, not reversed.** The default stays empty and exact matching stays
  exact; ADR-019's security reasoning is untouched and remains correct. What was missing is that
  *an application has now shipped such a client* (ADR-021), so the condition the safe default was
  waiting on has been met, and the deployment path had no way to express it.
- **"the thirteen configuration secrets"** and the teardown's **"all fourteen secrets"**
  (`Taskfile.yml`, `deploy:cloudrun` / `destroy:cloudrun` summaries) → **changed** to fourteen and
  fifteen. The counts are load-bearing: the setup block is what an operator works through, and the
  teardown claim is what "no orphans" is checked against.
- **"Verified on a simulator, emulator, or local macOS run"** (ROADMAP, backlog item 4) → **refined.**
  A local run verifies the *client*; it cannot verify the environment the client will actually talk
  to, because the value under test is supplied by hand at the point where it is later supplied by
  configuration. This is the general shape of the miss, and the reason the gate is a deploy-time
  assertion rather than another test.

### Consequence

The lesson generalizes past this one secret: **a security control that fails closed is a
deployment trap when its absence is indistinguishable from correct operation.** The empty allowlist
was right, the deploy omitting it was wrong, and no suite could see the difference — the image is
byte-identical either way, the web app is wholly unaffected, and every other assertion in
`verify:deploy` passed green on exactly the broken environment. The remedy is that the gate now
asserts *configuration*, not only code, against the real environment.

Verified: `verify:deploy` run against the live service reproduces the failure and exits non-zero,
with every other assertion green (both transport modes, the Wasm bundle, the admin panel).
`RedirectTargetsTest` 10/10, `task test:server` green, `task test:apps:server` 66/66,
`task test:client`, `task test:admin`, `task sync:contracts` and `task verify:docs` green, and
`task test:e2e` — the release gate, run for the first time across the native work — 10/10 against
real Supabase + Quarkus. The live environment itself is **still unfixed at the time of writing**:
creating the secret and redeploying are operator actions, and until they happen the deployed
service remains web-only in practice.

**Date:** 2026-07-29. **Status:** accepted. **Follows:** ADR-018, ADR-019, ADR-020.

### Decision

`zen_demo` now builds and runs on **macOS, the iOS Simulator and the Android emulator** as well as
the web, and an email link signs the user in on all of them. What that required, and what was
decided along the way:

- **A custom scheme, `zendemo://auth-callback`,** registered in `CFBundleURLTypes` (iOS, macOS) and
  a `BROWSABLE` `intent-filter` (Android). Not Universal Links or App Links: those need a domain
  serving a verification file plus a Team ID, which is a paid account and a domain commitment, and
  they prove nothing the scheme does not. Revisit only if a link must survive being opened by a
  browser that refuses custom schemes.
- **Delivery belongs to the application, consumption to the framework.** `AuthDeepLinks` (in the
  app, `app_links` behind a conditional import so the web bundle never sees it) hands a `Uri` to
  `IdentitySessionStore.consumeAuthLink`. The framework names no plugin and no platform.
- **A cold start is not a warm arrival**, and both are handled. Off the web `Uri.base` is a file
  path, so the launch URL is invisible to the startup path and must be fetched and replayed.
- **One link is one sign-in.** iOS delivers a launch URL as the initial link *and* replays it on
  the stream; a cold start spent the same token three times before this was fixed in the framework.
- **The Java version stays aligned across the product; only the Android distribution differs.**
  AGP's `jdkImage` transform shells out to `jlink`, which fails on **GraalVM at every version**
  (17, 21 and 25 alike). A standard Java 25 (Temurin) builds Android cleanly, so jZen does not
  split its Java version: server and Android are both 25.

### What this supersedes, and why

- **"`zen_demo_client` has no native runners at all (only `web/`), so there is no manifest to
  register a scheme in"** (ROADMAP item 4; ADR-019 Consequence) → **resolved.** *Why:* the runners
  now exist, the scheme is registered, and the flow is verified cold and warm on three targets.
- **"Native release pipelines … a mobile MVP does not touch this item"** (ADR-020) → **confirmed by
  doing it.** *Why:* worth recording as evidence rather than prediction — the whole native surface
  was built and verified with no developer account, no signing identity, and no store.
- **An earlier claim of mine that "AGP does not support Java 22+"** (written into `run:demo:native`
  and the READMEs before it was tested) → **withdrawn.** *Why:* it was inference from the GraalVM
  failures, not a result. Temurin 25 was then tried and built Android in 28 seconds. The guard now
  rejects GraalVM only, which is what the evidence supports.

### Consequence

- Four defects that only a real run could surface, each now fixed and documented in ROADMAP: the
  missing macOS `network.client` entitlement (a sandboxed app silently cannot reach any backend),
  the triple sign-in, the GraalVM/`jlink` collision, and two broken toolchain installs (a missing
  iOS simulator runtime; a truncated `android-36` system image with no `system.img`).
- `task run:demo:native` runs the app on any native target and refuses a GraalVM JDK up front.
  It cannot *fix* the JDK: Flutter's `--jdk-dir` is machine-wide and outranks `JAVA_HOME`,
  `GRADLE_OPTS` and `org.gradle.java.home`, all of which were tried. A task that pretended
  otherwise would be lying, so it checks and explains instead.
- Icons and copyright are the product's, not `flutter create`'s defaults: every launcher icon is
  generated from `jZenLogo*.svg`, and `PRODUCT_COPYRIGHT` names **jLogic Software**. `dev.jzen`
  remains what it always was — the identifier namespace, not the copyright holder.
- **Verified green:** `task test:apps:server` 66 tests, `task test:client`, `task test:admin`,
  `task sync:contracts` ("Contracts in sync"), `task verify:docs`. Deep links proven on all three
  native targets, cold and warm, with one exchange per link. `task test:e2e` was *not* run — the
  local Supabase stack's port is held by an unrelated project.

---

## ADR-020 — The POC is done and the MVP is not: the order after the POC, and three triggers that move

**Date:** 2026-07-28. **Status:** accepted. **Follows:** ADR-015.

### Decision

The POC named in ADR-015 is delivered and live (backend, Wasm web app, admin panel, same-origin,
image `bc488f0`). The next goal is an **MVP** — the product actually usable, with mobile and
desktop clients beside the web one — and it runs on the same infrastructure. Three consequences,
each of which contradicts something already written down:

1. **Teardown waits for the MVP, not the POC.** Two conditions, both required: nothing is being
   tested on the environment, and no data on it still matters. Once real users exist the second
   condition acquires legal weight a POC teardown never had.
2. **Publishing waits for the second product.** Not for CI, and not for a date.
3. **Native release pipelines leave the critical path.** "Mobile and desktop" here means a
   simulator, an emulator, and a local macOS run — none of which needs a paid developer account or
   a signing identity. Item 6 begins only if something is distributed to another machine.

### What this supersedes, and why

- **"Run `destroy:cloudrun` after the POC … run once the POC has been shown"** (ROADMAP, open
  backlog item 5) → **trigger reversed.** *Why:* the MVP is built on the same stack, so tearing
  down after the POC demolishes what the next milestone runs on. The reason teardown was scheduled
  early — that a proving run should not outlive its proof — still holds; it is simply the MVP that
  is now the proof. Worth stating plainly because the inverse is tempting and wrong: **teardown is
  never a prerequisite to testing.** Testing needs the environment teardown removes. What makes
  teardown safe when it does come is that the environment is reproducible from this repo — Flyway
  owns the schema, `deploy:cloudrun`'s summary documents the one-time setup and every secret — and
  what is *not* reproducible is data and the Supabase project ref.
- **"Publish the packages … Also gated on 6 [CI]"** (ROADMAP, delivery order item 7; backlog
  item 1) → **regated.** *Why:* CI was never the real constraint. While the framework's only
  consumer is a reference app written by its own authors, an awkward API is fixed in one commit
  across both sides and never felt — so `zen_demo` cannot falsify the framework/application
  boundary that ADR-001 draws. A second, different product can, and will want the API changed.
  Publishing first freezes an API about to be bent, and it is the only irreversible step in the
  plan: a published version is retractable, never removable. The one condition that would force it
  earlier is a consumer in a *different repository*, since path dependencies do not reach across
  repos.
- **"Native release pipelines … filed against an app when one ships"** (ROADMAP, "Two items are
  declarations") → **refined, and moved further out.** *Why:* the wording implied that a native
  client implies the pipeline. It does not. Running on a simulator or locally needs nothing paid;
  only distribution does. An earlier reading of this — that a mobile MVP means starting developer
  enrolment now — was wrong and is corrected here rather than left in the conversation.

### Consequence

- The post-POC order, recorded in ROADMAP: MVP scope written down → native deep-linking (backlog
  item 4's per-platform half, on simulator/local) → MVP live and tested → **second product** →
  publish → native pipelines *if ever* → teardown last.
- Backlog item 4 is verifiable **without a paid account and without email**: a token from one real
  confirmation mail can be replayed through `simctl openurl` / `adb` / `open`, which also confirms
  the custom-scheme choice over Universal/App Links for the first pass.
- Two known checks that belong to the MVP, not to the framework as it stands: the auth path assumes
  *"jZen serves Cloud Run directly, same-origin, browser cookies"* (STANDARDS "Deployment model"),
  and a native client is a different HTTP client — cookie persistence, `CORS_ORIGINS`, and
  `SameSite` need verifying on a running native build rather than assumed. And `--max-instances=1`
  stays valid for the MVP, with the documented trigger unchanged: raising it above 1 is what
  forces in-process state (rate limiting, caches) out to Postgres or Redis.
- Nothing in this ADR changes what the POC was. ADR-015's delivery order stands as the record of
  how it was reached; this supersedes only its tail.

---

## ADR-019 — A client may name where its email link returns to, and the server permits it only by exact match

**Date:** 2026-07-28. **Status:** accepted. **Follows:** ADR-018.

### Decision

One backend serves every client an application has. A web client is reachable at the origin that
served it — which is exactly the address the server already holds in `auth.redirect-uri` — but a
native build is reachable only through its own scheme, and no server-side default can name it. So
the client may **ask** for a return address, and the server decides:

- `RegisterRequest.redirect_uri` and `RestorePasswordRequest.redirect_uri` (both optional). Empty
  means "the server's default", which is what every web build sends.
- `RedirectTargets` (`zen-identity`) resolves the request against `auth.redirect-uri` plus the
  comma-separated `auth.redirect-uris`, **empty by default**. The default is a member of its own
  allowlist, so naming it explicitly is permitted.
- **Exact match, and nothing else.** Not a prefix, not a host check. `zen://auth` as a prefix also
  admits `zen://auth.evil.example`; a host check on `app.example.com` says nothing about the path
  a token lands on. Exact match has no such edges — a new client is one configuration entry, added
  by a person, once.
- A rejection is a 400 `invalid_redirect` that **does not echo the refused value**: it is untrusted
  text on its way into logs and a client-facing message, and the caller already knows what it sent.
- The check runs **before** Supabase is called, so a refused address sends no email at all.
- Client side, the request is compile-time: `ZEN_AUTH_REDIRECT_URI` (empty by default), matching
  every other client setting. `IdentitySessionStore.consumeAuthLink(Uri)` handles a link that
  arrives while the app is already running — the native case, where the OS hands a URL to a live
  app rather than starting it with one.

**Why the allowlist and not simply trusting the client:** the email Supabase sends carries a live
session token in the link's fragment. A return address taken on trust would let anyone request a
token for *someone else's* account and have it delivered to a destination they control — the victim
need only click a genuine email from their real provider. For recovery it is worse than a leak: a
recovery link can set a password, so it is an account takeover. This is the single most dangerous
input in the auth surface, which is why it gets the strictest possible check.

### What this supersedes, and why

- **`auth.redirect-uri` as the only return address** (`application.properties`; ADR-018's
  description of the flow) → **refined, not replaced.** *Why:* it remains the default and the only
  address in use until an application configures another. What changes is that it is no longer the
  *sole possibility*, because a native client cannot be served by it.
- **"what is left is per-platform link registration and handing the received URL to
  `ZenAuthLink.parse`"** (ROADMAP item 4, as written after ADR-018) → **corrected.** *Why:* that
  under-described the work. Handing over the URL needed an entry point that did not exist
  (`consumeAuthLink`), and the return address needed a server-side decision that did not exist
  either. Both are now built; what remains is genuinely per-platform.

### Consequence

- `zen_demo_client` **has no native runners** (`web/` only), so the remaining half of ROADMAP item 4
  has nowhere to be configured yet. The steps are recorded in that app's README, and are explicitly
  **not claimed as done**: they cannot be verified without a simulator or a device.
- New config: `auth.redirect-uris`, empty by default. Each entry must also be registered in the
  Supabase project's Redirect URLs, or GoTrue drops it — both halves or neither.
- **Verified green:** `task test:apps:server` — 66 tests. New `IdentityServiceTest` asserts the
  exact-match rule against the shapes a prefix or host check would have admitted
  (`…/../evil`, `….evil.example`, `…@evil.example`), that a rejection does not echo the address,
  and that a password change is made with the session's own bearer and no user id.
  `AuthResourceTest` asserts a refused address returns 400 with **no signup and no recovery email
  sent**. `task test:client` green (new: the return address travels on both email-sending calls; a
  link received while running signs in and raises the recovery gate; a spent one does not sign the
  current user out).
- One test was **removed rather than fixed**: an HTTP-level authenticated password change that
  paired `@TestSecurity` with a fabricated session cookie. It passed alone and failed after any
  test that set real cookies — a statement about how convincing the fake was, not about the code.
  Its two claims are now split between `AuthResourceTest` (an unauthenticated caller is refused)
  and `IdentityServiceTest` (the bearer used is the session's own).

---

## ADR-018 — Email links sign the user in: the implicit fragment flow, exchanged for a cookie, and not PKCE

**Date:** 2026-07-28. **Status:** accepted. **Follows:** ADR-007, ADR-016.

### Decision

Following a Supabase email link — confirmation, recovery, or invite — now **ends signed in**,
instead of returning the user to a login form. The mechanism is the **implicit fragment flow**:

- **`/auth/callback` still only redirects.** Supabase puts the session it minted in the URL
  *fragment* (`#access_token=…&type=…`), which by definition never reaches a server. The endpoint's
  job is to bounce the browser to the app with the fragment intact, and it stays that way.
- **The client is the only party that can read the fragment**, so it does. `ZenAuthLink`
  (`zen_identity`, pure Dart) parses the landing URL into one of five outcomes: nothing, a session,
  a recovery session, a confirmation with no token, or a link the provider rejected.
- **`POST /api/v1/auth/session` exchanges those tokens for the ordinary httpOnly cookie session.**
  It is `@PermitAll` by necessity — the caller has no session yet — and is *not* thereby unguarded:
  the access token is presented to Supabase (`GET /auth/v1/user`) and a cookie is issued only if
  Supabase vouches for it. Possession of a live provider token is the credential, exactly as
  possession of the right password is on `/login`.
- **The exchange happens before the app's first frame**, inside the session load that already
  splashes: `IdentitySessionStore.build()` consumes the link *before* probing for a cookie. Probing
  first would answer "anonymous", render the login screen, and only then sign the user in behind it.
- **Recovery signs in and then holds a gate up.** Being signed in is not the end of a recovery: the
  link exists to change a password nobody remembers. `passwordResetRequiredProvider` stays true
  until `POST /api/v1/auth/password` (authenticated; changes the password of whoever the session's
  own token belongs to) succeeds, and the app routes to `SetPasswordScreen` while it is.
- **Consumed tokens are erased from the URL** (`history.replaceState`, web-only by conditional
  import on `dart.library.js_interop`), so they do not linger in history or in a copied link.

**PKCE was considered and rejected.** Its `code_verifier` must be created by whoever *starts* the
sign-up and held until the link is followed. In jZen sign-up is a backend call
(`IdentityService.register` → GoTrue `/signup`), so the verifier would have to be minted on one
request, stored server-side, and matched to a different browser on a later one — inventing
cross-request state on a deployment whose whole premise is that in-process state is fine *because*
there is one instance. The implicit flow needs no such state, and the token it exposes is exposed to
the browser either way.

### What this supersedes, and why

- **"Not yet done, on purpose: consuming the fragment token to sign the user in automatically after
  they confirm … or Supabase's PKCE flow with a server-side code exchange"** (`AuthCallbackResource`
  javadoc; ROADMAP open-backlog item 3) → **done, and the alternative closed.** *Why:* the deferral
  was about sequencing, not doubt; and the parenthesised PKCE option is now ruled out for the
  reason above, so that it is not reopened as an equivalent choice later.
- **"the user confirms via Supabase's email link (which lands on `/auth/callback` →
  `/?auth=email-confirmed`, so the login screen greets them), then logs in"** (ROADMAP, "Defects
  surfaced by the first real deployment") → **refined.** *Why:* the greeting is now the *fallback*
  for a landing with no usable token, not the normal path. The normal path renders the app already
  signed in and never shows the login screen at all.
- **Item 4, native deep-linking** (ROADMAP open backlog) → **narrowed, not resolved.** *Why:* the
  consumption half is platform-neutral — `ZenAuthLink.parse` takes a `Uri` — so what remains is
  per-platform link registration. Off the web `Uri.base` is a file path, the parser finds no link,
  and the flow degrades to today's "confirm in a browser, then sign in" rather than breaking.

### Consequence

- New contract: `SessionExchangeRequest` and `SetPasswordRequest` in `proto/zen/v1/identity.proto`,
  with their OpenAPI component schemas in the app's static `META-INF/openapi.yaml`. Generated Dart
  messages and the admin `schema.generated.ts` regenerated through `task sync:contracts`.
- New framework surface, inherited by every jZen app: `ZenAuthLink` + `authLinkProvider`,
  `passwordResetRequiredProvider`, and `SetPasswordScreen`. An app decides only *where* the gate
  sits in its routing — `zen_demo` puts it ahead of everything, which is the intended shape.
- A token that reaches jZen from a URL is never trusted locally. Signature-checking it here would
  accept one Supabase had already revoked, so the provider is asked. That is one outbound call on a
  rare path, and it is the reason `@PermitAll` on `/session` is safe.
- **Verified green:** `task test:apps:server` — 59 tests, including a valid exchange setting
  httpOnly cookies, a forged token refused with no cookie issued, a missing token, `setPassword`
  updating with the session's own bearer, and `setPassword` rejected without a session.
  `task test:client` passes every workspace member (new: 7 `ZenAuthLink` parser cases, and 3 store
  cases covering auto-login, a spent link falling back to the probe, and the recovery gate).
  `task test:admin` typechecks. `flutter analyze` clean in `zen_ui_identity` and `zen_demo_client`.

---

## ADR-017 — RBAC: the framework owns the mechanism, the application owns the policy

**Date:** 2026-07-25. **Status:** accepted. **Follows:** ADR-001, ADR-005, ADR-010.

### Decision

jZen provides role-based access control through the **platform's** authorization mechanism, not a
bespoke one, and draws the framework/application line the same way ADR-010 drew it for capabilities:
the framework ships the *enforcement mechanism*; each application defines its *policy* (which roles
exist beyond the base set, who has many, what fine-grained permissions or tenant scoping mean).

**What the framework provides today, and it is complete as a mechanism:**

- **A role model** — `UserRole` in `zen-identity` (`USER`, `ADMIN`, `REVIEWER`, `B2B_ADMIN`), with
  `UserRole.Names.*` string constants because `@RolesAllowed` needs a compile-time constant (the
  ADR-003 pattern).
- **Roles stored in the database, never in the JWT** — a single `users.role` column, defaulted to
  `USER` at registration. This is deliberate and load-bearing: a role change or revocation takes
  effect on the **next request**, with no token refresh, no re-login, and no token bloat. The JWT
  establishes *who*; the database establishes *what they may do*.
- **`RoleAugmentor`** (a `SecurityIdentityAugmentor`) loads the role from the `users` table per
  request and adds it to the Quarkus `SecurityIdentity`.
- **Enforcement via standard Jakarta annotations** — `@RolesAllowed(UserRole.Names.ADMIN)`,
  `@PermitAll`, and `@Authenticated`, enforced by Quarkus proactive auth. `AdminUserResource` is the
  reference; role assignment itself runs through it (`@RolesAllowed(ADMIN)`), so admins grant roles.

**Two rules this entry fixes in place, because they are latent traps:**

1. **"Any logged-in user" is `@Authenticated`, never `@RolesAllowed(Names.USER)`.** Roles are single
   and `@RolesAllowed` has no hierarchy, so an `ADMIN` is *not* also a `USER`. `@RolesAllowed(USER)`
   would therefore 403 an admin. Nothing requires `USER` today (public is `@PermitAll`), so it does
   not bite yet — this rule ensures it never starts to.
2. **Row-Level Security is not the application's authorization.** The `V2` owner policy
   (`id = auth.uid()`) is active only on Supabase and guards *direct Supabase-side* access; the
   Quarkus app connects through the pooler as `postgres`, which bypasses RLS. For jZen's backend,
   `@RolesAllowed` is the only authorization layer — do not assume RLS is a safety net beneath it.

**What is application policy, not framework** (per ADR-010's second-consumer bar): multiple roles
per user (the `users.role` single column and the augmentor's single `addRole` are the current
limit; multi-role needs a `user_roles` join table and an augmentor loop), fine-grained permissions
or attribute/ownership checks ("edit your *own* order"), and tenant scoping (`B2B_ADMIN` anticipates
multitenancy — "admin of *their* org" needs a `tenant_id` dimension and tenant-scoped queries).
None is built; each belongs to an application until a **second** one needs the same shape, then it
promotes to the framework.

**Two framework gaps are committed to the plan** (ROADMAP "RBAC"), because they are general, small,
and awkward to retrofit: documenting the `@Authenticated` convention (rule 1 above), and multi-role
support. Everything past those stays application-side under the ADR-010 bar.

### What this supersedes, and why

- **Nothing is reversed.** This entry *names and records* a mechanism that already exists
  (`UserRole`, `RoleAugmentor`, `@RolesAllowed`) but was never stated as jZen's RBAC position, and
  it draws the same framework/policy line ADR-010 established so future requests ("add permissions",
  "add tenancy") have a decided answer instead of an open one.
- **BLUEPRINT "Persistence"/auth** and **STANDARDS** are *extended* with the two rules above; no
  prior rule changes.

### Consequence

RBAC has a written position: the framework's mechanism is the platform's (Jakarta Security +
DB-sourced roles), and role/permission/tenancy *policy* is application-owned until a second consumer
promotes it. The `@Authenticated` rule and the RLS clarification are now explicit, so neither trap
is discovered in production. No behaviour changed; the diff is this entry plus the two doc rules and
the ROADMAP item. `verify:docs` green.

## ADR-016 — jZen delivers the web app as WebAssembly

**Date:** 2026-07-25. **Status:** accepted. **Follows:** ADR-015 / ROADMAP POC delivery order.

### Decision

The reference app's web target is compiled to **WebAssembly** and that is what jZen ships to the
browser: `flutter build web --wasm` (dart2wasm + the **skwasm** renderer), not the default
`dart2js` output. `task build:web` carries `--wasm`, and the web deploy is not considered done
until the served bundle is Wasm.

The moving parts, stated honestly rather than as a slogan:

- **Two axes, and this decision is about the app-code axis.** Flutter web has always shipped Wasm
  in the form of the CanvasKit/Skia renderer (~40 MB of the bundle); that was never the *app*. This
  decision is about how jZen's own Dart compiles: **dart2wasm → `main.dart.wasm`**, replacing
  **dart2js → `main.dart.js`** as the delivered form. The renderer follows suit — skwasm rather
  than the JS-driven CanvasKit path.
- **WasmGC is the floor.** dart2wasm requires the browser's WebAssembly Garbage Collection
  proposal: Chrome/Edge 119+, Firefox 120+, and **Safari 18.2+** (December 2024). Below that floor
  a browser cannot run the Wasm bundle.
- **The JS build remains, as Flutter's automatic fallback — not as a second jZen target.** A
  `--wasm` build emits *both* the Wasm bundle and a dart2js fallback, and `flutter_bootstrap.js`
  selects at load time by probing WasmGC support. So "jZen delivers Wasm" means Wasm-first with a
  transparent fallback that Flutter owns, not that the JS output is deleted. jZen does not maintain
  the fallback; it is a property of the build, and the day the WasmGC floor is universal it
  disappears on its own.

### What this supersedes, and why

- **"tree-shake native-only code … out of the JS/Wasm web bundle"** (STANDARDS "Client config is
  compile-time") → **refined.** *Why:* that wording treated JS and Wasm as interchangeable names
  for "the web bundle." They are not interchangeable outputs, and jZen now commits to one:
  `--wasm`. The compile-time-config rule is *reinforced*, not weakened — `--wasm` is one more
  build-time selector, exactly the kind the rule exists to enable, and runtime config would defeat
  it here as everywhere.
- **The default `flutter build web` (dart2js)** → **replaced by `--wasm` from the first web
  deploy, not deferred to a later step.** *Why:* an earlier draft of this entry proved the
  same-origin serving path with the dart2js default and made Wasm a separate final step. That
  repeats the exact error [ADR-013 / the native-JSON bug](#) taught: proving one artifact on the
  JVM and shipping another as a native image is how the reflection 500 reached production. Proving
  dart2js serving and then shipping dart2wasm is the same substitution. **Test the artifact you
  ship.** So `build:web` carries `--wasm` from the outset, and `test:native` — which already
  exercises the real native image — asserts the real Wasm bundle: `main.dart.wasm` served with
  `Content-Type: application/wasm`. `verify:endpoints` keys its web-shell assertion on
  `flutter_bootstrap.js` (both compilations emit it), not `main.dart.js` (the fallback, absent from
  the Wasm view).
- **BLUEPRINT "Deployment"** and **STANDARDS "Frontend split"**, which described the web target
  without naming its compiled form → **extended** to state it is Wasm.

### Consequence

The web app jZen serves is WebAssembly, and the architecture docs say so. Three things follow:

- **A browser floor is now part of the product's contract:** WasmGC-capable browsers
  (Safari ≥ 18.2). This is a deliberate trade for the runtime speed and smaller-JS payload of the
  Wasm compilation, and it is stated so it is a decision rather than a surprise.
- **The same-origin delivery is unchanged.** Wasm vs JS is the *compilation* of the app that the
  backend serves at `/`; it does not touch ADR-015's requirement that the bundle be served
  same-origin with the API so the session cookie flows. The Dockerfile bakes whichever bundle
  `build:web` staged.
- **The `.wasm` MIME type is now a checked concern.** A browser stream-compiles WebAssembly only
  when the server sends `Content-Type: application/wasm`; the wrong type is a Wasm-specific failure
  invisible to a dart2js build. `verify:endpoints` asserts it, in the local `test:native` smoke and
  against the deployed service, so it is caught the way the native-reflection bug should have been —
  before production, not in it.
- **skwasm needs no cross-origin isolation here.** Multi-threaded skwasm would want COOP/COEP
  headers (for `SharedArrayBuffer`), but Flutter degrades to single-threaded skwasm when the page is
  not cross-origin isolated, so the Wasm app runs without them. That is deliberate: COOP/COEP would
  fight the same-origin cookie setup ADR-015 depends on, so jZen accepts single-threaded skwasm
  rather than add isolation headers.
- **The Wasm delivery uncovered and fixed a framework bug — exactly what "test the artifact you
  ship" is for.** The compile-time platform selectors guarded their web branch on
  `if (dart.library.html)`, which dart2js defines and dart2wasm does not, so under Wasm all three
  (`zen_transport`'s codec selector and session client, `zen_ui_navigation`'s widget selector) fell
  through to their stub and threw `Unsupported operation: Platform not supported` at startup — a
  bundle that compiled, served, and passed every curl check, then rendered a blank page in the
  browser. Every guard now keys on `dart.library.js_interop` (STANDARDS "Client config is
  compile-time"). This is the same shape as the native-JSON bug: green on one artifact, broken on
  the one actually shipped, caught only by driving the real thing — here a browser, not curl.

## ADR-015 — The appendix gains a delivery order, because a goal was named: a deployed POC

**Date:** 2026-07-24. **Status:** accepted. **Follows:** ADR-013, ADR-014.

### Decision

ADR-013 recorded the remaining pre-production work as an unordered census, and argued against giving
it an order. That argument was correct **for a census**. It stops being sufficient once an objective
is named, and one now is: **get a demonstrable POC deployed** — a running stack a person can be shown,
rather than a framework that composes on a laptop.

**1. The order comes from the goal, not from the items.** This is the part worth preserving from
ADR-013: the appendix items genuinely have no intrinsic sequence, each being independently
triggered. What creates a sequence is an objective, because an objective makes some items
prerequisites and others irrelevant. The order below is therefore a property of *this* goal and is
expected to change when the goal does — which is why it lives in the appendix as a delivery plan and
does **not** become Steps 10-11-12.

**2. The order, with the dependency that forces most of it:**

| | Item | Why here |
|---|---|---|
| 1 | Fix `format:`'s `\|\| true` | A rule violation (STANDARDS "Orchestration") in the tasks CI will later automate. Fixing a swallow after wiring a pipeline around it means the pipeline inherits the blind spot. Minutes of work. |
| 2 | Pin the toolchain | Presence is checked, versions are not; no `.tool-versions` / `mise.toml` / devcontainer exists. Native-image builds are sensitive to JDK/GraalVM drift, so this directly de-risks the next item. |
| 3 | Deploy the backend to Cloud Run | The hard prerequisite: everything visible depends on a live API. Also the step that finally makes GDPR retention *run* — see point 5. |
| 4 | Deploy the Flutter web app, same-origin | The POC's user-facing surface. Blocked by 3. |
| 5 | Deploy the admin panel, same container | The POC's third language binding. See point 4. |
| 6 | CI | Sustains quality; it does not produce the first deploy. |
| 7 | Publish the packages | Serves *other developers adopting the framework* — a different audience from the one a POC is for, and not on its path. |

**3. Publishing drops below the POC, reversing the emphasis ADR-013 gave it.** ADR-013 called
publishing "the largest of these", and it remains the largest *gap*. It is not the most urgent
*task*, because size and urgency are different properties: publishing matters when someone else
builds on jZen, whereas a POC proves the thing runs at all. Publishing is additionally gated on CI —
shipping unverified versions to a registry is worse than shipping none, since a registry version is
not retractable the way a branch is.

**4. The admin panel is part of the POC, not an item after it.** Two reasons, the second decisive:

- It is **already architected same-origin**, and more so than the Flutter app. `vite.config.ts`
  proxies `/api` and `/openapi` to the backend under the comment *"Same-origin proxy so the httpOnly
  `zen_access_token` cookie flows without CORS juggling"*. Deploying it same-origin makes production
  match dev. The web app is the surface that does *not* match: the appendix records it running on
  its own origin behind CORS locally.
- It is **the only surface that exercises the third language binding.** The contract-first claim is
  proto → Java **and** Dart **and** TypeScript; the Flutter client demonstrates the first two, and
  only the panel drives `schema.generated.ts`, the `Content-Range` pagination convention, and the
  JSON transport mode against generated types. A POC without it demonstrates two thirds of the
  headline claim. MANIFESTO names react-admin as one of three stack pillars, STANDARDS "Frontend
  split" makes Product UI and Admin UI co-equal, and ADR-005 made `@jzen/admin-core` framework code
  — leaving it undeployed leaves framework code unexercised.

**5. One consequence of the ordering is a correctness claim, not a preference.** ROADMAP 7a states
"The GDPR obligation is now discharged in production." That is true of the code and false of the
world: retention fires only when a Cloud Scheduler entry calls `POST /api/v1/jobs/trigger`, and no
such entry exists because nothing has been deployed. The mechanism is proven (ADR-008; 10 framework
unit tests over a driven clock, 2 e2e cases); the trigger is simply not wired to anything real.
Item 3 above is what makes that sentence true.

**6. Two items are declarations rather than queued work**, recorded so they are not mistaken for
work left undone:

- **Native release pipelines are per-application.** Signing identities, store accounts, and
  notarization credentials belong to whoever ships a product, not to the libraries it is built on.
  Filed against an app when an app ships; blocks nothing.
- **`task`'s `sources:`/`generates:` fingerprinting is refused, not merely unused.** It would defeat
  `sync:contracts`. Promoted to a STANDARDS "Orchestration" rule rather than left as a backlog note,
  because the hazard is invisible from the feature's description — see "What this supersedes" below.

### What this supersedes, and why

- **"The remaining work is an appendix, not Steps 10-11-12 … numbering them would misrepresent both
  their history and their nature — a numbered step is a commitment with an order, whereas these are
  a boundary the project has not yet crossed, each independently triggered."** (ADR-013 pt.2) →
  **refined.** *Why:* the conclusion stands and the appendix stays an appendix — nothing becomes a
  numbered step, the nine-step sequence stays readable as history, and no item is reframed as
  planned work that slipped. What ADR-013 lacked was an objective; it was written as a census of a
  boundary, and a census legitimately has no order. Point 1 above states the distinction that
  reconciles the two: the items still have no *intrinsic* order, and the sequence is a property of
  the goal now in hand. If the goal changes, the sequence is rewritten and ADR-013's reasoning is
  untouched.
- **"Publishing is the largest of these"** (ROADMAP appendix, following the gap table) →
  **reframed, not contradicted.** *Why:* it is still the largest gap. Point 3 separates size from
  urgency and puts it last for this goal, on audience rather than on effort.
- **"A deploy task that puts the bundle on GCP — its own container on Cloud Run, or static hosting —
  and a documented origin/CORS story for it."** (ROADMAP appendix, web-app row; the admin row
  inherited it) → **corrected.** *Why:* it presented as an open choice something two existing
  constraints already close. An edge that proxies the API is forbidden by STANDARDS "Deployment
  model", and `deploy:cloudrun` rules out `firebase deploy` by name — Firebase Hosting forwards only
  `__session` and jZen sets three cookies. A separate origin that does *not* proxy the API escapes
  that rule and lands on the other: `SessionService` sets all three cookies `SameSite=LAX` and
  `run.app` is on the Public Suffix List, so two default Cloud Run URLs are cross-site and the
  cookie is never attached — login returns 200 and every later request arrives anonymous. Both roads
  end at same-origin. The ROADMAP rows and the note beneath them now say so.

### Consequence

The appendix is now a delivery plan for a stated goal while remaining a boundary census, and the two
readings are distinguished rather than conflated. Three things hold as a result:

- **The POC's completion criterion is explicit**: a deployed backend, a deployed web app, and a
  deployed admin panel, all same-origin — at which point all three language bindings of the
  contract-first claim are demonstrated on live infrastructure rather than in a test suite.
- **The ordering is falsifiable.** It derives from one goal and two repository facts (the cookie
  policy and the admin's existing dev topology), all cited above. A different goal produces a
  different order, and that is not drift.
- **The GDPR sentence in ROADMAP 7a is on notice.** It is currently ahead of reality and becomes
  true at item 3; until then it should be read as describing the mechanism, not the deployment.

**No behaviour changed.** The diff is the ROADMAP appendix, this entry, and one STANDARDS
"Orchestration" rule; `verify:docs` is green and no task, module, or generated artifact is touched.

## ADR-014 — The orchestrator is a task runner by design: `task`, and not make, Bazel, Nx, or Melos

**Date:** 2026-07-24. **Status:** accepted. **Follows:** ADR-013.

### Decision

STANDARDS "Orchestration" has always *stated* the orchestrator rule — `Taskfile.yml` is the only
one, it triggers native tools rather than replacing them, and no second build driver joins it — but
it never **argued** it. A rule without its reasoning is indistinguishable from an arbitrary one, and
it invites the same question from every new reader: *why not `make`, which is everywhere and which
nobody has to learn?* That question was asked, answered in conversation, and lost. This entry is the
answer, recorded once.

**1. The category is the decision.** `task` is a **task runner**; `make`, Bazel, Pants, and Buck2
are **build systems**. jZen picks the runner category on purpose, and the reason is already written
down one line above the rule it explains: *"A task that reimplements what a package manager already
does is a bug."* Incrementality in this repository belongs to `mvnw`, `dart pub`, and `pnpm` — each
of which does it better for its own language than any orchestrator could. An orchestrator carrying
its own dependency graph is one that is *tempted* to duplicate them. **The orchestrator is chosen to
be too weak to become a build system.** That is a feature, and it is the same instinct that keeps
`zen_core` dependency-free and that answered "no" six times in ADR-010.

**2. Not `make`.** The strongest objection — universal availability, universal familiarity, no new
dependency — is real, and for a C, Go, or Rust project it would win. It loses here on four specific
counts, all measured against this repository rather than asserted:

- **The multi-line problem, which macOS makes fatal.** In `make`, every recipe line is its own
  subshell: variables and `cd` do not survive between lines. The remedy is `.ONESHELL:`, introduced
  in **GNU Make 3.82**. macOS ships **GNU Make 3.81 (2006)**, frozen at the GPLv3 licence change and
  never advanced — confirmed on the delivery machine. The Taskfile currently has **12 multi-line
  shell blocks** and **19 tasks using `dir:`** across 40 tasks. `deploy:cloudrun` alone assigns
  `IMAGE` and then uses it on three subsequent lines; under 3.81 that variable is gone by line two.
- **The escaping problem.** `make` claims `$`, so every shell variable doubles. `doctor` defines a
  shell function taking `$1 $2 $3` and reads `$HOME` and `$missing`; as a Makefile recipe those all
  become `$$1`, `$$HOME`, `$$missing`. That task is currently readable, and it would stop being so —
  which lands squarely on MANIFESTO's own bar.
- **The discovery problem, which is load-bearing here.** `task --list` emits every task with its
  `desc:`, and `verify:docs` (ADR-012) **mechanically asserts that every `task <name>` named in a
  README resolves in that list**. `make` has no equivalent; the conventional substitute is a
  hand-rolled `##`-comment convention plus an `awk` parser. Replacing a builtin with a bespoke
  comment DSL, in a project whose headline rule is "no custom magic", is the objection this entry
  finds hardest to answer.
- **The phony tax.** All 40 targets would need `.PHONY`, forever, or break the day a directory
  shares a target's name.

  The escape — move all 12 blocks into `scripts/` and have `make` call them — works, but splits the
  logic across two locations and trades "learn six YAML keys" for "learn `make` *and* navigate a
  script directory". Note also what is actually being avoided: a Taskfile is YAML with about six
  keys (`desc`, `cmds`, `deps`, `dir`, `silent`, `sources`/`generates`) wrapping plain bash, whereas
  `make` is a genuine macro language with automatic variables, pattern rules, text functions, and
  two assignment semantics. **`make` is the larger DSL.** It feels smaller only because it is
  familiar.

**3. Not Bazel, Pants, or Buck2.** These are the real industrial answer for polyglot monorepos at
scale, and they are wrong here for a structural reason, not a scale one: their model *is* replacing
native tool resolution with a hermetic graph, which contradicts the rule in point 1 directly. And
decisively — **Flutter has no viable Bazel story.** Dart's Bazel rules are effectively unmaintained
and Flutter insists on owning its own build and tree-shaking, which ADR-009 proved is load-bearing
for jZen (the web bundle's tree-shaking is *why* client config is compile-time). Adopting Bazel
would mean fighting the toolchain the architecture is built on.

**4. Not Nx or Turborepo.** JS-first. Both require `node_modules` and a JS toolchain at the
repository root, breaking the language-neutral root that BLUEPRINT and `CLAUDE.md` both state (no
root `pom.xml`, no root `pubspec.yaml` — and by the same logic, no root `package.json`). They would
still shell out to Java and Dart as opaque commands, exactly as the Taskfile does, while adding a
plugin system, a generator system, and a daemon. That is more magic, not less. **Moon** is the most
credibly polyglot of this family and remains the one to re-examine first if point 7 ever fires, but
Dart/Flutter is not first-class there either.

**5. Not Melos.** Already excluded by name in STANDARDS, and worth stating why the exclusion is
structural rather than a preference: Melos is Dart-only, so it could never be *the* orchestrator of
a repository that also builds Java and TypeScript. It could only ever be a *second* driver, which is
the thing the "one orchestrator, and only one" rule forbids.

**6. The MANIFESTO scope question, answered.** "No *custom* magic" is written about **code
generation** — it reads "jZen adopts industry-standard, inspectable **generators** only" and lists
generators. The orchestrator was never inside that clause, so `task` was never in violation of its
letter. This entry nonetheless holds the orchestrator to the clause's *spirit* — inspectable, no
bespoke DSL, nothing a reader must learn from scratch — because that is the bar a reader will apply
whether or not the sentence names it, and because points 2–5 are decided on exactly those grounds.

**7. The reversal trigger, stated as a testable condition** (the ADR-010 pattern: a trigger, not a
deferral). Two, and neither is met today:

- **If the Taskfile's recipe bodies collapse to one-line wrappers with the real logic living in
  `scripts/`**, then `task` is adding nothing that `make` does not, the four objections in point 2
  evaporate along with the multi-line blocks that cause them, and `make`'s ubiquity wins. Revisit
  then.
- **If a second application under `apps/` makes full-fanout CI wall-time unacceptable**, the answer
  is, in order: `sources:`/`generates:` fingerprinting (native to `task`, currently unused across all
  40 tasks), then affected-detection scripting, then Moon. **Bazel does not become correct at that
  point** — the Flutter constraint in point 3 is structural and does not soften with scale.

### What this supersedes, and why

- **"`Taskfile.yml` is the only orchestrator. It triggers native tools; it never replaces them."**
  (STANDARDS "Orchestration") → **refined, not reversed.** *Why:* the rule stands exactly as
  written; what it lacked was the reasoning that makes it defensible to someone encountering it
  cold. The sentence "a task that reimplements what a package manager already does is a bug" turns
  out to be the whole argument compressed to one line, and this entry unpacks it. STANDARDS gains a
  pointer here; its wording is otherwise untouched.
- **"Do not introduce Melos, Gradle-as-orchestrator, or any second build driver beside the
  Taskfile."** (STANDARDS "Orchestration") → **refined.** *Why:* that list reads as three specific
  prohibitions, so a reader may reasonably ask whether a tool not on it (Nx, Bazel, Moon, `just`) is
  therefore permitted. Points 2–5 supply the general test the list was standing in for: a candidate
  must not replace native tool resolution, must not require a language-specific toolchain at the
  repository root, and must not require jZen to hand-roll what `task` provides as a builtin.
- **"jZen adopts industry-standard, inspectable generators only"** (MANIFESTO "No *custom* magic") →
  **scope clarified.** *Why:* the clause is about code generation and does not reach the
  orchestrator, but it is routinely read as a whole-repository claim — which is what prompted this
  entry. Point 6 states the boundary and then voluntarily accepts the stricter reading.

### Consequence

The orchestrator choice now has a written argument, and the recurring question has a citable answer
instead of a rule that must be taken on faith. Three invariants follow:

- **The runner/build-system boundary is explicit.** Any future proposal to give the orchestrator its
  own dependency graph, cache, or resolution logic is now arguing against a recorded decision rather
  than filling a silence.
- **The trigger in point 7 is the only route to reopening this**, on the ADR-010 bar: a measured
  condition, not a preference. Both conditions are false as of this entry.
- **`task` itself remains an unpinned, unchecked dependency.** `doctor` cannot check it — `task` is
  what runs `doctor` — and no version is pinned for it or for any other tool: presence is checked,
  versions are not, and no `.tool-versions` / `mise.toml` / devcontainer exists. That is a real gap,
  it is tracked with the production backlog rather than here, and it should be closed alongside CI,
  where an unpinned toolchain stops being a local inconvenience and becomes a source of silent
  divergence between CI and a contributor's machine.

**No behaviour changed.** The diff is this entry plus a cross-reference in STANDARDS "Orchestration";
no task, module, or generated artifact is touched, so `build`, `test`, and `sync:contracts` are
unaffected by construction. What *was* measured, on the delivery machine, is the evidence in point 2:
`make --version` reports GNU Make 3.81 (2006), and the Taskfile contains 12 multi-line shell blocks
and 19 `dir:` declarations across 40 tasks.

## ADR-013 — Completing the roadmap is not being production-ready: the remaining work is named, not implied

**Date:** 2026-07-23. **Status:** accepted. **Follows:** ADR-012 / ROADMAP Step 9.

### Decision

Step 9 finished the last numbered step, and the documents it produced read as though the project
were finished. Reviewing them showed it is not, and that the gap had never been written down
anywhere. This entry records the gap and where it is tracked.

**1. The distinction is stated explicitly, in three places.** "The roadmap's planned steps are
complete" and "a product can ship on this" are different claims, and only the first is true. The
ROADMAP now says so where it closes, the root README carries a **Status** section a newcomer meets
before anything else, and ADR-012's consequence stops short of claiming production-readiness.
Documents that read as finished when the work is not are a defect of the same kind as a silent
failure: they remove the signal that something still needs doing.

**2. The remaining work is an appendix, not Steps 10-11-12.** It is recorded in ROADMAP's
"Beyond the roadmap" appendix. *Why an appendix:* these items were never planned work that
slipped, and numbering them would misrepresent both their history and their nature — a numbered
step is a commitment with an order, whereas these are a boundary the project has not yet crossed,
each independently triggered. It also keeps the nine-step sequence readable as the historical
record it is. The appendix states, for each gap, where it stands today and what "done" means.

**3. The gaps, as measured.**

- **The packages are unpublished** — everything `0.1.0`, Dart `publish_to: none`, npm `private`,
  Java installed to a local repository; consumption is by local path only. **This is the largest
  gap**, because it is the framework's whole distribution claim: until the packages are in
  registries, "build your app on jZen" means "check out this repository", and the lockstep-version
  contract has nothing to bite on. STANDARDS "Code generation" already names publishing as the
  exit condition for tracking generated code, so it is a promise the documents made and the
  project has not kept.
- **The web app and the admin panel have no deploy path** — both build to a bundle nothing ships;
  the backend container serves the API only. Not an exclusion by design, which is what the first
  draft of the README wrongly said; simply unbuilt.
- **Native app pipelines do not exist** — the one item genuinely left to each application.
- **The backend deploy path is unproven** — `deploy:cloudrun` has never run end to end.

**4. One latent defect was found by writing the documentation, and it is the argument for this
entry.** `Dockerfile.native-micro` still copied `zen-app/target/*-runner`, a path left behind when
ADR-001 relocated that module. Relative to the build context the deploy task actually uses, the
directory does not exist, so `task deploy:cloudrun` **failed at the `COPY`** — proven by building
the old and new Dockerfiles against a stub runner (`lstat /zen-app/target: no such file or
directory` versus a clean build). It survived because **nothing exercises it**: no test, no gate,
and no deployment has ever run. A stale rename inside an unexercised path is exactly what an
honest backlog is for, and the sweep that found it also cleared the same rot from five source
comments, a versioning example in STANDARDS, and the Cloud Run `SERVICE_NAME` default.

### What this supersedes, and why

- **ROADMAP Step 9's "This closes the ROADMAP … there is no Step 10", and ADR-012's consequence
  as first written** → **narrowed to the *planned steps*.** *Why:* the sequence really is
  finished, but the sentence was read — including by its author — as "nothing remains", which is
  false. The claim now names what it covers.
- **The root `README.md`'s deploy section, "the Flutter client and the admin panel have no jZen
  deploy task, **by design**"** → **corrected to "not yet built".** *Why:* it was not a decision,
  it was undone work, and describing an omission as a design choice is how a gap becomes
  permanent.

### Consequence

The roadmap is closed and the backlog is open, and no document now implies otherwise. **No
behaviour changed by this entry**; the one functional change in its scope is the `Dockerfile`
`COPY` fix, which repairs a path that could not have worked. Lockstep versioning is unchanged at
`0.1.0`, no Flyway band is claimed (200-299 remains free), and no dependency was added.

The next thing jZen does is not a roadmap step. It is either **publishing the packages** — which
converts the framework claim from an arrangement of folders into something an outside application
can depend on — or **a second application**, which is what ADR-001 says actually tests the claim.
Both are now written down as choices rather than assumed to be already handled.

---

## ADR-012 — READMEs are the front door; a documentation drift gate, and the licence propagated to every module

**Date:** 2026-07-23. **Status:** accepted. **Discharges:** ROADMAP Step 9, and closes the ROADMAP.

### Decision

Step 9 writes the READMEs — the front door to a codebase whose deep reference is
`docs/architecture/`. Five coupled choices, plus one correction forced by a required deliverable.

**1. Step 9's own specification was stale, and is corrected as part of discharging it.** It was
written at Step 0, and three later ADRs moved things underneath it. Each was verified against the
built tree and fixed in place (the same class of problem, and the same resolution, as Step 8's
verification line):

- It asked for **`client/zen_demo/README.md`**. There is no `client/zen_demo` — ADR-001 relocated
  the reference app to `apps/zen_demo/zen_demo_client/`. The reference-app README lives there, plus
  an app-level `apps/zen_demo/README.md` for the assembly as a whole.
- Its `server/README.md` brief listed the modules as **"zen-proto/core/transport/identity/email/app"**.
  `zen-app` no longer exists (ADR-001 relocated it to `apps/zen_demo/zen_demo_server`) and `zen-jobs`
  was missing (it did not exist until ADR-008). The built module map is
  `zen-proto/core/transport/identity/email/jobs`.
- Its *Repository map* bullet listed `server/ client/ admin/ proto/ supabase/` and **omitted
  `apps/`** — the framework-versus-applications split, the single most important structural fact
  about the repository (ADR-001) — as well as `scripts/` and `docs/`. The root README's map names all
  eight top-level directories.

**2. The rule for where a README goes is stated, so the answer for the next package is derivable.**
A directory gets its own README when it is a **front door** — a place a reader arrives at
independently and needs oriented from: the repo root; each top-level surface a contributor treats as
a unit (`server/`, `client/`, `admin/`, `proto/`, `supabase/`, `scripts/`); the reference app as a
unit (`apps/zen_demo/`) and its client (`zen_demo_client`, the surface `run:demo`/`test:e2e` drive);
and a **publication-shaped** package, whose pub.dev audience the monorepo view does not serve. A
directory reached only *through* a front door, whose story is fully told there, gets none — that is
where the drift cost buys nothing. Under the rule: **`zen_demo_server` and `zen_demo_admin` do not
get their own READMEs** (their reusable story is in `server/` and `admin/`; their assembly story is
`apps/zen_demo/README.md`), and **`zen_core`/`zen_transport`/`zen_identity` do not** (documented
collectively in `client/README.md`; the trigger to add one is the same signal the two `zen_ui_*`
packages already carry — a `LICENSE` and shaping for publication).

**3. The five pre-existing READMEs are dispositioned individually, not uniformly.** They were not a
set: `apps/zen_demo/zen_demo_client/README.md` was the **stock Flutter template stub** ("A new
Flutter project"), which described a different project and was **rewritten wholesale**; the two
`zen_ui_*` READMEs and the navigation `example/` README were **already accurate and in jZen's voice**
and were **kept**, the two publication-shaped ones gaining only a one-line "part of the jZen
monorepo" provenance note for their pub.dev audience; `scripts/README.md` — which Step 9 never names
— was **kept**, because `scripts/` is a front door under the rule above.

**4. A documentation drift gate ships: `task verify:docs`.** Prose has no compiler and no
`sync:contracts`, so a README that names a task or a test count rots silently — the exact failure
mode STANDARDS spends its length preventing everywhere else. The two mechanically-checkable things
are gated: (a) every `task <name>` a README mentions must exist in `task --list` (which would have
caught a README over-promising what `task run:all` does), and (b) every module `LICENSE` must be
byte-identical to the root (a diff, over sixteen copies of a 190-line file). The READMEs themselves
are written to **prefer prose that cannot go stale** — pointing at `task --list` and
`docs/architecture/` rather than transcribing 41 task descriptions or restating a rule that will
diverge from its source.

**5. The licence is Apache-2.0 and is propagated to every module.** The root `LICENSE` is
authoritative and was **copied byte-identically** (proven by `diff`) into every directory that roots
a build unit — every Dart package and every Java module, including the two `example/` apps,
`zen_demo_client`, and the `server/` parent aggregator: sixteen copies in all (two already existed).
Because **Maven and npm read metadata, not the file**, the file alone declares the licence to no
automatic reader on those tiers, so the same gap the file closes for Dart (pub.dev reads the file) is
closed for them in metadata: a `<licenses>` block in `server/pom.xml` (inherited by every module,
libraries and app servers alike) and a `"license": "Apache-2.0"` field in both `package.json` files.

**6. The contract-drift gate's proto watch is narrowed, because a required deliverable exposed it as
too broad.** `sync:verify` watched `proto/**` for drift; adding the required `proto/README.md` — a
documentation file, not a contract — turned `sync:contracts` red. The glob is scoped to the contract
sources it was always meant to watch, `proto/**/*.proto`. Verified: it still flags a real `.proto`
edit and no longer misreads a doc beside the contract as drift.

**7. Review corrections, made before this step was committed.** A read-through of the delivered
READMEs found five things wrong or missing, and they are part of this decision rather than a
follow-up, because each changes what the step claims:

- **Every publishable library gets its own README, not only the "publication-shaped" ones.** Point 2
  restricted per-package READMEs to packages already shaped for pub.dev. That premise was wrong:
  **all** the framework packages are publication-bound (STANDARDS "Code generation" names publishing
  as the exit condition), so `zen_core`, `zen_transport`, and `zen_identity` gained their own
  READMEs. Each carries a **"part of the jZen monorepo"** provenance note, as do the two `zen_ui_*`
  packages and `@jzen/admin-core`; the Java tier carries the same statement as Maven metadata
  inherited from `zen-parent`, because Maven reads metadata, not READMEs. It rides in
  `<description>` rather than `<url>`: Maven appends each module's artifactId to an inherited
  `<url>`, so every module would have advertised a path that does not exist, and the documented
  `child.project.url.inherit.append.path="false"` opt-out did not suppress it (checked with
  `help:effective-pom`). A description inherits verbatim.
  Packages that are never published — the two `example/` apps, `zen_demo_client`, the app's private
  admin panel — carry no note.
- **The deploy section said web and admin were excluded "by design". They are not; they are not yet
  built.** The backend has a Cloud Run path; the Flutter web bundle and the admin bundle have no
  deploy task, the backend container serves the API only, and in dev they run on their own origins
  behind CORS. That is unfinished work, and the README now says so. Only native mobile/desktop
  pipelines are genuinely left to each application.
- **"You copy the shape" was the wrong description of building an app on jZen**, and would have
  taught the opposite of the architecture. An application **depends on the libraries as versioned
  packages** and upgrades by bumping a version; a copied framework cannot be upgraded at all. Path
  dependencies are the distribution mechanism *until* the packages are published, not a licence to
  vendor source.
- **The server tier is labelled "Java/Quarkus", not "Java".** Naming only the language invited the
  reading that the backend is framework-free or hand-rolled. The two leaf modules `zen-proto` and
  `zen-core` remain deliberately Quarkus-free, and the module table still says so.
- **The reference app tells a first-time user how to sign in, on screen.** Documentation alone was
  insufficient for something every user meets before reading anything: `zen_demo` has no seeded
  account, and the login page now says so. `LoginScreen` (in `zen_ui_identity`) gained an optional
  **`banner`** slot — a framework mechanism carrying no wording, null by default, so the default
  screen is unchanged — and `zen_demo_client`'s `AuthFlow` fills it with a localized
  `DemoLocalizations` string. The framework supplies the slot, the application supplies the words:
  the same split ADR-007 drew for email and ADR-008 for jobs.

### What this supersedes, and why

- **ROADMAP Step 9's "`client/zen_demo/README.md`", the module map
  "`zen-proto/core/transport/identity/email/app`", and the repository-map bullet that omits `apps/`**
  (ROADMAP Step 9) → **corrected in place.** *Why:* three later ADRs (001, 008) moved the tree
  underneath a spec written at Step 0; following it literally would have produced files at paths that
  do not exist and a module map naming a module that was deleted and omitting one that was added.
- **ROADMAP Step 9's verification, "a new contributor can go from clone to a running `task run:all`
  … every command shown actually runs"** → **restated in the terms actually enforced.** *Why:* the
  human clone-to-run claim is real and was exercised, but the standing, mechanical guarantee is
  `task verify:docs`; the ROADMAP now states what the gate checks rather than only what a one-time
  walkthrough proved.
- **`sync:verify`'s `proto/**` watch** (STANDARDS "Code generation" describes the gate;
  `Taskfile.yml` `sync:verify` implements it) → **narrowed to `proto/**/*.proto`.** *Why:* the gate
  detects contract drift, and a README beside the contract is not a contract; the narrower glob
  watches exactly the source files and nothing else.
- **This entry's own point 2, "a publication-shaped package gets a README"** → **widened to every
  publishable library** (point 7). *Why:* the distinction it drew does not exist — every framework
  package is destined for a registry, so the ones without a README were simply the ones nobody had
  written yet.
- **MANIFESTO "What jZen explicitly discards"** → **retitled "Boundaries — what jZen is not", and
  its prose restated.** *Why:* "discards", "there is no … anywhere", and "Qute survives solely as"
  describe the *removal* of things from somewhere else, which is a frame a standalone product cannot
  use (ADR-011). The choices are unchanged; they now read as boundaries jZen holds rather than as a
  diff against a predecessor. **Earlier entries in this log cite the old title** (ADR-010's census
  row for a document store, and ADR-009's prose); because this log is sealed, those citations stand
  and **resolve to the retitled section** — this line is the mapping, exactly as ADR-011's table is
  the mapping for `TA-N`.

### Consequence

Fifteen tracked READMEs, and the rule that fixes the sixteenth. The diff is prose, licence files,
pom/`package.json` metadata, and two Taskfile edits (a new `verify:docs`, a narrowed `sync:verify`
glob).

**One behaviour change, deliberately.** Step 9 was scoped to prose and licence files, and everything
above holds to that except point 7's last item: `LoginScreen` gained an optional `banner` slot and
`zen_demo`'s login page now renders a localized sign-in hint. It is called out rather than smuggled
in, because a step that claims to change no behaviour must not quietly change some. The slot defaults
to null, so every existing caller renders exactly as before, and **every test count is unchanged** —
backend **50**, `zen-jobs` framework **10**, `test:client` **262** (`zen_ui_identity` still 39),
`test:apps:client` **11** (`zen_demo_client` still 11), `test:e2e` **10/10**.

`task build` and `task test` stay green after the licence propagation: adding files to sixteen module
directories disturbed neither the Maven reactor nor the two pub workspaces. `task sync:contracts` is
green ("Contracts in sync.", "Generated localizations correctly untracked."), `task verify:docs` is
green (all task references resolve; all sixteen `LICENSE` copies byte-identical to root), and both
`verify:docs` arms were shown to fail on injected drift — the task-reference arm caught a phantom
`stop:demo` in this step's own prose. **No structural change beyond the two Taskfile targets above:**
no framework module, no Flyway band claimed (200-299 remains free), no new dependency. Lockstep
versioning is unchanged at `0.1.0`.

**The ROADMAP's planned steps are complete** — there is no Step 10. Its remaining horizon is the
trigger conditions already written down: the second application under `apps/` (which exercises the
framework claim ADR-001 makes), and the capability triggers ADR-010 records for the six deferred
concerns, none of whose conditions is met today.

**That is not the same as production-ready, and this entry deliberately stops short of claiming it.**
Writing the READMEs surfaced work that no roadmap step ever covered: the framework packages are
unpublished (all `0.1.0`, `publish_to: none`, consumed by path), the web and admin surfaces have no
deploy path, and the Cloud Run deploy has never been executed end to end. Those are tracked as open
work rather than folded into this step's completion claim.

---

## ADR-011 — jZen is standalone; the decision log is sealed rather than rewritten

**Date:** 2026-07-23. **Status:** accepted. **Discharges:** ROADMAP Step 8.

### Decision

Step 8 removes every trace of the systems jZen was built from, so that the codebase explains itself
on its own terms. Five coupled choices, one of which is a genuine conflict between two rules this
project holds:

**1. The strip covers everything a reader or a contributor sees.** Source comments, `pom.xml` and
`pubspec.yaml` prose, `application.properties`, `supabase/config.toml`, the `.proto` files,
`MANIFESTO` / `BLUEPRINT` / `ROADMAP` / `STANDARDS`, both `CHANGELOG.md` files, the agent-facing
`CLAUDE.md` and `.claude/skills/`, and one pair of `.arb` files whose text a *user* could read.

**2. `DECISIONS.md` is sealed, not rewritten — and this is the one real decision in the step.**
ROADMAP Step 8 says to strip every reference, and its verification line says a grep must return
nothing. Applied literally to this log, that destroys the thing the log exists for. Its own charter
is "every drift from a prior decision is recorded here with its justification so the reasoning is
never lost", and in several entries the justification *is* the evidence: ADR-010 is a census whose
subjects are package names, ADR-008 declines a specific job-type triad, ADR-009 retires a package
because the constraint that motivated it belonged to another system. Rewriting those leaves
justifications that no longer parse - "not ported", but what wasn't? - and deleting them reopens
decisions that were settled on evidence no longer in the tree.

Four things resolve it, and they all point the same way:

- **Step 8's own scope clause already excluded this file.** It names "source comments, `pom.xml` /
  `pubspec.yaml` prose, `application.properties` comments, and these **four** docs". There are five
  architecture documents; "the four architecture docs" has meant `MANIFESTO`, `BLUEPRINT`,
  `ROADMAP`, `STANDARDS` since ROADMAP Step 0, with `DECISIONS` always cited separately. The scope
  clause is precise and the verification line is loose, so the verification line is what gets fixed.
- **ADR-010 pt.10 already did the work this depends on.** It deliberately phrased every
  forward-looking trigger in jZen's own terms "so Step 8 can strip citations without re-opening any
  of these decisions." The *live* content of this log is therefore already standalone; what remains
  is retrospect, which is the part an archive is for.
- **The log already has this norm.** ADR-009 kept ADR-004 "in this log unedited, as the record of a
  deferral that was honoured rather than forgotten."
- **A rewritten archive cannot be audited.** Once an accepted entry can be edited to match present
  circumstances, no entry can be trusted to say what was actually decided - and that failure is
  silent, which is the kind this project rejects everywhere else.

**3. The verification is a check that was run, not a standing gate.** It searches every **tracked**
file and excludes exactly one path, this log. Tracked rather than working-tree, so an untracked
local file cannot report a failure no clone would see.

Installing it as a permanent Taskfile target was tried and reverted. Step 8 is terminal: nothing in
the project produces these references any more, so the target would guard a failure mode that has
stopped occurring - and, holding the pattern it searches for, it would have had to exempt its own
definition, adding a second exemption that existed only because the first one did. The rule it
would enforce is better placed where a contributor meets it: STANDARDS, and `CLAUDE.md`'s
instruction to explain things on jZen's own terms. ROADMAP Step 8 states the search in words rather
than quoting a pattern that would match the document quoting it.

**4. The Technical Assessments section is deleted, and its rules are folded into STANDARDS.** TA-1
through TA-7 documented gaps between what jZen needed and what it started from, which is a category
that stops existing at this step. But three carried live rules `STANDARDS` did not yet state, and
deleting the section without folding them in would have lost a rule while deleting a citation:

| | Disposition |
|---|---|
| TA-1 | **Folded.** The `Response` + `@APIResponse(@Schema(ref=…))` + static `META-INF/openapi.yaml` merge is now STANDARDS "OpenAPI and the REST surface". Its other two findings (no server-side `quarkus-rest-jackson`; Jandex on every library module) were already carried. |
| TA-2 | **Folded.** "Every endpoint declares its own request and response messages; no generic payload type and no envelope" is now under STANDARDS "Source of truth". |
| TA-3 | **Deleted.** Closed by ADR-009; the package it described no longer exists and no rule survives it. |
| TA-4 | **Reworded in place.** STANDARDS "Deployment model" already carried the rule; it now states the constraint (nothing may sit between the client and Cloud Run that strips or renames cookies, and what it would cost to introduce one) instead of the history. |
| TA-5 | **Deleted.** A gap resolved in code at step 3; no rule survives it. |
| TA-6 | **Folded.** The client's two invariants - default format from `selectDefaultCodec()`, and a decode failure surfacing a `ZenError` rather than a null - are now STANDARDS "Failures surface; nothing is swallowed", together with the rule that no task swallows a failure. |
| TA-7 | **Deleted as a duplicate.** It was already restated verbatim as STANDARDS "Client config is compile-time (non-negotiable)". |

**The `TA-N` vocabulary had spread well beyond the section**: roughly 45 tracked files referenced an
assessment by number, including `.claude/skills/`, `Taskfile.yml`, `admin/`, Java sources, Dart
sources, tests, and YAML. None was caught by the reference grep, and every one would have become a
pointer into a section that no longer exists. All were repointed to the rule that now carries them.

**5. `CLAUDE.md` is in scope, though it is not one of the four docs.** It is the first file every
future contributor and agent reads, and it carried the "cite the source - for now" instruction. A
standalone product whose entry-point document tells the next contributor to cite sources that no
longer exist would undo this step at the first commit after it.

### What this supersedes, and why

- **STANDARDS "Fidelity to the source"** → **retired, which is what it was written to be.** It
  said so itself: "These citations are deliberate, removable scaffolding: ROADMAP step 8 strips
  every reference." Its read-only rule generalizes and survives as STANDARDS "Work happens inside
  this repository"; its do-not-carry-bugs-forward rule survives as the concrete invariants in
  "Failures surface; nothing is swallowed"; the citation rule is gone.
- **ROADMAP Step 8's verification, "`grep -ri …` (outside git history) returns nothing"** →
  **restated over tracked files, excluding this log.** *Why:* the original could not be satisfied as
  written without destroying this archive; and taken over the working tree rather than tracked
  files, it could be held red by a file no clone contains. It is also no longer quoted verbatim in
  the ROADMAP, because a document recording the removal of a pattern necessarily contains that
  pattern - the check is described in words instead.
- **MANIFESTO "Provenance, and its expiry"** → **deleted, having expired exactly as it predicted.**
  It promised that "the final roadmap step strips every reference and rewrites these documents to
  stand on their own; from that point jZen has only its own philosophy, its own history, and its own
  name." That point is now.
- **BLUEPRINT "Technical Assessments" (TA-1..TA-7)** → **deleted, with three rules folded into
  STANDARDS** per the table above. Earlier entries in this log refer to these by number; that table
  is where those references resolve from now on.
- **Both `CHANGELOG.md` files' `0.1.0` entries** → **rewritten** to describe what the release
  contains rather than what it was derived from. *Why:* a changelog ships inside the published
  package to consumers with no knowledge of this project's history, and `0.1.0` is unreleased, so
  no published record is being altered.
- **`client/pubspec.yaml`'s note recording `zen_localization`'s retirement** (ADR-009) →
  **deleted.** *Why:* a workspace list should describe the packages that exist. ADR-009 is the
  permanent record of the one that does not.

### Consequence

No tracked file outside this log names a system jZen was built from. The vocabulary is uniformly
jZen's, which is what makes **ROADMAP Step 9 (READMEs) writable** - there is now exactly one way to describe this codebase, so a README cannot
contradict the documents beneath it.

**No behaviour changed.** The diff is comments, prose, and regenerated generated-comments. The
seven references inside tracked `.pb.dart` files were cleared by fixing `common.proto`,
`demo.proto`, and `identity.proto` and running `task generate:proto` - never by editing generated
output, which STANDARDS forbids and `sync:contracts` is built to catch. **No structural change:**
no framework module, no Taskfile target, **no Flyway band claimed** (200-299 remains free), no new
dependency in any `pom.xml` or `pubspec.yaml`. Lockstep versioning is unchanged at `0.1.0`.

**One rule was earned the hard way and is now written down.** The three Flyway migrations carry
comment blocks, and editing them changed their checksums - Flyway hashes the whole file, comments
included - so every database that had already applied them refused to boot. It surfaced as a red
`test:e2e` against the local stack. Because jZen has never been deployed or published, no database
beyond a local one was affected and the clean comments were kept; a local reset was the entire cost.
This was the last moment that was true, and STANDARDS "Database migrations" now says so: **an
applied migration is immutable, including its comments.** Exempting `db/migration/*.sql` from the
verification was considered and rejected - the references there were pure provenance carrying no
reasoning, so removing them cost nothing, and a check that passes while the tree still names those
systems would be decoration. **This log is the only exclusion, and it is argued on archival grounds
rather than convenience.**

**One item is deliberately left alone.** `ZenTransportFormat.parseOrNull` accepts `"msgpack"` as an
alias for the binary format. No test asserts it and no jZen client sends it, but removing the branch
would change what an inbound `X-Zen-Transport: msgpack` resolves to (binary today, JSON after), and
this step changes no behaviour. Its comment no longer explains the value by naming where it came
from. Removing the alias is a small behavioural decision for a later step.

---

## ADR-010 — The deferred donor packages are settled: a complete census, six "never", and nothing ported

**Date:** 2026-07-23. **Status:** accepted. **Discharges:** ROADMAP Step 7, "Deferred package ports".

### Decision

Every package in the DartZen donor now has a disposition, and the open-ended "port only when a
consumer needs them" list is closed. **Nothing is ported by this step.** The verdict on all six
remaining packages is **never port the donor package**; where the underlying *capability* could
still be wanted, the trigger is written below in jZen's own terms, naming no donor path, so Step 8
is a mechanical strip rather than a second round of decisions.

**1. The census is complete, which the deferred list never was.** Sixteen packages, three verdicts:

| Donor package | LOC | Verdict | Where it stands |
|---|---|---|---|
| `dartzen_core` | 758 | **ported** | `zen_core` + `zen-core` (step 2) |
| `dartzen_transport` | 1579 | **ported** | `zen_transport` + `zen-transport` (steps 1-2) |
| `dartzen_identity` | 1005 | **ported** | `zen_identity` + `zen-identity` (step 3) |
| `dartzen_ui_navigation` | 693 | **ported** | `zen_ui_navigation` (step 3) |
| `dartzen_ui_identity` | 1274 | **ported** | `zen_ui_identity` (step 3) |
| `dartzen_jobs` | 1892 | **ported** | `zen-jobs` (step 7a, ADR-008) |
| `dartzen_localization` | 378 | **ported, then retired** | `zen_localization`, deleted at step 7b (ADR-009) |
| `dartzen_firestore` | 1150 | **never** | MANIFESTO "What jZen explicitly discards"; Supabase/Postgres |
| `dartzen_server` | 687 | **never** | MANIFESTO; the Quarkus backend is the server |
| `dartzen_ui_admin` | 1317 | **never** | MANIFESTO; react-admin per ADR-005, confirmed dropped at step 5 |
| `dartzen_telemetry` | 425 | **never** | pt.3 below |
| `dartzen_executor` | 1337 | **never** | pt.4 below |
| `dartzen_cache` | 750 | **never** | pt.5 below |
| `dartzen_storage` | 703 | **never** | pt.6 below |
| `dartzen_payments` | 1708 | **never** | pt.7 below |
| `dartzen_ai` | 2322 | **never** | pt.8 below |

The last three "never" rows in the upper block were already decided in the MANIFESTO and the
ROADMAP's "Explicitly out of scope", but **the deferred list never named them**, and an unnamed
package is exactly what makes Step 8's `grep` gate ambiguous. They are restated here so the census
is closed rather than merely believed to be.

**2. The six deferred packages are a closed dependency island, and its root has no consumers.**
This single measurement decides most of what follows. Counting every `pubspec.yaml` dependency and
every `package:` import across the whole donor, outside each package's own directory:

- `dartzen_ai` depends on cache, executor, telemetry, localization, transport, core. Its own
  consumers: **none**, in any package or app, including ZenDemo.
- `dartzen_executor` consumers: `dartzen_ai` only. `dartzen_cache` consumers: `dartzen_ai` only.
- `dartzen_payments` consumers: **none**.
- `dartzen_telemetry` consumers: `dartzen_ai`, `dartzen_payments`, `dartzen_jobs`.
- `dartzen_storage` consumers: `dartzen_server` and `dartzen_demo_server`, **both already deleted by
  decisions taken** (MANIFESTO; ROADMAP step 4).

So four of the six have no live consumer even in the donor; telemetry's only surviving consumer
path was `dartzen_jobs`, which jZen ported as `zen-jobs` **without** it (ADR-008), proving by
construction that it was not required; and storage's consumer count in jZen terms is zero by
construction. The island exists to serve a package nothing uses.

**3. `dartzen_telemetry` is not ported, and no `zen-telemetry` library is created.** ADR-008 already
removed its stated rationale. What remains does not survive its own evidence: `TelemetryStore` is
two methods, `TelemetryClient` is a four-method pass-through over it, and the only implementation is
`FirestoreTelemetryStore` - the package's `pubspec.yaml` declares a dependency on
`dartzen_firestore`. "The one clean store abstraction in DartZen" is an abstraction over the one
backend jZen discarded at MANIFESTO level.

Its semantic-event model (`auth.login.success` with user, session, and correlation ids) *is*
genuinely additive over what jZen has: `zen_jobs` rows are per-job operational state, Micrometer
counters are aggregates that cannot be queried per user, and structured logs are not queryable at
all. That is why this is a decision and not an oversight. It is nonetheless **not framework work**,
on ADR-001's axis: *which* events matter is product content, exactly as wording was for email
(ADR-007) and job identity was for scheduling (ADR-008). The mechanism a framework would own here is
Panache plus Flyway, which every jZen application already inherits. A `server/zen-telemetry` claiming
Flyway band 200-299 would ship a framework-owned table that **no framework code writes to**.

It also does not arrive free: per-user event rows land directly on `users.analytics_consent`, a GDPR
column the framework already carries, and would have to be anonymised by `UserRetentionService`
alongside the profile. Taking on a compliance obligation for a table with no consumer is the
opposite of what step 7a spent its effort discharging.

> **Trigger.** When a jZen application needs to answer a question about user behaviour over time
> that `zen_jobs` rows, Micrometer counters, and structured logs cannot answer, it defines its own
> event table in its own application migration band (1000+) and honours `users.analytics_consent`.
> It is promoted to `server/zen-telemetry` with a reserved band only when a **second** application
> needs the same table - the same evidence bar ADR-008 set for promoting `JobClock` into `zen-core`.

**4. `dartzen_executor` is not ported: it solves a constraint jZen does not have.** Its entire
`light` / `medium` / `heavy` taxonomy is a Dart event-loop concern. `light` runs inline, `medium`
runs in a `dart:isolate` with an enforced timeout, and `heavy` dispatches to `dartzen_jobs`. The
middle tier exists because a Dart server is single-threaded and CPU work blocks the event loop.
Quarkus has no such constraint: a JAX-RS resource already runs on a worker thread pool, and
`@Blocking` / `@NonBlocking` / `ManagedExecutor` are platform primitives. The `heavy` tier is
`zen-jobs`, already shipped - and ADR-008 already declined the donor's `endpoint` (Cloud Tasks) job
type that heavy dispatch targets, so the routing decision this package exists to make has no
remaining destinations.

It would also resurrect retired code: `ZenExecutor`'s constructor takes a `ZenLocalizationService`,
the mechanism ADR-009 deleted. **This is TA-3's shape exactly** - the technique was right for the
donor's runtime, the runtime is not jZen's, and the indirection goes with it. There is no trigger:
the capability is the JVM's.

**5. `dartzen_cache` is not ported.** Two implementations sit behind a four-method `CacheClient`
(`set`/`get`/`delete`/`clear`): an in-memory map, and `MemorystoreCache`, a **hand-written RESP
protocol client over a raw `dart:io` Socket** carrying `@visibleForTesting` socket-factory injection
hooks in the production file. STANDARDS "Deployment model" states that at `--max-instances=1`
in-process state is *valid by construction*, and that raising max-instances is the documented
trigger to externalize. So the Redis half solves the problem jZen deliberately does not have, and
the in-memory half is `quarkus-cache` - one annotation against 750 LOC.

**The Java precedent is zero, not substantial.** The BugEater files matching "cache" are
`Cache-Control` HTTP *response headers*, an unrelated concept; there is no `io.quarkus.cache`, no
`@CacheResult`, and no Redis anywhere in that codebase. The existing trigger in STANDARDS is
sufficient and needs no restatement: **raising `--max-instances` above 1 is the trigger to
externalize state**, and at that point the answer is the `quarkus-redis-client` extension, not a
hand-written RESP client.

**6. `dartzen_storage` is not ported, and `server/zen-storage` is not created now.** The package is
a read-only `ZenStorageReader.read(key)` over the GCS and Firebase SDKs, and its own barrel states
it is "explicitly GCS-focused" and "NOT a multi-cloud abstraction" - so it structurally cannot
front Supabase Storage, which is what jZen runs.

The Java evidence answers the "abstraction or passthrough?" question empirically, and answers it
against a library: BugEater's *entire* object-storage implementation is `SupabaseStorageClient`, a
**34-line `@RegisterRestClient` interface with two `GET` methods that differ only in `@Produces`**.
The ~60 remaining matches are call sites building public URL strings. A `zen-storage` library would
be that passthrough. MANIFESTO settles it directly: real dependencies are first-class and "not
smuggled behind a portability layer that no second implementation will ever justify."

> **Trigger.** An application that needs object storage declares its own `@RegisterRestClient`
> against Supabase Storage (or an S3 SDK, since the service is S3-compatible) in its own app server.
> Promote it to `server/zen-storage` only when a **second** application needs the same client.

**7. `dartzen_payments` is not ported, and payments is an application concern.** 1708 LOC across 25
files with **zero consumers anywhere in the donor**, wired to Adyen and Strapi, depending on
`dartzen_localization` (retired) and `dartzen_telemetry` (never ported), and shipping its
`TestExecutor` / `LocalExecutor` scaffolding inside the public API. The Java side has **no
implementation to harvest**: three incidental matches, none a payment flow.

Where there is no Java precedent, "port" is the wrong word - it would be greenfield Java design
merely *informed* by an unconsumed Dart package, a different order of cost and a different claim
about provenance. And on ADR-001's axis it is application work: a provider, its currencies, its tax
treatment, and its webhook contract are product policy. The framework share would be
`quarkus-rest-client` plus a table, which is not a mechanism worth a library until a second
application shares it.

> **Trigger.** When a jZen application sells something, it implements checkout in its own app server
> against its chosen provider's SDK, and writes its own migrations in the application band (1000+).
> `server/zen-payments` is created only when a **second** application needs the same integration.

**8. `dartzen_ai` is not ported.** 2322 LOC hard-wired to GCP Vertex AI and Gemini, with **zero
consumers** and **zero Java precedent**. It is the sole reason cache, executor, and telemetry exist
in the donor, so porting it means porting the whole island of pt.2. Its stated contract is that
"All AI operations MUST be executed via ZenExecutor" - a mandate that only makes sense under the
event-loop constraint pt.4 just retired. A provider-specific client written against one vendor's
2025 API is also the fastest-ageing code in the donor.

> **Trigger.** When a jZen application needs a model, it uses a maintained Quarkus extension in its
> own app server. jZen does not write its own vendor client.

**9. Micrometer stays in the application, not the framework.** `quarkus-micrometer-registry-prometheus`
is declared in `apps/zen_demo/zen_demo_server/pom.xml` and belongs there. A *registry* binding is a
deployment choice - which system scrapes you, on what protocol - and by ADR-001's axis that is
policy, not mechanism. Promoting it to a framework library would force every jZen application to
expose Prometheus metrics whether or not its host scrapes them. This is the same reasoning that
keeps mail wording (ADR-007) and job identity (ADR-008) application-side.

**10. Resolving this list before Step 8 is itself part of the decision.** Step 8 strips every donor
reference from the repository and rewrites these docs to stand alone, which makes the ordering
load-bearing rather than incidental:

- A package ported **after** Step 8 either reintroduces the citations Step 8 just removed, or is
  ported with no citation at all, violating STANDARDS "cite the source - for now."
- Leaving an open-ended "port when demanded" list **through** Step 8 is worse: as written it points
  at `../DartZen/packages/...` paths that Step 8 exists to erase, so **Step 8 could not honestly
  complete while the list stood**. A deferral that cites a path the next step deletes is not a
  deferral, it is a dangling reference.

That is why "never" had to be an available answer and why most of the list receives it. Every
trigger above is phrased in jZen's own terms - an application, a second application, a
`--max-instances` value - and none names a donor package or path, so Step 8 can strip citations
without re-opening any of these decisions.

### What this supersedes, and why

- **"Deferred package ports - port only when a consumer needs them"** and the five-package line
  **"`dartzen_executor`, `dartzen_payments`, `dartzen_ai`, `dartzen_cache`, `dartzen_storage`
  (→ Supabase Storage / S3) - no committed target until demanded"** (ROADMAP Step 7) → **closed and
  replaced by the table above.** *Why:* "deferred with no trigger" is indistinguishable from "not
  decided", and it was the last thing blocking Step 8 (pt.10). Each package now has a verdict, and
  each surviving capability has a testable trigger.
- **"`dartzen_telemetry` → a Panache-backed store (its `TelemetryStore` is the one clean store
  abstraction in DartZen). Pairs naturally with 7a, which needs somewhere to record job runs"**
  (ROADMAP Step 7) → **retired in both halves.** ADR-008 already answered the second clause ("Job
  runs are recorded in the `zen_jobs` row they belong to"); pt.3 answers the first: the abstraction
  is two methods over Firestore, the backend jZen discarded. *Why:* the sentence outlived both of
  its premises and would otherwise have been carried into a standalone document as a plan.
- **"A telemetry store remains deferred on its own merits, not as a prerequisite of this step"**
  (ADR-008, "What this supersedes") → **resolved.** Those merits were weighed here and did not
  carry; pt.3 records what a store would genuinely add and why it is still application work.
- **"These are defaulted/nullable now and their behavior is wired in later steps (email deletion
  warnings in step 6, payments in step 7)"** (BLUEPRINT "Persistence") and **"`is_premium` both
  exempts an account from that cycle and awaits payments in step 7"** (`User.java` javadoc) →
  **corrected.** Payments is not a step-7 deliverable and is not coming as framework work (pt.7).
  The **column stays and is already load-bearing**: `UserRetentionService` reads it for the premium
  exemption and `AdminUserResource` exposes it for administration. *Why:* a doc that promises a
  capability the next ADR declines would be carried verbatim into Step 8's standalone rewrite, which
  is precisely the drift this log exists to stop. Both wordings are updated to match.
- **`dartzen_firestore`, `dartzen_server`, and `dartzen_ui_admin` as decisions recorded only in
  prose** (MANIFESTO "What jZen explicitly discards"; ROADMAP "Explicitly out of scope"; ROADMAP
  step 5) → **unchanged in substance, entered into the census.** *Why:* the decisions were already
  correct; they were simply absent from the one list Step 8 will check against, and a package named
  nowhere cannot be verified as handled.

### Consequence

**Nothing is ported, and the port list is empty.** ROADMAP Step 7 is complete: 7a (`zen-jobs`), 7b
(typed client i18n), and 7c (this census) are all discharged, with no open sub-item. No framework
module is created, **no Flyway band is claimed** (200-299 remains free and the STANDARDS table is
unchanged), no Taskfile target is added, and no dependency enters any `pom.xml` or `pubspec.yaml`.
Lockstep versioning is unchanged at `0.1.0`.

The four surviving capabilities each have a trigger that is a testable condition rather than a
sentiment - a second application, an application that sells something, an application that needs a
model, a `--max-instances` above 1 - and none of them names a donor package, so they survive Step 8
verbatim.

**Step 8 is unblocked.** Its scope is now measured rather than assumed: 111 files carry a `dartzen`
or `bugeater` reference (excluding `.git`, `target`, `node_modules`, `.dart_tool`, and `build`), and
none of them is now a deferral pointing at a path Step 8 must delete.

Verified: no behaviour changed - the diff is three architecture documents plus one javadoc in
`User.java` - so the verification is that the baseline holds, measured before the edits and re-run
after rather than assumed. `task build` exits 0 and
`task test` exits 0 at their existing numbers: the backend suite is **50 tests, 0 failures**;
`task test:client` is **262** (`zen_core` 88, `zen_identity` 45, `zen_transport` 47,
`zen_ui_identity` 39, `zen_ui_navigation` 41, navigation example 2); `task test:apps:client` is
**11**; and `task test:e2e` is **10/10** against live Supabase + Quarkus. `task sync:contracts`
reports contracts in sync, including the ADR-009 check that generated localizations stay untracked.
Every figure matches what ADR-009 recorded, which is the point: no code changed.

---

## ADR-009 — Client i18n is typed and generated: `flutter gen-l10n` per package, and `zen_localization` is retired

**Date:** 2026-07-23. **Status:** accepted. **Discharges:** ADR-004.

### Decision

Six coupled choices for the Step-7b client-i18n capability, all following from one asymmetry
ADR-004 recorded and deliberately parked: the server went **typed and generated** for messages
(ADR-002, Qute `@MessageBundle`) while the client stayed **stringly-typed** - a hand-rolled
`ZenLocalizationService` looking string keys up at runtime in per-locale JSON. The two stacks now
make the same choice.

1. **The generator is Flutter's own: `intl` + ARB + `flutter gen-l10n`, not `slang`.** ADR-004
   named both as idiomatic; the tie-breaker is the reasoning ADR-002 already used. The server did
   not pick the best available i18n library, it picked **the platform's own typed mechanism**, so
   the client's answer is the one that ships inside the Flutter SDK. Three consequences follow and
   all of them matter here: no third-party dependency in a framework package; STANDARDS "only
   industry-standard, inspectable generators" is satisfied without argument; and the generated
   class plugs into `MaterialApp.locale` / `Localizations`, so **a runtime locale switch re-renders
   by the framework's own mechanism** rather than by a global mutable setting (`slang`'s
   `LocaleSettings`) that the widget tree has to be taught to observe.

2. **`zen_localization` is retired, not wrapped.** ADR-004 offered replace / wrap / retire. Every
   capability the package had is subsumed: the runtime JSON load, the string-key lookup, the
   dev-versus-prod merged-bundle split, `{param}` interpolation, the cache, and the
   conditional-import loader. A wrapper would have preserved the string-key API *this step exists to
   delete*, so it earns nothing. The package leaves `client/pubspec.yaml`'s workspace list and all
   four consuming pubspecs, and its **12 test files go with the mechanism they tested** - they
   asserted that a key reached a lookup table, and there is no lookup table now. What was worth
   keeping became typed tests instead (below).

   **This also makes TA-3 moot.** That assessment made `flutter` a dev-only dependency and kept the
   `loader_flutter` / `loader_io` / `loader_stub` conditional import so *Dart-only server packages*
   could consume localization. That constraint was the donor's: jZen has no Dart server, and every
   consumer of these strings - `zen_ui_identity`, `zen_ui_navigation`, both examples,
   `zen_demo_client` - is a Flutter package. The indirection was solving a problem jZen does not
   have, and it is gone with the package.

3. **Each package generates its own accessors; the application composes delegates.** `zen_ui_identity`
   owns `IdentityLocalizations`, `zen_ui_navigation` owns `NavigationLocalizations`, an app client
   owns its own (`DemoLocalizations`), each from its own `lib/src/l10n/*.arb` and its own `l10n.yaml`.
   An app registers the set it renders:

   ```dart
   localizationsDelegates: const [
     ...DemoLocalizations.localizationsDelegates,   // plus Flutter's Material/Cupertino/Widgets
     IdentityLocalizations.delegate,
     NavigationLocalizations.delegate,
   ],
   ```

   This is the gen-l10n norm and keeps a framework package able to render its own UI without an
   application supplying its wording - the same axis ADR-007 drew for email and ADR-008 for jobs.
   It also **fixes a live defect**: `zen_demo`'s merged `en.json`/`uk.json` hand-duplicated ~28
   identity and navigation keys, two copies of the same wording with nothing keeping them equal.
   Those keys are simply gone from the app.

4. **The generated output is BUILT, NOT TRACKED - the opposite of the `.pb.dart` rule, for the same
   reason.** STANDARDS "Code generation" tracks an artifact exactly when the toolchain that consumes
   it cannot produce it. `protoc` + `protoc-gen-dart` are a *system* install a Flutter developer
   would not otherwise have, so the Dart messages are committed; `flutter gen-l10n` is **part of the
   Flutter SDK that every consumer of these packages already runs**, so there is no boundary to
   carry the result across. `**/l10n/generated/` is gitignored, `task generate:l10n` produces it,
   and `build:client` / `build:apps:client` / `test:client` / `test:apps:client` run that task
   first so a clean checkout never analyzes a missing file.

   **It lives under `lib/src/`**, beside the ARB files and exactly where the retired JSON bundles
   sat - the same place `zen_transport` keeps its committed protobuf output. Generated code is
   implementation, so it belongs in `src/` like the rest of a package's implementation, reached
   publicly only through the barrel `export`. It also keeps every intra-package import one level
   deep (`../l10n/generated/…`, matching the sibling `../state/`, `../widgets/`, `../theme/`)
   rather than the `../../` a `lib/l10n/` output directory forces. Relative, not `package:`, is
   deliberate: Effective Dart prefers relative imports within a package's own `lib/`, and the
   enabled lints (`flutter_lints`) forbid only reaching *across* packages
   (`avoid_relative_lib_imports`, `implementation_imports`). The `zen_ui_navigation` example is the
   one exception, at `lib/l10n/`, because it has no `lib/src/` layer at all.

   **The gate is inverted to match.** `sync:contracts` asks of the proto/OpenAPI artifacts "did
   regeneration change a committed file?"; for the localizations it asks the mirror question, "is
   any of this output tracked?", and fails if so. That is the enforceable form of this decision: a
   generated file that is not in git cannot be hand-edited into the build. Drift between an ARB and
   its call sites needs no gate at all - it is a compile error, which is the entire point of going
   typed.

5. **`{en, uk}` parity is real, and there is one client-side declaration of it.** `zen_ui_identity`
   and `zen_ui_navigation` shipped **English only**; their Ukrainian wording already existed, copied
   into `zen_demo`'s merged `uk.json`, so the modules were half-localized while the app looked
   complete. Both now ship both locales, taken from those existing strings verbatim, and so does the
   navigation example (which gains a language toggle, since a locale nothing can select is not
   shipped). Alongside them, **`ZenLocales` in `zen_core`** mirrors the server's
   `zen.core.i18n.ZenLocales`: `supported = [en, uk]`, `fallback = en`, and `resolve(tag)` matching
   on the primary subtag. Each localized package has a test asserting its generated
   `supportedLocales` equals `ZenLocales.supported`, so a package whose ARB set drifts fails the
   suite instead of silently offering a language the server will not answer in.

6. **This reinforces TA-7; it is not an exception to it.** Typed generated strings are Dart
   constants compiled into the binary and tree-shaken per build, which is *more* compile-time than
   what they replace: the runtime JSON path is gone, `assets/l10n/` and the per-package l10n asset
   declarations are gone, and with them the app's localization boot phase (`zen_demo` no longer
   shows a spinner waiting for bundles - there is nothing to fetch before the first frame). Nothing
   in the l10n path is platform-conditional any more, so there is no web/native bundle split for
   locale data to leak across. `ZEN_ENV` / `ZEN_PLATFORM` are untouched: the locale is *app state*,
   not config, which is exactly why it stays runtime-selectable while config does not.

**The ambient locale (ADR-007) is preserved end to end, and is now one value doing both jobs.**
`languageProvider` (a `String`) becomes `localeProvider` (a `Locale`, typed over stringly-typed like
everything else here). It is `MaterialApp.locale`, so switching it re-renders every screen through
`Localizations`; and `main.dart` still hands `ZenClient` a *callback* over the same notifier -
`() => container.read(localeProvider).languageCode` - so a mid-session switch still reaches the next
request as `Accept-Language`, including `POST /auth/register`, where the server seeds
`users.language` and every later localized email follows from it. The language-code conversion
happens once, at that seam.

**Screens resolve their own wording.** `zen_ui_identity`'s screens no longer take a `messages:`
argument; each calls `IdentityLocalizations.of(context)`. That deletes the threading layer in
`app.dart`, `HomeShell`, `AuthFlow` and both examples, and it is what makes a locale change a single
rebuild rather than a re-plumbing. The one part of `IdentityMessages` that was never a message -
mapping a `ZenError` to *which* message it deserves - survives as `IdentityErrorText.errorText`, an
**extension on** the generated class: logic does not belong inside generated output, and an
extension keeps it typed without touching it.

### What this supersedes, and why

- **"Keep `zen_localization` for now ... evaluate migrating to `intl`/`gen-l10n` or `slang`"**
  (ADR-004, status *deferred*) → **discharged.** ADR-004 is now historical; the evaluation it asked
  for is pt.1 above and its three-way question is answered by pt.2. It stays in this log unedited,
  as the record of a deferral that was honoured rather than forgotten.
- **"Typed, generated client i18n ... deferred but committed to a plan"** (ROADMAP Step 7,
  "Framework improvements") → **delivered**, and marked done with the verification below.
- **TA-3's resolution, "keep its existing conditional-import pattern ... and move `flutter` to a
  dev-only dependency so `zen_localization` is Dart-pure"** (BLUEPRINT) → **obsolete, not reversed.**
  The technique was correct for the constraint; the constraint was the donor's and does not exist in
  jZen (pt.2). TA-3 is now annotated as closed by the retirement.
- **"`client/` ... `zen_core`, `zen_transport`, `zen_identity`, `zen_localization`, `zen_ui_*`"**
  (ADR-001; BLUEPRINT layout; CLAUDE.md) → **one package shorter.** The framework client libraries
  are `zen_core`, `zen_transport`, `zen_identity`, `zen_ui_*`.
- **The donor's `dartzen_localization`** (`../DartZen/packages/dartzen_localization`) → **superseded
  on the client.** Its port is deleted rather than evolved. *Why:* STANDARDS forbids carrying donor
  limitations forward, and stringly-typed lookup with a production mode that silently returns the
  key on a miss is precisely such a limitation - the missing string reached the user as
  `login.title`. Under generated accessors that failure cannot be written.
- **`zen_demo`'s merged bundles as the app's localization model** (`assets/l10n/{en,uk}.json`, the
  "production-mode localization: a single merged file per language" comment in `DemoMessages` and
  `providers.dart`) → **deleted.** *Why:* pt.3 - the merge existed only because packages could not
  own their strings, and it made every framework string an app's copy-paste responsibility.

### Consequence

Adding a locale to jZen is now symmetric on both stacks and needs no code edit on either: server -
a `@Localized` bundle variant plus its templates; client - one ARB file per localized package; then
the tag in `ZenLocales` on each side. Adding a *string* to a framework package no longer touches any
application. A new localized package declares an `l10n.yaml`, sets `flutter: generate: true`, and is
picked up by `task generate:l10n` automatically (it discovers by `l10n.yaml`, not by a list). Two new
dependencies appear in the localized packages, `flutter_localizations` (SDK) and `intl` pinned to the
`0.20.2` that `flutter_localizations` itself pins, so an app composing several jZen packages resolves
one `intl`. Lockstep versioning is unchanged at `0.1.0`.

Two latent defects surfaced when real wording replaced key strings and were fixed in passing: the
navigation example's home screen overflowed its viewport (it had only ever rendered bare keys,
because its bundles were never actually loaded) and is now scrollable; and
`AuthorityRolesScreen` had two hardcoded English literals (`"Not authenticated"`, `"No roles
assigned"`) inside a framework package, which are now ARB entries in both locales.

Verified: `task doctor` clean. `task build:client` and `task build:apps:client` analyze clean after
`generate:l10n`; `task build:apps:server` and `task test:apps:server` green (**50 tests, 0
failures**, unchanged - the server side of i18n was not touched). `task test:client` is **262 tests,
0 failures** (`zen_core` 88, `zen_identity` 45, `zen_transport` 47, `zen_ui_identity` 39,
`zen_ui_navigation` 41, navigation example 2), plus `task test:apps:client` **11**. The typed
behaviour is proven where the string-key tests used to be: `identity_localizations_test.dart` pumps
a real `LoginScreen`, asserts the English wording, pumps the same tree at `uk`, and asserts every
string re-rendered in Ukrainian and none of the English survived; `navigation_mobile_test.dart` does
the same for the overflow label the package owns; `demo_localizations_test.dart` proves one `Locale`
change re-renders **all three packages** at once *and* that the same provider read is what
`ZenClient` will send as `Accept-Language`. Three suites assert their generated `supportedLocales`
against `ZenLocales.supported`. `task sync:contracts` is green, including the new
tracked-localizations check, and rejects a generated l10n file that is added to the index.
`task test:e2e` is **10/10** against live Supabase + Quarkus, the "localized surface (en vs uk)"
case unchanged - the picked locale still reaches the server. `grep` for `ZenLocalizationService` over the tree returns nothing;
`zen_localization` survives only as prose recording its retirement (these docs, `CLAUDE.md`, and the
comment in `client/pubspec.yaml`'s workspace list).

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

---

## ADR-008 — Guaranteed scheduled work: an external trigger, due-ness from `last_run_at`, and no erasure without a delivered warning

**Date:** 2026-07-22. **Status:** accepted.

### Decision

Seven coupled choices for the Step-7a scheduling capability (`zen-jobs`), all following from one
fact already recorded in STANDARDS "Deployment model": under `--min-instances=0` the container
exists only while it is serving a request, so **in-process state is sound but in-process time is
not**.

1. **`zen-jobs` is a framework library; the application registers what to run.** The mechanism
   (`ZenJob`, `JobScheduler`, `JobState`, `JobTriggerResource`) lives in `server/zen-jobs`, and the
   trigger is a framework-owned JAX-RS resource served from the Jandex-indexed jar, exactly like
   `AuthResource` and `AdminUserResource` (ADR-001 pt.3). **`zen-identity` does not depend on
   `zen-jobs`**: it offers `UserRetentionJob.runCycle()` as a plain callable and knows nothing about
   scheduling, while `zen-jobs` knows how to run due work and nothing about users. The application
   joins them, in one 20-line class (`zen.demo.jobs.UserRetentionZenJob`). This is the same axis
   ADR-007 drew for email — the framework decides *that* something is due, the application decides
   *what* it is — and it keeps identity usable without the jobs table, the migration, and the
   trigger endpoint coming along.

2. **Due-ness is computed from `last_run_at`, never from "the timer fired."** `JobSchedule.isDue` is
   a pure function of the recorded last run, the interval, and an injected `now`. Nothing in the
   system observes ticks, so a tick missed while scaled to zero, mid-deploy, or during a scheduler
   outage costs nothing: the next tick sees a stale timestamp and the job is still due. This single
   property is what turns best-effort into a guarantee, and it is the reason a legal obligation can
   rest on it.

3. **Missed ticks coalesce: a due job runs once, not once per missed interval.** A job last run nine
   hours ago on an hourly interval runs exactly once, and `last_run_at` is stamped with that run's
   start rather than advanced interval by interval. jZen's jobs are reconciliations over current
   state ("anonymise every account whose final warning has expired"), not per-period batches, so
   replaying a backlog would repeat identical work. Stated once in `JobSchedule` as the framework
   contract for every job.

4. **The trigger authenticates with a shared secret header, not Google OIDC.** Cloud Scheduler sends
   `X-Zen-Job-Token`, compared in constant time against `zen.jobs.trigger.token`. Cloud Run serves
   jZen `--allow-unauthenticated` (Taskfile `deploy:cloudrun`), so this endpoint is internet
   reachable and platform IAM cannot guard it. Verifying Cloud Scheduler's OIDC token was rejected:
   `mp.jwt.token.header=Cookie` points SmallRye JWT at the Supabase session cookie, so a bearer
   token in `Authorization` is never parsed at all, and a second issuer would mean hand-wiring a
   second parser plus a live JWKS fetch that no hermetic test could satisfy. **The endpoint fails
   closed** — the framework declares no default token, so an unconfigured deployment rejects every
   call rather than accepting every call — and **a Supabase session is never sufficient**, admin
   included, which `JobTriggerResourceTest` asserts.

5. **One trigger endpoint with master-style batching**, ported from the donor's coordinator
   (`../DartZen/packages/dartzen_jobs/lib/src/master_job.dart`). N scheduler entries would mean N
   cold starts, fighting the single-instance cost model. Jobs run **sequentially**, each recording
   `last_run_at` / `last_status` / duration / error, and the tick returns a `JobTickResult` proto so
   a run is visible without reading the database. The **overlap guard is an in-process flag**, valid
   for the same reason in-process rate limiting is valid — at most one instance ever runs — and
   raising `--max-instances` above 1 is the documented trigger to move it to a Postgres advisory
   lock. `last_run_at` records that a job *ran*, not that it succeeded, so a failing job waits out
   its interval instead of retrying on every tick and hammering whatever broke it.

6. **No account is anonymised without a warning that was actually delivered**, and the modules stay
   decoupled. The retention cycle is inverted from *stamp, then fire asynchronously* to **find,
   notify, then stamp**: `UserRetentionService.findAccountsDue*Warning()` only reads,
   `UserRetentionJob` fires `AccountDeletionWarning` **synchronously**, and `stamp*Delivered()` is
   called only when the observer confirmed the event's `DeliveryReceipt`. `zen-identity` still names
   nothing in `zen-email`; it learns only that *something* confirmed delivery, so an application may
   warn users by any channel. The fire is synchronous because a retention cycle has no user waiting
   on it — the latency argument that made registration mail asynchronous does not apply — and only a
   synchronous fire can carry an answer back within the cycle that asked. **The failure mode is now
   safe by construction:** an undelivered warning leaves the timestamp null, so the account is found
   again next cycle instead of ageing toward erasure, and an application that observes nothing can
   never have its users erased.

7. **The clock is injectable, but scoped to `zen-jobs`.** `JobClock` produces a `Clock` (UTC) that
   `JobScheduler` injects, so due-ness, catch-up, and the recorded `last_run_at` are asserted at
   chosen instants rather than waited for. It was **not** promoted into `zen-core`: that module is
   deliberately zero-dependency pure Java ("Do not add framework deps here") and would have had to
   become a CDI bean archive to host a producer. `zen-jobs` is the only module that needs a
   controllable clock today — `UserRetentionService` keeps `OffsetDateTime.now()` because its tests
   are already deterministic by backdating rows — and a second consumer is the trigger to promote
   it, on evidence.

**Also settled, and written into STANDARDS:** each framework library owns a **reserved Flyway
version band** (`zen-identity` 1-99, `zen-jobs` 100-199, next library 200+, applications 1000+), so
two libraries can ship migrations to the same classpath `db/migration` without ever colliding on a
version. A location per module was rejected because it does not actually solve the problem: Flyway
versions must be unique across every location sharing one schema history, so it would need the band
convention anyway, plus per-application configuration.

### What this supersedes, and why

- **"`%prod` pins it off ... This leaves the GDPR obligation undischarged in production,
  deliberately and on the record"** (ADR-007 pt.4; ROADMAP Step 6; `application.properties`) →
  **discharged.** Retention now runs in production, driven from outside the container. The
  `zen.identity.retention.cron` property is **deleted** rather than re-pointed.
- **`UserRetentionJob`'s `@Scheduled` binding and `zen-identity`'s `quarkus-scheduler` dependency**
  (ROADMAP Step 6) → **removed.** *Why:* keeping a second, unsafe scheduling path beside the working
  one would invite an app to choose the path ADR-007 proved cannot fire, and two triggers on one
  data-destroying job is worse than none. Retention is now scheduled exactly one way. `runCycle()`
  stays a plain public method, which is what made this a configuration change rather than a rewrite.
- **"`AccountDeletionWarning` ... Applications observe them with `@ObservesAsync`"** and **"The stamp
  is committed before the event is fired"** (ADR-007 pt.2; the event's javadoc) → **reversed for this
  one event.** It is now observed synchronously and stamped afterwards, for the reason in pt.6 above.
  `UserRegistered` is unchanged and stays `@ObservesAsync`: registration is a user-facing request
  that must not wait for SMTP, and nothing depends on its outcome.
- **"a warning that failed to send still advances the clock toward anonymisation, and gating that
  needs the durable delivery state 7a introduces"** (ADR-007 pt.4) → **fixed, and more cheaply than
  predicted.** No durable per-warning delivery table was needed: the existing timestamp columns
  became the record, because writing them *after* confirmed delivery makes their presence mean
  "warned" rather than "attempted".
- **"`dartzen_telemetry` ... Pairs naturally with 7a, which needs somewhere to record job runs"**
  (ROADMAP Step 7, deferred packages) → **not needed.** Job runs are recorded in the `zen_jobs` row
  they belong to and returned in the tick's response. A telemetry store remains deferred on its own
  merits, not as a prerequisite of this step.
- **The donor's `JobType` triad and most of its `JobConfig`**
  (`../DartZen/packages/dartzen_jobs/lib/src/models/{job_type,job_config}.dart`) → **not ported.**
  jZen ships only the `periodic` shape. `endpoint` needs Cloud Tasks, which jZen does not use, and
  `scheduled` (per-job cron) is what the master tick exists to avoid. Likewise dropped:
  `dependencies`, `priority`, `skipDates`, `startAt`/`endAt`, and `maxRetries` — unused weight, and
  the donor's five `skipped*` statuses only describe those absent features. *Why:* STANDARDS forbids
  carrying donor limitations forward, and a status that can never be written is not a status.

### Consequence

`zen-jobs` carries a Jandex index (it contributes CDI beans, an `@Entity`, and a JAX-RS resource, so
without one the whole module would silently do nothing — the rule `zen-transport` established). The
`%dev` in-process cron survives and drives **the same** `JobScheduler.tick()` the external trigger
drives, so local work needs no GCP and dev and prod differ only in who pulls the trigger. Deployment
gains one secret (`ZEN_JOBS_TRIGGER_TOKEN`) and one Cloud Scheduler entry, both documented in
`deploy:cloudrun`. Surfacing job runs in the admin panel is **deferred**: the columns and the tick
response already make a run visible, and the panel is not needed to discharge the obligation.
Lockstep versioning is unchanged at `0.1.0`.

Verified: `task build:server`, `build:client`, `build:apps` green; the backend suite is **50 tests,
0 failures** (16 new), plus **10 new framework unit tests** in `zen-jobs` — the first tests
`task test:server` has ever had to run. `JobScheduleTest` and `JobSchedulerTest` drive an injected
clock to prove due-ness, that nine missed ticks are caught up by exactly one run, that a disabled
job never runs however overdue, that a failure is recorded without aborting the tick, and that an
overlapping tick is refused (proven by re-entering the scheduler from inside a job, so no threads
and no sleeps). `JobTriggerResourceTest` proves a valid secret runs retention end to end while an
absent one, a wrong one, and an authenticated **admin session** are each rejected with a `ZenError`.
`RetentionDeliveryGateTest` proves an account whose warning could not be sent is never stamped and
never anonymised however many cycles run, while one warned before the outage still is.
`UserRetentionTest` adds the idempotency the contract requires. No test touches GCP, SMTP, or a real
scheduler.

---

## ADR-007 — Email: the framework sends, the application speaks; identity publishes events

**Date:** 2026-07-21. **Status:** accepted.

### Decision

Four coupled choices for the Step-6 email capability, all following the framework/apps axis
(ADR-001):

1. **`zen-email` is a mechanism, not content.** `EmailService.send(LocalizedEmail)` owns locale
   resolution, per-locale template lookup, rendering, and sending; it owns no wording, no branding,
   and no template. The application supplies the subject (from its own typed Qute
   `@MessageBundle`) and the per-locale bodies under `templates/mail/`. This is the same split as
   TA-1's OpenAPI merge, where a framework resource declares a schema by `$ref` and the app's
   static `META-INF/openapi.yaml` supplies it. The alternative - shipping default templates inside
   the library jar for apps to override - was rejected: a jar-resident Qute template has no clean
   override mechanism, and generic framework branding in a product's mailbox is a defect, not a
   default.

2. **`zen-identity` publishes CDI events; it never sends mail.** `IdentityService.register(...)`
   fires `UserRegistered` and the retention cycle fires `AccountDeletionWarning`; applications
   observe them with `@ObservesAsync`. So `zen-identity` gains **no** dependency on `zen-email`.
   The framework knows *that* a user registered; only the application knows what to say. Both
   events are fired **after** the triggering transaction has committed and are observed
   asynchronously, so mail is never sent for a change that rolled back and registration neither
   waits for SMTP nor can be failed by it. `EmailService.send` compounds that by never throwing: a
   missing template, a render error, or an unreachable relay returns `false` and logs.

3. **`ZenLocales` (in `zen-core`) is the single declaration of the supported set.** `SUPPORTED =
   {en, uk}`, `FALLBACK = en`, with `resolve(tag)` for stored preferences (`users.language`, which
   email reads because it has no request) and `fromAcceptLanguage(header)` delegating to the pure
   `AcceptLanguage` parser. `Accept-Language` on `POST /auth/register` seeds `users.language`; it
   stays a header rather than a `RegisterRequest` field because the locale is a property of the
   request, not of the identity, which leaves the proto contract untouched.

   **On the client the locale is likewise ambient**, supplied once to `ZenClient` as a
   `String Function()?` and emitted on every request beside `X-Request-ID` and `X-Zen-Transport`,
   rather than added as an argument to `registerWithEmail`. A callback, not a value, because the
   locale is live app state and a mid-session language switch must reach the next request; a
   per-call `headers:` entry still overrides it, so `DemoRepository`'s explicit locale is
   unaffected. Making it a repository argument was rejected: it would have changed the
   `IdentityRepository` interface (TA-5 requires the implementation to match it exactly) and every
   fake in the `zen_ui_identity` suite, to express something that is request context rather than
   an endpoint parameter - and it would have fixed only the one endpoint that happens to need it
   today.

4. **Data retention ships now, opt-in, and is never scheduled in prod.** `UserRetentionService` +
   `UserRetentionJob` in `zen-identity` use the `users` GDPR columns the scaffold already carried:
   warn, warn finally, then anonymise. The cron defaults to `off` in the library's own
   `META-INF/microprofile-config.properties` - a framework must never start erasing user data
   because an app depends on it - and `zen_demo_server` enables it in dev only.

   **`%prod` pins it off**, because an in-process cron is incompatible with the deployment model:
   Cloud Run runs `--min-instances=0`, so at 03:00 there is normally no instance alive to fire the
   trigger, and a run that does happen is an accident of traffic rather than a schedule. This is
   the mirror image of the documented "one instance makes in-process state valid" invariant, and
   is now recorded beside it in STANDARDS "Deployment model": in-process *state* is sound under
   this model, in-process *time* is not. The hazard is not merely a missed run - because
   `EmailService` is deliberately non-fatal, an unconfigured SMTP relay would skip the warnings
   while the timestamps advanced, anonymising accounts whose owners were never warned. A product
   that needs retention on Cloud Run drives `runCycle()` from an external trigger (which also wakes
   the instance); that is its own scheduling design and not part of this step, which is why
   `runCycle()` is a plain public method and the cron binding is a thin wrapper over it.

   **This leaves the GDPR obligation undischarged in production, deliberately and on the record.**
   The trigger is specified as **ROADMAP step 7a** (`zen-jobs`), modelled on the donor's
   `../DartZen/packages/dartzen_jobs`: an external scheduler calling one endpoint, job state in
   Postgres, and due-ness computed from `last_run_at` rather than from a timer having fired, so a
   tick missed while scaled to zero is caught up instead of lost. Step 7a also owns the related
   hole this ADR knowingly accepts: because `EmailService` is non-fatal, a warning that failed to
   send still advances the clock toward anonymisation, and gating that needs the durable
   delivery state 7a introduces.

   Windows (330 / 23 / 7 days) are config, and the countdown quoted in a message is derived from
   them, so wording and schedule cannot drift apart.

### What this supersedes, and why

- **"These are defaulted/nullable now and wired in later steps (email deletion warnings in ROADMAP
  step 6 ...)"** (`User` javadoc; BLUEPRINT "Persistence") → **delivered.**
  `deletion_warning_sent_at` / `final_warning_sent_at` are now written by `UserRetentionService`.
  *Why:* the warning emails are the reason the columns exist, and a warning flow with no terminal
  action would promise a deletion that never happens - so the anonymisation step ships with them.
- **"`dartzen_jobs` → Quarkus `@Scheduled`" listed under "port only when a consumer needs them"**
  (ROADMAP Step 7, deferred packages) → **promoted and reframed.** A Quarkus `@Scheduled` bean is
  not a port of `dartzen_jobs` at all: the donor package exists precisely because in-process timers
  do not survive a serverless runtime, and its answer is an external trigger plus persisted job
  state. That work is now **step 7a, required before production rather than deferred**, since the
  GDPR cycle Step 6 delivered cannot legally rely on a timer that may never fire.
- **"`AppMessages` + `AppMessagesUk`"** (BLUEPRINT "Email", localized templates) → **renamed.** The
  reference app's mail subjects are `MailMessages` + `MailMessagesUk`, bundle name `mail`. *Why:* a
  Qute bundle name must be unique per application and `DemoMessages` already holds the default; the
  name now says what the bundle is for.
- **"the two Qute templates at `templates/mail/{warningEmail,finalWarningEmail}.html`" is "what is
  genuinely portable"** (`zen-email/pom.xml` header comment) → **not ported.** The donor templates
  are English-only hardcoded strings; jZen writes six templates instead
  (`{welcome,deletion_warning,final_warning}_{en,uk}.html`). *Why:* STANDARDS forbids carrying the
  donor's limitations forward, and localized-from-the-start is the whole point of the step.
- **The donor's fourth retention phase, deleting unconfirmed identities through the Supabase admin
  API** (`UserCleanupService.deleteUnconfirmedAccounts`) → **not ported.** *Why:* it needs a
  service-role key on the server and reaches into `auth.users`, which jZen deliberately does not
  own (BLUEPRINT "Persistence"). Anonymising the local profile is the part jZen's own schema models.
- **The donor's re-activation bug** (`UserCleanupService.java:143`: a user who signs back in keeps
  their warning stamps and is deleted anyway) → **fixed on port.** `UserStore.upsertOnLogin` clears
  both stamps on every sign-in. *Why:* STANDARDS "Do not carry over donor bugs".

### Consequence

`zen-email` now carries a Jandex index (it contributes a CDI bean, so without one `EmailService`
would be invisible from the jar - the rule that made `zen-transport` the reference).
`UserStore.upsertOnLogin` returns `Upsert(user, created)` so a welcome message is sent once per
profile, never again on a repeat signup. Adding a locale stays a three-file change with no code
edit: a `@Localized` bundle variant, the matching templates, and the tag in `ZenLocales.SUPPORTED`.
Lockstep versioning is unchanged at `0.1.0`.

Verified: `task build:server` and the app build green; the backend suite is **34 tests, 0 failures**
(11 new) - `WelcomeEmailTest` asserts a Ukrainian subject *and* Ukrainian body for
`Accept-Language: uk-UA` and English for none or an unsupported tag, that the header seeds
`users.language`, and that a repeat signup sends nothing; `UserRetentionTest` walks first warning →
final warning → anonymisation with localized subjects, proves premium accounts are exempt, and
proves `anonymous@example.com` is still warned (the `anon!_%` escape - an unescaped `_` is an HQL
wildcard); `EmailFailureTest` injects an unreachable mailer as a CDI alternative and shows
registration still returns 200. No test touches SMTP. Manually verified against live Supabase +
Quarkus dev: registering with `Accept-Language: uk-UA` produced `users.language = uk` and a mock
mailer capture of "Ласкаво просимо до jZen", `en-US` produced `en` and "Welcome to jZen".

---

## ADR-001 — jZen is a framework; libraries (`server/`, `client/`) vs applications (`apps/`)

**Date:** 2026-07-19. **Status:** accepted.

### Decision

jZen is a **framework/platform**, not a single product. The repository is organised on that axis:

- **`server/`** — the Java **framework libraries** (`zen-proto`, `zen-core`, `zen-transport`,
  `zen-identity`, `zen-email`): plain-jar modules under the `zen-parent` reactor.
- **`client/`** — the Dart/Flutter **framework libraries** (`zen_core`, `zen_transport`,
  `zen_identity`, `zen_localization`, `zen_ui_*`): a pub workspace.
- **`apps/`** — full-stack **application examples/products** that assemble the framework, each a
  folder holding its client and server: `apps/<app>/{<app>_client, <app>_server}`. Today
  `apps/zen_demo/{zen_demo_client, zen_demo_server}`; next `apps/workspaces/{client, server}`.
- The **repository root stays language-neutral** — only `Taskfile.yml` orchestrates. No root
  `pom.xml`, no root `pubspec.yaml`. There are two Maven build units (framework libs; app servers)
  and two pub workspaces (framework libs; app clients), wired by the Taskfile.

### What this supersedes, and why

1. **"No `apps/` wrapper; a package is a package whether a library or the demo app"**
   (BLUEPRINT "Repository layout"; memory `jzen-migration-project`) → **reversed.**
   *Why:* the client tier is a 1-lib-set : N-apps relationship — `zen_demo`, `workspaces`, … all
   sharing `zen_core`/`zen_transport`/… That is exactly where separating `apps/` from a shared-lib
   `client/` earns its keep (it does not exist on the single-deployable server side), and it makes
   the layout symmetric with the framework.

2. **"`server/` holds `zen-proto/core/transport/identity/email/app`; `zen-app` is the runnable app
   among the libs"** (BLUEPRINT "Backend: why multi-module"; memory) → **changed.**
   `server/` is framework libraries only; the runnable app moved to `apps/zen_demo/zen_demo_server`
   (artifactId `zen-demo-server`, package `zen.demo`). *Why:* the app is an *assembly* of the
   framework and belongs with the applications; this removes the app-among-libs asymmetry and
   mirrors `client`(libs) ↔ `apps`(apps).
   *Maven mechanics ("no root pom"):* `server/pom.xml` remains `zen-parent` (BOM, Java version,
   plugin/dependency management) **and** aggregates + `install`s the libraries. App server modules
   inherit `zen-parent` across directories via `<relativePath>../../../server/pom.xml</relativePath>`
   and resolve the libraries from the local repository. The shared Maven wrapper is invoked with
   `-f` (`server/mvnw -f apps/…/pom.xml`), so no wrapper is duplicated. Verified: framework
   `install` → app `package` produces the runnable jar and passes all tests.
   *Dart mechanics:* `apps/pubspec.yaml` is a second workspace; its members path-depend into
   `client/` libraries that declare `resolution: workspace`. Verified: pub resolves the
   cross-workspace path-dep and imports compile across the boundary.

3. **"`AuthResource` lives in `zen-app`, not `zen-identity`, because zen-app owns the REST surface"**
   (BLUEPRINT "Authentication"; ROADMAP Step 3; memory) → **reversed.**
   The auth REST surface (`AuthResource`, `AuthExceptionMapper`) moved into `zen-identity`, a
   Jandex-indexed framework library. *Why:* jZen is a framework for *all* new apps; auth must be
   reusable so a new product (`workspaces`) inherits login/register/logout rather than reinventing
   it. Quarkus discovers JAX-RS resources from a Jandex-indexed jar; the app module still runs
   SmallRye OpenAPI and supplies the referenced component schemas via its static `openapi.yaml`
   (paths come from the library resource, schemas from the app). Verified: the auth endpoints are
   served from the library and all auth tests pass.

4. **"`dartzen_demo_server` is deleted; the Quarkus backend (`server/`) is the server now"; "zen_demo
   is the Flutter reference app"** (ROADMAP Step 4; memory) → **reframed.**
   `zen-app` was always the reference backend (an assembly of framework libs); it is *relocated*,
   not deleted, to `apps/zen_demo/zen_demo_server`. `zen_demo` is now a folder holding
   `{zen_demo_client, zen_demo_server}`. *Why:* the reference app demonstrates building a full-stack
   app on jZen (client **and** server), and because both sides assemble the framework it is a
   genuine **framework** end-to-end gate.

5. **"A green `zen_demo` run is *the* product release gate"** (ROADMAP Step 4) → **refined.**
   `task test:e2e` proves the *framework* composes end-to-end via the reference app; each product
   app (`workspaces`) gets its own e2e. *Why:* the framework model.

### Consequence

The framework identity is reflected in MANIFESTO/BLUEPRINT wording, the layout sections, and the
Taskfile's `:apps` task group. Lockstep versioning is unchanged: the `apps/` members
(`zen_demo_client`, `zen-demo-server`, `apps/pubspec.yaml`) share the `0.1.0` product version.

---

## ADR-002 — Server i18n uses Qute `@MessageBundle`, not `.properties`

**Date:** 2026-07-19. **Status:** accepted.

**Decision.** Server-side localized messages are typed Qute `@MessageBundle` interfaces
(`DemoMessages` + a `@Localized("uk")` variant), selected per request. The reusable, framework-free
`Accept-Language` → locale resolution lives in `zen.core.i18n.AcceptLanguage` (a pure function,
reused by any module). Localized *documents* (the terms Markdown) stay as classpath `.md` files -
content, not messages.

**Supersedes** the interim Step-4 choice of a hand-rolled `.properties`-backed `DemoMessages` bean.
*Why:* `@MessageBundle` is the Quarkus-idiomatic, typed, generated mechanism and the direction
ROADMAP step 6 (localized email) already commits to; a third, hand-rolled l10n format was needless,
and locale resolution belongs in a shared framework utility, not a demo-local bean.

---

## ADR-003 — HTTP status codes: an extendable constant interface

**Date:** 2026-07-19. **Status:** accepted.

**Decision.** `@APIResponse(responseCode = …)` values reference `zen.core.http.ZenStatus`, an
**interface** of `public static final String` codes that jZen applications may `extends` to add
their own (e.g. `interface AppStatus extends ZenStatus { String PAYMENT_REQUIRED = "402"; }`).
*Reference or `extends` it; never `implements` it* (Effective Java Item 22, the constant-interface
antipattern).

**Supersedes** raw `"200"`/`"204"` literals in the resources. *Why:* centralization and
extensibility for jZen customers. A wrapper deriving the strings from Jakarta's `Response.Status`
is impossible for annotation use: an annotation value must be a *constant expression* (JLS 15.29),
and `String.valueOf(Status.OK.getStatusCode())` is a method call, not a constant (verified: it
fails "element value must be a constant expression"). A literal is the only annotation-legal form,
so these are documented literals; an *extended constant interface* keeps them compile-time constants
(verified to compile as annotation values).

---

## ADR-004 — Client (Flutter) i18n: keep `zen_localization` now, adopt typed/generated later

**Date:** 2026-07-19. **Status:** deferred (revisit as a framework decision).

**Context.** Server i18n went typed and generated (ADR-002, Qute `@MessageBundle`). The Flutter side
currently uses `zen_localization` — a hand-rolled service over per-locale JSON bundles with **string
keys** looked up at runtime. That is the `easy_localization` camp (stringly-typed), *not* the
idiomatic Flutter approach.

**What "idiomatic Flutter" is.** The Flutter/Google-recommended path is the `intl` package + **ARB**
files (`.arb`) + `flutter gen-l10n`, which *generates a typed `AppLocalizations`* class
(compile-checked keys, no runtime string lookups). The popular type-safe third-party alternative is
**`slang`** (generates typed accessors from JSON/YAML). *Effective Dart*'s ethos — typed over
stringly-typed — points the same way. So the consistent end state is **typed + generated on both
stacks**: `@MessageBundle` (Quarkus) ↔ `intl`/`gen-l10n` or `slang` (Flutter).

**Decision (deferred).** Keep `zen_localization` for now. It is a Step-2 **framework library**, so
changing it is a framework-wide decision larger than the app work that surfaced this, and it is not
on the critical path. **Recorded for a future step:** evaluate migrating `zen_localization` (or the
apps that consume it) to `intl`/`gen-l10n` or `slang` for a type-safe, generated client i18n that
mirrors the server's `@MessageBundle`. Not lost — parked here deliberately.

---

## ADR-005 — Admin panel: a framework scaffold + per-app panels; framework CRUD resource; bare-array pagination

**Date:** 2026-07-20. **Status:** accepted.

### Decision

Three coupled choices for the Step-5 admin (`admin/`), made to keep the panel consistent with the
framework/apps split (ADR-001):

1. **Split scaffold from panel.** The reusable react-admin machinery is a **framework scaffold**,
   `@jzen/admin-core` (kept at top-level `admin/`): a credentialed data provider wired to jZen's
   `Content-Range` pagination, an auth provider backed by the framework's Supabase session, and a
   login page — all type-generic (bound to no app's schema). Each app assembles it into its **own
   panel** under `apps/<app>/<app>_admin`, which registers domain `<Resource>`s and owns its
   generated `openapi-typescript` schema. Today: `apps/zen_demo/zen_demo_admin`. This mirrors
   `client/`(framework libs) ↔ `apps/`(app clients) on the TypeScript tier.

2. **The users CRUD resource is a framework resource.** `AdminUserResource`
   (`GET`/`PUT /api/v1/admin/users`) lives in `zen-identity`, beside `AuthResource`, `User`, and
   `RoleAugmentor` — the auth precedent (ADR-001 pt.3). It is `@RolesAllowed("admin")`, so every
   app's admin inherits user administration rather than reinventing it. Its wire type is a new
   `AdminUser` message in `proto/zen/v1/admin.proto` (component schema merged via the app's static
   `META-INF/openapi.yaml`, TA-1).

3. **List endpoints return a bare JSON array + `Content-Range`**, the stock `ra-data-simple-rest`
   convention, rather than a wrapper proto. Each element is still the declared `AdminUser` proto,
   rendered with `JsonFormat` (proto3 canonical JSON, zero-valued fields kept for a stable key
   set); the array is composed in the resource. This needs **no** `List<Message>` body writer and
   leaves the transport seam untouched. `Content-Range`/`Accept-Ranges` are added to the app's CORS
   `exposed-headers` so a cross-origin panel can read the total. Because the admin is JSON-only, the
   list endpoint is `application/json` only (the get/update endpoints keep the dual-transport
   `Response`-wraps-proto TA-1 form).

**Linking mechanism.** The per-app panel imports the scaffold **from source** via a TypeScript
`paths` alias + a Vite `resolve.alias` (with `dedupe` of `react`/`react-admin`), **not** a pnpm
dependency edge. This is the source-level analog of the Dart `path:` dep into `client/` and the
Maven `<relativePath>` inheritance: it keeps the repository root language-neutral (no root
`pnpm-workspace.yaml`), gives the app the single copy of React, and avoids a build/publish step for
the scaffold.

### What this supersedes, and why

- **"Flesh out `admin/` (the react-admin app)"** (ROADMAP Step 5; MANIFESTO/BLUEPRINT/STANDARDS
  wording that treated `admin/` as *the* app) → **refined.** `admin/` is now the framework scaffold
  `@jzen/admin-core`; the runnable panel is `apps/zen_demo/zen_demo_admin`. *Why:* an admin panel is
  a client of a specific app's backend, so per ADR-001 the reusable parts are a framework library
  and the assembly is an app. Docs and the Taskfile (`DEMO_ADMIN_DIR`, repointed
  `deps/build/test/run/generate` admin tasks, the `generate:types` openapi path) are updated to match.
- **"reuse `PageRequest` for list requests"** (Step-5 brief) → **not used on this path.** The
  ra-data-simple-rest convention passes `range`/`sort`/`filter` as query params, not a request body,
  so there is no request message to declare; `PageRequest` (common.proto) stays available for
  body-paged endpoints elsewhere.

### Consequence

Lockstep versioning holds: `@jzen/admin-core` and `@jzen/zen-demo-admin` are `0.1.0`. A second app
gets its own `apps/<app>/<app>_admin` assembling the same scaffold, and any admin resource that is
domain-specific (rather than identity) lands in that app's server, while identity administration
stays framework-side. Verified: `task build:admin`/`test:admin` green across the two-package
source-link; `AdminUserResourceTest` (7 tests) covers the role gate, `Content-Range` pagination, a
role filter, the get/update round-trip, and the `ZenError` not-found path.

---

## ADR-006 — Java namespace realignment: `dev.zen` → bare `zen`

**Date:** 2026-07-20. **Status:** accepted.

### Decision

The Java package root and Maven `groupId` are **bare `zen`**, not the reverse-DNS `dev.zen`:
`groupId zen`, packages `zen.core` / `zen.transport` / `zen.identity` / `zen.demo` / …, and every
proto now emits `option java_package = "zen.proto.v1"` **derived from** its own `package zen.v1`
rather than overriding it to `dev.zen.proto.v1`.

### What this supersedes, and why

- **`groupId dev.zen`, `package dev.zen.*`, `java_package "dev.zen.proto.v1"`** (Steps 0-4) →
  **renamed** repo-wide to `zen`. *Why (three reasons, one direction):*
  1. **The Zen source convention.** BugEater — the backend jZen is harvested from — uses a
     **bare brand namespace**: `groupId jlogicsoftware`, `package jlogicsoftware.*`, no reverse-DNS
     prefix, sliced by feature. jZen's `dev.` prefix departed from that for no stated reason.
  2. **Internal consistency.** Everything else in jZen is already bare `zen`: the canonical proto
     `package zen.v1`, the Dart libraries `zen_core`/`zen_transport`/…, the Maven artifacts
     `zen-core`/`zen-identity`/`zen-parent`. Only the Java package and `groupId` carried `dev.`, and
     the protos even overrode their own `package zen.v1` to `dev.zen.proto.v1` — a `zen.v1` ↔
     `dev.zen` mismatch baked into the contract layer.
  3. **The MANIFESTO.** "The contract is the single source of truth." The contract declares
     `package zen.v1`; the Java namespace must *follow* it (`zen.proto.v1`), not invent a different
     root. `dev.zen` (reverse-DNS for a `zen.dev` domain that is not the brand — the brand is
     jZen / jZenDev) contradicted all three.

### Mechanics

A literal `dev.zen` → `zen` replacement across all `.java`, `.proto`, `pom.xml`,
`application.properties` (the log category `"dev.zen"` → `"zen"`; the `%dev.` profile prefix is
untouched), plus moving each module's `src/**/java/dev/zen` to `src/**/java/zen`, then
`task generate:proto`. The Dart generated code is unaffected (it keys off the proto `package zen.v1`,
which did not change) — verified: the existing `*.pb.dart` are byte-identical after regeneration, and
the OpenAPI schema/TS types are likewise unchanged (schema names, not Java packages).

### Consequence

Verified green after the rename: framework `install`, the app package, and the full backend suite
(23 tests across `zen.demo.*`), plus `task test:admin`/`build:admin`. Stale `dev.zen` artifacts in
the local `~/.m2` are harmless. Prior ADRs' `dev.zen.*` references (e.g. ADR-003's
`zen.core.http.ZenStatus`) now read as `zen.*`.
