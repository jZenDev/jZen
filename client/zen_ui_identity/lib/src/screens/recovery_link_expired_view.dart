import 'package:material_ui/material_ui.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart' show ZenPageScaffold;

import '../l10n/generated/identity_localizations.dart';
import '../theme/identity_theme_extension.dart';
import '../widgets/identity_button.dart';

/// What the new-password screen becomes once the server no longer accepts the recovery session.
///
/// The server lets a recovery session set a password without the current one only briefly and only
/// once. After that no entry in the form can succeed, so the form is replaced: signing out is the
/// way to the sign-in screen, where a new link is requested.
class RecoveryLinkExpiredView extends StatelessWidget {
  const RecoveryLinkExpiredView({
    super.key,
    required this.theme,
    required this.messages,
    required this.onLogout,
  });

  final IdentityThemeExtension theme;
  final IdentityLocalizations messages;
  final VoidCallback onLogout;

  @override
  Widget build(BuildContext context) {
    return ZenPageScaffold(
      backgroundColor: theme.surfaceColor,
      body: Center(
        child: SingleChildScrollView(
          padding: theme.containerPadding,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // A live region: this replaces the form in place, with no navigation for a screen
                // reader to notice.
                Semantics(
                  container: true,
                  liveRegion: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Semantics(
                        header: true,
                        child: Text(
                          messages.recoveryExpiredTitle,
                          style: theme.titleStyle.copyWith(color: theme.brandColor),
                          textAlign: TextAlign.center,
                        ),
                      ),
                      SizedBox(height: theme.spacing),
                      Text(
                        messages.recoveryExpiredBody,
                        style: theme.subtitleStyle,
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
                SizedBox(height: theme.spacing * 2),
                IdentityButton(text: messages.logoutButton, onPressed: onLogout),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
