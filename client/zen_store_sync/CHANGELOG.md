# Changelog

## Unreleased

- Every failure of `ZenSync.start` and of the transports behind it carries `internalData['code']` from the closed set `ZenSyncStartCode` (`sync.refused_by_build`, `sync.needs_folder`, `sync.key_invalid`, `sync.cloudkit_not_entitled`, `sync.unavailable`); error classes are unchanged, and an application words the code, never `error.message` (ADR-094, #337).

## 0.1.0

- Initial release. `ZenSync.start` and `ZenSyncPlan` (ADR-079).
