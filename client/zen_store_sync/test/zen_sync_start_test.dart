import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_store/zen_store.dart';
import 'package:zen_store_shared_folder/zen_store_shared_folder.dart';
import 'package:zen_store_sync/zen_store_sync.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late ZenStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('zen_store_sync_test');
    final opened = await ZenStore.open(
      Directory('${root.path}/store')..createSync(),
      deviceName: 'Test device',
      key: List.generate(32, (i) => i),
    );
    store = opened.dataOrNull!;
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  Future<ZenResult<ZenSyncTransport>> start(
    ZenSyncPlan plan, {
    ZenFolderAccess? access,
    String folder = '',
  }) => ZenSync.startFor(
    plan,
    store,
    sharedFolder: access,
    syncKey: List.generate(32, (i) => 100 + i),
    folderCloudPath: folder,
  );

  String? codeOf(ZenResult<ZenSyncTransport> result) => ZenSyncStartCode.of(result.errorOrNull!);

  test('start() follows the defines this suite was built with', () async {
    // `task test:client` sets ZEN_PLATFORM to the host; a bare `flutter test` sets nothing. Either
    // way `start` must agree with the table, and an unset platform must be refused loudly.
    const sync = String.fromEnvironment('ZEN_SYNC');
    expect(ZenSync.plan, const ZenSyncPlan(zenPlatform, sync));
    if (zenPlatform.isEmpty) {
      final result = await ZenSync.start(store);
      expect(result.errorOrNull, isA<ZenValidationError>());
      expect(result.errorOrNull!.message, contains('ZEN_PLATFORM'));
      expect(codeOf(result), 'sync.refused_by_build');
    }
  });

  test('the web is refused with a ZenError, not a silent transport', () async {
    final result = await start(const ZenSyncPlan('web', ''));
    expect(result.errorOrNull, isA<ZenValidationError>());
    expect(result.errorOrNull!.message, contains('ADR-073'));
    expect(codeOf(result), 'sync.refused_by_build');
  });

  test('every combination the plan refuses is sync.refused_by_build', () async {
    const refused = [
      ZenSyncPlan('', ''),
      ZenSyncPlan('fuchsia', ''),
      ZenSyncPlan('web', 'folder'),
      ZenSyncPlan('ios', 'nonsense'),
      ZenSyncPlan('android', 'cloudkit'),
      ZenSyncPlan('linux', 'folder', release: true),
    ];
    for (final plan in refused) {
      final result = await start(plan, folder: '${root.path}/never');
      expect(result.errorOrNull, isA<ZenValidationError>(), reason: '$plan');
      expect(codeOf(result), ZenSyncStartCode.refusedByBuild, reason: '$plan');
    }
  });

  test('ios/macos ask CloudKit, which a host without the plugin reports as a ZenError', () async {
    for (final platform in ['ios', 'macos']) {
      final result = await start(ZenSyncPlan(platform, ''));
      expect(result.errorOrNull, isA<ZenNotFoundError>(), reason: platform);
      expect(result.errorOrNull!.message, contains('CloudKit'));
      expect(codeOf(result), 'sync.unavailable', reason: platform);
    }
  });

  test('android/windows/linux start the shared folder', () async {
    for (final platform in ['android', 'windows', 'linux']) {
      final folder = Directory('${root.path}/shared-$platform')..createSync();
      final result = await start(ZenSyncPlan(platform, ''), access: ZenDirectoryAccess(folder));
      final transport = result.dataOrNull;
      expect(transport, isA<ZenSharedFolderSync>(), reason: platform);
      await transport!.stop();
    }
  });

  test('the shared folder without a way to reach it is a ZenError', () async {
    final result = await start(const ZenSyncPlan('linux', ''));
    expect(result.errorOrNull, isA<ZenValidationError>());
    expect(result.errorOrNull!.message, contains('sharedFolder'));
    expect(codeOf(result), 'sync.needs_folder');
  });

  test('a damaged sync key is sync.key_invalid, not "this build cannot sync"', () async {
    final folder = Directory('${root.path}/shared-damaged')..createSync();
    final result = await ZenSync.startFor(
      const ZenSyncPlan('linux', ''),
      store,
      sharedFolder: ZenDirectoryAccess(folder),
      syncKey: [1, 2, 3],
    );
    expect(result.errorOrNull, isA<ZenValidationError>());
    expect(codeOf(result), 'sync.key_invalid');
  });

  test('ZEN_SYNC=folder starts ZenFolderCloud on every native platform', () async {
    for (final platform in ['ios', 'macos', 'android', 'windows', 'linux']) {
      final folder = '${root.path}/cloud-$platform';
      final result = await start(ZenSyncPlan(platform, 'folder'), folder: folder);
      final transport = result.dataOrNull;
      expect(transport, isA<ZenFolderCloud>(), reason: platform);
      await transport!.stop();
    }
  });

  test('ZEN_SYNC=folder without ZEN_SYNC_FOLDER is a ZenError', () async {
    final result = await start(const ZenSyncPlan('macos', 'folder'));
    expect(result.errorOrNull!.message, contains('ZEN_SYNC_FOLDER'));
    expect(codeOf(result), 'sync.refused_by_build');
  });

  test('ZEN_SYNC=folder in a path that cannot be created is sync.unavailable', () async {
    final blocker = File('${root.path}/a-file')..writeAsStringSync('not a directory');
    final result = await start(const ZenSyncPlan('macos', 'folder'), folder: '${blocker.path}/x');
    expect(result.errorOrNull, isA<ZenStorageError>());
    expect(codeOf(result), 'sync.unavailable');
  });

  test('ZEN_SYNC=cloudkit off Apple is refused before anything starts', () async {
    final result = await start(const ZenSyncPlan('android', 'cloudkit'));
    expect(result.errorOrNull, isA<ZenValidationError>());
    expect(codeOf(result), 'sync.refused_by_build');
  });

  test('a release build with ZEN_SYNC set starts nothing and names the define', () async {
    final folder = '${root.path}/cloud-release';
    final result = await start(const ZenSyncPlan('macos', 'folder', release: true), folder: folder);
    expect(result.errorOrNull, isA<ZenValidationError>());
    expect(result.errorOrNull!.message, contains('ZEN_SYNC'));
    expect(codeOf(result), 'sync.refused_by_build');
    expect(Directory(folder).existsSync(), isFalse);
  });
}
