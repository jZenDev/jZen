import 'package:email_validator/email_validator.dart';
import 'package:protobuf/protobuf.dart' show GeneratedMessage;
import 'package:zen_core/zen_core.dart';
import 'package:zen_transport/zen_transport.dart' as pb;

import 'identity_contracts.dart';
import 'zen_identity_config.dart';

/// A Supabase-backed [IdentityRepository].
///
/// It implements the declared [IdentityRepository] interface exactly (`getCurrentIdentity`,
/// `loginWithEmail`, `registerWithEmail`, `restorePassword`, `logout`), so the UI packages can
/// depend on the contract alone. The one thing beside it is [pb.ZenSessionRecovery], which is for
/// the clients sharing its session and not for the UI. It is backed by the zen-identity
/// Supabase endpoints, called through zen_transport's dual-mode [pb.ZenClient] with typed proto
/// messages; the wire format (JSON or Protobuf) is chosen compile-time by the transport layer.
///
/// The session lives in httpOnly cookies the server sets and SmallRye JWT reads; on the web
/// the browser attaches them automatically. (Native cookie persistence is a transport concern
/// addressed by zen_demo in ROADMAP step 4; it does not affect this repository's contract.)
///
/// **Every client on the same session client takes its `recoverSession` from this repository**,
/// its own client included (`recoverSession: () => identityRepository`). Each sign-in and sign-out
/// passes through here, so it is the one place that knows whose session a refused request was sent
/// in. An application that signs people in some other way must supply its own
/// [pb.ZenSessionRecovery]; with this one, its requests would not be sent again after a 401.
class SupabaseIdentityRepository implements IdentityRepository, pb.ZenSessionRecovery {
  /// Creates a repository. [client] is injectable for tests; by default it targets the
  /// compile-time [zenApiUrl].
  SupabaseIdentityRepository({pb.ZenClient? client})
    : _client = client ?? pb.ZenClient(baseUrl: zenApiUrl);

  final pb.ZenClient _client;

  /// The session the server last confirmed, or null when nobody is known to be signed in.
  _SignedInSession? _session;

  /// Sign-ins and sign-outs sent and not answered yet.
  int _changesInFlight = 0;

  /// Counts the sign-ins and sign-outs that took effect, so an identity asked for before one and
  /// answered after it is recognised as out of date.
  int _changesDone = 0;

  static const String _login = '/api/v1/auth/login';
  static const String _register = '/api/v1/auth/register';
  static const String _restorePassword = '/api/v1/auth/restore-password';
  static const String _exchange = '/api/v1/auth/session';
  static const String _confirm = '/api/v1/auth/confirm';
  static const String _password = '/api/v1/auth/password';
  static const String _language = '/api/v1/auth/language';
  static const String _refresh = '/api/v1/auth/refresh';
  static const String _logout = '/api/v1/auth/logout';
  static const String _identity = '/api/v1/auth/identity';

  @override
  Object? get currentSession => _changesInFlight > 0 ? null : _session;

  @override
  Future<bool> renewSession() async {
    final session = _session;
    final changesBefore = _changesDone;
    final result = await _client.post(pb.Identity.new, _refresh);
    return result.fold((identity) {
      if (session != null && identity.id == session.userId) return true;
      // The cookies turned out to be somebody else's, though nobody signed in through this
      // repository: on the web another tab can do that. Whoever is on screen here is not that
      // person, so nothing may be sent again until the application asks who is signed in.
      if (changesBefore == _changesDone) _session = null;
      return false;
    }, (_) => false);
  }

  /// Runs a request that replaces or ends the session, and records what it did.
  ///
  /// [userIdAfter] names the person signed in once it has succeeded, or null for nobody.
  /// [changesSession] is false for a success that left the cookies alone. A failure changes
  /// nothing.
  Future<ZenResult<pb.Identity>> _changeSession(
    Future<ZenResult<pb.Identity>> Function() request, {
    required String? Function(pb.Identity identity) userIdAfter,
    bool Function(pb.Identity identity)? changesSession,
  }) async {
    _changesInFlight++;
    try {
      final result = await request();
      final identity = result.dataOrNull;
      if (identity != null && (changesSession?.call(identity) ?? true)) {
        _changesDone++;
        _recordSession(userIdAfter(identity));
      }
      return result;
    } finally {
      _changesInFlight--;
    }
  }

  /// Makes [userId] the signed-in person, keeping the session they already have if it is theirs.
  void _recordSession(String? userId) {
    if (userId == null || userId.isEmpty) {
      _session = null;
    } else if (_session?.userId != userId) {
      _session = _SignedInSession(userId);
    }
  }

  @override
  Future<ZenResult<IdentityContract?>> getCurrentIdentity() async {
    final changesBefore = _changesDone;
    final result = await _client.get(pb.Identity.new, _identity);
    return result.fold((identity) {
      // A 204 (anonymous) decodes to an empty Identity; an empty id means "no session". It does
      // not end the one recorded here: an expired access token gets the same answer, and the
      // refresh token behind it can still renew that session.
      if (identity.id.isEmpty) return const ZenResult.ok(null);
      if (changesBefore == _changesDone) _recordSession(identity.id);
      return ZenResult.ok(_toContract(identity));
    }, (error) => ZenResult.err(error));
  }

  @override
  Future<ZenResult<IdentityContract>> loginWithEmail({
    required String email,
    required String password,
  }) {
    return _authenticate(
      email: email,
      path: _login,
      body: pb.LoginRequest(email: email, password: password),
    );
  }

