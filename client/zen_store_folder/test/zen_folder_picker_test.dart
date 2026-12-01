import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_store_folder/zen_store_folder.dart';
import 'package:zen_store_shared_folder/zen_store_shared_folder.dart';

void main() {
  // Android restores a Storage Access Framework tree URI; everywhere else the reference is a path.
  const pathOnly = zenIsAndroid ? 'a path reached with dart:io is not how Android restores' : false;
  const safOnly = zenIsAndroid ? false : 'a tree URI is how only Android restores';

  test('a desktop folder is restored from its path and reached with dart:io', () async {
    final dir = await Directory.systemTemp.createTemp('zen_folder_picker');
    addTearDown(() => dir.delete(recursive: true));
    final choice = ZenFolderPicker.restore(dir.path);
    expect(choice.reference, dir.path);
    expect(choice.label, dir.path);
    expect(await choice.access.check(), ZenFolderState.ready);
  }, skip: pathOnly);

  test('a folder that is gone is unreachable, not ready', () async {
    final choice = ZenFolderPicker.restore('${Directory.systemTemp.path}/zen_gone_folder');
    expect(await choice.access.check(), ZenFolderState.unreachable);
  }, skip: pathOnly);

  test('an Android folder is restored from its tree URI and labelled by its path', () {
    const uri = 'content://com.android.externalstorage.documents/tree/primary%3ADocuments%2FSync';
    final choice = ZenFolderPicker.restore(uri);
    expect(choice.reference, uri);
    expect(choice.label, 'Documents/Sync');
    expect(choice.access, isA<ZenSafFolderAccess>());
  }, skip: safOnly);
}
