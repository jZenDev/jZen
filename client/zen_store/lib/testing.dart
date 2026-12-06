/// Test support for code that syncs through a `ZenSyncTransport`. Import it from a test, never
/// from library source: `task verify:boundaries` fails if a `lib/` depends on it, so nothing in a
/// release build refers to it.
///
/// - [ZenOfflineTransport]: a transport that is online only inside an explicit sync, so a test can
///   say that a device is offline and be right.
library;

export 'src/zen_offline_transport.dart';
