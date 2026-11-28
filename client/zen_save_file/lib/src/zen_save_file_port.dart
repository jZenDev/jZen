import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

/// The one platform operation behind [zenSaveFile], so a suite can stand in for the plugin and
/// check the capability's rules without a device.
abstract interface class ZenSaveFilePort {
  /// Shows the platform's save surface for [bytes] named [name]. True once written, or on the web
  /// once the download was started; false when the person cancelled (see `zenSaveFile` for Linux);
  /// throws when the platform refused the save.
  Future<bool> save(String name, Uint8List bytes, String mimeType);
}

/// The plugin-backed port: `file_picker`'s save sheet on iOS, Android, macOS, Windows and Linux,
/// and a download on the web. The plugin writes the bytes itself on every one of them, so the
/// application never writes a path of its own.
final class ZenPluginSaveFilePort implements ZenSaveFilePort {
  /// Creates the port.
  const ZenPluginSaveFilePort();

  @override
  Future<bool> save(String name, Uint8List bytes, String mimeType) async {
    final saved = await FilePicker.saveFile(fileName: name, bytes: bytes, mimeType: mimeType);
    // A null answer means "cancelled" everywhere but the web. There the plugin's download mode, the
    // only one asked for here, starts the download and always answers null, and the page is told
    // nothing more about it. `kIsWeb` is a compile-time constant, so each build keeps one branch.
    return kIsWeb || saved != null;
  }
}
