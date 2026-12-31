/// jZen Store - encrypted, offline-first persistence for a jZen Local (serverless) application.
///
/// - [ZenStore]: proto messages by collection and id, AES-256-GCM on disk, readable offline
/// - [ZenCollection]: a typed view of one collection, answering with `ZenResult`
/// - [ZenSnapshot]: a record as a person was shown it, which their edit is written against
/// - [ZenBatch]: writes and deletes across collections that are saved as one, or not at all
/// - [ZenConflict]: edits that cannot both be kept, waiting for a person to choose
/// - [ZenMergePolicy]: a field that merges on its own when two devices record the same intent
/// - [ZenSyncTransport]: what carries records between devices (`zen_store_cloudkit` in release)
/// - [ZenSyncStartCode]: why a transport did not start, as the closed set of codes a failure carries
/// - [ZenPairing]: the code that hands the sync key to a new device, typed or as a QR code
/// - [ZenFolderCloud]: a CloudKit stand-in in a folder, for development without an Apple account
///
/// See docs/architecture/DECISIONS.md ADR-065.
library;

export 'src/zen_batch.dart' show ZenBatch;
export 'src/zen_collection.dart' show ZenCollection;
export 'src/zen_conflict.dart';
export 'src/zen_folder_cloud.dart';
export 'src/zen_merge_policy.dart' show ZenMergePolicy;
export 'src/zen_pairing.dart';
export 'src/zen_proto_fields.dart' show ZenPresence;
export 'src/zen_snapshot.dart';
export 'src/zen_storage_error.dart';
export 'src/zen_store.dart';
export 'src/zen_sync_report.dart';
export 'src/zen_sync_start_code.dart';
export 'src/zen_sync_transport.dart';
