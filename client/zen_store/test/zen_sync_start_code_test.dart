import 'dart:io';

import 'package:test/test.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_store/zen_store.dart';

final List<int> key = List.generate(32, (i) => i);

void main() {
  late Directory root;

  setUp(() async => root = await Directory.systemTemp.createTemp('zen_sync_start_code_test'));
  tearDown(() async => root.delete(recursive: true));

  test('the set is closed, and every code is in the sync. namespace', () {
    expect(ZenSyncStartCode.all, {
      'sync.refused_by_build',
      'sync.needs_folder',
      'sync.key_invalid',
      'sync.cloudkit_not_entitled',
      'sync.unavailable',
    });
  });

  test('of reads a start failure\'s code and nothing else', () {
    expect(
      ZenSyncStartCode.of(
        const ZenValidationError('x', internalData: {'code': ZenSyncStartCode.keyInvalid}),
      ),
      'sync.key_invalid',
    );
    expect(ZenSyncStartCode.of(const ZenValidationError('x')), isNull);
    expect(ZenSyncStartCode.of(const ZenValidationError('x', internalData: {'code': 7})), isNull);
    expect(
      ZenSyncStartCode.of(
        const ZenValidationError('x', internalData: {'code': 'invalid_credentials'}),
      ),
      isNull,
    );
  });

  test('ZenFolderCloud in a folder that cannot be created fails as sync.unavailable', () async {
    final store = (await ZenStore.open(
      Directory('${root.path}/store'),
      deviceName: 'a',
      key: key,
    )).dataOrNull!;
    addTearDown(store.close);
    final blocker = File('${root.path}/a-file')..writeAsStringSync('not a directory');

    final result = await ZenFolderCloud.start(store, Directory('${blocker.path}/cloud'));

    expect(result.errorOrNull, isA<ZenStorageError>());
    expect(result.errorOrNull!.internalData?['code'], ZenSyncStartCode.unavailable);
  });
}
