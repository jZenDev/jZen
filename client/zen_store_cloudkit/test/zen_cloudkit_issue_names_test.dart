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

  test('the issues a Keychain failure is reported as are ZenSyncIssue names', () {
    final source = File('darwin/zen_store_cloudkit/Sources/ZenRecordNames/ZenRecordNames.swift')
        .readAsStringSync();
    final body = RegExp(r'var syncIssue: String \{([^}]*\{[^}]*\}[^}]*)\}').firstMatch(source);
    expect(body, isNotNull);
    final issues = RegExp(r'"(\w+)"').allMatches(body!.group(1)!).map((m) => m.group(1)!).toSet();

    expect(issues, containsAll(['keychainUnreadable', 'other']));
    expect(issues.difference(names), isEmpty);
  });

  test('the bridge reports a Keychain failure by the issue the error names', () {
    // The bridge links Flutter and no test drives it, so its use of `syncIssue` is read from source.
    final bridge = File('darwin/zen_store_cloudkit/Sources/zen_store_cloudkit/ZenCloudKitBridge.swift')
        .readAsStringSync();

    expect(bridge, contains('ZenRecordNamesError)?.syncIssue'));
  });
}
