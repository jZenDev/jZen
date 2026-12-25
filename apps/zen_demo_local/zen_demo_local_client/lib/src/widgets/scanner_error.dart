import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../l10n/generated/local_localizations.dart';

/// Why the camera shows nothing. The typed field stays one button away.
class ScannerError extends StatelessWidget {
  final MobileScannerException error;

  const ScannerError({super.key, required this.error});

  @override
  Widget build(BuildContext context) {
    final messages = LocalDemoLocalizations.of(context);
    final theme = Theme.of(context);
    final text = error.errorCode == MobileScannerErrorCode.permissionDenied
        ? messages.scannerDenied
        : messages.scannerFailed(error.errorDetails?.message ?? error.errorCode.name);
    return Center(
      child: SingleChildScrollView(
        child: Semantics(
          liveRegion: true,
          child: Text(
            text,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.error),
          ),
        ),
      ),
    );
  }
}
