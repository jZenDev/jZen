@TestOn('vm')
library;

// What a launch does to the stored session when the renewal does not succeed. Nothing between the
// session store and the socket is faked: the real IdentitySessionStore, SupabaseIdentityRepository,
// ZenClient and native session client talk to a live dart:io server, because the defect this
// guards against lay in how a transport failure was read several layers up.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:zen_identity/zen_identity.dart';
import 'package:zen_transport/zen_transport.dart' hide Identity;
import 'package:zen_ui_identity/src/state/identity_repository.dart';
import 'package:zen_ui_identity/src/state/identity_session_store.dart';
import 'package:zen_ui_identity/src/state/session_client_provider.dart';

const _refreshPath = '/api/v1/auth/refresh';
const _refreshCookie = 'zen_refresh_token';

/// The identity routes of a jZen server. [onRefresh] null means "renew the session".
class _Backend {
  _Backend._(this._server) {
    _server.listen(_handle);
  }

  static Future<_Backend> start({int port = 0}) async =>
      _Backend._(await HttpServer.bind(InternetAddress.loopbackIPv4, port));

  final HttpServer _server;
  FutureOr<void> Function(HttpResponse response)? onRefresh;

  /// The refresh cookie each refresh request carried; null for one without it.
  final List<String?> refreshTokens = [];

  int get port => _server.port;

  Future<void> stop() => _server.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    switch (request.uri.path) {
      case _refreshPath:
        final sent = request.cookies.where((c) => c.name == _refreshCookie).firstOrNull?.value;
        refreshTokens.add(sent);
        final answer = onRefresh;
        if (answer != null) {
          await answer(response);
        } else if (sent == null) {
          _zenError(401, 'unauthorized')(response);
        } else {
          response.cookies
            ..add(Cookie('zen_access_token', 'access')..maxAge = 3600)
            ..add(Cookie(_refreshCookie, 'rotated')..maxAge = 604800);
          response.write(jsonEncode({'id': 'alice'}));
        }
      case '/api/v1/auth/login':
        _zenError(401, 'invalid_credentials')(response);
      case '/api/v1/auth/identity':
        response.statusCode = 204;
      default:
        response.statusCode = 404;
    }
    await response.close();
  }
}

void Function(HttpResponse) _zenError(int status, String code) => (response) {
  response
    ..statusCode = status
    ..write(jsonEncode({'code': code, 'message': code}));
};

void Function(HttpResponse) _page(int status) => (response) {
  response
    ..statusCode = status
    ..write('<html>not the jZen server</html>');
};

/// The native client, for an application that gives up on a slow request.
class _ImpatientClient extends ZenSessionClient {
  _ImpatientClient(this._inner);

  final ZenSessionClient _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _inner.send(request).timeout(const Duration(milliseconds: 200));

  @override
  Future<bool> restore() => _inner.restore();

  @override
  void suspend() => _inner.suspend();

  @override
  Future<void> clear() => _inner.clear();

  @override
  void close() => _inner.close();
}

/// One run of the application: everything in memory is new, only the [TokenStore] is shared.
class _Launch {
  _Launch(int port, TokenStore tokens, {bool impatient = false}) {
    final native = createSessionClient(store: tokens);
    session = impatient ? _ImpatientClient(native) : native;
    addTearDown(session.close);

    // The reference application's wiring, renewal on a 401 included.
    late final SupabaseIdentityRepository repository;
    repository = SupabaseIdentityRepository(
      client: ZenClient(
        baseUrl: 'http://127.0.0.1:$port',
        format: ZenTransportFormat.json,
        httpClient: session,
        recoverSession: () async => (await repository.refreshSession()).isSuccess,
      ),
    );
    container = ProviderContainer(
      overrides: [
        identityRepositoryProvider.overrideWithValue(repository),
        sessionClientProvider.overrideWithValue(session),
      ],
    );
    addTearDown(container.dispose);
  }

  late final ZenSessionClient session;
  late final ProviderContainer container;

  Future<Identity?> get identity => container.read(identitySessionStoreProvider.future);
}

void main() {
  late _Backend backend;
  late InMemoryTokenStore tokens;

  setUp(() async {
    backend = await _Backend.start();
    tokens = InMemoryTokenStore();
    await tokens.write(
      jsonEncode({
        'value': 'stored',
        'expires': DateTime.now().toUtc().add(const Duration(days: 6)).toIso8601String(),
      }),
    );
  });

  tearDown(() => backend.stop());

  Future<void> expectNextLaunchResumes() async {
    expect(await tokens.read(), contains('stored'), reason: 'nobody refused this token');
    backend.onRefresh = null;
    expect((await _Launch(backend.port, tokens).identity)?.id.value, 'alice');
    expect(backend.refreshTokens.last, 'stored');
    expect(await tokens.read(), contains('rotated'));
  }

  test('with nothing listening the token stays and the next launch resumes', () async {
    final port = backend.port;
    await backend.stop();

    final launch = _Launch(port, tokens);
    expect(await launch.identity, isNull);
    expect(launch.session.handshakeHeaders(), isEmpty);

    backend = await _Backend.start(port: port);
    await expectNextLaunchResumes();
  });

  test('with a server that never answers the token stays and the next launch resumes', () async {
    final released = Completer<void>();
    backend.onRefresh = (_) => released.future;

    expect(await _Launch(backend.port, tokens, impatient: true).identity, isNull);
    released.complete();

    await expectNextLaunchResumes();
  });

  final failures = <String, void Function(HttpResponse)>{
    '500': _zenError(500, 'internal_error'),
    '503': _zenError(503, 'service_unavailable'),
    '503 with an error page': _page(503),
    '429': _zenError(429, 'rate_limited'),
    // A proxy or a captive portal, which cannot judge the token.
    '401 that is not the server\'s own': _page(401),
  };
  failures.forEach((name, answer) {
    test('on a $name the token stays and the next launch resumes', () async {
      backend.onRefresh = answer;

      final launch = _Launch(backend.port, tokens);
      expect(await launch.identity, isNull);
      expect(launch.session.handshakeHeaders(), isEmpty);

      await expectNextLaunchResumes();
    });
  });

  for (final code in ['unauthorized', 'invalid_credentials']) {
    test('a 401 "$code" deletes the token', () async {
      backend.onRefresh = _zenError(401, code);

      final launch = _Launch(backend.port, tokens);
      expect(await launch.identity, isNull);
      expect(launch.session.handshakeHeaders(), isEmpty);
      expect(await tokens.read(), isNull);
    });
  }

  test('a run that began signed out is not renewed behind the login screen', () async {
    backend.onRefresh = _zenError(503, 'service_unavailable');
    final launch = _Launch(backend.port, tokens);
    expect(await launch.identity, isNull);

    // The server is back, and the person mistypes a password. That 401 makes ZenClient try to
    // renew, which must not find the old session.
    backend
      ..onRefresh = null
      ..refreshTokens.clear();
    final result = await launch.container
        .read(identitySessionStoreProvider.notifier)
        .login('alice@example.com', 'mistyped');

    expect(result.isSuccess, isFalse);
    expect(backend.refreshTokens, [null]);
    expect(launch.session.handshakeHeaders(), isEmpty);
    expect(launch.container.read(identitySessionStoreProvider).value, isNull);

    await expectNextLaunchResumes();
  });
}
