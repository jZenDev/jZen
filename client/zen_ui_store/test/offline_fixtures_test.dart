import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:protobuf/well_known_types/google/protobuf/api.pb.dart';

import 'support/conflict_fixture.dart';
import 'support/devices_fixture.dart';

/// The fixtures make conflicts out of edits that two devices made without having seen each other.
/// That holds only if a device is offline between syncs, which `pollEvery: null` does not make it:
/// a running transport syncs the moment a record becomes unsent. These prove that an edit made
/// between syncs reaches no one until its device syncs.
void main() {
  /// Every file under [folder] and how long it is: a device that sent nothing leaves it unchanged.
  Map<String, int> contents(Directory folder) => {
    for (final entity in folder.listSync(recursive: true))
      if (entity is File) entity.path: entity.lengthSync(),
  };

  /// Lets every microtask and every timer a background sync could hang on run, for real.
  Future<void> drain() async {
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
  }

  test('ConflictFixture: an edit between syncs does not reach the other device', () async {
    final fixture = await ConflictFixture.create();
    addTearDown(fixture.dispose);
    final folder = Directory('${fixture.root.path}/cloud');
    final before = contents(folder);

    await fixture.items(fixture.mac).put('2', Api(name: 'Only on the Mac'));
    await drain();

    expect(fixture.mac.unsent, {'items:2'});
    expect(contents(folder), before);
    await fixture.phoneCloud.syncNow();
    await drain();
    expect(fixture.items(fixture.phone).get('2').isSuccess, isFalse);
    expect(contents(folder), before);

    await fixture.macCloud.syncNow();
    expect(fixture.mac.unsent, isEmpty);
    expect(contents(folder), isNot(before));
    expect(fixture.items(fixture.phone).get('2').isSuccess, isFalse);
    await fixture.phoneCloud.syncNow();
    expect(fixture.items(fixture.phone).get('2').dataOrNull?.name, 'Only on the Mac');
  });

  test('DevicesFixture: an edit between syncs does not reach the other device', () async {
    final fixture = await DevicesFixture.create(['Work Mac', 'My iPhone', 'Old iPad']);
    addTearDown(fixture.dispose);
    await fixture.seed(['1']);
    final folder = Directory('${fixture.root.path}/cloud');
    final before = contents(folder);

    await fixture.edit('Work Mac', '1', 'from the Mac');
    await drain();

    expect(fixture['Work Mac'].unsent, {'items:1'});
    expect(contents(folder), before);
    await fixture.sync('My iPhone');
    await fixture.sync('Old iPad');
    await drain();
    for (final other in ['My iPhone', 'Old iPad']) {
      expect(fixture.items(other).get('1').dataOrNull?.version, 'base');
    }
    expect(contents(folder), before);

    await fixture.sync('Work Mac');
    expect(fixture['Work Mac'].unsent, isEmpty);
    expect(contents(folder), isNot(before));
    expect(fixture.items('My iPhone').get('1').dataOrNull?.version, 'base');
    await fixture.sync('My iPhone');
    expect(fixture.items('My iPhone').get('1').dataOrNull?.version, 'from the Mac');
    expect(fixture.items('Old iPad').get('1').dataOrNull?.version, 'base');
  });
}
