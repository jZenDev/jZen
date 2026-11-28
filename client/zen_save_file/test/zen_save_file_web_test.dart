@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:file_picker_web/file_picker_web.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_web_plugins/flutter_web_plugins.dart';
import 'package:web/web.dart';
import 'package:zen_save_file/zen_save_file.dart';

/// What the page handed to the browser: the name on the download link and the bytes behind it.
typedef _Download = ({String name, Future<List<int>> bytes});

Future<List<int>> _read(String url) async {
  final response = await window.fetch(url.toJS).toDart;
  final buffer = await response.arrayBuffer().toDart;
  return buffer.toDart.asUint8List();
}

// The real port over the real web plugin: only the browser's last step, the click that starts the
// download, is caught, so a run leaves no file on the machine. A fake `ZenSaveFilePort` cannot see
// what the plugin answers on the web, which is what these tests are about.
void main() {
  final prototype = globalContext
      .getProperty<JSObject>('HTMLAnchorElement'.toJS)
      .getProperty<JSObject>('prototype'.toJS);
  final downloads = <_Download>[];

  setUpAll(() => FilePickerWeb.registerWith(webPluginRegistrar));

  setUp(() {
    downloads.clear();
    // `click` is inherited from HTMLElement: an own property shadows it, and removing it restores it.
    prototype.setProperty(
      'click'.toJS,
      ((HTMLAnchorElement anchor) {
        // The blob URL is read now because the plugin revokes it as soon as `click` returns.
        downloads.add((name: anchor.download, bytes: _read(anchor.href)));
      }).toJSCaptureThis,
    );
  });
  tearDown(() => prototype.delete('click'.toJS));

  final bytes = Uint8List.fromList([1, 2, 3, 250, 0, 7]);

  test('a started download answers true', () async {
    final saved = await zenSaveFile('export.json', bytes, mimeType: 'application/json');

    expect(downloads, hasLength(1));
    expect(downloads.single.name, 'export.json');
    expect(await downloads.single.bytes, bytes);
    expect(saved, isTrue);
  });

  // The web plugin refuses a name with no extension, before it starts anything.
  test('a save the browser plugin refuses throws, and starts no download', () async {
    await expectLater(
      zenSaveFile('export', bytes),
      throwsA(isA<ZenSaveFileError>().having((e) => e.message, 'message', contains('extension'))),
    );
    expect(downloads, isEmpty);
  });
}