  @override
  Future<ZenResult<IdentityContract>> registerWithEmail({
    required String email,
    required String password,
  }) {
    return _authenticate(
      email: email,
      path: _register,
      // The build says where its confirmation link should come back to. Empty (every web build)
      // leaves the choice to the server, which is the only sensible default: a web client is
      // reachable at the origin that served it, and the server already knows that address.
      body: pb.RegisterRequest(email: email, password: password, redirectUri: zenAuthRedirectUri),
      // Unverified means the account waits for its confirmation email: the server sent no cookies,
      // so whoever was signed in still is.
      changesSession: (identity) => identity.emailVerified,
    );
  }

  @override
  Future<ZenResult<void>> restorePassword({required String email}) async {
    if (!EmailValidator.validate(email)) {
      return const ZenResult.err(ZenValidationError('Invalid email address'));
    }
    final result = await _client.post(
      pb.Identity.new,
      _restorePassword,
      body: pb.RestorePasswordRequest(email: email, redirectUri: zenAuthRedirectUri),
    );
    return result.fold((_) => const ZenResult<void>.ok(null), ZenResult<void>.err);
  }

  @override
  Future<ZenResult<IdentityContract>> exchangeLinkSession({
    required String accessToken,
    String? refreshToken,
  }) async {
    // No local inspection of the token: this repository does not decode it, check its expiry, or
    // decide whether it looks plausible. It came from a URL, so only the backend's check against
    // the identity provider means anything, and a second opinion here would only be one more place
    // to be wrong.
    final result = await _changeSession(
      () => _client.post(
        pb.Identity.new,
        _exchange,
        body: pb.SessionExchangeRequest(accessToken: accessToken, refreshToken: refreshToken ?? ''),
      ),
      userIdAfter: (identity) => identity.id,
    );
    return result.fold(
      (identity) => ZenResult.ok(_toContract(identity)),
      (error) => ZenResult.err(error),
    );
  }

  @override
  Future<ZenResult<IdentityContract>> confirmEmailLink({
    required String tokenHash,
    required String type,
  }) async {
    final result = await _changeSession(
      () => _client.post(
        pb.Identity.new,
        _confirm,
        body: pb.AuthConfirmRequest(tokenHash: tokenHash, type: type),
        // A 401 is the provider's definitive answer that this one-time hash was rejected. The
        // ordinary session refresh/replay path could spend it again after that response.
        recoverSessionOn401: false,
      ),
      userIdAfter: (identity) => identity.id,
    );
    return result.fold(
      (identity) => ZenResult.ok(_toContract(identity)),
      (error) => ZenResult.err(error),
    );
  }

  @override
  Future<ZenResult<void>> setPassword({required String password, String? currentPassword}) async {
    // The generated setter marks a field present the moment it is assigned, even to "" - so the
    // constructor argument is used only when there is a value to send. Passing currentPassword: ''
    // for the recovery path would serialize an explicit empty string, which the server cannot tell
    // apart from a caller who forgot to send it.
    final body = pb.SetPasswordRequest(password: password);
    if (currentPassword != null) {
      body.currentPassword = currentPassword;
    }
    final result = await _client.post(pb.Identity.new, _password, body: body);
    return result.fold((_) => const ZenResult<void>.ok(null), ZenResult<void>.err);
  }

  @override
  Future<ZenResult<void>> setLanguage(String language) async {
    final result = await _client.put(
      pb.Identity.new,
      _language,
      body: pb.SetLanguageRequest(language: language),
    );
    return result.fold((_) => const ZenResult<void>.ok(null), ZenResult<void>.err);
  }

  @override
  Future<ZenResult<IdentityContract>> refreshSession() async {
    final changesBefore = _changesDone;
    final result = await _client.post(pb.Identity.new, _refresh);
    return result.fold((identity) {
      // A launch resumes its session here, so this is where a resumed session becomes known.
      if (changesBefore == _changesDone) _recordSession(identity.id);
      return ZenResult.ok(_toContract(identity));
    }, (error) => ZenResult.err(error));
  }

  @override
  Future<ZenResult<void>> logout() async {
    final result = await _changeSession(
      () => _client.post(pb.Identity.new, _logout),
      userIdAfter: (_) => null,
    );
    return result.fold((_) => const ZenResult<void>.ok(null), ZenResult<void>.err);
  }

  /// Shared login/register path: validate the email, POST the typed [body], map the reply.
  Future<ZenResult<IdentityContract>> _authenticate({
    required String email,
    required String path,
    required GeneratedMessage body,
    bool Function(pb.Identity identity)? changesSession,
  }) async {
    if (!EmailValidator.validate(email)) {
      return const ZenResult.err(ZenValidationError('Invalid email address'));
    }
    final result = await _changeSession(
      () => _client.post(pb.Identity.new, path, body: body),
      userIdAfter: (identity) => identity.id,
      changesSession: changesSession,
    );
    return result.fold(
      (identity) => ZenResult.ok(_toContract(identity)),
      (error) => ZenResult.err(error),
    );
  }

  /// Maps the wire [pb.Identity] proto to the transport-agnostic [IdentityContract].
  IdentityContract _toContract(pb.Identity identity) => IdentityContract(
    id: identity.id,
    lifecycle: IdentityLifecycleContract(
      state: identity.lifecycleState.isEmpty ? 'active' : identity.lifecycleState,
      reason: identity.lifecycleReason.isEmpty ? null : identity.lifecycleReason,
    ),
    authority: AuthorityContract(
      roles: identity.roles.toList(),
      capabilities: identity.capabilities.toList(),
    ),
    createdAt: identity.createdAtMs.toInt(),
    emailVerified: identity.emailVerified,
  );
}

/// One person's signed-in session, from sign-in to sign-out, through every renewal between.
///
/// Compared by identity on purpose: the same person signing in again after somebody else is a new
/// session, and a request left over from the old one is not theirs to repeat.
class _SignedInSession {
  _SignedInSession(this.userId);

  final String userId;
}
