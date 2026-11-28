@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:file_picker_platform_interface/file_picker_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zen_save_file/zen_save_file.dart';

/// A native save sheet under the plugin: it answers where it saved, or null for a cancel.
final class _SaveSheet extends FilePickerPlatform {
  Uri? answer;

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    Function(FilePickerStatus)? onFileSaving,
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => answer;
}

// The real port off the web, where the plugin's answer decides the result. The web, which answers
// null either way, is `zen_save_file_web_test.dart`.
void main() {
  late _SaveSheet sheet;

  setUp(() => FilePickerPlatform.instance = sheet = _SaveSheet());

  final bytes = Uint8List.fromList([1, 2, 3]);

  test('a saved location answers true', () async {
    sheet.answer = Uri.file('/chosen/export.json');

    expect(await zenSaveFile('export.json', bytes), isTrue);
  });

  test('no location is a cancel and answers false', () async {
    sheet.answer = null;

    expect(await zenSaveFile('export.json', bytes), isFalse);
  });
}
