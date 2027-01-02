# Changelog

## Unreleased

- **Breaking:** `ZenClient.recoverSession` is now `ZenSessionRecovery Function()?`; it was
  `Future<bool> Function()?`. With `zen_identity`'s repository, replace a callback around
  `refreshSession()` with `recoverSession: () => identityRepository`, on every client that shares
  the session client. An application with its own sign-in implements `ZenSessionRecovery` (ADR-105).
- **Fix:** a request refused with 401 is no longer sent again once the session it was sent in has
  ended or somebody else has signed in, which could write one person's data into another's. It is
  also not sent again if the session was not known when it left. Concurrent 401s share a renewal
  only within one session.
- **Fix:** on native, `CookieJarClient` takes a request's cookies and CSRF token when the request
  is made, not after its connection has opened, so a sign-in in between cannot put the next
  person's cookies on it.

## 0.1.0

- Initial release. The dual-mode transport seam and the HTTP client:
  - one header (`X-Zen-Transport`) negotiates canonical proto3 JSON or Protobuf binary over
    the same typed endpoints, with `selectDefaultCodec` choosing the default at compile time
    so the wrong platform's codec tree-shakes out of each bundle;
  - `ZenProtoCodec` carries typed protobuf bodies: binary via the protobuf runtime, JSON via
    canonical proto3 JSON. The generated messages are committed under `lib/generated/` — a
    public path, so an application whose own protos import `zen/v1` can name them (ADR-047);
  - request and response bodies are typed proto messages with no envelope. HTTP status
    carries the status, `X-Request-ID` carries the request id, and the shared `ZenError`
    proto carries errors;
  - `ZenClient` never swallows a failure: any decode failure surfaces a `ZenError` rather
    than a null payload;
  - `ZenWebSocket` sends and receives the same typed messages over binary frames.
