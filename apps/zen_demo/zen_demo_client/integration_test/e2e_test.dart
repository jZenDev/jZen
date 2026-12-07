@TestOn('vm')
@Timeout(Duration(minutes: 2))
library;

// The living end-to-end test stand (ROADMAP step 4). A pure-Dart VM suite (package:test, no
// flutter) so it runs headless and cheap under `dart test` in CI (task test:e2e), yet exercises
// the same zen_transport / SupabaseIdentityRepository code the app uses - including the native
// cookie jar, because the VM is a dart:io platform. No mocks: every call hits the live Quarkus +
// Supabase stack. The base URL is the compile-time zenApiUrl (ZEN_API_URL); pass ZEN_ENV=dev so
// the default codec is JSON.
//
// What it asserts end to end: register + login via Supabase, the session cookie surviving across
// requests (getCurrentIdentity and the auth-gated /demo/profile on a different client sharing the
// jar), a typed round trip in BOTH transport modes, a localized surface (en vs uk), the WebSocket
// echo, an error path returning a ZenError, the authenticated job trigger, password recovery from
// the mailed link, and logout clearing the session.
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:zen_identity/zen_identity.dart';
import 'package:zen_transport/zen_transport.dart';

import 'package:zen_demo_client/src/demo_repository.dart';

