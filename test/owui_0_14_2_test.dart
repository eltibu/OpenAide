// What OpenAide does with Open WebUI 0.14.1 and 0.14.2, without a server:
// short sign-ins kept with a native session, the browser sign-in through an
// approved login request, and the one folder list.
import 'dart:convert';

import 'package:flutter/material.dart' show Color;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nexus_assistant/core/api/openwebui_client.dart';
import 'package:nexus_assistant/core/api/server_version.dart';
import 'package:nexus_assistant/core/auth/token_keeper.dart';
import 'package:nexus_assistant/features/auth/sso_login_screen.dart';
import 'package:nexus_assistant/features/chat/shared_folders.dart';
import 'package:nexus_assistant/features/library/canvas_view.dart';
import 'package:nexus_assistant/features/library/library_api.dart';
import 'package:nexus_assistant/features/notes/note_links_history.dart';
import 'package:nexus_assistant/features/workspace/models_api.dart';

String jwt(Map<String, dynamic> claims) {
  String part(Object o) =>
      base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
  return '${part({'alg': 'HS256'})}.${part(claims)}.sig';
}

SessionCredentials creds(String token, String refresh, int expiresAt) =>
    SessionCredentials(
      token: token,
      refreshToken: refresh,
      expiresAt: expiresAt,
      sessionId: 's1',
    );

