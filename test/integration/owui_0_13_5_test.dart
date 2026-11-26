// Runs against a real Open WebUI 0.13.5 or newer; see server_sync_test.dart.
// What OpenAide does with 0.13.5: terminals called machines (old addresses
// moved), router models in place of arena models, folder chat priorities,
// note tags, notes kept in folders, and automations with a webhook that
// can be shared.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_assistant/core/api/openwebui_client.dart';
import 'package:nexus_assistant/core/api/server_version.dart';
import 'package:nexus_assistant/core/models/chat.dart';
import 'package:nexus_assistant/features/admin/integrations_screen.dart';
import 'package:nexus_assistant/features/admin/router_models_screen.dart';
import 'package:nexus_assistant/features/automations/automations_api.dart';
import 'package:nexus_assistant/features/chat/chat_controller.dart';
import 'package:nexus_assistant/features/chat/folder_board.dart';
import 'package:nexus_assistant/features/notes/notes_api.dart';
import 'package:nexus_assistant/features/terminal/terminal_api.dart';
import 'package:nexus_assistant/features/workspace/access_editor.dart';

void main() {
  final url = Platform.environment['OWUI_URL'];
  final email = Platform.environment['OWUI_EMAIL'];
  final password = Platform.environment['OWUI_PASSWORD'];
  var skip = url == null ? 'Set OWUI_URL, OWUI_EMAIL, OWUI_PASSWORD' : null;
  late OpenWebUiClient client;

  setUpAll(() async {
    if (url == null) return;
    final c = OpenWebUiClient(baseUrl: url);
    final version =
        '${((await c.send('GET', '/api/version')) as Map)['version']}';
    if (!serverAtLeast(version, 0, 13, 5)) {
      skip = 'Open WebUI $version is older than 0.13.5';
    }
  });

  setUp(() async {
    if (skip != null) return;
    client = OpenWebUiClient(baseUrl: url!);
    await client.signIn(email!, password!);
    await client.config();
  });

  Future<String> newFolder(String name) async {
    final folder = await client.send(
      'POST',
      '/api/v1/folders/',
      body: {'name': '$name ${DateTime.now().microsecondsSinceEpoch}'},
    ) as Map;
    final id = '${folder['id']}';
    addTearDown(
      () => client.send(
        'DELETE',
        '/api/v1/folders/$id',
        query: {'delete_contents': 'true'},
      ),
    );
    return id;
  }

  test('terminals are reached at their new machines address', () async {
    if (skip != null) return markTestSkipped(skip!);
    expect(client.machines, isTrue);
    final servers = await terminalServers(client);
    expect(servers.map((s) => s.id), contains('local'));
    // The admin list answers MACHINE_CONNECTIONS.
    final res = await client.send('GET', terminalServerKind.path) as Map;
    expect(res.containsKey('MACHINE_CONNECTIONS'), isTrue);
    expect(terminalServerKind.listIn(res), isNotEmpty);
    // A client that hasn't read the version yet finds it too.
    final fresh = OpenWebUiClient(baseUrl: url!);
    await fresh.signIn(email!, password!);
    expect(fresh.machines, isNull);
    expect(await terminalServers(fresh), isNotEmpty);
    expect(fresh.machines, isTrue);
  });

  test('a chat keeps its machine', () async {
    if (skip != null) return markTestSkipped(skip!);
    final chat = await client.createChat(
      Chat(id: '', title: 'Machine chat', messages: {}, models: ['fake']),
    );
    addTearDown(() => client.deleteChat(chat.id));
    // The app sends both names, as it does not know which the server reads.
    await client.patchChat(chat.id, {
      'machine_id': 'local',
      'terminal_id': 'local',
      'working_directory': '',
    });
    final saved = await client.chat(chat.id);
    expect(saved.extra['machine_id'], 'local');
    expect(chatTerminalChoice(saved), 'local');
    await client.patchChat(chat.id, {'machine_id': null, 'terminal_id': null});
    expect(chatTerminalChoice(await client.chat(chat.id)), '');
  });

  test('router models are saved and show up as models', () async {
    if (skip != null) return markTestSkipped(skip!);
    final before = await client.send('GET', routerModelsPath) as Map;
    addTearDown(() => client.send('POST', routerModelsPath, body: before));
    final router = routerModel(
      id: 'nexus-router',
      name: 'Nexus Router',
      description: 'Picks a model',
      routes: const [
        RouterRoute('fake'),
        RouterRoute('fake', pattern: r'(?i)\bcode\b'),
      ],
    );
    final saved = await client.send(
      'POST',
      routerModelsPath,
      body: {
        'ROUTER_MODELS': [router],
      },
    ) as Map;
    final back = (saved['ROUTER_MODELS'] as List).single as Map;
    expect(back['id'], 'nexus-router');
    final routes = [
      for (final r in back['meta']['routes'] as List)
        RouterRoute.fromJson(r as Map),
    ];
    expect(routes.map((r) => r.kind), ['pattern', 'default']);
    final models = await client.send('GET', '/api/models') as Map;
    final listed = [
      for (final m in models['data'] as List)
        if (m['id'] == 'nexus-router') m,
    ];
    expect(listed, hasLength(1));
    expect(listed.single['owned_by'], 'router');
    // A route can't use another router.
    await expectLater(
      client.send(
        'POST',
        routerModelsPath,
        body: {
          'ROUTER_MODELS': [
            router,
            routerModel(
              id: 'loop',
              name: 'Loop',
              routes: const [RouterRoute('nexus-router')],
            ),
          ],
        },
      ),
      throwsA(isA<ApiException>()),
    );
  });

  test('a folder chat gets a priority and is sorted by it', () async {
    if (skip != null) return markTestSkipped(skip!);
    final id = await newFolder('Priorities');
    final low = await client.createChat(
      Chat(id: '', title: 'Low one', messages: {}, models: ['fake']),
    );
    final urgent = await client.createChat(
      Chat(id: '', title: 'Urgent one', messages: {}, models: ['fake']),
    );
    for (final c in [low, urgent]) {
      await client.moveChat(c.id, id);
    }
    await client.send(
      'PATCH',
      '/api/v1/folders/$id/chats/${low.id}/priority',
      body: {'priority': 'low'},
    );
    await client.send(
      'PATCH',
      '/api/v1/folders/$id/chats/${urgent.id}/priority',
      body: {'priority': 'urgent'},
    );
    final page = await client.send(
      'GET',
      '/api/v1/folders/$id/shared/chats',
      query: folderChatQuery(page: 1, urgentFirst: true),
    ) as Map;
    final rows = [
      for (final c in page['chats'] as List)
        FolderChat({
          ...(c as Map).cast<String, dynamic>(),
          'folder_write': page['folder_permission'] == 'write',
        }),
    ];
    expect(rows.map((r) => r.title), ['Urgent one', 'Low one']);
    expect(rows.first.priority, 'urgent');
    expect(rows.first.canEditStatus, isTrue);
    // Cleared again.
    await client.send(
      'PATCH',
      '/api/v1/folders/$id/chats/${urgent.id}/priority',
      body: {'priority': null},
    );
    final again = await client.send(
      'GET',
      '/api/v1/folders/$id/shared/chats',
      query: folderChatQuery(page: 1),
    ) as Map;
    final row = (again['chats'] as List).firstWhere(
      (c) => c['id'] == urgent.id,
    );
    expect(FolderChat((row as Map).cast<String, dynamic>()).priority, isNull);
  });

  test('a note gets tags with colors and lives in a folder', () async {
    if (skip != null) return markTestSkipped(skip!);
    final api = NotesApi(client);
    final note = await api.create('Project brief', 'The plan.');
    addTearDown(() => api.delete(note.id));

    var tags = await api.addTag(note.id, 'Project X');
    expect(tags.map((t) => t.name), ['Project X']);
    tags = await api.setTagColor(note.id, 'Project X', 'blue');
    expect(tags.single.color, 'blue');
    expect((await api.allTags()).map((t) => t.name), contains('Project X'));
    final found = await api.search(tagIds: [tagIdOf('Project X')]);
    expect(found.map((n) => n.id), contains(note.id));
    tags = await api.removeTag(note.id, 'Project X');
    expect(tags, isEmpty);

    final folder = await newFolder('Notes');
    await api.moveToFolder(note.id, folder);
    expect((await api.get(note.id)).folderId, folder);
    expect((await api.inFolder(folder)).map((n) => n.id), [note.id]);
    await api.moveToFolder(note.id, null);
    expect((await api.get(note.id)).folderId, isNull);
    expect(await api.inFolder(folder), isEmpty);
  });

  test('an automation gets a webhook and can be shared', () async {
    if (skip != null) return markTestSkipped(skip!);
    final api = AutomationsApi(client);
    final a = await api.save(null, {
      'name': 'Form reply ${DateTime.now().millisecondsSinceEpoch}',
      'data': {
        'prompt': 'Reply to {{name}}',
        'model_id': 'fake',
        'rrule': '',
        'webhook': {'allow_get': false},
      },
      'is_active': true,
    });
    addTearDown(() => api.delete(a.id));
    final first = a.webhookUrl(client.baseUrl);
    expect(first, isNotNull);
    expect(a.accessGrants, isNotNull);

    final renewed = await api.regenerateToken(a.id);
    final second = renewed.webhookUrl(client.baseUrl);
    expect(second, isNotNull);
    expect(second, isNot(first));

    // Shared with a group, which may run it.
    final group = await client.send(
      'POST',
      '/api/v1/groups/create',
      body: {'name': 'Automation sharers', 'description': ''},
    ) as Map;
    addTearDown(
      () => client.send('DELETE', '/api/v1/groups/id/${group['id']}/delete'),
    );
    final grants = <Grant>[
      (type: 'group', id: '${group['id']}', permission: 'write'),
    ];
    await client.send(
      'POST',
      accessPath('automation', a.id),
      body: {'access_grants': writeGrants(grants)},
    );
    final shared = await api.get(a.id);
    expect(readGrants(shared.accessGrants), grants);

    // Turned off again.
    final off = await api.save(a.id, {
      'name': shared.name,
      'data': {...shared.data, 'webhook': null},
      'is_active': true,
    });
    expect(off.webhook, isNull);
  });
}
