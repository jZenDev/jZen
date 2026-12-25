import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../l10n/generated/local_localizations.dart';
import 'scanner_error.dart';

/// A camera view that hands over the text of each QR code it reads.
///
/// The camera reports the same code for as long as it is in view, so a text is handed over once:
/// the screen that receives it would otherwise try a refused code again several times a second.
class PairingScanner extends StatefulWidget {
  final ValueChanged<String> onCode;

  const PairingScanner({super.key, required this.onCode});

  @override
  State<PairingScanner> createState() => _PairingScannerState();
}

class _PairingScannerState extends State<PairingScanner> {
  String? _seen;

  void _detected(BarcodeCapture capture) {
    for (final barcode in capture.barcodes) {
      final text = barcode.rawValue;
      if (text == null || text == _seen) continue;
      _seen = text;
      widget.onCode(text);
      return;
    }
  }

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    label: LocalDemoLocalizations.of(context).scannerLabel,
    child: MobileScanner(
      onDetect: _detected,
      errorBuilder: (context, error) => ScannerError(error: error),
    ),
  );
}