void main() {
  test('0.14.1 and 0.14.2 are told apart', () {
    expect(isOwui0141({'version': '0.14.1'}), isTrue);
    expect(isOwui0141({'version': '0.14.0'}), isFalse);
    expect(isOwui0142({'version': '0.14.2'}), isTrue);
    expect(isOwui0142({'version': '0.14.1'}), isFalse);
    expect(
      isOwui0142({
        'version': '0.14.2',
        'features': {'auth_sessions': false},
      }),
      isFalse,
    );
  });

  test("Open WebUI's own browser cookies are never sent back", () {
    expect(
      gateCookies('portal=abc; token=jwt; refresh_token=r; other=1'),
      'portal=abc; other=1',
    );
    expect(gateCookies('token=jwt'), isNull);
    expect(gateCookies(null), isNull);
    expect(gateCookies(' '), isNull);
  });

  test('credentials read and write the server shape', () {
    final c = SessionCredentials.fromJson({
      'session_id': 's1',
      'token': 'a',
      'token_type': 'Bearer',
      'expires_at': 100,
      'refresh_token': 'r',
      'refresh_expires_at': 900,
    })!;
    expect(c.sessionId, 's1');
    expect(c.refreshExpiresAt, 900);
    final again = SessionCredentials.decode(c.withPending('p').encode())!;
    expect(again.pendingRequestId, 'p');
    expect(again.refreshToken, 'r');
    // A sign-in answer without a refresh token isn't a session.
    expect(SessionCredentials.fromJson({'token': 'a'}), isNull);
  });

  test('a short sign-in asks for a native session, a long one does not', () {
    final now = nowSeconds();
    final short = OpenWebUiClient(
      baseUrl: 'https://x',
      token: jwt({'id': 'u', 'sid': 's', 'exp': now + 900}),
    );
    expect(short.needsNativeSession, isTrue);
    final long = OpenWebUiClient(
      baseUrl: 'https://x',
      token: jwt({'id': 'u', 'exp': now + 28 * 86400}),
    );
    expect(long.needsNativeSession, isFalse);
    expect(
      OpenWebUiClient(baseUrl: 'https://x', token: 'sk-123').needsNativeSession,
      isFalse,
    );
  });

  test('the keeper renews before the token runs out, once at a time', () async {
    var now = 1000;
    final bodies = <Map>[];
    final mock = MockClient((req) async {
      expect(req.url.path, '/api/v1/auths/sessions/refresh');
      // A native client: no browser cookies.
      expect(req.headers['Cookie'], 'portal=1');
      final body = jsonDecode(req.body) as Map;
      bodies.add(body);
      return http.Response(
        jsonEncode({
          'session_id': 's1',
          'token': 'a${bodies.length + 1}',
          'expires_at': now + 900,
          'refresh_token': 'r${bodies.length + 1}',
          'refresh_expires_at': now + 9000,
        }),
        200,
      );
    });
    final saved = <SessionCredentials>[];
    final keeper = TokenKeeper(
      baseUrl: 'https://x',
      credentials: creds('a1', 'r1', 1900),
      cookie: 'portal=1; token=old',
      httpClient: mock,
      clock: () => now,
      onChange: (c) async => saved.add(c),
    );
    expect(await keeper.fresh(), 'a1');
    expect(bodies, isEmpty);
    now = 1850;
    final both = await Future.wait([keeper.fresh(), keeper.fresh()]);
    expect(both, ['a2', 'a2']);
    expect(bodies, hasLength(1));
    expect(bodies.single['refresh_token'], 'r1');
    // The request id was saved before the refresh went out.
    expect(saved.first.pendingRequestId, bodies.single['request_id']);
    expect(saved.last.refreshToken, 'r2');
    expect(saved.last.pendingRequestId, isNull);
    keeper.dispose();
  });

  test('a lost answer is retried with the same request id', () async {
    final ids = <String>[];
    var fail = true;
    final mock = MockClient((req) async {
      ids.add('${(jsonDecode(req.body) as Map)['request_id']}');
      if (fail) throw http.ClientException('lost');
      return http.Response(
        jsonEncode({'token': 'a2', 'refresh_token': 'r2', 'expires_at': 99999}),
        200,
      );
    });
    final keeper = TokenKeeper(
      baseUrl: 'https://x',
      credentials: creds('a1', 'r1', 0),
      httpClient: mock,
      clock: () => 1000,
    );
    await expectLater(keeper.fresh(), throwsA(isA<http.ClientException>()));
    fail = false;
    expect(await keeper.fresh(), 'a2');
    expect(ids, hasLength(2));
    expect(ids.first, ids.last);
    keeper.dispose();
  });

  test('a refused refresh token ends the session', () async {
    var ended = false;
    final keeper = TokenKeeper(
      baseUrl: 'https://x',
      credentials: creds('a1', 'r1', 0),
      httpClient: MockClient(
        (_) async => http.Response('{"detail":"no"}', 401),
      ),
      clock: () => 1000,
      onEnded: () => ended = true,
    );
    await expectLater(keeper.fresh(), throwsA(isA<SessionEnded>()));
    expect(ended, isTrue);
    expect(keeper.ended, isTrue);
  });

  test(
    'a request refused for an expired token renews and goes again',
    () async {
      var refreshes = 0;
      final seen = <String?>[];
      final mock = MockClient((req) async {
        if (req.url.path.endsWith('/sessions/refresh')) {
          refreshes++;
          return http.Response(
            jsonEncode({
              'token': 'new',
              'refresh_token': 'r2',
              'expires_at': nowSeconds() + 900,
            }),
            200,
          );
        }
        seen.add(req.headers['Authorization']);
        return req.headers['Authorization'] == 'Bearer new'
            ? http.Response('{"id":"u"}', 200)
            : http.Response('{"detail":"expired"}', 401);
      });
      final keeper = TokenKeeper(
        baseUrl: 'https://x',
        credentials: creds('old', 'r1', nowSeconds() + 900),
        httpClient: mock,
      );
      final client = OpenWebUiClient(
        baseUrl: 'https://x',
        httpClient: mock,
        keeper: keeper,
      );
      expect(await client.me(), {'id': 'u'});
      expect(seen, ['Bearer old', 'Bearer new']);
      expect(refreshes, 1);
      expect(client.token, 'new');
      keeper.dispose();
    },
  );

  test('the browser sign-in code comes back to the loopback address', () {
    expect(loopbackCode('$loopbackCallback?code=abc&state=xyz'), (
      code: 'abc',
      state: 'xyz',
    ));
    expect(loopbackCode('https://chat.example/auth?code=abc&state=x'), isNull);
    expect(loopbackCode(loopbackCallback), isNull);
    // The server accepts only this phone's own http address, no query.
    final callback = Uri.parse(loopbackCallback);
    expect(callback.scheme, 'http');
    expect(callback.host, '127.0.0.1');
    expect(callback.hasPort, isTrue);
  });

  test('PKCE pairs match what the server checks', () {
    final p = Pkce.create();
    expect(p.verifier.length, inInclusiveRange(43, 128));
    expect(p.challenge.length, 43);
    expect(p.state.length, greaterThanOrEqualTo(32));
    expect(RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(p.state), isTrue);
    // RFC 7636 appendix B.
    expect(
      Pkce.challengeOf('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk'),
      'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM',
    );
  });

  test(
    'the login request and code exchange send what the server expects',
    () async {
      final sent = <String, Map>{};
      final mock = MockClient((req) async {
        sent[req.url.path] = jsonDecode(req.body) as Map;
        if (req.url.path.endsWith('/requests')) {
          return http.Response('{"session_id":"req-1"}', 200);
        }
        return http.Response(
          jsonEncode({
            'session_id': 'req-1',
            'token': 'a',
            'refresh_token': 'r',
            'expires_at': 5,
          }),
          200,
        );
      });
      final client = OpenWebUiClient(baseUrl: 'https://x', httpClient: mock);
      final pkce = Pkce.create();
      final id = await client.requestBrowserSignIn(
        name: 'OpenAide',
        redirectUri: loopbackCallback,
        pkce: pkce,
      );
      expect(id, 'req-1');
      expect(sent['/api/v1/auths/sessions/requests'], {
        'name': 'OpenAide',
        'redirect_uri': loopbackCallback,
        'state': pkce.state,
        'code_challenge': pkce.challenge,
      });
      final c = await client.exchangeBrowserSignIn(
        sessionId: 'req-1',
        code: 'code',
        pkce: pkce,
        redirectUri: loopbackCallback,
      );
      expect(c.refreshToken, 'r');
      expect(
        sent['/api/v1/auths/sessions/exchange']!['code_verifier'],
        pkce.verifier,
      );
    },
  );

  test('your folder list leaves out folders others shared (0.14.1)', () async {
    final client = OpenWebUiClient(
      baseUrl: 'https://x',
      httpClient: MockClient(
        (_) async => http.Response(
          jsonEncode([
            {'id': 'a', 'name': 'Mine', 'user_id': 'me'},
            {
              'id': 'b',
              'name': 'Theirs',
              'user_id': 'them',
              'owner_name': 'Sam',
              'write_access': true,
            },
          ]),
          200,
        ),
      ),
    );
    expect((await client.folders(me: 'me')).map((f) => f.id), ['a']);
    expect((await client.folders()).map((f) => f.id), ['a', 'b']);
  });

  test('shared folders come from the one list on 0.14.1', () {
    final list = [
      {'id': 'a', 'name': 'Mine', 'user_id': 'me'},
      {'id': 'b', 'name': 'Theirs', 'user_id': 'them', 'write_access': true},
      {'id': 'c', 'name': 'Read', 'user_id': 'them', 'write_access': false},
    ];
    final shared = sharedFoldersIn(list, 'me', combined: true);
    expect(shared.map((f) => f.id), ['b', 'c']);
    expect(shared.first.writable, isTrue);
    expect(shared.last.writable, isFalse);
    // The old /shared answer.
    final old = sharedFoldersIn(
      [
        {'id': 'b', 'user_id': 'them', 'permission': 'write'},
      ],
      'me',
      combined: false,
    );
    expect(old.single.writable, isTrue);
  });

  test('a fresh sign-in being needed is said plainly', () {
    expect(
      friendlyApiError(403, 'reauthentication_required'),
      contains('fresh sign-in'),
    );
  });

  test('models can take audio and video as they are (0.14.1)', () {
    expect(modelCapabilities['audio_input'], isNotNull);
    expect(modelCapabilities['video_input'], isNotNull);
    expect(owui0141Capabilities, {'audio_input', 'video_input'});
  });

  test('library items read the server shape', () {
    final a = Artifact({
      'id': 'a1',
      'title': 'Budget',
      'version_id': 'v2',
      'write_access': true,
      'data': {
        'files': [
          {'path': 'index.html', 'content_type': 'text/html', 'size': 10},
        ],
        'tools': [
          {'id': 'calendar', 'name': 'Calendar'},
        ],
      },
      'updated_at': 1765000000000000000,
    });
    expect(a.files.single['path'], 'index.html');
    expect(a.tools, ['Calendar']);
    expect(a.updatedAt, 1765000000);
    final c = CanvasBoard({
      'id': 'c1',
      'title': 'Plan',
      'data': {
        'nodes': {
          'n1': {
            'type': 'text',
            'x': 0,
            'y': 0,
            'width': 100,
            'height': 50,
            'text': 'Start',
          },
          'n2': {
            'type': 'text',
            'x': 200,
            'y': 0,
            'width': 100,
            'height': 50,
            'text': 'End',
            'color': '4',
          },
          'd1': {
            'type': 'drawing',
            'x': 10,
            'y': 100,
            'strokes': [
              [
                [0, 0],
                [5, 5],
              ],
            ],
          },
          'bad': {'type': 'text'},
        },
        'edges': {
          'e1': {'fromNode': 'n1', 'toNode': 'n2', 'label': 'then'},
        },
      },
    });
    expect(c.nodes.map((n) => n.id), ['n1', 'n2', 'd1']);
    expect(c.nodes.last.strokes.single.last, (15.0, 105.0));
    expect(c.edges.single.label, 'then');
    final json = c.toJsonCanvas();
    expect((json['nodes'] as List).first['id'], 'n1');
    expect((json['edges'] as List).single['fromNode'], 'n1');
    expect(canvasColor('4'), isNotNull);
    expect(canvasColor('#ff0000'), const Color(0xFFFF0000));
    expect(canvasColor('nope'), isNull);
    final bounds = canvasBounds(c.nodes);
    expect(bounds.left, lessThan(0));
    expect(bounds.right, greaterThan(300));
  });

  test('a backlink says which note and page it comes from', () {
    expect(
      backlinkTitle({'note_title': 'Trip', 'page_title': 'Day 1'}),
      'Trip › Day 1',
    );
    expect(backlinkTitle({'note_title': 'Trip', 'page_title': 'Trip'}), 'Trip');
    expect(backlinkTitle({}), 'Untitled');
  });
}
