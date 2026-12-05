import 'package:meta/meta.dart';

import '../l10n/generated/store_localizations.dart';
import 'zen_conflict_source.dart';

/// How each device is named wherever the conflict screens name one.
///
/// A person can give two devices the same name, and every screen that names a device to choose
/// between would then offer two identical buttons that keep different data. So devices that share
/// a name are numbered, in the order of their ids: ids are the same on every device, so the same
/// device is "iPhone #1" on the list, in the intro, on its button and on every other device the
/// list is opened on. A name only one device has is shown as it is. The numbers are decided
/// across every conflict listed, not within one sweep, so two sweeps over different same-named
/// pairs never read the same.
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

  /// The device's own name, shared or not.
  String name(String device) => _names[device]!;

  /// What the person reads for [device]: its name, numbered when another device has the same one.
  String label(String device, StoreLocalizations messages) => switch (_numbers[device]) {
    final number? => messages.deviceNumbered(name(device), number),
    null => name(device),
  };
}
