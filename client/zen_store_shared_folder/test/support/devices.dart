import 'dart:io';
import 'dart:typed_data';

import 'package:protobuf/well_known_types/google/protobuf/api.pb.dart';
import 'package:test/test.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_store/testing.dart';
import 'package:zen_store/zen_store.dart';
import 'package:zen_store_shared_folder/zen_store_shared_folder.dart';

/// Api stands in for an application's message: two independent text fields (name, version).
Api item(String name, [String? version]) => Api(name: name, version: version);

final List<int> storeKey = List.generate(32, (i) => i);
final List<int> syncKey = List.generate(32, (i) => 100 + i);
final List<int> otherSyncKey = List.generate(32, (i) => 200 + i);

/// Every write a device made through its access, as the paths it wrote.
final class RecordingAccess implements ZenFolderAccess {
  final ZenFolderAccess inner;
  final List<String> writes = [];
  RecordingAccess(this.inner);

  @override
  Future<ZenFolderState> check() => inner.check();
  @override
  Future<List<ZenFolderEntry>> list(String path) => inner.list(path);
  @override
  Future<Uint8List?> read(String path) => inner.read(path);
  @override
  Future<void> write(String path, Uint8List bytes) {
    writes.add(path);
    return inner.write(path, bytes);
  }

  @override
  Future<void> delete(String path) => inner.delete(path);

  @override
  Stream<void>? watch() => inner.watch();
}

/// The directory the transport keeps [syncKeyBytes]'s files in: `<folder>/<key id>`.
Future<Directory> keyDirectory(Directory folder, [List<int>? syncKeyBytes]) async =>
    Directory('${folder.path}/${await ZenSharedFolderSync.keyIdOf(syncKeyBytes ?? syncKey)}');

/// One device: its store, the transport, and the folder replica it syncs through.
///
/// A device is either running or offline. A running one has a [ZenSharedFolderSync] started on its
/// store, which syncs the moment a record becomes unsent, whatever `pollEvery` says, and reports
/// what the transport reports ([sync]). An offline one (`openDevice(offline: true)`) has a
/// transport that is online only inside [transport]`.syncNow`, so what it writes between two syncs
/// is made without having seen the others, and reaches no one until it syncs.
final class Device {
  final String name;
  final Directory storeDirectory;
  final Directory folder;
  final ZenStore store;
  final ZenSyncTransport transport;
  final ZenSharedFolderSync? _running;
  final RecordingAccess access;

  Device(
    this.name,
    this.storeDirectory,
    this.folder,
    this.store,
    this.transport,
    this._running,
    this.access,
  );

  /// Whether the device is online only inside its syncs.
  bool get offline => _running == null;

  /// The running transport, for what the transport interface does not offer (`lastReport`,
  /// `rekey`, `whenIdle`). An offline device has none: it starts one per sync.
  ZenSharedFolderSync get sync =>
      _running ?? (throw StateError('Device $name is offline: sync through its transport.'));

  ZenCollection<Api> get items => store.collection('items', Api.fromBuffer);

  /// Syncs, then waits until the transport is at rest: a write or a merge also queues a sync of
  /// its own, which may run after the one the test asked for. An offline device has no other.
  Future<void> syncUntilQuiet() async {
    await transport.syncNow();
    await _running?.whenIdle();
  }

  /// A snapshot of everything the device shows, conflicts included, to compare devices.
  String snapshot(Iterable<String> ids) => [
    for (final id in ids)
      '$id=${items.get(id).dataOrNull?.name}/${items.get(id).dataOrNull?.version}'
          '${items.conflictFor(id).dataOrNull == null ? '' : ' conflict:${(items.conflictFor(id).dataOrNull!.sides.map((s) => '${s.value?.name}/${s.value?.version}').toList()..sort()).join('|')}'}',
  ].join('\n');
}

/// Opens a device named [name] under [root], syncing through [folder] (default: the one every
/// device of the test shares, `root/folder`).
///
/// With [offline] the device is online only inside its own syncs (see [Device]); a test that is
/// about edits made without having seen each other uses it, since a running transport would send
/// them in the background. A running device is what a test of the transport itself needs.
Future<Device> openDevice(
  Directory root,
  String name, {
  Directory? folder,
  List<int>? key,
  bool paired = true,
  List<int>? withSyncKey,
  ZenFolderAccess Function(Directory)? accessFor,
  bool offline = false,
}) async {
  final storeDirectory = Directory('${root.path}/store_$name');
  final store = (await ZenStore.open(
    storeDirectory,
    deviceName: 'device $name',
    key: storeKey,
  )).dataOrNull!;
  final replica = folder ?? Directory('${root.path}/folder');
  // A chosen folder exists; tests that want it gone remove it.
  replica.createSync(recursive: true);
  final access = RecordingAccess(accessFor?.call(replica) ?? ZenDirectoryAccess(replica));
  Future<ZenResult<ZenSharedFolderSync>> start() => ZenSharedFolderSync.start(
    store,
    access,
    syncKey: paired ? (withSyncKey ?? syncKey) : null,
    pollEvery: null,
    watch: false,
  );
  if (offline) {
    final transport = ZenOfflineTransport(start);
    addTearDown(transport.stop);
    addTearDown(store.close);
    return Device(name, storeDirectory, replica, store, transport, null, access);
  }
  final sync = (await start()).dataOrNull!;
  addTearDown(sync.stop);
  addTearDown(store.close);
  return Device(name, storeDirectory, replica, store, sync, sync, access);
}

/// Syncs every device, [rounds] times over, so that what one sends the others have fetched and
/// sent back.
Future<void> syncAll(List<Device> devices, {int rounds = 3}) async {
  for (var round = 0; round < rounds; round++) {
    for (final device in devices) {
      await device.transport.syncNow();
    }
  }
  for (final device in devices) {
    await device._running?.whenIdle();
  }
}

/// Every file under [folder], by path relative to it.
List<File> filesUnder(Directory folder) =>
    folder.listSync(recursive: true).whereType<File>().toList();
