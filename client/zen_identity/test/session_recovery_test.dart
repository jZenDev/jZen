import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:zen_core/zen_core.dart' show ZenResult;
import 'package:zen_identity/zen_identity.dart' show SupabaseIdentityRepository;
import 'package:zen_transport/zen_transport.dart';

/// A server and the one cookie jar its device holds.
///
/// It keeps the property the whole suite is about: a request is served as whoever owns the cookie
/// when it arrives, whoever meant to send it. Access tokens never work until they are renewed.
class _Device {
  /// Whose cookies the device holds, or null for none.
  String? cookieOwner;

  /// Whether the access token in that cookie is still good.
  bool accessValid = false;

  /// Every write, as `METHOD path as <person the cookie named>`, refused ones included.
  final List<String> writes = [];

  int refreshes = 0;

  /// Holds back the first answer from a path until completed.
  final Map<String, Completer<void>> gates = {};

  late final ZenClient client = ZenClient(
    baseUrl: 'http://test.local',
    format: ZenTransportFormat.json,
    httpClient: MockClient(_serve),
    recoverSession: () => repository,
  );

  late final SupabaseIdentityRepository repository = SupabaseIdentityRepository(client: client);

  Completer<void> hold(String path) => gates[path] = Completer<void>();

  Future<http.Response> _serve(http.Request request) async {
    final path = request.url.path;
    final sentBy = cookieOwner;
    final gate = gates.remove(path);

    switch (path) {
      case '/api/v1/auth/login':
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        // Cookies are stored as the answer arrives, which is before its body has been read.
        if (body['password'] == 'wrong-1') {
          await gate?.future;
          return _refused();
        }
        final person = (body['email'] as String).split('@').first;
        cookieOwner = person;
        accessValid = true;
        await gate?.future;
        return _identity(person);
      case '/api/v1/auth/register':
        await gate?.future;
        return _identity('newcomer', emailVerified: false);
      case '/api/v1/auth/confirm' || '/api/v1/auth/session':
        cookieOwner = 'bob';
        accessValid = true;
        await gate?.future;
        return _identity('bob');
      case '/api/v1/auth/logout':
        cookieOwner = null;
        accessValid = false;
        await gate?.future;
        return _noContent();
      case '/api/v1/auth/refresh':
        refreshes++;
        await gate?.future;
        if (sentBy == null) return _refused();
        cookieOwner = sentBy;
        accessValid = true;
        return _identity(sentBy);
      case '/api/v1/auth/identity':
        await gate?.future;
        return sentBy == null || !accessValid ? _noContent() : _identity(sentBy);
      default:
        writes.add('${request.method} $path as $sentBy');
        final accepted = accessValid;
        await gate?.future;
        return accepted ? _noContent() : _refused();
    }
  }

  http.Response _noContent() => http.Response('', 204, headers: {'x-zen-transport': 'json'});

  http.Response _refused() => _json(ZenError(code: 'unauthorized').toProto3Json(), 401);

  http.Response _identity(String id, {bool emailVerified = true}) =>
      _json(Identity(id: id, emailVerified: emailVerified).toProto3Json(), 200);

  http.Response _json(Object? body, int status) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json', 'x-zen-transport': 'json'},
  );
}

