import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zen_store/zen_store.dart';

// The status crosses the channel as a string: Swift writes a `ZenSyncIssue` name and Dart looks it
// up by name, falling back to `other`. A misspelt name in the bridge would therefore not fail
// anywhere; it would quietly show the person the wrong words. This reads the Swift sources, so the
// two sides cannot drift without a red test.
void main() {
  final swift = Directory('darwin/zen_store_cloudkit/Sources')
      .listSync(recursive: true)
      .whereType<File>()
      .where((file) => file.path.endsWith('.swift'))
      .toList();
  final names = ZenSyncIssue.values.map((issue) => issue.name).toSet();

  test('the Swift sources are found', () {
    expect(swift, isNotEmpty);
  });

  test('every issue the bridge reports is a ZenSyncIssue', () {
    final literal = RegExp(r'issue:\s*"(\w+)"');
    final reported = {
      for (final file in swift)
        for (final match in literal.allMatches(file.readAsStringSync())) match.group(1)!,
    };

    expect(reported, isNotEmpty);
    expect(reported.difference(names), isEmpty);
  });

  test('the issue a Keychain failure is reported as is a ZenSyncIssue', () {
    final source = File('darwin/zen_store_cloudkit/Sources/ZenRecordNames/ZenRecordNames.swift')
        .readAsStringSync();
    final match = RegExp(r'var syncIssue: String \{ "(\w+)" \}').firstMatch(source);

    expect(match, isNotNull);
    expect(ZenSyncIssue.values.asNameMap()[match!.group(1)], ZenSyncIssue.keychainUnavailable);
  });
}
