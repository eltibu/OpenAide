// Runs against a real Open WebUI 0.14.2 or newer; see server_sync_test.dart.
// What OpenAide does with 0.14.2's short sign-ins: a native session that
// renews itself, and the browser sign-in as an approved login request.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_assistant/core/api/openwebui_client.dart';
import 'package:nexus_assistant/core/api/server_version.dart';
import 'package:nexus_assistant/core/auth/token_keeper.dart';
import 'package:nexus_assistant/features/auth/sso_login_screen.dart'
    show loopbackCallback, loopbackCode;
import 'package:nexus_assistant/features/chat/shared_folders.dart';
import 'package:nexus_assistant/features/library/library_api.dart';
import 'package:nexus_assistant/features/notes/notes_api.dart';

void main() {
  final url = Platform.environment['OWUI_URL'];
  final email = Platform.environment['OWUI_EMAIL'];
  final password = Platform.environment['OWUI_PASSWORD'];
  var skip = url == null ? 'Set OWUI_URL, OWUI_EMAIL, OWUI_PASSWORD' : null;

  setUpAll(() async {
    if (url == null) return;
    final config = await OpenWebUiClient(baseUrl: url).config();
    if (!isOwui0142(config)) {
      skip = 'Open WebUI ${config['version']} is older than 0.14.2';
    }
  });

  test('a short sign-in becomes a session that renews itself', () async {
    if (skip != null) return markTestSkipped(skip!);
    final client = OpenWebUiClient(baseUrl: url!);
    await client.signIn(email!, password!);
    expect(client.needsNativeSession, isTrue);
    final signInSid = jwtClaims(client.token!)['sid'] as String;
    final creds = await client.startNativeSession('OpenAide test');
    expect(creds, isNotNull);
    expect(creds!.refreshToken, isNotEmpty);

    final saved = <SessionCredentials>[];
    final keeper = TokenKeeper(
      baseUrl: url,
      credentials: creds,
      onChange: (c) async => saved.add(c),
    );
    client.keeper = keeper;
    // The sign-in's own short session is ended; the app's goes on.
    await client.endNativeSession(signInSid);
    expect((await client.me())['email'], email);

    final before = client.token;
    final renewed = await keeper.fresh(force: true);
    expect(renewed, isNot(before));
    expect(saved.last.refreshToken, isNot(creds.refreshToken));
    expect((await client.me())['email'], email);

    // The person's list of sign-ins names the app.
    final sessions = await client.send('GET', sessionsPath) as List;
    expect(sessions.any((s) => '$s'.contains('OpenAide test')), isTrue);

    // Signing out ends it on the server: renewing no longer works.
    await client.endNativeSession(keeper.credentials.sessionId);
    final again = TokenKeeper(baseUrl: url, credentials: keeper.credentials);
    await expectLater(again.fresh(force: true), throwsA(isA<SessionEnded>()));
    keeper.dispose();
  }, skip: skip);

  test(
    'the browser sign-in: a login request, approved, swapped for a session',
    () async {
      if (skip != null) return markTestSkipped(skip!);
      final app = OpenWebUiClient(baseUrl: url!);
      final pkce = Pkce.create();
      final id = await app.requestBrowserSignIn(
        name: 'OpenAide',
        redirectUri: loopbackCallback,
        pkce: pkce,
      );
      expect(id, isNotNull);

      // What the server's approval page does for the signed-in person.
      final person = OpenWebUiClient(baseUrl: url);
      await person.signIn(email!, password!);
      final info = await person.send('GET', '$sessionsPath/$id/request') as Map;
      expect(info['name'], 'OpenAide');
      final approved = await person.send(
        'POST',
        '$sessionsPath/$id/authorize',
        query: {'confirm': 'true'},
      ) as Map;
      final answer = loopbackCode('${approved['redirect_uri']}');
      expect(answer, isNotNull);
      expect(answer!.state, pkce.state);

      final creds = await app.exchangeBrowserSignIn(
        sessionId: id!,
        code: answer.code,
        pkce: pkce,
        redirectUri: loopbackCallback,
      );
      final signedIn = OpenWebUiClient(
        baseUrl: url,
        keeper: TokenKeeper(baseUrl: url, credentials: creds),
      );
      expect((await signedIn.me())['email'], email);
      // A code works once.
      await expectLater(
        app.exchangeBrowserSignIn(
          sessionId: id,
          code: answer.code,
          pkce: pkce,
          redirectUri: loopbackCallback,
        ),
        throwsA(isA<ApiException>()),
      );
      await signedIn.endNativeSession(creds.sessionId);
      signedIn.keeper!.dispose();
    },
    skip: skip,
  );

  test(
    'Library: artifacts open, rename and keep versions; canvases; pins',
    () async {
      if (skip != null) return markTestSkipped(skip!);
      final client = OpenWebUiClient(baseUrl: url!);
      await client.signIn(email!, password!);
      final api = LibraryApi(client);
      final made = Artifact(
        await client.send(
          'POST',
          '/api/v1/artifacts/create',
          body: {
            'title': 'OpenAide page',
            'operations': [
              {'op': 'put', 'path': 'index.html', 'content': '<h1>Hello</h1>'},
            ],
          },
        ) as Map,
      );
      try {
        final (list, total) = await api.artifacts(query: 'OpenAide page');
        expect(total, greaterThanOrEqualTo(1));
        expect(list.any((a) => a.id == made.id), isTrue);
        final renamed = await api.renameArtifact(made, 'OpenAide page 2');
        expect(renamed.title, 'OpenAide page 2');
        expect(
          (await api.artifact(made.id)).files.single['path'],
          'index.html',
        );
        final history = await api.artifactHistory(made.id);
        expect(history, isNotEmpty);
        // The page opens with the address the server gives, no headers.
        final view = await api.viewArtifact(made.id);
        final page = await HttpClient().getUrl(view.url).then((r) => r.close());
        expect(page.statusCode, 200);
        final html = await page
            .transform(const SystemEncoding().decoder)
            .join();
        expect(html, contains('Hello'));
        expect(view.usesTools, isFalse);
        // Back to the first version.
        final first = history.last;
        final back = await api.restoreArtifact(renamed, '${first['id']}');
        expect(back.versionId, '${first['id']}');

        await api.pin('artifact', made.id);
        expect(
          (await api.pins()).any((p) => p['resource_id'] == made.id),
          isTrue,
        );
        await api.unpin('artifact', made.id);
        expect(
          (await api.pins()).any((p) => p['resource_id'] == made.id),
          isFalse,
        );
      } finally {
        await api.deleteArtifact(made.id);
      }

      final board = await api.createCanvas('OpenAide board');
      try {
        await api.renameCanvas(board.id, 'OpenAide board 2');
        final got = await api.canvas(board.id);
        expect(got.title, 'OpenAide board 2');
        expect(got.nodes, isEmpty);
        final (boards, _) = await api.canvases(query: 'OpenAide board');
        expect(boards.any((c) => c.id == board.id), isTrue);
      } finally {
        await api.deleteCanvas(board.id);
      }
    },
    skip: skip,
  );

  test('notes: links to a page and its version history answer', () async {
    if (skip != null) return markTestSkipped(skip!);
    final client = OpenWebUiClient(baseUrl: url!);
    await client.signIn(email!, password!);
    final notes = NotesApi(client);
    final note = await notes.create('OpenAide linked', 'Hello');
    try {
      expect(await notes.backlinks(note.id), isA<List<Map>>());
      expect(await notes.backlinks(note.id, pageId: 'main'), isA<List<Map>>());
      final pageId = note.pages.isEmpty ? 'main' : note.pages.first.id;
      expect(await notes.history(note.id, pageId), isA<List<Map>>());
    } finally {
      await notes.delete(note.id);
    }
  }, skip: skip);

  test('your folder list and the shared ones stay apart (0.14.1)', () async {
    if (skip != null) return markTestSkipped(skip!);
    final client = OpenWebUiClient(baseUrl: url!);
    await client.signIn(email!, password!);
    final me = '${(await client.me())['id']}';
    final f = await client.send(
      'POST',
      '/api/v1/folders/',
      body: {'name': 'OpenAide own'},
    ) as Map;
    try {
      final mine = await client.folders(me: me);
      expect(mine.any((x) => x.id == f['id']), isTrue);
      final shared = await loadSharedFolders(client, me);
      expect(shared.any((x) => x.id == f['id']), isFalse);
    } finally {
      await client.send('DELETE', '/api/v1/folders/${f['id']}');
    }
  }, skip: skip);
}
