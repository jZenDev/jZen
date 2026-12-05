import 'package:zen_core/zen_core.dart';

/// Why `ZenSync.start` (or the transport behind it) did not start syncing: the closed set of
/// strings a failure carries in `ZenError.internalData['code']`.
///
/// An application words each code itself, in its own languages, and never shows `ZenError.message`
/// (English text meant for a developer). The set is closed: a failure of a start carries exactly
/// one of these, and a new cause is a new constant here, not a free string at the throw site. The
/// codes live in `zen_store` because every transport (`ZenFolderCloud`, `zen_store_shared_folder`,
/// `zen_store_cloudkit`) depends on it and none on another.
///
/// A new code is a new constant here, in [all], and a new row in the table on `ZenSync.start`.
///
/// A cause that arises while sync runs, such as no iCloud account, is not a start failure: sync
/// starts and `ZenSyncTransport.status` says why it waits (`ZenSyncIssue`).
abstract final class ZenSyncStartCode {
  /// This build can never sync: the web, an unknown `ZEN_PLATFORM`, `ZEN_SYNC=cloudkit` off Apple,
  /// a release build that carries `ZEN_SYNC`, or `ZEN_SYNC=folder` without `ZEN_SYNC_FOLDER`.
  /// Nothing the person does helps; a different build does.
  static const String refusedByBuild = 'sync.refused_by_build';

  /// The shared-folder transport was started without `sharedFolder`, how the folder the person
  /// chose is reached. The person has not chosen one yet, or the application has lost the choice.
  static const String needsFolder = 'sync.needs_folder';

  /// The stored sync key is not 32 bytes: it is damaged. The device has to be paired again.
  static const String keyInvalid = 'sync.key_invalid';

  /// The app is not signed for CloudKit or for the container it names: no CloudKit capability, a
  /// container that is not among the app's, or no application identifier. A build problem on
  /// Apple platforms (ADR-090), not one the person can fix.
  static const String cloudKitNotEntitled = 'sync.cloudkit_not_entitled';

  /// The chosen transport cannot run here and none of the above says why: CloudKit without its
  /// plugin on this host, the platform refusing the start for another reason, or a development
  /// sync folder that cannot be created. Retrying does not help on its own; an application words it as
  /// 'sync is not available on this device or build'.
  static const String unavailable = 'sync.unavailable';

  /// Every code, for a test that asserts the set stays closed and for an application that maps
  /// them exhaustively.
  static const Set<String> all = {
    refusedByBuild,
    needsFolder,
    keyInvalid,
    cloudKitNotEntitled,
    unavailable,
  };

  /// The code [error] carries, or null when it is not one of a start failure.
  static String? of(ZenError error) {
    final code = error.internalData?['code'];
    return code is String && all.contains(code) ? code : null;
  }
}
