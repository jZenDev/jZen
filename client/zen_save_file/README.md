# zen_save_file

**"Save this data to a file the person chooses", the same call on every platform.** An
application never names a platform plugin or branches on the platform:

```dart
final saved = await zenSaveFile('export.json', bytes, mimeType: 'application/json');
if (saved) {
  // written (on the web: handed to the browser's downloads)
} else {
  // the person cancelled: nothing was written, and that is not an error (Linux: see below)
}
```

- iOS and Android: the platform's own save or share-to-Files sheet.
- macOS, Windows, Linux: the save panel.
- Web: a download. See "What `true` means on the web".
- A write the platform refuses throws a `ZenSaveFileError`, so a refused write is never answered
  as a cancel or as saved.
- On Linux `false` is not only a cancel: the plugin also answers it, with no error, when the
  desktop's file chooser portal reports that the request failed or ends without a response. Read
  from `file_picker_linux`'s source, not run.

The sheet is `file_picker`'s `saveFile`, which writes the bytes itself on every platform. On iOS
and macOS it is a Swift package (`file_picker_darwin` ships a `Package.swift`), so no runner needs a
`Podfile`; this package adds no native code of its own.

`ZenSaveFilePort` is the seam under the plugin, so the suite checks the capability's rules (a known
byte string is saved under its name and reads back, a cancel writes nothing, a refused write throws)
with a fake platform.

## macOS setup

A macOS app that calls `zenSaveFile` needs the read-write files entitlement in **every**
entitlements file of its runner. In an app made by `flutter create` those are
`macos/Runner/DebugProfile.entitlements` and `macos/Runner/Release.entitlements`; include any
others you added. Put this inside the `<dict>` of each, next to what is there:

```xml
<key>com.apple.security.files.user-selected.read-write</key>
<true/>
```

- **Read-only is not enough.** `com.apple.security.files.user-selected.read-only` lets an app open
  files, not save one. Replace it with the read-write key, which covers opening too.
- **Sandboxed or not**, the plugin asks for the key before it shows the panel. Without it,
  `zenSaveFile` throws a `ZenSaveFileError` (`ENTITLEMENT_REQUIRED_WRITE`) and no panel opens.
  `zen_save_file` never turns that check off. (`file_picker` has a call that does,
  `FilePicker.skipEntitlementsChecks()`, for apps that are not sandboxed.)
- **Nothing else fails.** The app builds and tests that stand in for the plugin pass, in debug and
  release alike, until a person presses the button. Rebuild the app after editing the files.

An application whose Taskfile includes jZen's `Taskfile.app.yml` has this checked by
`verify:save-file-entitlements`, a step of `test:client`. It looks at the packages git tracks under
`DART_ROOTS` (default: `CLIENT_DIR`) and fails for a macOS runner among them that depends on this
package, directly or through another, when a `*.entitlements` file under its `macos/Runner` lacks the
key, or there is none. It does not read the Xcode project, so a file kept elsewhere or a build
configuration signed with no entitlements is not caught.

## What `true` means on the web

On the web `true` means the file was **handed to the browser, not known to be kept**. The package
starts a download, and the browser tells the page nothing about what follows: it can block the
download, fail to write it, or show its own prompt that the person dismisses. So:

- the web never answers `false`;
- word the message for what is known, such as "handed to your browser's downloads", not "saved";
- a name with no extension (`export`) is refused on the web with a `ZenSaveFileError`.

## Temporary copies on iOS

To show the save sheet, the plugin first writes the bytes to a file under the app's temporary
directory. This package requires `file_picker_darwin` 2.5.2 or newer, which deletes that file when
the request ends. On an iOS 27.0 simulator no copy remained after a save or after the sheet was
swiped away. An empty `tmp/flutter_file_picker` folder stays.

Some copies can still survive, in plain text, and this package has no call that removes them:

- Seen on an iOS 27.0 simulator: if the app is killed while the sheet is open, that export survives
  the relaunch and a later `zenSaveFile` call. The plugin deletes only the current request's file.
- Read from the plugin's source and changelog, not observed: upgrading does not remove copies that
  an older release left. 2.5.1 left them in `tmp/flutter_file_picker`. Releases before 2.5.1 wrote
  outside that folder, so the plugin's own `clearTemporaryFiles()` misses them; they stay until iOS
  clears the temporary directory.

## Verification

The host suite stands in for the plugin. `test/zen_save_file_web_test.dart` runs the real port over
the real web plugin in headless Chrome, compiled to WebAssembly, as part of `task test:client`, so
that task needs Chrome (`CHROME_EXECUTABLE` names one that Flutter does not find). It catches the
click that starts the download, so it checks what is handed to the browser and not a file on disk.

Checked by hand on 2026-11-28 with throwaway apps: the sheet on the iOS simulator as above, debug
builds for the iOS simulator and macOS, and ad-hoc signed macOS release builds for "macOS setup".
Without the key, with read-only alone and with the sandbox off, `zenSaveFile` threw
`ENTITLEMENT_REQUIRED_WRITE`; with the key added as written there, it threw nothing and was still
waiting for the person when the app was stopped.

Checked by hand on 2026-12-06 (macOS 27.2, Flutter 3.50.1, Xcode 27.2), from this README alone: a
throwaway app made with `flutter create --platforms=macos`, depending on this package, with the
read-write key added to `DebugProfile.entitlements` and `Release.entitlements` and nothing else.
The built debug app was sandboxed and carried the key. `zenSaveFile` opened the save panel; Save
with the default folder answered `true`, and the file was in the app's container with exactly the
bytes passed in.

**Not verified:** a file written through the save panel of a release build or of a build signed
for distribution, the sheet on a real iOS device or on Android, and any browser but Chrome.
