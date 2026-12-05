# zen_ui_lock

[![jZen](https://img.shields.io/badge/jZen-monorepo-blue.svg)](https://github.com/jZenDev/jZen)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

**No sign-in, but not open to whoever picks up the phone: an optional PIN for a jZen Local app.**

A Local application (ADR-065, ADR-073) has no account and no login. This package lets its user close it
with a PIN anyway — off by default, turned on from settings.

## 🚀 Use

```dart
final lock = (await ZenPinLock.load()).dataOrNull!;

MaterialApp(
  localizationsDelegates: [lockLocaleDelegate, ...],
  builder: (context, child) => ZenLockGate(lock: lock, child: child!),
  home: ...,
);

// In settings:
ZenPinLockSwitch(lock: lock)        // on → set a PIN; off → enter the current one
showZenPinSetup(context, lock)      // change the PIN
```

`ZenLockGate` goes in `builder`, above the navigator, so every route is covered.

`showZenPinSetup` and the other PIN screens open in a `showAdaptivePresentation` sheet, which on iOS keeps them clear of the notch and the home indicator. The sheet's own colour runs to the edges, so a PIN page that paints its own colour shows a strip of the sheet's colour under it.

## 🔐 What it does

- **Starts locked** when a PIN is set, and **locks again** after the app has been in the
  background for `relockAfter` (a minute by default).
- **Covers the app in the app switcher**, so the snapshot does not show what the PIN protects.
- **Keeps the app mounted** while locked — a half-typed form survives — but not painted, not
  tappable and not read by a screen reader.
- **Stores only a salted PBKDF2-HMAC-SHA256 hash**, in the Keychain with
  `first_unlock_this_device`: off backups and off every other device, so each device has its own
  PIN.
- **Shuts out guessing**: from the fifth wrong PIN, attempts wait 30 s, doubling to at most an
  hour, and the count survives a restart.
- **"Forgot PIN?"** asks for the device's own passcode, Face ID, Touch ID or Windows Hello (Windows has none until `local_auth_windows` builds with Visual Studio 18, ADR-081 and ADR-086, so it erases this device's copy as Linux does), then
  removes the PIN. There is no server to recover through, and whoever can unlock the device already
  holds what the PIN protects. The app must declare `NSFaceIDUsageDescription` in its iOS
  `Info.plist`.
- **On a device that cannot check its owner** — Linux (`local_auth` has no implementation there), or
  a device with no passcode — "Forgot PIN?" instead offers to **erase this device's copy** after a
  confirmation, and the other devices re-sync it (ADR-078). Pass the eraser to
  `ZenPinLock.load(eraseDeviceCopy: ...)`; without one that device shows no "Forgot PIN?".
- **Desktop windows** lock too: losing focus starts the clock on Windows, Linux and macOS.

## 🧪 Test

```sh
cd client/zen_ui_lock && flutter test --dart-define=ZEN_PLATFORM=ios
```