void main() {
  // The base URL comes from the ZEN_API_URL environment variable (the Taskfile sets it to the
  // live server). This is a VM test harness, not the shipped client bundle, so reading it at
  // runtime is fine - the compile-time-config rule is about tree-shaking the app bundle, and
  // `dart test` does not forward compile-time defines to the compiled test anyway (so a define
  // for ZEN_API_URL would not reach here). Falls back to zenApiUrl.
  final baseUrl = Platform.environment['ZEN_API_URL'] ?? zenApiUrl;
  final email = 'zen-e2e-${DateTime.now().microsecondsSinceEpoch}@example.com';
  const password = 'secret123';

  late ZenSessionClient session;
  late SupabaseIdentityRepository identity;
  late DemoRepository demo;

  setUpAll(() async {
    session = createSessionClient();
    // Wired exactly as main.dart wires it, including the 401 -> renew -> replay loop: a gate that
    // exercised a differently assembled client would prove less than it appears to.
    Future<bool> recoverSession() async => (await identity.refreshSession()).isSuccess;
    identity = SupabaseIdentityRepository(
      client: ZenClient(baseUrl: baseUrl, httpClient: session, recoverSession: recoverSession),
    );
    demo = DemoRepository(baseUrl: baseUrl, session: session, recoverSession: recoverSession);

    // Register a fresh user; with local Supabase auto-confirm this logs in and sets the cookies.
    final registered = await identity.registerWithEmail(email: email, password: password);
    expect(
      registered.isSuccess,
      isTrue,
      reason: 'register should succeed against the live stack: ${registered.errorOrNull?.message}',
    );
  });

  tearDownAll(() {
    session.close();
  });

  test('the session cookie survives across requests (getCurrentIdentity)', () async {
    final current = await identity.getCurrentIdentity();
    expect(current.isSuccess, isTrue);
    final model = current.dataOrNull;
    expect(model, isNotNull, reason: 'the registration cookie must be resent on native');
    expect(model!.id, isNotEmpty);
  });

  test('the auth-gated demo profile works on a client sharing the jar', () async {
    final profile = await demo.profile();
    expect(
      profile.isSuccess,
      isTrue,
      reason: 'the session cookie must reach /demo/profile: ${profile.errorOrNull?.message}',
    );
    expect(profile.dataOrNull!.email, email);
  });

  test('ping round-trips in JSON mode', () async {
    final result = await demo.ping(format: ZenTransportFormat.json, language: 'en');
    expect(result.isSuccess, isTrue);
    expect(result.dataOrNull!.message, 'Server is alive');
    expect(result.dataOrNull!.timestampMs.toInt(), greaterThan(0));
  });

  test('ping round-trips in Protobuf mode', () async {
    final result = await demo.ping(format: ZenTransportFormat.protobuf, language: 'en');
    expect(result.isSuccess, isTrue);
    expect(result.dataOrNull!.message, 'Server is alive');
  });

  test('the surface is localized (en vs uk)', () async {
    final en = await demo.ping(format: ZenTransportFormat.json, language: 'en');
    final uk = await demo.ping(format: ZenTransportFormat.json, language: 'uk');
    expect(en.dataOrNull!.message, 'Server is alive');
    expect(uk.dataOrNull!.message, isNot(equals(en.dataOrNull!.message)));

    final termsEn = await demo.terms(language: 'en');
    final termsUk = await demo.terms(language: 'uk');
    expect(termsEn.dataOrNull!.content, contains('Terms of Service'));
    expect(termsUk.dataOrNull!.content, contains('Умови використання'));
  });

  test('the WebSocket echoes a message back', () async {
    // Also the proof that the authenticated handshake works on native: DemoWebSocket is
    // @Authenticated, and nothing attaches the session cookie to a dart:io upgrade unless
    // ZenWebSocket is handed the cookie jar's handshakeHeaders(). If that seam breaks, this
    // reads as a closed socket rather than as a wrong echo.
    final socket = demo.connectWebSocket();
    addTearDown(() => socket.close());
    final echoes = socket.responses(WebSocketMessage.new);
    final first = echoes.first;
    socket.send(WebSocketMessage(type: 'message', payload: 'hello-e2e'));
    final reply = await first.timeout(const Duration(seconds: 10));
    expect(reply.type, 'echo');
    expect(reply.payload, 'hello-e2e');
  });

  test('an anonymous WebSocket handshake is refused', () async {
    // The socket used to be the one route into the application that needed no credential at
    // all. It is also the one route the rate limiter cannot police after the upgrade, since the
    // limiter is a JAX-RS filter and the connection leaves JAX-RS behind - so the handshake is
    // where it has to be stopped. An anonymous client has no cookie jar entry to send.
    // A bare dart:io WebSocket rather than ZenWebSocket, deliberately: a refused upgrade errors
    // the WebSocketChannel's stream AND its sink, and the sink's error escapes the test zone as
    // an unhandled async error no matter how the stream's is caught. dart:io's connect() is a
    // single Future with nothing dangling behind it, and the status code is the assertion anyway.
    // The authenticated half of the same seam is covered by the echo test above.
    final wsUrl = Uri.parse(
      baseUrl,
    ).replace(scheme: Uri.parse(baseUrl).scheme == 'https' ? 'wss' : 'ws', path: '/api/v1/demo/ws');

    await expectLater(
      WebSocket.connect(wsUrl.toString()),
      throwsA(
        // Matched on toString rather than .message: dart:io appends the status code there, and
        // the code is the assertion — a socket that failed to open for any other reason would
        // pass a bare isA<WebSocketException> while proving nothing about authentication.
        isA<WebSocketException>().having((e) => e.toString(), 'toString', contains('401')),
      ),
      reason: 'the server must refuse an unauthenticated upgrade rather than serve it',
    );
  });

  test('an anonymous demo profile returns a ZenError', () async {
    final anonSession = createSessionClient();
    addTearDown(anonSession.close);
    final anon = DemoRepository(baseUrl: zenApiUrl, session: anonSession);

    final result = await anon.profile();
    expect(result.isFailure, isTrue);
    expect(result.errorOrNull!.message, isNotEmpty);
  });

  // Guaranteed scheduled work (ROADMAP step 7a). Both halves of the trigger's contract are
  // asserted against the live server, and both stay hermetic: the credential is the local
  // %dev secret, so nothing here needs Cloud Scheduler, GCP, or any real clock to pass.
  group('the job trigger', () {
    final triggerUrl = Uri.parse('$baseUrl/api/v1/jobs/trigger');

    test('refuses a call with no credential', () async {
      final anonymous = http.Client();
      addTearDown(anonymous.close);

      final response = await anonymous.post(triggerUrl);

      // The endpoint is internet-reachable in production (Cloud Run serves the service
      // allow-unauthenticated), and it drives the job that erases personal data.
      expect(response.statusCode, 401);
      expect(response.body, contains('unauthorized'));
    });

    test('runs due jobs when the shared secret is presented', () async {
      final scheduler = http.Client();
      addTearDown(scheduler.close);

      final response = await scheduler.post(
        triggerUrl,
        // Matches %dev.zen.jobs.trigger.token in application.properties.
        headers: {'X-Zen-Job-Token': 'dev-job-trigger-token'},
      );

      expect(response.statusCode, 200);
      final tick = jsonDecode(response.body) as Map<String, dynamic>;
      // A tick always reports itself, whether or not anything happened to be due: this is
      // what makes a run visible after the fact.
      expect(tick['startedAtMs'], isNotNull);
      expect(tick['skippedOverlap'] ?? false, isFalse);
    });
  });

  // An expired access cookie against a real provider-issued session. All three of these answered
  // 401 before SessionCookieAuthenticationMechanism existed, because proactive auth rejected the
  // unverifiable cookie before any route ran — measured on a live server, not inferred.
  //
  // A garbage value stands in for an expired one: to the JWT layer they fail identically, and a
  // genuinely expired Supabase token would mean waiting an hour inside a test.
  group('a session cookie that no longer verifies', () {
    String cookiesWithDeadAccessToken() {
      final jar = session.handshakeHeaders()['cookie'] ?? session.handshakeHeaders()['Cookie'];
      expect(jar, isNotNull, reason: 'the jar must hold the registration cookies');
      return jar!
          .split('; ')
          .map((c) => c.startsWith('zen_access_token=') ? 'zen_access_token=expired.or.garbage' : c)
          .join('; ');
    }

    test('refresh still works, so the seven-day token is reachable', () async {
      // The sharpest of the three. This endpoint exists to be called once the access token has
      // died, and its credential is the refresh cookie — but the dead access cookie travelling
      // beside it used to kill the request first, stranding a session that had six more days.
      final client = http.Client();
      addTearDown(client.close);

      final refreshed = await client.post(
        Uri.parse('$baseUrl/api/v1/auth/refresh'),
        headers: {'Cookie': cookiesWithDeadAccessToken(), 'X-Zen-Transport': 'json'},
      );

      expect(refreshed.statusCode, 200);
      expect(
        refreshed.headers['set-cookie'],
        contains('zen_access_token'),
        reason: 'a successful refresh must re-issue the session cookies',
      );
    });

    test('the identity probe answers anonymous rather than refusing', () async {
      final client = http.Client();
      addTearDown(client.close);

      final probe = await client.get(
        Uri.parse('$baseUrl/api/v1/auth/identity'),
        headers: {'Cookie': cookiesWithDeadAccessToken(), 'X-Zen-Transport': 'json'},
      );

      expect(probe.statusCode, 204);
    });

    test('an authenticated route still refuses, so it fails closed', () async {
      // The other direction, and the one that matters most: reclassifying the failure produces no
      // identity, never an assumed one.
      final client = http.Client();
      addTearDown(client.close);

      final profile = await client.get(
        Uri.parse('$baseUrl/api/v1/demo/profile'),
        headers: {'Cookie': cookiesWithDeadAccessToken(), 'X-Zen-Transport': 'json'},
      );

      expect(profile.statusCode, 401);
    });
  });

  // The only place the CSRF check can be exercised against a session the identity provider
  // actually issued. Everywhere else it is either a unit test of the decision (CsrfFilterTest) or
  // a bean-discovery assertion (CsrfWiringTest): with proactive auth on, a fabricated cookie is
  // refused with a 401 before any JAX-RS filter runs, so only a real session reaches the filter.
  group('the CSRF check', () {
    test('refuses a mutating call that carries the session but a wrong token', () async {
      // What a cross-site page could manage at best. The browser would attach the cookies for it;
      // the same-origin policy stops it reading XSRF-TOKEN, so the header is a guess.
      final attacker = http.Client();
      addTearDown(attacker.close);

      // handshakeHeaders() is the jar's cookies as a `Cookie:` header - the same set a browser
      // would attach on its own, which is what makes this a faithful stand-in for the forgery.
      final forged = await attacker.post(
        Uri.parse('$baseUrl/api/v1/auth/logout'),
        headers: {
          ...session.handshakeHeaders(),
          'X-CSRF-Token': 'not-the-token',
          'X-Zen-Transport': 'json',
        },
      );

      expect(forged.statusCode, 403);
      expect(forged.body, contains('csrf_failed'));

      // And the session it tried to end is still live, which is the actual claim.
      final current = await identity.getCurrentIdentity();
      expect(current.dataOrNull, isNotNull, reason: 'a refused forgery must not end the session');
    });

    test('permits the same call when the client echoes the real token', () async {
      // The client half of the seam, end to end: nothing in the app sets this header by hand -
      // the session client reads XSRF-TOKEN from its own jar and echoes it on every mutating
      // request. A read is never asked for it.
      final profile = await demo.profile();
      expect(profile.isSuccess, isTrue, reason: 'a GET carries no token and must not be refused');
    });
  });

  // Password recovery against the real provider. The claim under test depends on what GoTrue puts
  // in the session it issues for an emailed hash, so no mock can stand in for it: the backend suite
  // would only be asserting its own assumption about the provider back at itself.
  group('password recovery', () {
    // The inbox the local stack delivers auth mail to: supabase/config.toml's port, unless the
    // stack under test was started on another one.
    final inbox = Platform.environment['ZEN_E2E_INBOX_URL'] ?? 'http://127.0.0.1:54324';
    const newPassword = 'recovered-456';

    Future<String> recoveryTokenHash(String address) async {
      for (var attempt = 0; attempt < 50; attempt++) {
        final found = await http.get(
          Uri.parse('$inbox/api/v1/search').replace(queryParameters: {'query': 'to:$address'}),
        );
        final messages = (jsonDecode(found.body) as Map<String, dynamic>)['messages'] as List;
        if (messages.isNotEmpty) {
          final id = (messages.first as Map<String, dynamic>)['ID'] as String;
          final message = await http.get(Uri.parse('$inbox/api/v1/message/$id'));
          final text = (jsonDecode(message.body) as Map<String, dynamic>)['HTML'] as String;
          // The stock template links to /verify?token=<hash>; jZen's names it token_hash.
          final match = RegExp(r'token(?:_hash)?=([A-Za-z0-9_-]+)').firstMatch(text);
          if (match != null) return match.group(1)!;
        }
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      fail('no recovery mail for $address arrived at $inbox');
    }

    SupabaseIdentityRepository repository(ZenTransportFormat format) {
      final jar = createSessionClient();
      addTearDown(jar.close);
      return SupabaseIdentityRepository(
        client: ZenClient(baseUrl: baseUrl, format: format, httpClient: jar),
      );
    }

    for (final format in ZenTransportFormat.values) {
      test('a recovery link sets a new password without the old one (${format.name})', () async {
        final address = 'zen-recovery-${DateTime.now().microsecondsSinceEpoch}@example.com';
        expect(
          (await repository(format).registerWithEmail(email: address, password: password)).isSuccess,
          isTrue,
        );

        final person = repository(format);
        expect((await person.restorePassword(email: address)).isSuccess, isTrue);
        final confirmed = await person.confirmEmailLink(
          tokenHash: await recoveryTokenHash(address),
          type: 'recovery',
        );
        expect(confirmed.isSuccess, isTrue, reason: confirmed.errorOrNull?.message);
        // The permission follows the provider's session, so renewing the access token keeps it.
        expect((await person.refreshSession()).isSuccess, isTrue);

        final changed = await person.setPassword(password: newPassword);
        expect(changed.isSuccess, isTrue, reason: changed.errorOrNull?.message);

        // The session the change re-issued is an ordinary one: the link was good for one change.
        final again = await person.setPassword(password: 'third-789');
        expect(again.errorOrNull?.internalData?['code'], 'current_password_required');

        expect(
          (await repository(format).loginWithEmail(email: address, password: newPassword)).isSuccess,
          isTrue,
        );
        expect(
          (await repository(format).loginWithEmail(email: address, password: password)).isSuccess,
          isFalse,
        );
      });

      test('a password login still has to name the current password (${format.name})', () async {
        final person = repository(format);
        expect((await person.loginWithEmail(email: email, password: password)).isSuccess, isTrue);

        final refused = await person.setPassword(password: newPassword);
        expect(refused.errorOrNull?.internalData?['code'], 'current_password_required');
      });
    }
  });

  test('logout clears the session', () async {
    final loggedOut = await identity.logout();
    expect(loggedOut.isSuccess, isTrue);

    final current = await identity.getCurrentIdentity();
    expect(current.isSuccess, isTrue);
    expect(current.dataOrNull, isNull, reason: 'logout must clear the session cookie');
  });
}
