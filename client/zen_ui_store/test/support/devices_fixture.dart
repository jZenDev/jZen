import 'dart:io';

import 'package:protobuf/well_known_types/google/protobuf/api.pb.dart';
import 'package:zen_store/testing.dart';
import 'package:zen_store/zen_store.dart';
import 'package:zen_ui_store/zen_ui_store.dart';

/// Several real stores, one per device name, syncing through one folder — for conflicts that the
/// two-device `ConflictFixture` cannot make: many records at once, and a third device.
///
/// Every device is online only inside [sync] and [syncAll], so that what it writes between two of
/// them is made without having seen the others. A running transport would not do: it syncs the
/// moment a record becomes unsent whatever `pollEvery` says.
///
/// Api stands in for an application's message (name = field 1, version = field 4).
final class DevicesFixture {
  final Directory root;
  final Map<String, ZenStore> stores;
  final Map<String, ZenSyncTransport> transports;

  DevicesFixture._(this.root, this.stores, this.transports);

  ZenStore operator [](String device) => stores[device]!;

  ZenCollection<Api> items(String device) => this[device].collection('items', Api.fromBuffer);

  /// File I/O never completes under a widget test's fake clock, so callers run this inside
  /// `tester.runAsync`.
  ///
  /// Stores are looked up by [keys], which default to [deviceNames]. Two devices a person named
  /// alike need distinct keys: `create(['iPhone', 'iPhone'], keys: ['phone A', 'phone B'])`.
  static Future<DevicesFixture> create(List<String> deviceNames, {List<String>? keys}) async {
    keys ??= deviceNames;
    assert(keys.length == deviceNames.length && keys.toSet().length == keys.length);
    final root = await Directory.systemTemp.createTemp('zen_ui_store_devices');
    final stores = <String, ZenStore>{};
    final transports = <String, ZenSyncTransport>{};
    for (final (index, name) in deviceNames.indexed) {
      final key = keys[index];
      final store = (await ZenStore.open(
        Directory('${root.path}/${key.replaceAll(' ', '_')}'),
        deviceName: name,
        key: List.filled(32, 3),
        now: () => DateTime.utc(2026, 10, 1, 9 + index).millisecondsSinceEpoch,
      )).dataOrNull!;
      stores[key] = store;
      transports[key] = ZenOfflineTransport(
        () => ZenFolderCloud.start(store, Directory('${root.path}/cloud'), pollEvery: null),
      );
    }
    return DevicesFixture._(root, stores, transports);
  }

  /// One sync of [device]; the others hear nothing until they sync themselves.
  Future<void> sync(String device) => transports[device]!.syncNow();

  Future<void> syncAll() async {
    for (var round = 0; round < 3; round++) {
      for (final device in stores.keys) {
        await sync(device);
      }
    }
  }

  /// Every record in [ids] exists on every device, with the version "base".
  Future<void> seed(Iterable<String> ids) async {
    final first = stores.keys.first;
    for (final id in ids) {
      await items(first).put(id, Api(name: 'Record $id', version: 'base'));
    }
    await syncAll();
  }

  /// [device] sets the version of record [id] to [version].
  Future<void> edit(String device, String id, String version) async =>
      items(device).put(id, Api(name: 'Record $id', version: version));

  ZenConflictSource<Api> source(String device) =>
      ZenConflictSource<Api>(collection: items(device), title: (value) => value.name);

  Future<void> dispose() async {
    for (final transport in transports.values) {
      await transport.stop();
    }
    await root.delete(recursive: true);
  }
}
