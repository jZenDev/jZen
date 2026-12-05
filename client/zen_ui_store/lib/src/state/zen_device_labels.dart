import 'package:meta/meta.dart';

import '../l10n/generated/store_localizations.dart';
import 'zen_conflict_source.dart';

/// How each device is named wherever the conflict screens name one.
///
/// A person can give two devices the same name, and every screen that names a device to choose
/// between would then offer two identical buttons that keep different data. So devices that share
/// a name are numbered, in the order of their ids. Within one list of conflicts the same device is
/// "iPhone #1" on the list row, in the intro, on its button and on the card of every record, and
/// two sweeps over different same-named pairs never read alike, because the numbers are decided
/// across every conflict listed, not within one sweep. A name only one device has is shown as it
/// is.
///
/// The numbers are counted over the devices in the conflicts currently listed, so they can change
/// when that list does: a new device of the same name, or the conflicts of one pair being settled,
/// can renumber the others. A person who settles from a screen drawn before such a change is
/// protected by the stale-choice check, never by the label.
@internal
final class ZenDeviceLabels {
  final Map<String, String> _names;

  /// The position of a device among those that share its name; absent for a name only one has.
  final Map<String, int> _numbers;

  const ZenDeviceLabels._(this._names, this._numbers);

  /// The labels for every device that has a version in [conflicts].
  factory ZenDeviceLabels.of(Iterable<ZenConflictView> conflicts) {
    final names = <String, String>{};
    for (final conflict in conflicts) {
      for (final side in conflict.sides) {
        names[side.device] = side.deviceName;
      }
    }
    final byName = <String, List<String>>{};
    for (final MapEntry(key: device, value: name) in names.entries) {
      (byName[name] ??= []).add(device);
    }
    final numbers = <String, int>{};
    for (final devices in byName.values) {
      if (devices.length < 2) continue;
      devices.sort();
      for (final (index, device) in devices.indexed) {
        numbers[device] = index + 1;
      }
    }
    return ZenDeviceLabels._(names, numbers);
  }

  /// Whether [device] is one of the devices these labels were made for.
  bool knows(String device) => _names.containsKey(device);

  /// What the person reads for [device]: its name, numbered when another device has the same one.
  /// A device the labels were not made for is shown by [fallbackName] alone.
  String label(String device, StoreLocalizations messages, {String? fallbackName}) {
    assert(_names.containsKey(device) || fallbackName != null, 'No name known for $device.');
    final name = _names[device] ?? fallbackName!;
    return switch (_numbers[device]) {
      final number? => messages.deviceNumbered(name, number),
      null => name,
    };
  }
}
