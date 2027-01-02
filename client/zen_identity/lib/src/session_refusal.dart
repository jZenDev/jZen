import 'package:zen_core/zen_core.dart';
import 'package:zen_transport/zen_transport.dart' show ZenTransportError;

/// The codes `POST /api/v1/auth/refresh` answers 401 with (`IdentityService.refresh` on the server).
///
/// The server also answers `unauthorized` to a provider error it does not recognise, so a 401 is the
/// server's decision about the session, not proof that the provider rejected this very token.
const Set<String> _refusalCodes = {'unauthorized', 'invalid_credentials', 'email_not_confirmed'};

/// Whether [error], returned by `IdentityRepository.refreshSession()`, means that the server
/// refused the session, as opposed to the renewal having merely failed.
///
/// Only a refusal ends a session. After anything else the refresh token may still be good, and
/// deleting it would sign a person out because of a lift, a plane or a server restart:
///
/// - no connection, a timeout, a 5xx: nobody judged the token;
/// - 429: the server declined to look at it yet;
/// - an answer that is not the server's own `ZenError` (a captive portal, a proxy's error page):
///   it came from something that cannot judge the token, whatever its HTTP status.
///
/// So an unknown error counts as a failure, not as a refusal. The cost of being wrong that way is
/// one more refused renewal; the other way, it is the session.
///
/// [ZenUnauthorizedError] counts too, for a repository that is not built on `ZenClient`.
bool isSessionRefused(ZenError error) => switch (error) {
  ZenUnauthorizedError() => true,
  ZenTransportError(:final zenError) => _refusalCodes.contains(zenError.code),
  _ => false,
};
