# zen_identity

[![jZen](https://img.shields.io/badge/jZen-monorepo-blue.svg)](https://github.com/jZenDev/jZen)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

**Login, register, and session state — implemented once, reused by every screen and every app.**

The identity capability for the jZen client: the `IdentityRepository` contract and its
Supabase-backed implementation, called over `zen_transport`'s dual-mode `ZenClient`. It is the
data/logic layer for authentication — login, register, restore password, the current identity —
with no UI of its own (the adaptive screens live in `zen_ui_identity`, which depends only on this
contract).

> Part of the [jZen](https://github.com/jZenDev/jZen) monorepo. Inside the repo it is a path
> dependency in the `client/` pub workspace, versioned in lockstep with the product; this README
> also stands on its own for a reader who meets the package by itself.

## 🧘 What it provides

- **`IdentityRepository`** — the contract the app and the UI depend on, so the backing
  implementation is injected rather than baked in.
- **`SupabaseIdentityRepository`** — the implementation that calls the jZen auth endpoints
  (`POST /api/v1/auth/{login,register,restore-password,confirm,logout,refresh}`,
  `GET /api/v1/auth/identity`) over `ZenClient`, and manages the session.
- **Identity models** — the typed shapes the flows exchange.

Auth on the server is framework-side too (the `AuthResource` in `zen-identity`), so the client
contract and the server surface are two halves of the same capability.

## 🚀 Using it

```yaml
dependencies:
  zen_identity:
    path: ../zen_identity
```

Provide the repository to the UI by overriding `identityRepositoryProvider` in your app's
`ProviderScope` (see [`../zen_ui_identity/README.md`](../zen_ui_identity/README.md)):

```dart
ProviderScope(
  overrides: [
    identityRepositoryProvider.overrideWith((ref) => SupabaseIdentityRepository()),
  ],
  child: const MyApp(),
);
```

That minimal form renews nothing: a 401 reaches the caller, and on native no session cookie is
kept between requests. To keep a session, give the repository a client on a session client, and take
`recoverSession` from the repository itself:

```dart
final session = createSessionClient();
late final SupabaseIdentityRepository identity;
identity = SupabaseIdentityRepository(
  client: ZenClient(baseUrl: zenApiUrl, httpClient: session, recoverSession: () => identity),
);
```

**Every `ZenClient` on that session client takes the same `recoverSession: () => identity`.** The
repository sees each sign-in and sign-out that goes through it, so it can tell whether a refused
request is still its sender's to repeat (`ZenSessionRecovery`, in
[`zen_transport`](../zen_transport/README.md)). An application that signs people in some other way
supplies its own implementation; with this repository, its requests would not be sent again.

What is not sent again, even though it was refused:

- a request sent before the repository knows who is signed in (a launch learns it from
  `refreshSession()` or `getCurrentIdentity()`);
- a sign-in or sign-out, and anything refused while one is unfinished;
- any request, once a renewal has turned out to be somebody else's (on the web another tab can
  change the cookies unnoticed), until the application asks who is signed in.

This covers replay only. On native, a renewal answered late can still overwrite the next person's
cookies ([#397](https://github.com/jZenDev/jZen/issues/397)).

## 🧪 Testing

`task test:client` runs the suite (pure Dart). Directly: `cd client/zen_identity && dart test`.
