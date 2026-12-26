import 'package:flutter/foundation.dart';
import 'package:zen_ui_store/zen_ui_store.dart';

import '../widgets/pairing_scanner.dart';

/// The camera that reads a pairing code, or null where the build has none to offer (ADR-077).
///
/// `mobile_scanner` has no Windows or Linux implementation, so those devices type the code.
ZenQrScannerBuilder? pairingScanner(TargetPlatform platform) => switch (platform) {
  TargetPlatform.android ||
  TargetPlatform.iOS ||
  TargetPlatform.macOS => (context, onCode) => PairingScanner(onCode: onCode),
  _ => null,
};
