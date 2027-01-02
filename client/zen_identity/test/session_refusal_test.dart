import 'package:test/test.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_identity/zen_identity.dart';
import 'package:zen_transport/zen_transport.dart' as pb;

pb.ZenTransportError _error(String code) =>
    pb.ZenTransportError(pb.ZenError(code: code, message: 'irrelevant'));

void main() {
  // The same codes AuthResourceTest pins on the server for POST /api/v1/auth/refresh.
  for (final code in ['unauthorized', 'invalid_credentials', 'email_not_confirmed']) {
    test('the server\'s "$code" refuses the session', () {
      expect(isSessionRefused(_error(code)), isTrue);
    });
  }

  for (final code in [
    'network_error',
    'http_error',
    'decode_error',
    'rate_limited',
    'service_unavailable',
    'internal_error',
    'a_code_nobody_knows',
    '',
  ]) {
    test('"$code" is a failure, not a refusal', () {
      expect(isSessionRefused(_error(code)), isFalse);
    });
  }

  test('a repository without ZenClient refuses with ZenUnauthorizedError', () {
    expect(isSessionRefused(const ZenUnauthorizedError('no')), isTrue);
    expect(isSessionRefused(const ZenUnknownError('odd')), isFalse);
  });
}
