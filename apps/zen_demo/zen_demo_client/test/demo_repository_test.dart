import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zen_identity/zen_identity.dart';
import 'package:zen_transport/zen_transport.dart';

import 'package:zen_demo_client/src/demo_repository.dart';

/// Unit tests for DemoRepository with a stubbed http.Client (the injectable session client),
/// wrapped in a PassthroughSessionClient because the repository now takes a ZenSessionClient:
/// its WebSocket handshake has to carry the session, and only that type can produce it.
/// Passthrough adds nothing to these HTTP assertions - it forwards to the MockClient unchanged.
/// The live stack is exercised by the e2e suite;
/// here we assert the wiring: correct path, method, Accept-Language, forced transport format,
/// and typed parse/error handling. No live server.
void main() {
  group('DemoRepository', () {
    test('ping(json) GETs /api/v1/demo/ping with json format and Accept-Language', () async {
      late http.Request seen;
      final client = MockClient((request) async {
        seen = request;
        return http.Response(
          '{"message":"Server is alive","timestampMs":"1"}',
          200,
          headers: {'content-type': 'application/json', 'x-zen-transport': 'json'},
        );
      });
      final repo = DemoRepository(
        baseUrl: 'http://localhost:8080',
        session: PassthroughSessionClient(client),
      );

      final result = await repo.ping(format: ZenTransportFormat.json, language: 'en');

      expect(seen.method, 'GET');
      expect(seen.url.path, '/api/v1/demo/ping');
      expect(seen.headers['X-Zen-Transport'], 'json');
      expect(seen.headers['Accept-Language'], 'en');
      expect(result.isSuccess, isTrue);
      expect(result.dataOrNull?.message, 'Server is alive');
    });

    test('ping(protobuf) forces the protobuf transport header', () async {
      late http.Request seen;
      final client = MockClient((request) async {
        seen = request;
        final body = Ping(message: 'Server is alive').writeToBuffer();
        return http.Response.bytes(
          body,
          200,
          headers: {'content-type': 'application/x-protobuf', 'x-zen-transport': 'protobuf'},
        );
      });
      final repo = DemoRepository(
        baseUrl: 'http://localhost:8080',
        session: PassthroughSessionClient(client),
      );

      final result = await repo.ping(format: ZenTransportFormat.protobuf, language: 'uk');

      expect(seen.headers['X-Zen-Transport'], 'protobuf');
      expect(seen.headers['Accept-Language'], 'uk');
      expect(result.isSuccess, isTrue);
    });

    test('terms GETs /api/v1/demo/terms with Accept-Language', () async {
      late http.Request seen;
      final client = MockClient((request) async {
        seen = request;
        return http.Response(
          '{"content":"# Terms","contentType":"text/markdown"}',
          200,
          headers: {'content-type': 'application/json', 'x-zen-transport': 'json'},
        );
      });
      final repo = DemoRepository(
        baseUrl: 'http://localhost:8080',
        session: PassthroughSessionClient(client),
      );

      final result = await repo.terms(language: 'uk');

      expect(seen.url.path, '/api/v1/demo/terms');
      expect(seen.headers['Accept-Language'], 'uk');
      expect(result.dataOrNull?.contentType, 'text/markdown');
    });

    test('profile surfaces a ZenError on 401 (the demo error path)', () async {
      final client = MockClient((request) async {
        return http.Response(
          '{"code":"unauthorized","message":"Authentication required"}',
          401,
          headers: {'content-type': 'application/json', 'x-zen-transport': 'json'},
        );
      });
      final repo = DemoRepository(
        baseUrl: 'http://localhost:8080',
        session: PassthroughSessionClient(client),
      );

      final result = await repo.profile();

      expect(result.isFailure, isTrue);
      expect(result.errorOrNull?.message, isNotEmpty);
    });
  });

  // Wired as main.dart wires it: the identity repository is the recovery of both repositories.
  group('a refused profile request', () {
    late String cookieOwner;
    late bool accessValid;
    late List<String> profileRequests;
    late Completer<void> profileAnswer;
    late SupabaseIdentityRepository identity;
    late DemoRepository demo;

    http.Response json(int status, String body) => http.Response(
      body,
      status,
      headers: {'content-type': 'application/json', 'x-zen-transport': 'json'},
    );

    setUp(() async {
      profileRequests = [];
      profileAnswer = Completer<void>();
      final session = PassthroughSessionClient(
        MockClient((request) async {
          switch (request.url.path) {
            case '/api/v1/auth/login':
              cookieOwner = request.body.contains('bob@') ? 'bob' : 'alice';
              accessValid = true;
              return json(200, '{"id":"$cookieOwner"}');
            case '/api/v1/auth/refresh':
              accessValid = true;
              return json(200, '{"id":"$cookieOwner"}');
            default:
              profileRequests.add(cookieOwner);
              if (accessValid) return json(200, '{"email":"$cookieOwner@b.com"}');
              await profileAnswer.future;
              return json(401, '{"code":"unauthorized","message":"Authentication required"}');
          }
        }),
      );
      ZenSessionRecovery recoverSession() => identity;
      identity = SupabaseIdentityRepository(
        client: ZenClient(
          baseUrl: 'http://localhost:8080',
          format: ZenTransportFormat.json,
          httpClient: session,
          recoverSession: recoverSession,
        ),
      );
      demo = DemoRepository(
        baseUrl: 'http://localhost:8080',
        session: session,
        recoverSession: recoverSession,
      );
      await identity.loginWithEmail(email: 'alice@b.com', password: 'secret1');
      accessValid = false;
    });

    test('is sent again once the same person has a renewed session', () async {
      profileAnswer.complete();

      expect((await demo.profile()).dataOrNull?.email, 'alice@b.com');
      expect(profileRequests, ['alice', 'alice']);
    });

    test('is not sent again as the person who signed in meanwhile', () async {
      final profile = demo.profile();
      await pumpEventQueue();
      await identity.loginWithEmail(email: 'bob@b.com', password: 'secret1');
      profileAnswer.complete();

      expect((await profile).isFailure, isTrue);
      expect(profileRequests, ['alice']);
    });
  });
}
