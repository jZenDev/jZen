import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_store/zen_store.dart';
import 'package:zen_ui_store/zen_ui_store.dart';

import 'support/conflict_fixture.dart';

final class _Transport implements ZenSyncTransport {
  // Synchronous, so each `set` reaches the banner before the next pump: an async broadcast
  // controller delivers on a microtask that may land after that pump's frame.
  final StreamController<ZenSyncStatus> controller = StreamController.broadcast(sync: true);
  @override
  ZenSyncStatus status = const ZenSyncStatus(ZenSyncState.upToDate);

  void set(ZenSyncStatus next) {
    status = next;
    controller.add(next);
  }

  @override
  Stream<ZenSyncStatus> get statusChanges => controller.stream;
  @override
  Future<void> syncNow() async {}
  @override
  Future<ZenResult<void>> eraseEverywhere() async => const ZenResult.ok(null);
  @override
  Future<void> stop() async {}
}

void main() {
  testWidgets('says nothing while sync works, and why when it stops', (tester) async {
    final transport = _Transport();
    await tester.pumpWidget(
      conflictApp(
        home: Scaffold(body: ZenSyncStatusBanner(transport: transport)),
      ),
    );
    expect(
      find.descendant(of: find.byType(ZenSyncStatusBanner), matching: find.byType(Text)),
      findsNothing,
    );

    transport.set(
      const ZenSyncStatus(ZenSyncState.unavailable, issue: ZenSyncIssue.accountChanged),
    );
    await tester.pump();
    expect(find.textContaining('different iCloud account'), findsOneWidget);

    transport.set(const ZenSyncStatus(ZenSyncState.syncing));
    await tester.pump();
    expect(
      find.descendant(of: find.byType(ZenSyncStatusBanner), matching: find.byType(Text)),
      findsNothing,
    );
  });

  // The words each issue owes the person. Every value has a row, so a new `ZenSyncIssue` without
  // wording fails here instead of reaching the banner's fallback unnoticed.
  final words = <ZenSyncIssue?, String Function(StoreLocalizations)>{
    ZenSyncIssue.noAccount: (m) => m.syncNoAccount,
    ZenSyncIssue.keychainUnavailable: (m) => m.syncKeychainUnavailable,
    ZenSyncIssue.keychainUnreadable: (m) => m.syncKeychainUnreadable,
    ZenSyncIssue.accountChanged: (m) => m.syncAccountChanged,
    ZenSyncIssue.cloudDataDeleted: (m) => m.syncCloudDataDeleted,
    ZenSyncIssue.quotaExceeded: (m) => m.syncQuotaExceeded,
    ZenSyncIssue.unreadableRecords: (m) => m.syncUnreadableRecords,
    ZenSyncIssue.noFolder: (m) => m.syncNoFolder,
    ZenSyncIssue.folderUnreachable: (m) => m.syncFolderUnreachable,
    ZenSyncIssue.accessRevoked: (m) => m.syncAccessRevoked,
    ZenSyncIssue.notPaired: (m) => m.syncNotPaired,
    ZenSyncIssue.newerAppVersion: (m) => m.syncNewerAppVersion,
    ZenSyncIssue.erasedEverywhere: (m) => m.syncErasedEverywhere,
    ZenSyncIssue.keyReplaced: (m) => m.syncKeyReplaced,
    ZenSyncIssue.other: (m) => m.syncOther,
    null: (m) => m.syncOther,
  };

  test('every ZenSyncIssue has wording pinned here', () {
    expect(words.keys.whereType<ZenSyncIssue>().toSet(), ZenSyncIssue.values.toSet());
  });

  for (final tag in ZenLocales.shipped) {
    testWidgets('each issue shows its own words, exactly ($tag)', (tester) async {
      final messages = lookupStoreLocalizations(Locale(tag));
      final transport = _Transport();
      await tester.pumpWidget(
        conflictApp(
          locale: tag,
          home: Scaffold(body: ZenSyncStatusBanner(transport: transport)),
        ),
      );
      final shown = find.descendant(
        of: find.byType(ZenSyncStatusBanner),
        matching: find.byType(Text),
      );

      for (final entry in words.entries) {
        transport.set(ZenSyncStatus(ZenSyncState.unavailable, issue: entry.key));
        await tester.pump();
        final text = tester.widget<Text>(shown).data;
        expect(text, entry.value(messages), reason: '${entry.key?.name ?? 'no issue'} ($tag)');
      }

      // The words are told apart: two issues sharing one text would hide a swapped arm.
      final distinct = {
        for (final entry in words.entries)
          if (entry.key != null) entry.value(messages),
      };
      expect(distinct, hasLength(ZenSyncIssue.values.length));

      for (final state in [ZenSyncState.upToDate, ZenSyncState.syncing, ZenSyncState.off]) {
        transport.set(ZenSyncStatus(state));
        await tester.pump();
        expect(shown, findsNothing, reason: '${state.name} says nothing ($tag)');
      }
    });
  }

  for (final issue in [...ZenSyncIssue.values, null]) {
    testWidgets('every issue has words of its own, legible (${issue?.name ?? 'none'})', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final transport = _Transport()
        ..status = ZenSyncStatus(ZenSyncState.unavailable, issue: issue);
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          conflictApp(
            theme: ThemeData(
              colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal, brightness: brightness),
            ),
            home: Scaffold(body: ZenSyncStatusBanner(transport: transport)),
          ),
        );
        expect(
          find.descendant(of: find.byType(ZenSyncStatusBanner), matching: find.byType(Text)),
          findsOneWidget,
        );
        await expectLater(tester, meetsGuideline(textContrastGuideline));
      }
      handle.dispose();
    });
  }
}
