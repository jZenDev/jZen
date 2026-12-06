import 'dart:async';

import 'package:zen_core/zen_core.dart';

import 'zen_storage_error.dart';
import 'zen_sync_transport.dart';

/// For tests: a transport that is online only inside [syncNow] and [eraseEverywhere]. Each opens the
/// real transport, runs it, and stops it, so a device is offline in between because nothing is
/// running.
///
/// A real transport cannot be made offline by configuration. `pollEvery: null` switches off
/// polling and nothing else; the transport still listens to the store's `unsentChanges` and syncs
/// the moment a record becomes unsent. A test that keeps a transport running and calls it
/// "offline" therefore has writes reach the shared folder in the background, and what the other
/// device sees depends on how those syncs interleave with the test's next step.
///
/// Stopping is what ends the listening (`ZenSyncTransport.stop`: "The store keeps working
/// offline, and its unsent records stay unsent"), so that is what this does.
///
/// One difference a screen can show: [status] is [ZenSyncStatus.off] until the first explicit
/// sync, where a real transport reports at once what is wrong (a shared-folder transport that is
/// not paired says `notPaired` as soon as it starts). So a widget test of the sync line sees no
/// problem here before it syncs; a test of that line uses a transport of its own that reports the
/// status it wants.
///
/// It lives in the library `package:zen_store/testing.dart`. No library source depends on it
/// (`task verify:boundaries` checks), so nothing in a release build refers to it.
final class ZenOfflineTransport implements ZenSyncTransport {
  final Future<ZenResult<ZenSyncTransport>> Function() _open;
  final StreamController<ZenSyncStatus> _changes = StreamController<ZenSyncStatus>.broadcast();
  ZenSyncStatus _status = ZenSyncStatus.off;
  Future<void> _running = Future<void>.value();
  bool _stopped = false;

  /// [open] starts the real transport on the device's store; it is called once per sync.
  ZenOfflineTransport(this._open);

  /// How the last sync ended; [ZenSyncStatus.off] before the first one and after [stop].
  @override
  ZenSyncStatus get status => _status;

  @override
  Stream<ZenSyncStatus> get statusChanges => _changes.stream;

  @override
  Future<void> syncNow() => _once((transport) => transport.syncNow());

  /// Erases everywhere through the real transport, online only for the call.
  ///
  /// A transport that cannot be started is reported as the error it is, as a real one reports an
  /// unreachable shared place, but unlike a real one this does not first erase the store: nothing
  /// is running to do it. A test never reaches that case while its transports start.
  @override
  Future<ZenResult<void>> eraseEverywhere() async {
    const stopped = ZenResult<void>.err(ZenStorageError('The transport is stopped.'));
    if (_stopped) return stopped;
    ZenResult<void>? result;
    try {
      await _once((transport) async => result = await transport.eraseEverywhere());
    } on StateError catch (e) {
      return ZenResult.err(ZenStorageError('$e'));
    }
    // Null only when [stop] ran after this call and before its stretch began, so nothing ran.
    return result ?? stopped;
  }

  @override
  Future<void> stop() async {
    _stopped = true;
    await _running;
    _setStatus(ZenSyncStatus.off);
    await _changes.close();
  }

  /// One online stretch: start, [work], read the status the work left, stop. Stretches never
  /// overlap, as a real transport's syncs never do.
  Future<void> _once(Future<void> Function(ZenSyncTransport transport) work) {
    if (_stopped) return Future.value();
    final run = _running.then((_) async {
      // A stretch queued before [stop] must not open the real transport after it, as a real
      // transport's queued sync returns once stopped.
      if (_stopped) return;
      final started = await _open();
      switch (started) {
        case ZenFailure(:final error):
          _setStatus(
            ZenSyncStatus(
              ZenSyncState.unavailable,
              issue: ZenSyncIssue.other,
              message: error.message,
            ),
          );
          // A test that asked for a sync the transport could not start must not read as done.
          throw StateError('The transport could not be started: ${error.message}');
        case ZenSuccess(:final data):
          try {
            await work(data);
            // What the transport reports once [work] is done: its own queued syncs (the one it
            // starts with, the one a write triggers) may still be running, so this can be one sync
            // behind. [data.stop] below waits for them.
            _setStatus(data.status);
          } finally {
            await data.stop();
          }
      }
    });
    _running = run.catchError((Object _) {});
    return run;
  }

  void _setStatus(ZenSyncStatus status) {
    if (status == _status || _changes.isClosed) return;
    _status = status;
    _changes.add(status);
  }
}
