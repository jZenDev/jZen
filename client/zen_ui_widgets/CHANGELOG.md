# Changelog

All notable changes to this package will be documented in this file.

## Unreleased

- A disabled `ZenListRow` is grey on Apple platforms, as it already was on Material: its text and
  leading icon take `CupertinoColors.inactiveGray` unless the caller set a colour. A trailing icon
  keeps its colour there, because a trailing button still works. On every platform a disabled row
  that was given an `onTap` is announced as an unavailable button; it was read as plain text (#378).
- On Apple platforms a `ZenSegmentedControl` segment is at least 44 points tall, Apple's minimum tap
  target; it was 35, so a screen holding one is a few points taller (#352).
- On Apple platforms an unchecked `ZenCheckboxRow` box and an unchosen `ZenRadioGroup` radio are
  outlined in the theme's `outline` colour, at least 3:1 against the page; it was cupertino_ui's pale
  grey, about 1.5:1.
- The Cupertino sheet (iOS, `showAdaptivePresentation`) keeps its content out of the safe area at the sides and the bottom: on a landscape iPhone nothing sits under the notch (47 px at each side) or the home indicator, and a portrait sheet now keeps its content above the home indicator (34 px) where it used to run under it. The sheet's `systemBackground` still runs to the edges, so a full-page caller with its own page colour (the PIN screens) shows a strip of it under that colour. A Material sheet and both dialogs are unchanged (#328).
- `ZenRadioGroup` accepts a single option (it asserted at least two), because a list that comes from
  data may hold one. An empty list is still refused.
- `ZenRadioGroup` puts its name on the semantics node that has the radio group role; that node was
  unnamed and the name sat on its parent.
- `ZenRadioGroup` gains `showLabel` (default `true`; existing callers are unchanged). With `false`
  the label is not drawn and still names the group, for a screen that draws those words itself.
- `ZenTextField` gains `autofocus` (default `false`; existing callers are unchanged).
- `ZenCheckboxRow` (with a mixed state), `ZenRadioGroup` / `ZenRadioOption`, `ZenFilterChip`,
  `ZenSlider`, `ZenRangeSlider` (two named thumbs, `start <= end` enforced), `ZenSearchField` (with
  a localized clear button), `ZenActionMenu` / `ZenMenuAction` and `ZenExpandableSection`, each
  Cupertino on Apple platforms and Material elsewhere, built to WCAG 2.2 AA. `ZenIconButton` gains an
  optional `focusNode`, and `ZenWidgetsLocalizations` gains `clearSearch` (`en`, `uk`).
- `ZenListItemActions` adapts consumer-supplied row actions to desktop, web and mobile, with a
  labeled non-swipe alternative on web and mobile.

- `ZenButton`, `ZenSwitchRow`, `ZenSegmentedControl`, `ZenSelect`, `ZenDateField`,
  `ZenDateRangeField`, `ZenAmountField`, `ZenAmountRangeField` (with `normalizeAmount`,
  `parseAmount`, `ZenAmountInputFormatter`), each Cupertino on Apple platforms and Material
  elsewhere, built to WCAG 2.2 AA (one announcement per control, visible focus, contrast).
- `ZenTextField` (label, validator, error, obscure text, input formatters; no trailing-widget slot) and
  `ZenProgressIndicator`, both Cupertino on Apple platforms. `ZenAmountField` is now built on
  `ZenTextField`, so it is Cupertino on iOS and macOS too (it was Material everywhere), and
  `ZenButton`'s spinner is a `ZenProgressIndicator`.
- `FocusRing` moved here from `zen_ui_navigation` and is exported; new `FocusRing.wrapping`.
- `ZenWidgetsLocalizations` (`en`, `uk`) and `zenWidgetsLocaleDelegate` for the controls' strings.

## 0.1.0

- Initial release: `showAdaptivePresentation`, a sheet on native mobile and a dialog on desktop
  and web, Cupertino on iOS and macOS and Material elsewhere.