/// A refused request made while one person is signed in must never be sent again as another.
void main() {
  const ledger = '/api/v1/ledger';
  const language = '/api/v1/auth/language';
  const password = '/api/v1/auth/password';
  const refresh = '/api/v1/auth/refresh';
  const login = '/api/v1/auth/login';

  /// The three ways a write leaves on the session client: the application's own request, and the
  /// two the repository makes itself.
  final writes =
      <String, ({String path, String line, Future<ZenResult<Object?>> Function(_Device) send})>{
        'an application request': (
          path: ledger,
          line: 'POST $ledger as alice',
          send: (device) => device.client.post(Identity.new, ledger),
        ),
        'setLanguage': (
          path: language,
          line: 'PUT $language as alice',
          send: (device) => device.repository.setLanguage('uk'),
        ),
        'setPassword': (
          path: password,
          line: 'POST $password as alice',
          send: (device) => device.repository.setPassword(password: 'new-1', currentPassword: 'o'),
        ),
      };

  late _Device device;

  Future<void> signIn(String person) async {
    final result = await device.repository.loginWithEmail(email: '$person@b.com', password: 'pw-1');
    expect(result.dataOrNull?.id, person);
  }

  void expectRefused(ZenResult<Object?> result) =>
      expect(result.errorOrNull?.internalData?['code'], 'unauthorized');

  setUp(() => device = _Device());

  for (final MapEntry(key: name, value: write) in writes.entries) {
    group(name, () {
      test("is replayed exactly once when the sender's own session is renewed", () async {
        await signIn('alice');
        device.accessValid = false;

        final result = await write.send(device);

        expect(result.isSuccess, isTrue);
        expect(device.writes, [write.line, write.line]);
        expect(device.refreshes, 1);
      });

      test('is not replayed when somebody else signed in before the 401 arrived', () async {
        await signIn('alice');
        device.accessValid = false;
        final answer = device.hold(write.path);

        final pending = write.send(device);
        await pumpEventQueue();
        await signIn('bob');
        answer.complete();

        expectRefused(await pending);
        expect(device.writes, [write.line]);
      });

      test('is not replayed when somebody else signed in while the renewal ran', () async {
        await signIn('alice');
        device.accessValid = false;
        final renewal = device.hold(refresh);

        final pending = write.send(device);
        await pumpEventQueue();
        expect(device.refreshes, 1);
        await signIn('bob');
        renewal.complete();

        expectRefused(await pending);
        expect(device.writes, [write.line]);
      });
    });
  }

  group('the session is known, so its requests are replayed, after', () {
    test('a launch that resumed it from the stored refresh token', () async {
      device.cookieOwner = 'alice';
      await device.repository.refreshSession();
      device.accessValid = false;

      expect((await device.repository.setLanguage('uk')).isSuccess, isTrue);
      expect(device.writes, hasLength(2));
    });

    test('a launch that found it still live', () async {
      device
        ..cookieOwner = 'alice'
        ..accessValid = true;
      await device.repository.getCurrentIdentity();
      device.accessValid = false;

      expect((await device.repository.setLanguage('uk')).isSuccess, isTrue);
      expect(device.writes, hasLength(2));
    });

    test('an email link opened it', () async {
      await device.repository.confirmEmailLink(tokenHash: 'hash', type: 'signup');
      device.accessValid = false;

      expect((await device.repository.setLanguage('uk')).isSuccess, isTrue);
      expect(device.writes, hasLength(2));
    });

    test('an identity probe answered "nobody" because the access token had run out', () async {
      await signIn('alice');
      device.accessValid = false;
      expect((await device.repository.getCurrentIdentity()).dataOrNull, isNull);

      expect((await device.repository.setLanguage('uk')).isSuccess, isTrue);
    });

    test('a sign-in attempt that failed', () async {
      await signIn('alice');
      await device.repository.loginWithEmail(email: 'bob@b.com', password: 'wrong-1');
      device.accessValid = false;

      expect((await device.repository.setLanguage('uk')).isSuccess, isTrue);
    });

    test('a registration that still waits for its confirmation email', () async {
      await signIn('alice');
      await device.repository.registerWithEmail(email: 'new@b.com', password: 'pw-1');
      device.accessValid = false;

      expect((await device.repository.setLanguage('uk')).isSuccess, isTrue);
      expect(device.writes.last, 'PUT $language as alice');
    });
  });

  group('a refused request is not sent again when', () {
    late Completer<void> answer;
    late Future<ZenResult<void>> pending;

    setUp(() async {
      await signIn('alice');
      device.accessValid = false;
      answer = device.hold(language);
      pending = device.repository.setLanguage('uk');
      await pumpEventQueue();
    });

    tearDown(() async {
      expectRefused(await pending);
      expect(device.writes, ['PUT $language as alice']);
    });

    test('an email link signed somebody else in', () async {
      await device.repository.confirmEmailLink(tokenHash: 'hash', type: 'signup');
      answer.complete();
    });

    test('a legacy email link signed somebody else in', () async {
      await device.repository.exchangeLinkSession(accessToken: 'token');
      answer.complete();
    });

    test("somebody else's sign-in has set its cookies but is not read yet", () async {
      final loginAnswer = device.hold(login);
      final bob = device.repository.loginWithEmail(email: 'bob@b.com', password: 'pw-1');
      await pumpEventQueue();
      expect(device.cookieOwner, 'bob');
      answer.complete();
      await pending;
      loginAnswer.complete();
      await bob;
    });

    test("its own renewal succeeded while somebody else's sign-in was under way", () async {
      // Whose cookies a replay would carry depends on which answer landed last, and nobody knows.
      final renewal = device.hold(refresh);
      answer.complete();
      await pumpEventQueue();
      expect(device.refreshes, 1);
      final loginAnswer = device.hold(login);
      final bob = device.repository.loginWithEmail(email: 'bob@b.com', password: 'pw-1');
      await pumpEventQueue();
      renewal.complete();
      await pending;
      loginAnswer.complete();
      await bob;
    });

    test('its sender signed out', () async {
      await device.repository.logout();
      answer.complete();
      await pending;
      expect(device.repository.currentSession, isNull);
      // The server would refuse it anyway, for want of a cookie. It must not even be asked.
      expect(device.refreshes, 0);
    });

    test('its sender came back after somebody else', () async {
      await signIn('bob');
      await signIn('alice');
      answer.complete();
    });

    test('the cookies became somebody else\'s without a sign-in here', () async {
      // Another browser tab shares the cookies but not this repository.
      device.cookieOwner = 'bob';
      answer.complete();
      await pending;
      expect(device.repository.currentSession, isNull, reason: 'the one on screen is not Bob');
    });
  });

  test('a waiting request is replayed when its own sender signed in again meanwhile', () async {
    await signIn('alice');
    device.accessValid = false;
    final answer = device.hold(language);
    final pending = device.repository.setLanguage('uk');
    await pumpEventQueue();

    await signIn('alice');
    answer.complete();

    expect((await pending).isSuccess, isTrue);
    expect(device.writes, ['PUT $language as alice', 'PUT $language as alice']);
  });

  test("a late renewal that turned out to be a stranger's does not undo a sign-in", () async {
    await signIn('alice');
    // Another browser tab changed the cookies, and then Bob signed in here.
    device.cookieOwner = 'carol';
    final renewalAnswer = device.hold(refresh);
    final renewal = device.repository.renewSession();
    await pumpEventQueue();
    await signIn('bob');
    final bobs = device.repository.currentSession;
    expect(bobs, isNotNull);

    renewalAnswer.complete();

    expect(await renewal, isFalse);
    expect(device.repository.currentSession, same(bobs));
  });

  test('a late answer about the previous person does not undo a sign-in', () async {
    await signIn('alice');
    final probeAnswer = device.hold('/api/v1/auth/identity');
    final refreshAnswer = device.hold(refresh);
    final probe = device.repository.getCurrentIdentity();
    final refreshed = device.repository.refreshSession();
    await pumpEventQueue();
    await signIn('bob');
    final bobs = device.repository.currentSession;

    probeAnswer.complete();
    refreshAnswer.complete();
    await probe;
    await refreshed;

    expect(device.repository.currentSession, same(bobs));
  });
}
