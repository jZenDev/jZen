# Changelog

## Unreleased

- `ZenIssueAction(label:, run:)` takes an optional `confirmation: ZenIssueConfirmation(title:, message:, confirmLabel:)`: `ZenIssueScreen` asks it before calling `run`, and cancelling calls nothing and shows nothing. Without it the action runs as soon as it is pressed, as before (#350).
- `ZenSyncStatusBanner` words `ZenSyncIssue.keychainUnreadable` ("Unlock the device and open the app again") in `en` and `uk` (`syncKeychainUnreadable`) (ADR-095, #341)
- The prompt of a `ZenIssueAction.choose` no longer adds safe-area padding of its own: `showAdaptivePresentation` now keeps a Cupertino sheet's content clear of the notch and the home indicator, so the prompt keeps its landscape margin without the workaround (#328).
- Devices that share a name are numbered ("iPhone #1", "iPhone #2") on the conflict list, when settling many records at once, and on the record screen, so two choices never read alike; the same device keeps its number across them. A card's "version n of m" now counts only one device's own versions (ADR-092, #310).
- `ZenIssueAction.choose` and `ZenChoiceIssueAction(...)` are no longer declared `const`: their non-empty check on `choices` cannot be evaluated at compile time, so no `const` invocation ever compiled (#302). `ZenIssueAction` and `ZenIssueAction.text` stay `const`.
- The conflict screens show every version, including several from one device: cards of one device are numbered, the list names a device once with its number of versions, and settling many records at once leaves a record with several versions from one device to the person (ADR-089, #286).
- A choice on `ZenConflictResolveScreen` is no longer saved over a version it never showed: if a sync changed or settled the record since the screen was drawn, nothing is written, and the screen says so and redraws (#286).
- `ZenIssueAction.choose` (a choice among candidates) and `ZenIssueAction.text` (a short text): `ZenIssueScreen` asks for the input itself and calls `run` only when the person confirms; cancelling runs nothing.
- **Breaking:** `ZenIssueAction` is now sealed, with `ZenPlainIssueAction`, `ZenChoiceIssueAction` and `ZenTextIssueAction`. The `ZenIssueAction(label:, run:)` constructor is unchanged, but `run` now lives on the subtypes, so code that read `.run` from a `ZenIssueAction` must switch over the kinds.
- A `ZenIssueAction.choose` with one candidate no longer asserts when tapped: the candidate is shown, and the person picks it and continues like any other choice.
- The prompt of a `ZenIssueAction.choose` shows the action's label once, as its title above the candidates, and a screen reader hears it once, as the name of their radio group. It was also drawn as that group's label, so it was shown and read twice. The title is no longer announced as a heading.
- On a short screen at a large text scale (a landscape phone) the prompt of a `ZenIssueAction.choose` scrolls as one, so every candidate, Continue and Cancel can be reached and the whole question read; on a taller screen it is as before (#308).
- `ZenAddDeviceScreen`, `ZenJoinScreen`, `ZenQrScannerBuilder` and `ZenPairingCodeView`: pairing a new device with a code (ADR-077).

## 0.1.0

- Initial release. `ZenConflictBanner`, `ZenConflictsScreen`, `ZenConflictResolveScreen` and
  `ZenConflictSideCard` over `ZenConflictSource`, and `ZenSyncStatusBanner`, in English and Ukrainian (ADR-065).
