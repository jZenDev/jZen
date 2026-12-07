import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_identity/zen_identity.dart';
import 'package:zen_ui_identity/zen_ui_identity.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart' show ZenButton;

import '../support/a11y.dart';
import '../support/localized_app.dart';

/// A recovery link that signs in, followed by whatever the server says to the new password.
class _RecoveryRepo extends Fake implements IdentityRepository {
  _RecoveryRepo(this.setPasswordResult);

  final ZenResult<void> setPasswordResult;
  int logouts = 0;

  @override
  Future<ZenResult<IdentityContract>> confirmEmailLink({
    required String tokenHash,
    required String type,
  }) async => const ZenResult.ok(
    IdentityContract(
      id: 'u1',
      lifecycle: IdentityLifecycleContract(state: 'active'),
      authority: AuthorityContract(roles: ['user']),
      createdAt: 1,
      emailVerified: true,
    ),
  );

  @override
  Future<ZenResult<void>> setPassword({required String password, String? currentPassword}) async =>
      setPasswordResult;

  @override
  Future<ZenResult<void>> logout() async {
    logouts++;
    return const ZenResult.ok(null);
  }
}

const _refused = ZenResult<void>.err(
  ZenValidationError(
    'Please confirm your current password.',
    internalData: {'code': 'current_password_required'},
  ),
);

/// Routes the way an application does: signed out, behind the recovery gate, or in the app.
class _Root extends ConsumerWidget {
  const _Root();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ref
        .watch(identitySessionStoreProvider)
        .when(
          loading: () => const SizedBox(),
          error: (error, _) => Text('$error'),
          data: (identity) {
            if (identity == null) return const Text('signed out');
            if (ref.watch(passwordResetRequiredProvider)) return const SetPasswordScreen();
            return const Text('in the app');
          },
        );
  }
}

Future<ProviderContainer> _pump(
  WidgetTester tester,
  _RecoveryRepo repo, {
  String locale = ZenLocales.en,
  ThemeData? theme,
}) async {
  final container = ProviderContainer(
    overrides: [
      identityRepositoryProvider.overrideWithValue(repo),
      authLinkProvider.overrideWithValue(
        ZenAuthLink.parse(Uri.parse('https://app.example.com/?token_hash=h&type=recovery')),
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: localizedApp(home: const _Root(), locale: locale, theme: theme),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

Future<void> _submitPassword(WidgetTester tester) async {
  await tester.enterText(find.byType(EditableText).first, 'new-password');
  await tester.enterText(find.byType(EditableText).last, 'new-password');
  await tester.tap(find.byType(ZenButton));
  await tester.pumpAndSettle();
}

void main() {
  for (final locale in ZenLocales.shipped) {
    testWidgets('a refused recovery replaces the form with the way out ($locale)', (tester) async {
      final messages = await identityMessages(locale);
      await _pump(tester, _RecoveryRepo(_refused), locale: locale);

      await _submitPassword(tester);

      expect(find.text(messages.recoveryExpiredTitle), findsOneWidget);
      expect(find.text(messages.recoveryExpiredBody), findsOneWidget);
      expect(find.byType(EditableText), findsNothing);
      expect(find.text(messages.errorValidation), findsNothing);
      expect(find.widgetWithText(ZenButton, messages.logoutButton), findsOneWidget);
    });
  }

  testWidgets('logging out leaves the screen and lowers the recovery gate', (tester) async {
    final repo = _RecoveryRepo(_refused);
    final container = await _pump(tester, repo);
    await _submitPassword(tester);

    await tester.tap(find.text('Log Out'));
    await tester.pumpAndSettle();

    expect(repo.logouts, 1);
    expect(find.text('signed out'), findsOneWidget);
    expect(container.read(passwordResetRequiredProvider), isFalse);
  });

  testWidgets('any other refusal keeps the form for another try', (tester) async {
    await _pump(
      tester,
      _RecoveryRepo(
        const ZenResult.err(
          ZenValidationError('Weak password.', internalData: {'code': 'weak_password'}),
        ),
      ),
    );

    await _submitPassword(tester);

    expect(find.text('Validation failed. Please check your input.'), findsOneWidget);
    expect(find.byType(EditableText), findsNWidgets(2));
    expect(find.text('This recovery link is no longer valid'), findsNothing);
  });

  group('the refused recovery, for assistive technology', () {
    testWidgets('is announced when it replaces the form, with a heading and a button', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await _pump(tester, _RecoveryRepo(_refused));
      await _submitPassword(tester);

      final title = tester.getSemantics(find.text('This recovery link is no longer valid'));
      expect(title.flagsCollection.isHeader, isTrue);

      expect(
        find.ancestor(
          of: find.text('This recovery link is no longer valid'),
          matching: find.byWidgetPredicate(
            (widget) => widget is Semantics && widget.properties.liveRegion == true,
          ),
        ),
        findsOneWidget,
      );

      final button = tester.getSemantics(find.bySemanticsLabel('Log Out'));
      expect(button.flagsCollection.isButton, isTrue);

      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(
        tester,
        meetsGuideline(zenIsApplePlatform ? iOSTapTargetGuideline : androidTapTargetGuideline),
      );
      semantics.dispose();
    });

    for (final entry in auditThemes.entries) {
      testWidgets('meets AA text contrast (${entry.key})', (tester) async {
        final semantics = tester.ensureSemantics();
        await _pump(tester, _RecoveryRepo(_refused), theme: entry.value);
        await _submitPassword(tester);

        await expectLater(tester, meetsGuideline(textContrastGuideline));
        semantics.dispose();
      });
    }
  });
}
