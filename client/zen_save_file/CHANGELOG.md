# Changelog

## 0.1.0

- `zenSaveFile`: save bytes to a file the person chooses on iOS, Android, desktop and web.
- Requires `file_picker_darwin` 2.5.2 or newer, so a save on iOS no longer leaves a copy of the
  bytes in the app's temporary directory once the request ends. A copy can still survive if the app
  is killed while the sheet is open, and upgrading does not remove copies that older releases left
  (see the README, "Temporary copies on iOS").
- On the web, `zenSaveFile` answers `true` once it has started the download, instead of `false`, the
  answer for a cancel. `true` there means handed to the browser, not known to be kept.
- The README names the macOS setup: `com.apple.security.files.user-selected.read-write` in every
  entitlements file of the runner. `zen:test:client` now fails when a runner under `DART_ROOTS` that
  depends on this package has an entitlements file in `macos/Runner` without it
  (`verify:save-file-entitlements`).
